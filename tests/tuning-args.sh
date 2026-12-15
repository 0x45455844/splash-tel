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
# live in; --cache-history-spacing with the same zero, since the restore
# points it spaces ARE SSD cache files; and --cache-dir without
# --persistent-cache, a directory for a cache that would not exist) and the
# deliberate ABSENCE of an
# engine_supports guard on these
# seven: a box whose engine has no such flag does not set the value, and a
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
# start), and it has NO path override — the script reads `tune.local` next to
# itself. The one adjudicated exception (C32, dykzei): MAX_CONTEXT — a non-empty
# export beats the file line, because splash-up resolves the box's ctx table and
# the explicit CTX through that export; the file is the passive fallback beneath
# it. So every run here executes a COPY of the script placed in the fixture
# bin, which makes the fixture directory the script's own directory: the file
# under test is at the DEFAULT path, and a tune.local belonging to the
# developer's real box cannot impersonate a fixture. That is also what makes the
# escape assertions falsifiable — a bug that refills a default would refill it
# with the planted file, not with the developer's valid one.

set -u

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ctl="$repo/splash-ctl"
PORT="${SPLASH_TEST_PORT:-8198}"
mkdir -p "$repo/.scratch"
t=$(mktemp -d "$repo/.scratch/tuning-args.XXXXXX") || exit 1
ready_pid=''
cleanup() {
    [ -n "$ready_pid" ] && kill "$ready_pid" 2>/dev/null
    [ -f "$t/ready.pid" ] && kill "$(cat "$t/ready.pid" 2>/dev/null)" 2>/dev/null
    rm -rf "$t"
}
trap cleanup EXIT INT TERM

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

mkdir -p "$t/home" "$t/bin"

# fake engine: help screen on `serve --help`, else record argv and die (so `up`
# reports the death instead of waiting for /ready forever).
# `fake-modern` lists the seven flags in its help; `fake-bare` lists none of
# them, which is how a box with an older engine looks.
cat >"$t/bin/fake-modern" <<EOF
#!/bin/sh
if [ "\$2" = --help ]; then
    echo "usage: fake serve [--model M] [--host H] [--persistent-cache] [--max-cache-disk S]"
    echo "                   [--cache-history-spacing N] [--cache-dir D] [--ple-memory S] [--activations A] [--verify-rows R]"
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
# THE UNIT UNDER TEST is a copy of splash-ctl sitting in the fixture bin, because
# the value file has no path override: the script reads tune.local next to
# itself, so "next to itself" has to be inside the fixture.
cp "$ctl" "$t/bin/splash-ctl"
ctl_run="$t/bin/splash-ctl"
chmod +x "$t/bin/fake-modern" "$t/bin/fake-bare" "$t/bin/splash-webui" "$t/bin/splash-ctl"

# mkargs <engine> <ENV=val...> — run `up`, echo the argv the engine saw (empty
# = it never started), leave the stderr of that run in $t/err and its EXIT CODE
# in $t/rc (an assertion on "the engine never started" passes for a script that
# refused and exited 0, which is exactly what a caller's `&&` would walk past).
# The seven knobs are blanked FIRST so a value left in the developer's own shell
# cannot impersonate the fixture; the caller's assignments come after and win.
mkargs() {
    rm -f "$t/argv" "$t/err" "$t/rc"
    ( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
      env SPLASH_CMD="$1" MODEL=owner/model \
          PERSISTENT_CACHE= MAX_CACHE_DISK= CACHE_HISTORY_SPACING= CACHE_DIR= \
          PLE_MEMORY= ACTIVATIONS= VERIFY_ROWS= \
          $2 sh "$ctl_run" up "$PORT" >"$t/out" 2>"$t/err"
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

# tune_file <content> / no_tune_file — the value file at the path the copy under
# test reads: next to itself, which is the fixture bin.
tune_file()    { printf '%s\n' "$1" >"$t/bin/tune.local"; }
no_tune_file() { rm -f "$t/bin/tune.local"; }

# ctl_tuning — stdout of `tuning` from the copy; stderr lands in $t/terr.
ctl_tuning() {
    ( cd "$t" && export HOME="$t/home"
      env $1 sh "$ctl_run" tuning 2>"$t/terr" )
}

has()  { case "|$1|" in *"|$2|"*) return 0 ;; esac; return 1; }
pair() { case "|$1|" in *"|$2|$3|"*) return 0 ;; esac; return 1; }

echo "== unset knobs pass nothing (the engine default stands) =="
a=$(mkargs fake-modern "")
for f in --persistent-cache --max-cache-disk --cache-history-spacing --cache-dir --ple-memory --activations --verify-rows; do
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
a=$(mkargs fake-modern "CACHE_HISTORY_SPACING=4K")
pair "$a" --cache-history-spacing 4K && ok "CACHE_HISTORY_SPACING reaches the engine whole" || bad "argv: $a"
a=$(mkargs fake-modern "PERSISTENT_CACHE=1 CACHE_DIR=$t/cache")
pair "$a" --cache-dir "$t/cache" && ok "CACHE_DIR reaches the engine whole" || bad "argv: $a"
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
# the spacing knob spaces files that only exist when the SSD cache does
a=$(mkargs fake-modern "CACHE_HISTORY_SPACING=4K MAX_CACHE_DISK=0")
[ -z "$a" ] && ok "denser restore points + zero quota never reach the engine" || bad "started the refused pair: $a"
refused "the spacing pair"
grep -q "CACHE_HISTORY_SPACING needs a non-zero MAX_CACHE_DISK" "$t/err" \
    && ok "and the refusal names the knob to change" || bad "message: $(cat "$t/err")"
a=$(mkargs fake-modern "CACHE_HISTORY_SPACING=4K MAX_CACHE_DISK=128G")
pair "$a" --cache-history-spacing 4K && pair "$a" --max-cache-disk 128G \
    && ok "a real quota with a spacing is NOT caught by that check" || bad "over-broad refusal: $a"
a=$(mkargs fake-modern "CACHE_HISTORY_SPACING=4K")
pair "$a" --cache-history-spacing 4K \
    && ok "spacing with an auto quota (unset MAX_CACHE_DISK) is the engine's to honour" || bad "argv: $a"
# a cache directory is a PERSISTENT cache directory: without the flag it is a
# place nothing writes to, and the engine says so at startup
a=$(mkargs fake-modern "CACHE_DIR=$t/cache")
[ -z "$a" ] && ok "a cache dir with no persistent cache never reaches the engine" || bad "started the refused pair: $a"
refused "the cache-dir pair"
grep -q "CACHE_DIR needs PERSISTENT_CACHE=1" "$t/err" \
    && ok "and the refusal names the flag to set" || bad "message: $(cat "$t/err")"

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

echo "== C32: MAX_CONTEXT is the adjudicated exception (dykzei) =="
# The environment is this launch's active hand, tune.local the passive standing
# file: for MAX_CONTEXT a non-empty export beats the file line; the file fills
# in only when nothing was exported — the box fallback under the menu's ctx
# table. Every other knob keeps file-wins-over-export (pinned above).
tune_file "MAX_CONTEXT=420000"
a=$(mkargs fake-modern "MAX_CONTEXT=262144")
pair "$a" --max-context 262144 \
    && ok "an exported MAX_CONTEXT beats the file line" \
    || bad "export-vs-file: $a"
grep -q "deferred to the export" "$t/out" \
    && ok "…and the deferral is reported, never silent" \
    || bad "deferral note missing: $(cat "$t/out")"
a=$(mkargs fake-modern "MAX_CONTEXT=")
pair "$a" --max-context 420000 \
    && ok "with nothing exported the file fills in — the box fallback" \
    || bad "file-fills: $a"
if grep -q "deferred to the export" "$t/out"; then
    bad "a file-filled start reported a deferral: $(cat "$t/out")"
else
    ok "…and no deferral is reported when nothing was exported"
fi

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

printf 'PLE_MEMORY=4G\r\n' >"$t/bin/tune.local"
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
     sh "$ctl_run" stop "$PORT" 2>&1 ); rc=$?
case "$o" in
    *"not running"*) [ $rc -eq 0 ] && ok "a broken file never blocks stop: the port stays freeable" || bad "stop rc=$rc: $o" ;;
    *) bad "stop with a broken value file: rc=$rc $o" ;;
esac

echo "== the file cannot decide who can reach this server =="
# HOST and ALLOWED_HOSTS are out of the file's allowlist on purpose, so the two
# halves both matter: a file line is refused, and the environment still works.
tune_file "HOST=0.0.0.0"
a=$(mkargs fake-modern "")
[ -z "$a" ] && ok "a tune.local HOST line never starts the engine" || bad "the file set HOST: $a"
refused "HOST set from the value file"
grep -q "HOST' is not a tuning knob" "$t/err" \
    && ok "and says the name is not a knob" || bad "message: $(cat "$t/err")"
grep -q "HOST and ALLOWED_HOSTS are the environment's" "$t/err" \
    && ok "and gives the RIGHT reason (not 'model selection', which would send the reader to models.list)" || bad "message: $(cat "$t/err")"
tune_file "ALLOWED_HOSTS=evil.example"
a=$(mkargs fake-modern "")
[ -z "$a" ] && ok "nor an ALLOWED_HOSTS line" || bad "the file set ALLOWED_HOSTS: $a"
refused "ALLOWED_HOSTS set from the value file"
no_tune_file
a=$(mkargs fake-modern "HOST=127.0.0.1")
pair "$a" --host 127.0.0.1 && ok "and with the file silent, the exported HOST reaches the engine" || bad "argv: $a"

echo "== the escape the refusal offers: move the file aside =="
# The file has no path override, so the escape is the file's own name. The first
# line is the premise: with a broken file at the DEFAULT path a start must
# refuse, or nothing below it could fail.
tune_file "this is not a knob at all
PLE_MEMORY=4G"
a=$(mkargs fake-modern "PLE_MEMORY=8G")
[ -z "$a" ] && ok "premise: the broken file at the default path refuses the start" || bad "the broken file did not refuse — the two lines below would prove nothing: $a"
refused "the broken default file refusing the start"
mv "$t/bin/tune.local" "$t/bin/tune.local.off"
a=$(mkargs fake-modern "PLE_MEMORY=8G")
[ -n "$a" ] && ok "moved aside (tune.local.off), the start goes ahead" || bad "a moved-aside file still blocked the start: $(cat "$t/err")"
pair "$a" --ple-memory 8G && ok "...and the exported value is what the engine gets" || bad "argv: $a"
grep -q "tune.local" "$t/err" && bad "the moved-aside file was still read: $(cat "$t/err")" || ok "...and nothing was read from the name it no longer answers to"
grep -q "tune.local.off" "$t/err" && bad "the refusal named tune.local.off — a moved file is not a problem: $(cat "$t/err")" || ok "...and the .off name is not reported as a problem"
# The escape WRITES a file, so the ignore list has to cover it: "values are never
# committed" is only true until a `git add -A` sweeps the moved-aside one in.
# Checked against the repo's own patterns, without creating anything there.
if git -C "$repo" rev-parse --git-dir >/dev/null 2>&1; then
    # -v and the SOURCE column, not just an exit code: check-ignore also consults
    # .git/info/exclude and the global/system ignores, and a name covered THERE
    # would pass this test while a fresh clone still leaks on `git add -A`.
    git -C "$repo" check-ignore -v "$repo/tune.local.off" 2>/dev/null | grep -q '^\.gitignore:' \
        && ok "and the escape's tune.local.off is ignored BY .gitignore (not by some local exclude)" \
        || bad "tune.local.off is not ignored by the repo's own .gitignore: the escape leaks this box's values into the next 'git add -A'"
else
    ok "ignore check skipped: the checkout is not a git repo here"
fi
mv "$t/bin/tune.local.off" "$t/bin/tune.local"

echo "== there is no path override: TUNE_LOCAL / TUNE_FILE in the environment are inert =="
# Pinning a deletion, under BOTH names: the knob was cut because one name next to
# the script is one thing to look at, and an escape that cannot be misspelled. The
# current internal name (TUNE_FILE) is pinned too, or someone could re-invent the
# knob under it and every assertion here would still pass.
tune_file "PLE_MEMORY=4G"
printf 'PLE_MEMORY=99G\n' >"$t/elsewhere.local"
a=$(mkargs fake-modern "TUNE_LOCAL=$t/elsewhere.local TUNE_FILE=$t/elsewhere.local")
pair "$a" --ple-memory 4G && ok "the file next to the script is what runs, whatever TUNE_LOCAL or TUNE_FILE says" || bad "argv: $a (99G would mean an env path was honoured)"
rm -f "$t/elsewhere.local"
no_tune_file

echo "== a path that exists but is not a file is said as what it is =="
no_tune_file
mkdir -p "$t/bin/tune.local"
o=$(ctl_tuning "")
grep -q "exists but is not a regular file" "$t/terr" \
    && ok "tuning: a directory at the value-file path is reported as not a regular file (this exact line is do_tuning's, not apply_tune_local's)" || bad "stderr: $(cat "$t/terr")"
grep -q "does not exist" "$t/terr" && bad "tuning contradicts itself about a path that exists: $(cat "$t/terr")" || ok "...and does not also claim the path is missing"
rmdir "$t/bin/tune.local"

echo "== a file that is there but cannot be read is not an empty file =="
tune_file "PLE_MEMORY=4G"
chmod 000 "$t/bin/tune.local"
if [ -r "$t/bin/tune.local" ]; then
    ok "unreadable-file case skipped: this user reads any mode (running as root?)"
    chmod 644 "$t/bin/tune.local"
else
    a=$(mkargs fake-modern "")
    [ -z "$a" ] && ok "an unreadable tune.local never starts the engine" || bad "started while the file went unread: $a"
    refused "a value file that cannot be read"
    grep -q "cannot be read" "$t/err" \
        && ok "and says it could not read it, not that it held nothing" || bad "message: $(cat "$t/err")"
    chmod 644 "$t/bin/tune.local"
fi
no_tune_file

echo "== tuning: what this box runs, printed =="
tune_file "PERSISTENT_CACHE=1
MAX_CACHE_DISK=128G
PLE_MEMORY=4G"
o=$(ctl_tuning "PLE_MEMORY=8G"); rc=$?
[ $rc -eq 0 ] && ok "tuning exits 0" || bad "tuning rc=$rc"
printf '%s\n' "$o" | grep -q "^PLE_MEMORY=4G$" && ok "it prints the value in effect (the file's)" || bad "tuning: $o"
printf '%s\n' "$o" | grep -q "^PLE_MEMORY=8G$" && bad "it printed the exported value as well: $o" || ok "each knob once, not both spellings"
printf '%s\n' "$o" | grep -q "^PERSISTENT_CACHE=1$" && ok "and every knob the box sets" || bad "tuning: $o"
printf '%s\n' "$o" | grep -q "^HOST=" && ok "and it names the bind address too, though no file can set it" || bad "tuning did not print HOST: $o"
grep -q "$t/bin/tune.local" "$t/terr" && ok "stderr names the file it read" || bad "stderr: $(cat "$t/terr")"
grep -q "PLE_MEMORY(exported '8G', file '4G')" "$t/terr" \
    && ok "and says out loud when the file overrode an export" || bad "stderr: $(cat "$t/terr")"
no_tune_file
ctl_tuning "" >/dev/null
grep -q "does not exist" "$t/terr" && ok "with no file, it says there is none" || bad "stderr: $(cat "$t/terr")"

echo "== a ready server is a no-op, bad tuning or not =="
# The stub answers /v1/models for the model this run asks for, on this box's
# key: `up` on a ready server now VERIFIES what is served (roadmap SU4) instead
# of trusting a keyless /ready, so a /ready-only stub would make this group test
# the verification rather than the start-path rule it pins.
ready_key=ready-fake-key
mkdir -p "$t/home/Library/Application Support/Splash/api-keys"
printf '%s\n' "$ready_key" >"$t/home/Library/Application Support/Splash/api-keys/$PORT"
python3 "$repo/tests/fake_engine.py" --port "$PORT" --key "$ready_key" \
    --model owner/model >>"$t/ready.log" 2>&1 &
ready_pid=$!; printf '%s\n' "$ready_pid" >"$t/ready.pid"
i=0
while [ $i -lt 40 ] && ! curl -sf -m 1 -H "Authorization: Bearer $ready_key" \
        "http://127.0.0.1:$PORT/v1/models" >/dev/null 2>&1; do
    sleep 0.25; i=$((i + 1))
done
o=$( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
     env SPLASH_CMD=fake-modern MODEL=owner/model PERSISTENT_CACHE=yes sh "$ctl_run" up "$PORT" 2>&1 )
rc=$?
case "$o" in
    *"server ready on :$PORT"*) [ $rc -eq 0 ] && ok "tuning check is start-path only: no-op, exit 0" || bad "no-op rc=$rc: $o";;
    *) bad "expected a no-op on a ready server, got: $o";;
esac
kill "$ready_pid" 2>/dev/null; wait "$ready_pid" 2>/dev/null; ready_pid=''; rm -f "$t/ready.pid"

echo "== syntax and help =="
sh -n "$ctl" && ok "sh -n splash-ctl" || bad "splash-ctl syntax"
( export HOME="$t/home"; sh "$ctl_run" help 2>/dev/null ) >"$t/help"
for v in PERSISTENT_CACHE MAX_CACHE_DISK CACHE_HISTORY_SPACING CACHE_DIR PLE_MEMORY ACTIVATIONS VERIFY_ROWS; do
    grep -q "$v" "$t/help" && ok "help lists $v" || bad "help does not list $v"
done
grep -q "tune.local" "$t/help" && ok "help names the per-box value file" || bad "help: no tune.local section"
grep -q "splash-ctl tuning" "$t/help" && ok "help lists the tuning command" || bad "help: no tuning command"
grep -q "TUNE_LOCAL" "$t/help" && bad "help still documents a path override that no longer exists" || ok "help does not promise a path override (the knob was cut)"
grep -q "VERIFY_ROWS" "$t/help" && grep -q "auto|all" "$t/help" \
    && ok "help gives VERIFY_ROWS its values" || bad "help: no values for VERIFY_ROWS"

echo
if [ $fail -eq 0 ]; then echo "ALL PASS"; else echo "FAILURES (fixture kept at $t)"; trap - EXIT INT TERM; exit 1; fi
