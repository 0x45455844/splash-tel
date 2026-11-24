#!/bin/sh
# tests/tuning-args.sh — gate for the SSD-cache / PLE / precision tuning knobs.
#
# What it protects: the two ways these knobs fail SILENTLY, which is the whole
# reason they are worth a test. (a) A knob set but never passed: the engine
# quietly runs its default and every later number is about a config nobody
# chose. (b) A boolean typo: `PERSISTENT_CACHE=yes` reads as "set" to a human
# and as "off" to `[ "$V" = "1" ]`, so the cache stays in $TMPDIR and nothing
# downstream differs from off — so the value is pinned to 0|1 before the start.
# It also pins the pair the engine refuses (--persistent-cache with
# --max-cache-disk 0: a cache meant to outlive the restart needs a quota to
# live in) and the deliberate ABSENCE of an engine_supports guard on these
# five: a box whose engine has no such flag does not set the value, and a
# guard would drop a value that WAS set without saying so.
#
# Run it after touching the tuning defaults / tune_check / do_up's argv:
#
#     sh tests/tuning-args.sh      # exits 0 and prints "ALL PASS"
#
# It never starts a real engine: the server is a script that records its argv
# and dies, the "ready" server is a python stub, everything runs against a
# throwaway HOME and a spare port (override with SPLASH_TEST_PORT=).
#
# The per-box value file is part of the contract now (tune.local: the file wins
# over the exported environment, and a line that does not parse is a refusal to
# start), so every run here points TUNE_LOCAL at the fixture directory: a
# tune.local belonging to the developer's own box must never impersonate a
# fixture, the same reason the five knobs are blanked below.

set -u

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ctl="$repo/splash-ctl"
PORT="${SPLASH_TEST_PORT:-8198}"
mkdir -p "$repo/.scratch"
t=$(mktemp -d "$repo/.scratch/tuning-args.XXXXXX") || exit 1
ready_pid=''
cleanup() {
    [ -n "$ready_pid" ] && kill "$ready_pid" 2>/dev/null
    rm -rf "$t"
}
trap cleanup EXIT INT TERM

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

mkdir -p "$t/home" "$t/bin"

# fake engine: help screen on `serve --help`, else record argv and die (so `up`
# reports the death instead of waiting for /ready forever).
# `fake-modern` lists the five flags in its help; `fake-bare` lists none of
# them, which is how a box with an older engine looks.
cat >"$t/bin/fake-modern" <<EOF
#!/bin/sh
if [ "\$2" = --help ]; then
    echo "usage: fake serve [--model M] [--persistent-cache] [--max-cache-disk S]"
    echo "                   [--ple-memory S] [--activations A] [--verify-rows R]"
    exit 0
fi
printf '%s\n' "\$@" >>"$t/argv"
exit 1
EOF
cat >"$t/bin/fake-bare" <<EOF
#!/bin/sh
if [ "\$2" = --help ]; then echo "usage: fake serve [--model M]"; exit 0; fi
printf '%s\n' "\$@" >>"$t/argv"; exit 1
EOF
# `up` on a ready server launches the webui; keep the real one off this box
printf '#!/bin/sh\nexit 0\n' >"$t/bin/splash-webui"
chmod +x "$t/bin/fake-modern" "$t/bin/fake-bare" "$t/bin/splash-webui"

# mkargs <engine> <ENV=val...> — run `up`, echo the argv the engine saw (empty
# = it never started), leave the stderr of that run in $t/err and its EXIT CODE
# in $t/rc (an assertion on "the engine never started" passes for a script that
# refused and exited 0, which is exactly what a caller's `&&` would walk past).
# The five knobs are blanked FIRST so a value left in the developer's own shell
# cannot impersonate the fixture; the caller's assignments come after and win.
mkargs() {
    rm -f "$t/argv" "$t/err" "$t/rc"
    ( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
      env SPLASH_CMD="$1" MODEL=owner/model TUNE_LOCAL="$t/tune.local" \
          PERSISTENT_CACHE= MAX_CACHE_DISK= PLE_MEMORY= ACTIVATIONS= VERIFY_ROWS= \
          $2 sh "$ctl" up "$PORT" >"$t/out" 2>"$t/err"
      echo "$?" >"$t/rc" )
    [ -f "$t/argv" ] && tr '\n' '|' <"$t/argv"
}

# rc_of — the exit code of the run mkargs just did. A LOST rc file is a
# FAILURE, never a pass: `cat "$t/rc" 2>/dev/null || echo missing` used to print
# the word `missing`, and `[ "$(rc)" != 0 ]` read that as "non-zero, as
# expected", so an assertion about the exit code passed by the code never
# running the check at all. Only a numeric, non-zero rc is a refusal.
rc_of() {
    [ -f "$t/rc" ] || return 2
    case $(cat "$t/rc") in
        ''|*[!0-9]*) return 2 ;;
        0) return 1 ;;
        *) return 0 ;;
    esac
}

# refused <what it must not have done> — assert the last run exited non-zero.
refused() {
    rc_of
    case $? in
        0) ok "$1, and exited non-zero so a caller's && stops here" ;;
        1) bad "exit code 0 (started anyway): $1" ;;
        *) bad "no exit code recorded for $1 (the run never reached the check?)" ;;
    esac
}

# tune_file <content> / no_tune_file — the per-box value file under test.
tune_file()  { printf '%s\n' "$1" >"$t/tune.local"; }
no_tune_file() { rm -f "$t/tune.local"; }

# run_copy <ENV assignments> — the same fixture run against a COPY of the script
# placed in the fixture bin, so the script's own DEFAULT tune.local path lands
# inside the fixture. Needed for the escape hatch: the bug was that `TUNE_LOCAL=`
# refilled the default, and next to the real script that default is the
# developer's own tune.local — valid, harmless, and indistinguishable from the
# file being ignored. Only a broken file at the DEFAULT path can fail the bug.
run_copy() {
    rm -f "$t/argv" "$t/err" "$t/rc"
    ( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
      env SPLASH_CMD=fake-modern MODEL=owner/model \
          PERSISTENT_CACHE= MAX_CACHE_DISK= PLE_MEMORY= ACTIVATIONS= VERIFY_ROWS= \
          $1 sh "$t/bin/splash-ctl" up "$PORT" >"$t/out" 2>"$t/err"
      echo "$?" >"$t/rc" )
    [ -f "$t/argv" ] && tr '\n' '|' <"$t/argv"
}

has()  { case "|$1|" in *"|$2|"*) return 0 ;; esac; return 1; }
pair() { case "|$1|" in *"|$2|$3|"*) return 0 ;; esac; return 1; }

echo "== unset knobs pass nothing (the engine default stands) =="
a=$(mkargs fake-modern "")
for f in --persistent-cache --max-cache-disk --ple-memory --activations --verify-rows; do
    has "$a" "$f" && bad "unset knob leaked $f into argv: $a" || ok "unset: no $f"
done
has "$a" "--model" && has "$a" "owner/model" || bad "baseline argv lost --model: $a"

echo "== each value reaches the engine as flag + value =="
a=$(mkargs fake-modern "PERSISTENT_CACHE=1")
has "$a" "--persistent-cache" && ok "PERSISTENT_CACHE=1 passes --persistent-cache" || bad "argv: $a"
a=$(mkargs fake-modern "PERSISTENT_CACHE=0")
has "$a" "--persistent-cache" && bad "PERSISTENT_CACHE=0 passed the flag: $a" || ok "PERSISTENT_CACHE=0 passes nothing"
a=$(mkargs fake-modern "MAX_CACHE_DISK=128G")
pair "$a" --max-cache-disk 128G && ok "MAX_CACHE_DISK reaches the engine whole" || bad "argv: $a"
a=$(mkargs fake-modern "PLE_MEMORY=4G")
pair "$a" --ple-memory 4G && ok "PLE_MEMORY reaches the engine whole" || bad "argv: $a"
a=$(mkargs fake-modern "ACTIVATIONS=bf16")
pair "$a" --activations bf16 && ok "ACTIVATIONS reaches the engine whole" || bad "argv: $a"
a=$(mkargs fake-modern "VERIFY_ROWS=all")
pair "$a" --verify-rows all && ok "VERIFY_ROWS reaches the engine whole" || bad "argv: $a"

echo "== a boolean typo is an error, not a silent off =="
a=$(mkargs fake-modern "PERSISTENT_CACHE=yes")
[ -z "$a" ] && ok "PERSISTENT_CACHE=yes never starts the engine" || bad "started with a typo'd boolean: $a"
refused "a rejected value"
grep -q "PERSISTENT_CACHE must be 0 or 1" "$t/err" \
    && ok "and says which var and what it takes" || bad "message: $(cat "$t/err")"

echo "== the pair the engine refuses is refused here first =="
a=$(mkargs fake-modern "PERSISTENT_CACHE=1 MAX_CACHE_DISK=0")
[ -z "$a" ] && ok "persistent cache + zero quota never reaches the engine" || bad "started the refused pair: $a"
refused "the refused pair"
grep -q "non-zero MAX_CACHE_DISK" "$t/err" \
    && ok "the refusal says why (and what to change)" || bad "message: $(cat "$t/err")"
# only the spelling `0` is measured against the engine, so the check must not be
# the one spelling that was tried: every size with no non-zero digit is zero
for z in 00 0G 0M; do
    a=$(mkargs fake-modern "PERSISTENT_CACHE=1 MAX_CACHE_DISK=$z")
    [ -z "$a" ] && ok "MAX_CACHE_DISK=$z refused too (a zero is a zero)" || bad "$z reached the engine: $a"
done
a=$(mkargs fake-modern "PERSISTENT_CACHE=1 MAX_CACHE_DISK=128G")
pair "$a" --max-cache-disk 128G && has "$a" "--persistent-cache" \
    && ok "a real quota is NOT caught by the widened check" || bad "over-broad refusal: $a"
a=$(mkargs fake-modern "PERSISTENT_CACHE=0 MAX_CACHE_DISK=0")
pair "$a" --max-cache-disk 0 && ok "MAX_CACHE_DISK=0 alone is still the engine's to honour" || bad "argv: $a"

echo "== no capability guard: an older engine is TOLD, not quietly trimmed =="
a=$(mkargs fake-bare "PLE_MEMORY=4G")
pair "$a" --ple-memory 4G && ok "engine without the flag in --help still gets the value" || bad "trimmed a set value: $a"
a=$(mkargs fake-bare "PERSISTENT_CACHE=1")
has "$a" "--persistent-cache" && ok "...and so does the boolean" || bad "trimmed a set flag: $a"

echo "== tune.local: this box's value file, and what it may not do =="
no_tune_file
a=$(mkargs fake-modern "PLE_MEMORY=8G")
pair "$a" --ple-memory 8G && ok "no file at all: the exported value still reaches the engine" || bad "argv: $a"

tune_file "PLE_MEMORY=4G"
a=$(mkargs fake-modern "")
pair "$a" --ple-memory 4G && ok "a file value reaches the engine" || bad "argv: $a"
a=$(mkargs fake-modern "PLE_MEMORY=8G")
pair "$a" --ple-memory 4G && ok "the file wins over an exported var (Decided 9)" || bad "the export beat the file: $a"

tune_file "# this box's tuned values

PERSISTENT_CACHE=1
   MAX_CACHE_DISK = 128G   
PLE_MEMORY=4G"
a=$(mkargs fake-modern "")
if has "$a" --persistent-cache && pair "$a" --max-cache-disk 128G && pair "$a" --ple-memory 4G; then
    ok "comments, blank lines and padding are free"
else
    bad "argv: $a"
fi

tune_file "PLE_MEMORY=8G
PLE_MEMORY=4G"
a=$(mkargs fake-modern "")
pair "$a" --ple-memory 4G && ok "the last line for a knob wins" || bad "argv: $a"

tune_file "PLE_MEMORY="
a=$(mkargs fake-modern "PLE_MEMORY=8G")
has "$a" --ple-memory && bad "an empty value did not clear the knob: $a" || ok "an empty value clears the knob, even an exported one"

# The boolean is the one knob whose empty value a check could mistake for the
# typo it guards (an empty EXPORT cannot reach it — the default turns it into 0
# — so only the file can produce it, and the file documents it as "clears").
tune_file "PERSISTENT_CACHE="
a=$(mkargs fake-modern "PERSISTENT_CACHE=1")
[ -n "$a" ] && ok "an empty value on the boolean is 'not set', not a refused typo" || bad "start refused for an empty value: $(cat "$t/err")"
has "$a" --persistent-cache && bad "an empty value did not clear the boolean: $a" || ok "...and the flag is not passed"

printf 'PLE_MEMORY=4G\r\n' >"$t/tune.local"
a=$(mkargs fake-modern "")
pair "$a" --ple-memory 4G && ok "a CRLF file still parses (a CR is not part of the value)" || bad "argv: $(printf '%s' "$a" | cat -v)"

tune_file "PLE_MEMORY=4G
PLE_MEMORY=\$(touch $t/pwned)"
a=$(mkargs fake-modern "")
[ -e "$t/pwned" ] && bad "a value was EXECUTED, not assigned" || ok "a value is data: a command substitution in it runs nothing"
if [ -f "$t/argv" ] && grep -qxF '$(touch '"$t"'/pwned)' "$t/argv"; then
    ok "...and reaches the engine as those same characters"
else
    bad "argv: $a"
fi

echo "== a file that does not parse is a refusal to start, never a half-read config =="
tune_file "PLE_MEMORY 4G"
a=$(mkargs fake-modern "")
[ -z "$a" ] && ok "a line that is not NAME=value never starts the engine" || bad "started on an unreadable line: $a"
refused "an unreadable value line"
grep -q ":1: 'PLE_MEMORY 4G' is not NAME=value" "$t/err" \
    && ok "the message names the line number and the line" || bad "message: $(cat "$t/err")"

tune_file "PERSISTANT_CACHE=1"
a=$(mkargs fake-modern "")
[ -z "$a" ] && ok "a typo'd knob name never starts the engine" || bad "started with an unknown knob: $a"
refused "an unknown knob name"
grep -q "PERSISTANT_CACHE' is not a tuning knob" "$t/err" \
    && ok "and says which name it could not place" || bad "message: $(cat "$t/err")"

tune_file "MODEL=owner/other"
a=$(mkargs fake-modern "")
[ -z "$a" ] && ok "model selection is not this file's to set (it has models.local)" || bad "a tune.local set MODEL: $a"
refused "MODEL set from the value file"

tune_file "PERSISTENT_CACHE=yes"
a=$(mkargs fake-modern "")
[ -z "$a" ] && ok "a bad boolean from the file is refused like one from the environment" || bad "started on a bad boolean from the file: $a"
refused "a bad boolean coming from the file"
grep -q "PERSISTENT_CACHE must be 0 or 1" "$t/err" \
    && ok "...by the same check that guards the environment" || bad "message: $(cat "$t/err")"

tune_file "this is not a knob at all"
o=$( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
     env TUNE_LOCAL="$t/tune.local" sh "$ctl" stop "$PORT" 2>&1 ); rc=$?
case "$o" in
    *"not running"*) [ $rc -eq 0 ] && ok "a broken file never blocks stop: the port stays freeable" || bad "stop rc=$rc: $o" ;;
    *) bad "stop with a broken value file: rc=$rc $o" ;;
esac

echo "== TUNE_LOCAL= is the escape the refusal offers, so it must actually work =="
# The named-path case: TUNE_LOCAL pointed at a broken file, then at nothing.
a=$(mkargs fake-modern "TUNE_LOCAL= PLE_MEMORY=4G")
[ -n "$a" ] && ok "TUNE_LOCAL= ignores a broken file and starts anyway" || bad "TUNE_LOCAL= did not disable the file: $(cat "$t/err")"
pair "$a" --ple-memory 4G && ok "...and the environment is back in charge of the knobs" || bad "argv: $a"
grep -q "is not a tuning knob" "$t/err" && bad "the disabled file was still read: $(cat "$t/err")" || ok "...and the file is not read at all"
o=$( cd "$t" && export HOME="$t/home"
     env TUNE_LOCAL= sh "$ctl" tuning 2>"$t/terr" )
grep -q "disabled" "$t/terr" \
    && ok "tuning says the file is disabled, not that it is missing (of these four, the only one whose outcome differs on the broken code)" \
    || bad "stderr: $(cat "$t/terr")"

# The default-path case, which is what actually broke. A copy of the script runs
# with a broken tune.local planted beside it, so the DEFAULT path is the broken
# file. The first line is the premise: if the default does not refuse here, the
# assertions after it cannot fail and prove nothing.
cp "$ctl" "$t/bin/splash-ctl"
printf 'this is not a knob at all\nPLE_MEMORY=4G\n' >"$t/bin/tune.local"
a=$(run_copy "")
[ -z "$a" ] && ok "premise: the DEFAULT path is the broken file here, so the escape can be falsified" || bad "the default path did not refuse — the two lines below would prove nothing: $a"
refused "the default tune.local refusing the start"
a=$(run_copy "TUNE_LOCAL= PLE_MEMORY=8G")
[ -n "$a" ] && ok "TUNE_LOCAL= starts anyway against a broken DEFAULT file (this is the assertion the bug fails)" || bad "TUNE_LOCAL= did not disable the default file: $(cat "$t/err")"
pair "$a" --ple-memory 8G && ok "...and the exported value is what the engine gets" || bad "argv: $a"
grep -q "tune.local:1:" "$t/err" && bad "the default file was still read: $(cat "$t/err")" || ok "...and the default file is not read at all"
rm -f "$t/bin/splash-ctl" "$t/bin/tune.local"

echo "== a path that exists but is not a file is said as what it is =="
mkdir -p "$t/notafile"
o=$( cd "$t" && export HOME="$t/home"
     env TUNE_LOCAL="$t/notafile" sh "$ctl" tuning 2>"$t/terr" )
grep -q "not a regular file" "$t/terr" \
    && ok "tuning: a directory is reported as not a regular file" || bad "stderr: $(cat "$t/terr")"
grep -q "does not exist" "$t/terr" && bad "tuning contradicts itself about a path that exists: $(cat "$t/terr")" || ok "...and does not also claim the path is missing"
no_tune_file

echo "== a file that is there but cannot be read is not an empty file =="
tune_file "PLE_MEMORY=4G"
chmod 000 "$t/tune.local"
if [ -r "$t/tune.local" ]; then
    ok "unreadable-file case skipped: this user reads any mode (running as root?)"
    chmod 644 "$t/tune.local"
else
    a=$(mkargs fake-modern "")
    [ -z "$a" ] && ok "an unreadable tune.local never starts the engine" || bad "started while the file went unread: $a"
    refused "a value file that cannot be read"
    grep -q "cannot be read" "$t/err" \
        && ok "and says it could not read it, not that it held nothing" || bad "message: $(cat "$t/err")"
    chmod 644 "$t/tune.local"
fi
no_tune_file

echo "== tuning: what this box runs, printed =="
tune_file "PERSISTENT_CACHE=1
MAX_CACHE_DISK=128G
PLE_MEMORY=4G"
o=$( cd "$t" && export HOME="$t/home"
     env TUNE_LOCAL="$t/tune.local" PLE_MEMORY=8G sh "$ctl" tuning 2>"$t/terr" ); rc=$?
[ $rc -eq 0 ] && ok "tuning exits 0" || bad "tuning rc=$rc"
printf '%s\n' "$o" | grep -q "^PLE_MEMORY=4G$" && ok "it prints the value in effect (the file's)" || bad "tuning: $o"
printf '%s\n' "$o" | grep -q "^PLE_MEMORY=8G$" && bad "it printed the exported value as well: $o" || ok "each knob once, not both spellings"
printf '%s\n' "$o" | grep -q "^PERSISTENT_CACHE=1$" && ok "and every knob the box sets" || bad "tuning: $o"
printf '%s\n' "$o" | grep -q '=' || bad "tuning printed no NAME=value at all: $o"
grep -q "$t/tune.local" "$t/terr" && ok "stderr names the file it read" || bad "stderr: $(cat "$t/terr")"
grep -q "PLE_MEMORY(exported '8G', file '4G')" "$t/terr" \
    && ok "and says out loud when the file overrode an export" || bad "stderr: $(cat "$t/terr")"
no_tune_file
o=$( cd "$t" && export HOME="$t/home"
     env TUNE_LOCAL="$t/tune.local" sh "$ctl" tuning 2>"$t/terr" )
grep -q "does not exist" "$t/terr" && ok "with no file, it says there is none" || bad "stderr: $(cat "$t/terr")"

echo "== a ready server is a no-op, bad tuning or not =="
cat >"$t/ready-fake.py" <<'PY'
import sys, http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"ok\n")
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
python3 "$t/ready-fake.py" "$PORT" & ready_pid=$!
i=0
while [ $i -lt 40 ] && ! curl -sf -m 1 "http://127.0.0.1:$PORT/ready" >/dev/null 2>&1; do
    sleep 0.25; i=$((i + 1))
done
o=$( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
     env SPLASH_CMD=fake-modern MODEL=owner/model TUNE_LOCAL="$t/tune.local" PERSISTENT_CACHE=yes sh "$ctl" up "$PORT" 2>&1 )
rc=$?
case "$o" in
    *"already ready"*) [ $rc -eq 0 ] && ok "tuning check is start-path only: no-op, exit 0" || bad "no-op rc=$rc: $o";;
    *) bad "expected a no-op on a ready server, got: $o";;
esac
kill "$ready_pid" 2>/dev/null; wait "$ready_pid" 2>/dev/null; ready_pid=''

echo "== syntax and help =="
sh -n "$ctl" && ok "sh -n splash-ctl" || bad "splash-ctl syntax"
( export HOME="$t/home" TUNE_LOCAL="$t/tune.local"; sh "$ctl" help 2>/dev/null ) >"$t/help"
for v in PERSISTENT_CACHE MAX_CACHE_DISK PLE_MEMORY ACTIVATIONS VERIFY_ROWS TUNE_LOCAL; do
    grep -q "$v" "$t/help" && ok "help lists $v" || bad "help does not list $v"
done
grep -q "tune.local" "$t/help" && ok "help names the per-box value file" || bad "help: no tune.local section"
grep -q "splash-ctl tuning" "$t/help" && ok "help lists the tuning command" || bad "help: no tuning command"
grep -q "VERIFY_ROWS" "$t/help" && grep -q "auto|all" "$t/help" \
    && ok "help gives VERIFY_ROWS its values" || bad "help: no values for VERIFY_ROWS"

echo
if [ $fail -eq 0 ]; then echo "ALL PASS"; else echo "FAILURES (fixture kept at $t)"; trap - EXIT INT TERM; exit 1; fi
