#!/bin/sh
# tests/model-dir.sh — gate for the models.local / --model-dir lookup.
#
# What it protects: the one failure this feature can cause that nobody would
# notice until it was 100 GB deep — a mapping that silently fails to map, so
# `splash-ctl up` pulls from the Hub instead of serving the local shards. It
# also pins the argv `do_up` hands the engine (--model-dir survives as ONE
# argument, so a path with spaces is not torn in two) and the rule that a
# ready server is a no-op regardless of MODEL_DIR.
#
# Run it after touching model_dir_mapped / resolve_model_dir / do_up:
#
#     sh tests/model-dir.sh        # exits 0 and prints "ALL PASS"
#
# It never starts a real engine: the server is a script that records its argv
# and dies, the "ready" server is a python stub, everything runs against a
# throwaway HOME and a spare port (override with SPLASH_TEST_PORT=).

set -u

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ctl="$repo/splash-ctl"
PORT="${SPLASH_TEST_PORT:-8199}"
mkdir -p "$repo/.scratch"
t=$(mktemp -d "$repo/.scratch/model-dir.XXXXXX") || exit 1
ready_pid=''
cleanup() {
    [ -n "$ready_pid" ] && kill "$ready_pid" 2>/dev/null
    rm -rf "$t"
}
trap cleanup EXIT INT TERM

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

mkdir -p "$t/home" "$t/bin" "$t/has space" "$t/real" "$t/home/tilde-target"

# fake engine: help screen on `serve --help`, else record argv and die (so `up`
# reports "server process died" instead of waiting for /ready)
cat >"$t/bin/fake-splash" <<EOF
#!/bin/sh
if [ "\$2" = --help ]; then
    echo "usage: fake serve [--model-dir PATH] [--host A] [--allowed-host H] [--prefill-mode M]"
    exit 0
fi
printf '%s\n' "\$@" >>"$t/argv"
exit 1
EOF
cat >"$t/bin/fake-old-splash" <<EOF
#!/bin/sh
if [ "\$2" = --help ]; then echo "usage: fake serve [--host A]"; exit 0; fi
printf '%s\n' "\$@" >>"$t/argv"; exit 1
EOF
# `up` on a ready server launches the webui; keep the real one off this box
printf '#!/bin/sh\nexit 0\n' >"$t/bin/splash-webui"
chmod +x "$t/bin/fake-splash" "$t/bin/fake-old-splash" "$t/bin/splash-webui"

cat >"$t/models.local" <<EOF
# comment -> not an entry

owner/padded   ->   $t/real
owner/tilde -> ~/tilde-target
owner/gone -> $t/does-not-exist
owner/space -> $t/has space
owner/nospace->$t/real
owner/dup -> $t/real
owner/dup -> $t/has space
owner/typo-no-arrow /path
owner/empty-dir ->
owner/other:UD-Q8_0 -> $t/real
exact/first:Q8 -> $t/real
exact/first:Q4 -> $t/has space
other/repo:Q4 -> $t/real
EOF

ctl() { # ctl <ENV=val...> — `splash-ctl model`, private HOME, stderr in $t/err
    ( export HOME="$t/home"
      env MODEL_LOCAL="$t/models.local" "$@" sh "$ctl" model "$PORT" 2>"$t/err" )
}

echo "== resolution (splash-ctl model) =="
out=$(ctl MODEL=owner/unmapped)
printf '%s' "$out" | grep -q "^dir    Hub" && ok "unmapped id -> Hub" || bad "unmapped: $out"
# the fixture's malformed line is reported on every call; anything ELSE is a bug
grep -v "not an entry" "$t/err" | grep -q "note:" \
    && bad "unmapped id should be silent: $(grep -v 'not an entry' "$t/err")" \
    || ok "unmapped id: no note"

out=$(ctl MODEL=owner/gone)
printf '%s' "$out" | grep -q "^dir    Hub" && ok "mapped dir missing -> Hub, no crash" || bad "missing: $out"
grep -q "not a directory" "$t/err" && ok "missing dir warns on stderr" || bad "no warning for missing dir"

out=$(ctl MODEL_DIR="$t/real" MODEL=owner/unmapped)
printf '%s' "$out" | grep -q "^dir    $t/real" && ok "MODEL_DIR overrides the mapping" || bad "override: $out"

out=$(ctl MODEL_DIR="$t/nope" MODEL=owner/unmapped); rc=$?
[ $rc -ne 0 ] && grep -q "is not a directory" "$t/err" \
    && ok "bad MODEL_DIR is a hard error (exit $rc)" || bad "bad override rc=$rc out=$out"

out=$(ctl MODEL=owner/tilde)
printf '%s' "$out" | grep -q "^dir    $t/home/tilde-target" && ok "~ expanded against HOME" || bad "tilde: $out"

out=$(ctl MODEL=owner/space)
printf '%s' "$out" | grep -q "^dir    $t/has space" && ok "path with spaces kept" || bad "space: $out"

out=$(ctl MODEL=owner/padded)
printf '%s' "$out" | grep -q "^dir    $t/real" && ok "whitespace around the arrow trimmed" || bad "padded: $out"

out=$(ctl MODEL=owner/nospace)
printf '%s' "$out" | grep -q "^dir    $t/real" && ok "arrow without spaces still parses" || bad "nospace: $out"

out=$(ctl MODEL=owner/dup)
printf '%s' "$out" | grep -q "^dir    $t/real" && ok "first match wins" || bad "dup: $out"

out=$(ctl MODEL=owner/space MODEL_LOCAL="$t/absent")
printf '%s' "$out" | grep -q "^dir    Hub" && ok "no models.local file -> Hub" || bad "absent file: $out"

ctl MODEL=owner/typo-no-arrow >/dev/null
grep -q "not an entry" "$t/err" && ok "line without '->' reported, not silently ignored" || bad "no malformed-line warning"

out=$(ctl MODEL=owner/padded)
printf '%s' "$out" | grep -q "^model  owner/padded" && ok "prints the resolved id" || bad "id line: $out"

echo "== an entry with an empty directory =="
out=$(ctl MODEL=owner/empty-dir)
printf '%s' "$out" | grep -q "^dir    Hub" && ok "empty dir -> Hub" || bad "empty dir: $out"
grep -q "empty directory" "$t/err" \
    && ok "empty dir is REPORTED (no silent 104 GB pull)" || bad "empty dir silent: $(cat "$t/err")"

echo "== variant mismatch =="
out=$(ctl MODEL=owner/other:UD-Q4_K_XL)
printf '%s' "$out" | grep -q "^dir    Hub" && ok "wrong variant -> Hub (no loose match)" || bad "variant: $out"
grep -q "owner/other:UD-Q8_0" "$t/err" && grep -q "no local copy of this variant" "$t/err" \
    && ok "note names the entry that IS mapped" || bad "variant note: $(cat "$t/err")"

out=$(ctl MODEL=exact/first:Q4)
printf '%s' "$out" | grep -q "^dir    $t/has space" && ok "exact match wins over a near-miss above it" || bad "exact: $out"
grep -v "not an entry" "$t/err" | grep -q "note:" \
    && bad "exact match should be silent: $(grep -v 'not an entry' "$t/err")" || ok "exact match: no note"

out=$(ctl MODEL=other/repo:Q9)
grep -q "no local copy of this variant" "$t/err" \
    && ok "file entry with no variant, pick with one -> noted" || bad "no-variant note: $(cat "$t/err")"

ctl MODEL=owner/unmapped >/dev/null
grep -c "no local copy" "$t/err" | grep -q "^0$" && ok "a different repo is not a near miss" || bad "spurious near-miss note"

ctl MODEL=owner/gone >/dev/null
grep -c "no local copy" "$t/err" | grep -q "^0$" \
    && ok "missing-dir note is not doubled by a variant note" || bad "doubled note"

echo "== argv built by do_up (fake engine, spare port) =="
mkargs() {
    rm -f "$t/argv"
    ( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
      env SPLASH_CMD="$1" MODEL="$2" MODEL_LOCAL="$t/models.local" MODEL_DIR="${3:-}" \
      ALLOWED_HOSTS="host-a host-b" MAX_MEMORY="48G" \
      sh "$ctl" up "$PORT" >/dev/null 2>&1 )
    [ -f "$t/argv" ] && tr '\n' '|' <"$t/argv"
}

a=$(mkargs fake-splash owner/space)
case "|$a|" in *"|--model-dir|$t/has space|"*) ok "--model-dir is ONE arg (spaces intact)";; *) bad "argv: $a";; esac
case "|$a|" in *"--model|owner/space|"*)      ok "--model id still passed";; *) bad "argv: $a";; esac
case "|$a|" in *"--api-key|"*)                ok "--api-key still passed";; *) bad "argv: $a";; esac
case "|$a|" in *"--max-memory|48G|"*)         ok "tuning knobs still passed";; *) bad "argv: $a";; esac
case "|$a|" in *"--allowed-host|host-a|--allowed-host|host-b|"*) ok "ALLOWED_HOSTS still split";; *) bad "argv: $a";; esac

a=$(mkargs fake-splash owner/unmapped)
case "|$a|" in *"|--model-dir|"*) bad "unmapped id got --model-dir: $a";; *) ok "unmapped id: no --model-dir";; esac

a=$(mkargs fake-old-splash owner/space)
[ -z "$a" ] && ok "engine without --model-dir refuses to start (no argv)" || bad "should have refused: $a"
( export HOME="$t/home" PATH="$t/bin:$PATH"
  env SPLASH_CMD=fake-old-splash MODEL=owner/space MODEL_LOCAL="$t/models.local" \
    sh "$ctl" up "$PORT" 2>&1 >/dev/null ) | grep -q "no --model-dir" \
    && ok "refusal explains the Hub-pull risk" || bad "refusal message"

a=$(mkargs fake-splash owner/unmapped "$t/real")
case "|$a|" in *"|--model-dir|$t/real|"*) ok "MODEL_DIR one-off reaches argv";; *) bad "argv: $a";; esac

echo "== a ready server is a no-op, MODEL_DIR or not =="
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
run_up() {
    ( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
      env SPLASH_CMD=fake-splash MODEL="$1" MODEL_LOCAL="$t/models.local" MODEL_DIR="${2:-}" \
      sh "$ctl" up "$PORT" 2>&1 )
}
o=$(run_up owner/unmapped "$t/nope"); rc=$?
case "$o" in
    *"already ready"*) [ $rc -eq 0 ] && ok "bad MODEL_DIR on a ready server: no-op, exit 0" || bad "no-op rc=$rc: $o";;
    *) bad "expected no-op, got: $o";;
esac
o=$(run_up owner/empty-dir "")
case "$o" in
    *"already ready"*) ok "empty-dir mapping on a ready server: no note, no-op";;
    *) bad "expected no-op: $o";;
esac
kill "$ready_pid" 2>/dev/null; wait "$ready_pid" 2>/dev/null; ready_pid=''

echo "== syntax and help =="
sh -n "$ctl" && ok "sh -n splash-ctl" || bad "splash-ctl syntax"
sh -n "$repo/splash-up" && ok "sh -n splash-up" || bad "splash-up syntax"
( export HOME="$t/home"; sh "$ctl" help 2>/dev/null ) >"$t/help"
grep -q "MODEL_DIR" "$t/help" && grep -q "MODEL_LOCAL" "$t/help" && grep -q "splash-ctl model" "$t/help" \
    && ok "help lists MODEL_DIR / MODEL_LOCAL / model" || bad "help missing new knobs"
grep -q "State lives in" "$t/help" && ok "help no longer truncates at line 50" || bad "help truncated"

echo
if [ $fail -eq 0 ]; then echo "ALL PASS"; else echo "FAILURES (fixture kept at $t)"; trap - EXIT INT TERM; exit 1; fi
