#!/bin/sh
# tests/splash-up-args.sh — splash-up reads its arguments before it acts, and
# only acts on them at the end.
#
# Gates for the help, lock, and session rules. `splash-up --help` used to run the whole
# launch: mint a key, re-point this box's models.json row, and RESTART the engine
# when the resident model was not the one it resolved — and only then hand the
# flag to pi. Asking how to use the launcher was the thing that ran it.
#
# The session rule is the other half: the script ended in `exec pi`, so the everyday command
# for "bring this engine up" bundled a session nobody asked for. Now the
# PRESENCE of an argument is the request for a session: no arguments means stop
# once the engine is verified (and print the `pi` line that would start one), any
# argument means exec pi with them. Nothing here asserts a pi verb on a
# no-argument run, and one group pins that no-argument runs never issue one.
#
# Nothing here touches a real engine, a real key store, or the real
# ~/.pi/agent/models.json: splash-ctl and pi are fakes in a fixture bin, and
# HOME / PI_CODING_AGENT_DIR / MODEL_LIST point into the fixture. The fake ctl
# emulates the one piece of state splash-up reads back — the runtime lock that
# says which model is resident — and it emulates it honestly: `up` no-ops on a
# server that is already ready (so it does NOT change the resident model),
# `restart` does. A fake that let `up` switch models would hide the very
# restart this test is looking for.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/splash-up-args.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails + 1)); }

BOX_DEFAULT="a/BoxDefault:V1"
LIVE_MODEL="b/LiveResident:V2"
LOCK_STALE_MODEL="c/StaleLock:V9"
STOCK_UNUSED="unsloth/Qwen3.8-27B-GGUF:UD-Q6_K_XL"

box=$scratch/box
runtime="$box/home/Library/Application Support/Splash/runtime"
mkdir -p "$runtime" "$box/home/Library/Application Support/Splash/api-keys" \
         "$box/agent" "$box/bin"
cp "$repo/splash-up" "$box/bin/splash-up"

printf '# this box menu\n%s | the box default\nc/Other:V3 | another entry\n' \
    "$BOX_DEFAULT" >"$box/models.list"

cat >"$box/bin/splash-ctl" <<'EOF'
#!/bin/sh
# fake splash-ctl: records every call; emulates the runtime lock honestly.
printf '%s\n' "$*" >>"$CTL_LOG"
lock="$HOME/Library/Application Support/Splash/runtime/serve-${PORT:-8100}.lock"
case "$1" in
    key)
        # Honest key store, the way the real one splits the two forms: `key`
        # MINTS, `key --show` reads and exits 1 when there is no file — it
        # never generates. A fixture whose --show always answers cannot express
        # the refusing-port event: an engine up while the key file is ABSENT.
        kf="$HOME/Library/Application Support/Splash/api-keys/${PORT:-8100}"
        if [ "${2:-}" = "--show" ]; then
            [ -s "$kf" ] || exit 1
            cat "$kf"
            exit 0
        fi
        mkdir -p "$(dirname "$kf")"
        [ -s "$kf" ] || printf 'faked-key-for-tests\n' >"$kf"
        exit 0 ;;
    up)
        # "Ready" is answered by the ENGINE (/ready), not by the lock file, so
        # the fake asks the same question: is something answering? That is the
        # lock OR a /status that answers — and it is what makes the no-lock
        # group below able to catch a restart at all. A fake that asked only
        # "is the lock there?" would start a second engine in the fixture where
        # the real one would no-op, and the restart this test looks for would
        # never appear.
        if [ ! -f "$lock" ] \
           && { [ -z "${FAKE_STATUS_MODEL:-}" ] || [ "${FAKE_STATUS_PORT:-}" != "${PORT:-8100}" ]; }; then
            printf '{"pid": 4242, "model": "%s", "port": %s}\n' "${MODEL:-}" "${PORT:-8100}" >"$lock"
        fi
        exit 0 ;;
    restart)
        # FAKE_RESTART_MODEL makes the restart FAIL to deliver what was asked,
        # which is the only way to reach the post-restart re-check.
        printf '{"pid": 4243, "model": "%s", "port": %s}\n' "${FAKE_RESTART_MODEL:-${MODEL:-}}" "${PORT:-8100}" >"$lock"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF
cat >"$box/bin/curl" <<'EOF'
#!/bin/sh
# fake curl: answers /status with whatever model the fixture says is resident.
# It exists for the state a lock file cannot express: an engine that ANSWERS
# while its lock is gone. Readiness is decided by /ready, not by the lock, so
# that combination would restart a live engine if the launcher trusted the lock
# alone — and a fixture whose "is it up?" is "is the lock there?" cannot see it.
#
# The /status read needs the HTTP CODE, not just the body — 401 is a REFUSAL
# and "nobody home" is a different event — so the launcher asks with
# curl's own body/code split, which this fake implements:
#   -o FILE     the body goes to FILE
#   -w FORMAT   FORMAT goes to stdout with %{http_code} replaced
# A call with neither gets the body on stdout, like plain curl.
#   FAKE_STATUS_MODEL  the model the engine serves (unset: nothing answers)
#   FAKE_STATUS_PORT   which port answers
#   FAKE_STATUS_KEY    when set, the bearer the engine accepts: any other
#                      bearer gets FAKE_STATUS_CODE (default 401 — the refusal)
#   FAKE_STATUS_CODE   the wrong-bearer answer, for the codes that are NOT a
#                      refusal (500: an engine that answers must not collapse
#                      into REFUSED and lose the lock fallback)
printf '%s\n' "$*" >>"${CURL_LOG:-/dev/null}"
# Port-aware, and that is the point: an engine answers on ITS port, so a fake
# that answers /status for any port lets a /status call that hardcoded 8100 pass
# every assertion — and on a real second port that call would read another
# engine's model and restart this one onto it. Only FAKE_STATUS_PORT answers.
url=""; out=""; fmt=""; auth=""; prev=""
for a in "$@"; do
    case "$prev" in
        -o)  out=$a;  prev=""; continue ;;
        -w)  fmt=$a;  prev=""; continue ;;
        -H)  auth=$a; prev=""; continue ;;
        -m)  prev=""; continue ;;
    esac
    case "$a" in
        -o|-w|-H|-m) prev=$a ;;
        http*) url=$a ;;
    esac
done
port=${url##*:}; port=${port%%/*}; port=${port%%/v1*}
answer() {
    if [ -n "$out" ]; then printf '%s\n' "$2" >"$out"; else printf '%s\n' "$2"; fi
    [ -z "$fmt" ] || printf '%s' "$fmt" | sed "s/%{http_code}/$1/"
}
case "$url" in
    */status|*/ready)
        if [ -z "${FAKE_STATUS_MODEL:-}" ] || [ "$port" != "${FAKE_STATUS_PORT:-}" ]; then
            # nothing home: the code curl reports for a failed connection
            answer 000 ""
            exit 22
        fi
        case "$url" in
            */status)
                if [ -n "${FAKE_STATUS_KEY:-}" ] && [ "$auth" != "Bearer $FAKE_STATUS_KEY" ]; then
                    answer "${FAKE_STATUS_CODE:-401}" '{"error": "invalid api key"}'
                    exit 22
                fi
                answer 200 "{\"instance\": {\"model\": \"$FAKE_STATUS_MODEL\"}}"
                ;;
            *) answer 200 'ok' ;;
        esac
        exit 0 ;;
esac
exit 0
EOF
cat >"$box/bin/pi" <<'EOF'
#!/bin/sh
# fake pi: records the argv it was handed
printf '%s\n' "$@" >>"$PI_LOG"
exit 0
EOF
chmod +x "$box/bin/splash-ctl" "$box/bin/pi" "$box/bin/curl"

seed_models_json() {
    printf '{\n  "providers": {\n    "Splash": {\n      "baseUrl": "http://127.0.0.1:8100/v1",\n      "api": "openai-completions",\n      "apiKey": "!$HOME/.local/bin/splash-ctl key --show 8100",\n      "models": [ { "id": "z/OldRow:V0", "reasoning": true, "samplingParams": { "temperature": 0.7 } } ]\n    }\n  }\n}\n' \
        >"$box/agent/models.json"
}
seed_models_json
PORT=8100
lock_path() { printf '%s/serve-%s.lock' "$runtime" "$1"; }
live_up() { printf '{"pid": 4242, "model": "%s", "port": %s}\n' "$1" "${2:-$PORT}" >"$(lock_path "${2:-$PORT}")"; }
no_live() { rm -f "$(lock_path "$PORT")"; }
row_id() {
    python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));p=d["providers"]["Splash"];print(p["models"][0]["id"])' \
        "$box/agent/models.json" 2>/dev/null
}
sampling_kept() {
    grep -q 'samplingParams' "$box/agent/models.json" 2>/dev/null
}

# run [VAR=val ...] -- args...   (no tty on stdin: that is the unattended path)
# Every knob the fakes read is passed explicitly: `env -i` gives the script an
# empty environment, so a fixture variable that is not listed here is invisible
# to the code under test — which is also how a PORT or FAKE_* leak between
# groups is prevented.
run() {
    rm -f "$box/ctl.log" "$box/pi.log" "$box/curl.log"
    env -i PATH="$box/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$box/home" \
        PI_CODING_AGENT_DIR="$box/agent" MODEL_LIST="$box/models.list" \
        CTL_LOG="$box/ctl.log" PI_LOG="$box/pi.log" CURL_LOG="$box/curl.log" \
        PORT="$PORT" \
        ${MODEL:+MODEL="$MODEL"} \
        ${THINKING:+THINKING="$THINKING"} \
        ${FAKE_STATUS_MODEL:+FAKE_STATUS_MODEL="$FAKE_STATUS_MODEL"} \
        ${FAKE_STATUS_PORT:+FAKE_STATUS_PORT="$FAKE_STATUS_PORT"} \
        ${FAKE_STATUS_KEY:+FAKE_STATUS_KEY="$FAKE_STATUS_KEY"} \
        ${FAKE_STATUS_CODE:+FAKE_STATUS_CODE="$FAKE_STATUS_CODE"} \
        ${FAKE_RESTART_MODEL:+FAKE_RESTART_MODEL="$FAKE_RESTART_MODEL"} \
        sh "$box/bin/splash-up" "$@" </dev/null 2>&1
}
verbs() { [ -f "$box/ctl.log" ] && cat "$box/ctl.log"; }

echo "== -h / --help: the usage summary, and NOTHING else =="
live_up "$LIVE_MODEL"
seed_models_json
before=$(cksum "$box/agent/models.json")
out=$(run --help); rc=$?
echo "$out" | head -3 | sed 's/^/  | /'
[ "$rc" -eq 0 ] && ok "exit 0" || bad "exit $rc (help is not an error)"
case "$out" in *"no server verb"*) ok "usage text printed";; *) bad "no usage text: $out";; esac
[ -z "$(verbs)" ] && ok "no splash-ctl call at all — not even the key (a help flag minted one before)" \
                  || bad "splash-ctl was called: $(verbs | tr '\n' ';')"
[ ! -f "$box/pi.log" ] && ok "pi was never exec'd (help did not reach it either)" \
                       || bad "pi ran with: $(tr '\n' ' ' <"$box/pi.log")"
[ "$before" = "$(cksum "$box/agent/models.json")" ] \
    && ok "models.json byte-identical (the row was not re-pointed, sampling intact)" \
    || bad "models.json was rewritten by a help flag"

out=$(run -h); rc=$?
[ "$rc" -eq 0 ] && [ -z "$(verbs)" ] && ok "-h too: exit 0, no state touched" \
                 || bad "-h acted: rc=$rc verbs=$(verbs | tr '\n' ';')"

# help is help wherever it sits in the argument list
out=$(run --continue --help); rc=$?
[ "$rc" -eq 0 ] && [ -z "$(verbs)" ] && [ ! -f "$box/pi.log" ] \
    && ok "--help after other arguments still means help, still touches nothing" \
    || bad "--continue --help acted: rc=$rc verbs=$(verbs | tr '\n' ';')"

echo "== an unattended launch does not switch a running engine's model =="
live_up "$LIVE_MODEL"
seed_models_json
out=$(run)
case "$out" in *"keeping it"*) ok "says it is keeping the resident model";; *) bad "silent about the model: $out";; esac
verbs | grep -q '^restart ' && bad "RESTARTED a running engine nobody asked to switch: $(verbs | tr '\n' ';')" \
                            || ok "no restart verb (the engine that was up stayed up)"
[ "$(row_id)" = "$LIVE_MODEL" ] && ok "the models.json row names what is actually resident, not the box default" \
                                || bad "row id is $(row_id), expected $LIVE_MODEL"
sampling_kept && ok "hand-authored sampling survived the launch" || bad "sampling was dropped"
[ ! -f "$box/pi.log" ] && ok "a launch with NO arguments issues no pi verb — it stops at the engine" \
                       || bad "pi ran on a no-argument launch: $(tr '\n' ' ' <"$box/pi.log")"
case "$out" in *"pi --provider Splash --model '$LIVE_MODEL'"*) ok "and it prints the pi line that would start the session";; *) bad "no pi line printed: $out";; esac

echo "== naming a model still switches, deliberately =="
live_up "$LIVE_MODEL"
seed_models_json
# `MODEL=x out=$(run)` would LEAK: a simple command made only of assignments
# persists them in the shell, and every later group would run with MODEL set.
out=$(export MODEL="$BOX_DEFAULT"; run)
verbs | grep -q '^restart ' && ok "MODEL=<id> on a live engine: restart verb present" \
                            || bad "a named model did not switch the engine: $(verbs | tr '\n' ';')"
[ "$(row_id)" = "$BOX_DEFAULT" ] && ok "row re-pointed to the model it now serves" \
                                || bad "row id is $(row_id), expected $BOX_DEFAULT"

echo "== nothing running: the box default, as before =="
no_live
seed_models_json
out=$(run)
verbs | grep -q '^up ' && ok "the server was started" || bad "no up verb: $(verbs | tr '\n' ';')"
verbs | grep -q '^restart ' && bad "restarted a server that was not running" || ok "no restart needed"
[ "$(row_id)" = "$BOX_DEFAULT" ] && ok "box default (first models.list entry) served and declared" \
                                || bad "row id is $(row_id), expected $BOX_DEFAULT"
[ ! -f "$box/pi.log" ] && ok "no pi verb on a no-argument launch, even a fresh one" \
                       || bad "pi ran: $(tr '\n' ' ' <"$box/pi.log")"

echo "== an engine that ANSWERS with no lock keeps its model =="
# The hole the lock alone leaves: readiness is `curl /ready`, not the lock file,
# so a live engine whose lock is missing or unreadable must not read as "nothing
# is running" — otherwise it resolves the box default and restarts a running
# engine onto it, which is the accident this whole change exists to prevent.
no_live
seed_models_json
out=$(export FAKE_STATUS_MODEL="$LIVE_MODEL" FAKE_STATUS_PORT="$PORT"; run)
case "$out" in *"keeping it"*) ok "the engine answered for itself: it is kept";; *) bad "silent about a live engine: $out";; esac
verbs | grep -q '^restart ' && bad "RESTARTED a live engine because a lock file was missing: $(verbs | tr '\n' ';')" \
                            || ok "no restart verb with the lock gone and /status answering"
[ "$(row_id)" = "$LIVE_MODEL" ] && ok "the row names the model /status reported, not the box default" \
                                || bad "row id is $(row_id), expected $LIVE_MODEL"

echo "== a stale lock does not outrank what the engine says it serves =="
# The stale-lock rule: the lock is a file some launch left behind, and nothing re-writes it when
# the engine changes what it holds. Read first, it agreed with itself and lost:
# no restart verb, and the models.json row re-pointed at a model the engine
# never served, so pi declared a weight that is not resident. The engine is the
# only party that knows what it holds.
live_up "$LOCK_STALE_MODEL"
seed_models_json
out=$(export FAKE_STATUS_MODEL="$LIVE_MODEL" FAKE_STATUS_PORT="$PORT"; run)
case "$out" in *"keeping it"*) ok "the engine's answer is what got kept";; *) bad "silent about the live engine: $out";; esac
case "$out" in *"$LOCK_STALE_MODEL"*) bad "the stale lock's model leaked into the output: $out";; *) ok "the lock's model appears nowhere in what the launcher says";; esac
verbs | grep -q '^restart ' && bad "RESTARTED on a lock/engine disagreement nobody asked about: $(verbs | tr '\n' ';')" \
                            || ok "no restart verb — a disagreement is not a request to switch"
[ "$(row_id)" = "$LIVE_MODEL" ] && ok "the row names the engine's answer, not the lock's" \
                                || bad "row id is $(row_id), expected the engine's $LIVE_MODEL (the lock said $LOCK_STALE_MODEL)"

echo "== an engine that REFUSES our key is refused, not 'nothing resident' =="
# The refusing-port event: a server started by hand, or one launched before its key file
# existed — the port answers /status and 401s the ask (here: the empty bearer,
# because the key file is absent). That is NOT "nothing is running": resolving
# the box default off it re-points this box's models.json row at a model the
# answering engine never served, and step 2 RESTARTS the engine that answered.
no_live
seed_models_json
out=$(export FAKE_STATUS_MODEL="$LIVE_MODEL" FAKE_STATUS_PORT="$PORT" FAKE_STATUS_KEY="deadbeefdeadbeefdeadbeefdeadbeef"; run); rc=$?
[ "$rc" -ne 0 ] && ok "exit non-zero on a refusal (got $rc)" || bad "exit 0 while the port refused our key"
case "$out" in *REFUSED*) ok "names the refusal";; *) bad "does not name the refusal: $out";; esac
case "$out" in *"keeping it"*|*"$BOX_DEFAULT"*) bad "resolved a default off a refusal: $out";; *) ok "no default resolved, nothing kept on a guess";; esac
verbs | grep '^key' | grep -v -- '--show' | grep -q . \
    && bad "minted a key for the refusing engine: $(verbs | tr '\n' ';')" \
    || ok "no key mint — the refusal was read before any secret was created"
verbs | grep -q '^restart ' && bad "RESTARTED the engine that answered: $(verbs | tr '\n' ';')" \
                            || ok "no restart verb — the engine that answered stayed untouched"
verbs | grep -q '^up ' && bad "handed out an up verb on a refused port: $(verbs | tr '\n' ';')" \
                       || ok "no up verb either (a second engine onto a live port is the other half of the accident)"
[ "$(row_id)" = "z/OldRow:V0" ] && ok "the models.json row was not re-pointed at a model nobody serves" \
                                || bad "row id is $(row_id) — a refusal re-pointed it"
[ ! -f "$box/pi.log" ] && ok "pi never started on an unverified engine" || bad "pi ran: $(tr '\n' ' ' <"$box/pi.log")"

echo "== a refusal is not every other wrong answer: 403 refuses, 500 does not =="
# The two verdicts must not collapse into each other at either edge. 403 is a
# refusal too; a 500 is an engine that ANSWERED without naming itself — that is
# UNANSWERED, and it keeps the lock fallback, or the restart accident comes back
# wearing a status code.
live_up "$LIVE_MODEL"
seed_models_json
printf 'stale-box-key\n' >"$box/home/Library/Application Support/Splash/api-keys/$PORT"
out=$(export FAKE_STATUS_MODEL="$LIVE_MODEL" FAKE_STATUS_PORT="$PORT" FAKE_STATUS_KEY="deadbeefdeadbeefdeadbeefdeadbeef" FAKE_STATUS_CODE=403; run); rc=$?
[ "$rc" -ne 0 ] && case "$out" in *REFUSED*) ok "403 is the same verdict as 401: refused";; *) bad "403 not named a refusal: $out";; esac \
                  || bad "403 exited 0"
no_live
live_up "$LIVE_MODEL"
seed_models_json
printf 'stale-box-key\n' >"$box/home/Library/Application Support/Splash/api-keys/$PORT"
out=$(export FAKE_STATUS_MODEL="$LIVE_MODEL" FAKE_STATUS_PORT="$PORT" FAKE_STATUS_KEY="deadbeefdeadbeefdeadbeefdeadbeef" FAKE_STATUS_CODE=500; run); rc=$?
case "$out" in *REFUSED*) bad "a 500 was called a refusal — the verdicts collapsed: $out";; *) ok "a 500 is not a refusal";; esac
case "$out" in *"keeping it"*) ok "and it keeps the lock fallback (the restart accident stays prevented)";; *) bad "500 lost the lock fallback: $out";; esac
verbs | grep -q '^restart ' && bad "RESTARTED on a 500 + lock: $(verbs | tr '\n' ';')" || ok "no restart verb on the 500"
rm -f "$box/home/Library/Application Support/Splash/api-keys/$PORT"

echo "== a named model does not get to restart a refusing engine =="
# The switch verb reads the lock when /status will not identify itself; under a
# refusal that guess is the only thing standing between a live engine and a
# restart. A named model is still a named model — but not against an engine
# this box cannot even authenticate to.
live_up "$LIVE_MODEL"
seed_models_json
out=$(export MODEL="$BOX_DEFAULT" FAKE_STATUS_MODEL="$LIVE_MODEL" FAKE_STATUS_PORT="$PORT" FAKE_STATUS_KEY="deadbeefdeadbeefdeadbeefdeadbeef"; run); rc=$?
[ "$rc" -ne 0 ] && ok "exit non-zero (got $rc)" || bad "exit 0 — the switch ran past a refusal"
case "$out" in *REFUSED*) ok "says why: refused, not switched";; *) bad "no refusal named: $out";; esac
verbs | grep -q '^restart ' && bad "RESTARTED the refusing engine on a lock's guess: $(verbs | tr '\n' ';')" \
                            || ok "no restart verb — the lock's guess did not buy the switch"

echo "== an engine that answers with NO key is kept, not refused =="
# The empty-bearer ask must not collapse into REFUSED: a server started without
# a key answers it, and the rule — the engine answers for its own model —
# still applies. A fixture that refused every keyless ask would die here.
no_live
seed_models_json
out=$(export FAKE_STATUS_MODEL="$LIVE_MODEL" FAKE_STATUS_PORT="$PORT"; run); rc=$?
[ "$rc" -eq 0 ] && ok "a keyless engine that answers is a healthy box (exit 0)" \
                || bad "died on an engine that answered the empty ask: $out"
case "$out" in *"keeping it"*) ok "its model is kept (the answer is read, not refused)";; *) bad "silent about the answering engine: $out";; esac
verbs | grep -q '^restart ' && bad "RESTARTED a keyless engine that answered: $(verbs | tr '\n' ';')" || ok "no restart verb"

echo "== a restart that does not deliver the model is an error, not a silent pi =="
# The post-restart re-check: without it, pi starts on a model the server is not
# serving and every answer comes from weights nobody chose.
live_up "$LIVE_MODEL"
seed_models_json
out=$(export MODEL="$BOX_DEFAULT" FAKE_RESTART_MODEL="c/RefusedToSwitch:V9"; run); rc=$?
[ "$rc" -ne 0 ] && ok "exit non-zero when the restart did not deliver MODEL (got $rc)" \
                || bad "a restart that served the wrong model exited 0 — pi would have started on it"
case "$out" in *"server still serves"*) ok "says which model it still serves";; *) bad "no re-check message: $out";; esac
[ ! -f "$box/pi.log" ] && ok "and pi was never exec'd on a model the engine does not serve" \
                       || bad "pi started anyway: $(tr '\n' ' ' <"$box/pi.log")"

echo "== a port other than 8100 reads its OWN lock =="
# Without this group, a live_model() that hardcoded serve-8100.lock would pass
# every assertion above, and on a second box port the keep-live rule would read
# the wrong engine ("" -> box default -> restart).
PORT=8201
rm -f "$runtime"/serve-*.lock   # no lock from another group may answer for this port
live_up "$LIVE_MODEL" 8201
seed_models_json
out=$(run)
verbs | grep -q '^restart ' && bad "restarted :8201 onto the box default (read the wrong lock?): $(verbs | tr '\n' ';')" \
                            || ok "no restart on :8201 (the resident model was read from serve-8201.lock)"
[ "$(row_id)" = "$LIVE_MODEL" ] && ok "row names :8201's resident model" \
                                || bad "row id is $(row_id), expected $LIVE_MODEL"
rm -f "$(lock_path 8201)"
PORT=8100

echo
echo "== the /status call asks ITS port, not 8100 =="
# /status is asked FIRST and the lock answers only when nothing does, so this
# call is the primary read and its port is the fence: hardcoding 8100 into the
# `key --show` argument and the /status URL passed every assertion while the fake
# answered any port. The no-lock groups this fence was written against ran on 8100;
# this one runs on 8201, so a hardcoded port now fails here. On a real second port
# that mutation reads ANOTHER engine's model and restarts this one onto it — the
# port-hardcoding accident, off the default port.
PORT=8201
rm -f "$runtime"/serve-*.lock
seed_models_json
out=$(export FAKE_STATUS_MODEL="$LIVE_MODEL" FAKE_STATUS_PORT=8201; run)
case "$out" in *"keeping it"*) ok ":8201 with no lock read its own /status";; *) bad "silent about live :8201: $out";; esac
verbs | grep -q '^restart ' && bad "restarted :8201 using another port's answer: $(verbs | tr '\n' ';')" \
                            || ok "no restart verb on :8201, lockless"
[ "$(row_id)" = "$LIVE_MODEL" ] && ok "row names what :8201 reported" \
                                || bad "row id is $(row_id), expected $LIVE_MODEL"
rm -f "$runtime"/serve-*.lock

echo "== another port's engine is not THIS port's engine =="
# :8100 answers, :8201 is asked for and nothing is there: the launch must start
# :8201 on the box default, and must not read 8100's model into 8201's row.
PORT=8201
seed_models_json
out=$(export FAKE_STATUS_MODEL="$LIVE_MODEL" FAKE_STATUS_PORT=8100; run)
verbs | grep -q '^up ' && ok "nothing answering on :8201, so the server was started" \
                       || bad "no up verb: $(verbs | tr '\n' ';')"
verbs | grep -q '^restart ' && bad "restarted a port that was not answering: $(verbs | tr '\n' ';')" \
                            || ok "no restart verb on a port that was not answering"
[ "$(row_id)" = "$BOX_DEFAULT" ] && ok "the row names the box default, not :8100's resident model" \
                                || bad "row id is $(row_id) — another port's model leaked into this port's row"
PORT=8100

echo "== extra arguments still go to pi, untouched =="
no_live
run --continue --mode json >/dev/null
grep -qx -- "--continue" "$box/pi.log" && grep -qx -- "--mode" "$box/pi.log" \
    && ok "splash-up --continue --mode json forwards both (splash-up takes no flags of its own)" \
    || bad "pi argv: $(tr '\n' ' ' <"$box/pi.log")"
grep -qx -- "--provider" "$box/pi.log" && grep -qx "Splash" "$box/pi.log" \
    && ok "an argument IS the request for a session: pi is exec'd on this provider" \
    || bad "pi argv: $(tr '\n' ' ' <"$box/pi.log")"
grep -qx -- "--model" "$box/pi.log" \
    && ok "...and on the model the engine was just verified to serve" \
    || bad "pi argv: $(tr '\n' ' ' <"$box/pi.log")"

echo "== the launcher does not pick a thinking level =="
# THINKING is gone: `pi --thinking ${THINKING:-medium}` on every launch
# overrode this session's own thinking setting, and the engine's default is the
# engine's to declare (its /v1/models `reasoning` object), not this script's to
# invent. An exported THINKING must change nothing in what pi is handed.
no_live
out=$(export THINKING=high; run --continue)
grep -qx -- "--thinking" "$box/pi.log" \
    && bad "the launcher still passes --thinking: $(tr '\n' ' ' <"$box/pi.log")" \
    || ok "no --thinking in pi's argv (pi and models.json own the level)"
case "$out" in *"high"*) bad "THINKING still reaches the output: $out";; *) ok "and an exported THINKING is inert";; esac
no_live
out=$(export THINKING=high; run)
grep -qx -- "--thinking" "$box/pi.log" 2>/dev/null && bad "THINKING resurrected a pi exec on a no-argument run" \
                                                   || ok "...and it does not turn a bare launch into a session"
unset THINKING

echo "== a flag splash-up does not have is pi's, not a model choice =="
# The typo case that started this: an unknown --flag must not be read as a
# request to serve the box default. Engine up on $LIVE_MODEL, no MODEL asked:
# the argument goes to pi and the engine is left alone.
live_up "$LIVE_MODEL"
seed_models_json
out=$(run --cont)
verbs | grep -q '^restart ' && bad "an unknown flag switched the engine: $(verbs | tr '\n' ';')" \
                            || ok "an unknown flag cost the engine nothing"
grep -qx -- "--cont" "$box/pi.log" && ok "and it was forwarded to pi, which is where pi's flags belong" \
                                   || bad "pi argv: $(tr '\n' ' ' <"$box/pi.log")"

echo
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "FAILURES ($fails)"; exit 1; }
