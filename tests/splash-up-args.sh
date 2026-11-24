#!/bin/sh
# tests/splash-up-args.sh — splash-up reads its arguments before it acts.
#
# Gate for roadmap id SU1. `splash-up --help` used to run the whole launch:
# mint a key, re-point this box's models.json row, and RESTART the engine when
# the resident model was not the one it resolved — and only then hand the flag
# to pi. Asking how to use the launcher was the thing that ran it.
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
lock="$HOME/Library/Application Support/Splash/runtime/serve-8100.lock"
case "$1" in
    key)
        [ "${2:-}" = "--show" ] && printf 'faked-key-for-tests\n'
        exit 0 ;;
    up)
        # a ready server no-ops: only a server that is NOT up gets started here
        if [ ! -f "$lock" ]; then
            printf '{"pid": 4242, "model": "%s", "port": 8100}\n' "${MODEL:-}" >"$lock"
        fi
        exit 0 ;;
    restart)
        printf '{"pid": 4243, "model": "%s", "port": 8100}\n' "${MODEL:-}" >"$lock"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF
cat >"$box/bin/pi" <<'EOF'
#!/bin/sh
# fake pi: records the argv it was handed
printf '%s\n' "$@" >>"$PI_LOG"
exit 0
EOF
chmod +x "$box/bin/splash-ctl" "$box/bin/pi"

seed_models_json() {
    printf '{\n  "providers": {\n    "Splash": {\n      "baseUrl": "http://127.0.0.1:8100/v1",\n      "api": "openai-completions",\n      "apiKey": "!$HOME/.local/bin/splash-ctl key --show 8100",\n      "models": [ { "id": "z/OldRow:V0", "reasoning": true, "samplingParams": { "temperature": 0.7 } } ]\n    }\n  }\n}\n' \
        >"$box/agent/models.json"
}
seed_models_json
live_up() { printf '{"pid": 4242, "model": "%s", "port": 8100}\n' "$1" >"$runtime/serve-8100.lock"; }
no_live() { rm -f "$runtime/serve-8100.lock"; }
row_id() {
    python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));p=d["providers"]["Splash"];print(p["models"][0]["id"])' \
        "$box/agent/models.json" 2>/dev/null
}
sampling_kept() {
    grep -q 'samplingParams' "$box/agent/models.json" 2>/dev/null
}

# run [VAR=val ...] -- args...   (no tty on stdin: that is the unattended path)
run() {
    rm -f "$box/ctl.log" "$box/pi.log"
    env -i PATH="$box/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$box/home" \
        PI_CODING_AGENT_DIR="$box/agent" MODEL_LIST="$box/models.list" \
        CTL_LOG="$box/ctl.log" PI_LOG="$box/pi.log" PORT=8100 \
        ${MODEL:+MODEL="$MODEL"} \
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
grep -qx -- "--model" "$box/pi.log" && grep -qx "$LIVE_MODEL" "$box/pi.log" \
    && ok "pi started on the resident model" || bad "pi argv: $(tr '\n' ' ' <"$box/pi.log")"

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
grep -qx "$BOX_DEFAULT" "$box/pi.log" && ok "pi started on the box default" || bad "pi argv: $(tr '\n' ' ' <"$box/pi.log")"

echo "== extra arguments still go to pi, untouched =="
no_live
run --continue --mode json >/dev/null
grep -qx -- "--continue" "$box/pi.log" && grep -qx -- "--mode" "$box/pi.log" \
    && ok "splash-up --continue --mode json forwards both (splash-up takes no flags of its own)" \
    || bad "pi argv: $(tr '\n' ' ' <"$box/pi.log")"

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
