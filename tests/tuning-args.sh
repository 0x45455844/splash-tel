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
      env SPLASH_CMD="$1" MODEL=owner/model \
          PERSISTENT_CACHE= MAX_CACHE_DISK= PLE_MEMORY= ACTIVATIONS= VERIFY_ROWS= \
          $2 sh "$ctl" up "$PORT" >"$t/out" 2>"$t/err"
      echo "$?" >"$t/rc" )
    [ -f "$t/argv" ] && tr '\n' '|' <"$t/argv"
}
rc() { cat "$t/rc" 2>/dev/null || echo missing; }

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
[ "$(rc)" != 0 ] && ok "and exits non-zero, so a caller's && stops here" || bad "exit code $(rc) on a rejected value"
grep -q "PERSISTENT_CACHE must be 0 or 1" "$t/err" \
    && ok "and says which var and what it takes" || bad "message: $(cat "$t/err")"

echo "== the pair the engine refuses is refused here first =="
a=$(mkargs fake-modern "PERSISTENT_CACHE=1 MAX_CACHE_DISK=0")
[ -z "$a" ] && ok "persistent cache + zero quota never reaches the engine" || bad "started the refused pair: $a"
[ "$(rc)" != 0 ] && ok "and exits non-zero, so a caller's && stops here" || bad "exit code $(rc) on the refused pair"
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
     env SPLASH_CMD=fake-modern MODEL=owner/model PERSISTENT_CACHE=yes sh "$ctl" up "$PORT" 2>&1 )
rc=$?
case "$o" in
    *"already ready"*) [ $rc -eq 0 ] && ok "tuning check is start-path only: no-op, exit 0" || bad "no-op rc=$rc: $o";;
    *) bad "expected a no-op on a ready server, got: $o";;
esac
kill "$ready_pid" 2>/dev/null; wait "$ready_pid" 2>/dev/null; ready_pid=''

echo "== syntax and help =="
sh -n "$ctl" && ok "sh -n splash-ctl" || bad "splash-ctl syntax"
( export HOME="$t/home"; sh "$ctl" help 2>/dev/null ) >"$t/help"
for v in PERSISTENT_CACHE MAX_CACHE_DISK PLE_MEMORY ACTIVATIONS VERIFY_ROWS; do
    grep -q "$v" "$t/help" && ok "help lists $v" || bad "help does not list $v"
done
grep -q "VERIFY_ROWS" "$t/help" && grep -q "auto|all" "$t/help" \
    && ok "help gives VERIFY_ROWS its values" || bad "help: no values for VERIFY_ROWS"

echo
if [ $fail -eq 0 ]; then echo "ALL PASS"; else echo "FAILURES (fixture kept at $t)"; trap - EXIT INT TERM; exit 1; fi
