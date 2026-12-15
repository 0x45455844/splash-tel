#!/bin/sh
# tests/splash-up-ctx.sh — gate for C32's context seam and post-up row-write.
#
# What it protects: the precedence the engines.md § Context window ruling gives
# splash — explicit CTX → the menu's ctx table → tune.local fallback → engine
# default (the fallback tier is splash-ctl's, pinned in tuning-args.sh) — the
# K-dialect normalization, and the unidirectional row-write: the SERVED window
# (/status maximum_context_tokens) lands in the row this launch maintains, so
# pi's compaction never disagrees with the engine's cap. Nothing here touches a
# real engine, a real key store, or the real ~/.pi/agent/models.json:
# splash-ctl, curl and pi are fakes in a fixture bin, and HOME /
# PI_CODING_AGENT_DIR / MODEL_LIST point into the fixture.
#
# Run it after touching splash-up's context seam, ctx_for_id, or the writer:
#
#     sh tests/splash-up-ctx.sh    # exits 0 and prints "ALL PASS"

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/splash-up-ctx.XXXXXX") || exit 1
cleanup() { rm -rf "$scratch"; }
trap cleanup EXIT INT TERM

fail=0
ok() { echo "  ok   $1"; }
bad() { echo "  FAIL $1" >&2; fail=1; }

box=$scratch/box
mkdir -p "$box/home/Library/Application Support/Splash/runtime" \
         "$box/home/Library/Application Support/Splash/api-keys" \
         "$box/agent" "$box/bin"
cp "$repo/splash-up" "$box/bin/splash-up"
chmod +x "$box/bin/splash-up"

# fake splash-ctl: records every call and the MAX_CONTEXT each server verb was
# handed (the seam C32 resolves), and emulates the runtime lock.
cat >"$box/bin/splash-ctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$CTL_LOG"
lock="$HOME/Library/Application Support/Splash/runtime/serve-${PORT:-8100}.lock"
case "$1" in
    key)
        kf="$HOME/Library/Application Support/Splash/api-keys/${PORT:-8100}"
        if [ "${2:-}" = "--show" ]; then
            [ -s "$kf" ] || exit 1
            cat "$kf"
            exit 0
        fi
        mkdir -p "$(dirname "$kf")"
        [ -s "$kf" ] || printf 'faked-key-for-tests\n' >"$kf"
        exit 0 ;;
    up|restart)
        printf '%s\n' "${MAX_CONTEXT:-}" >>"$CTX_LOG"
        printf '{"pid": 4242, "model": "%s", "port": %s}\n' "${MODEL:-}" "${PORT:-8100}" >"$lock"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF

# fake curl: /status answers the model the fixture says is resident plus the
# SERVED context window; nothing home (FAKE_STATUS_MODEL unset) answers like a
# failed connection, so the lock fallback keeps its meaning. The -o/-w split is
# the one live_model_status uses (the body to a file, the code on stdout).
cat >"$box/bin/curl" <<'EOF'
#!/bin/sh
url=""; out=""; fmt=""; prev=""
for a in "$@"; do
    case "$prev" in
        -o) out=$a; prev=""; continue ;;
        -w) fmt=$a; prev=""; continue ;;
        -H|-m) prev=""; continue ;;
    esac
    case "$a" in
        -o|-w|-H|-m) prev=$a ;;
        http*) url=$a ;;
    esac
done
answer() {
    if [ -n "$out" ]; then printf '%s\n' "$2" >"$out"; else printf '%s\n' "$2"; fi
    [ -z "$fmt" ] || printf '%s' "$fmt" | sed "s/%{http_code}/$1/"
}
case "$url" in
    */status)
        if [ -z "${FAKE_STATUS_MODEL:-}" ]; then answer 000 ""; exit 22; fi
        answer 200 "{\"maximum_context_tokens\": ${FAKE_SERVED_CTX:-0}, \
\"instance\": {\"model\": \"$FAKE_STATUS_MODEL\"}}"
        exit 0 ;;
    */ready) answer 200 'ok'; exit 0 ;;
esac
exit 0
EOF

cat >"$box/bin/pi" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >>"$PI_LOG"
exit 0
EOF
chmod +x "$box/bin/splash-ctl" "$box/bin/curl" "$box/bin/pi"

# The box's menu: one entry with the ctx column, one without (the two-column
# shape must keep parsing — entry_id takes field 1 either way).
printf 'a/WithCtx:Q4 | the ctx table entry | 256K\nb/NoCtx:Q4 | the ctx-less entry\n' \
    >"$box/models.list"

# seed_models_json — one legacy row the step-1 writer re-points.
seed_models_json() {
    printf '{\n  "providers": {\n    "Splash": {\n      "baseUrl": "http://127.0.0.1:8100/v1",\n      "api": "openai-completions",\n      "apiKey": "!$HOME/.local/bin/splash-ctl key --show 8100",\n      "models": [ { "id": "z/OldRow:V0", "reasoning": true, "samplingParams": { "temperature": 0.7 } } ]\n    }\n  }\n}\n' \
        >"$box/agent/models.json"
}

# _run_up <ENV=val...> — one splash-up run: locks and logs reset, the recorded
# CTX_LOG lines and the exit code land where the assertions read them.
# env -u first: hermetic whatever the outer shell exports.
_run_up() {
    rm -f "$box/ctl.log" "$box/ctx.log" "$box/out" "$box/rc" \
          "$box/home/Library/Application Support/Splash/runtime/"*.lock
    ( cd "$box" \
      && env -u CTX -u MAX_CONTEXT -u MODEL HOME="$box/home" \
             PI_CODING_AGENT_DIR="$box/agent" MODEL_LIST="$box/models.list" \
             PATH="$box/bin:$PATH" \
             CTL_LOG="$box/ctl.log" CTX_LOG="$box/ctx.log" PI_LOG="$box/pi.log" \
             PORT=8100 \
             "$@" \
             sh "$box/bin/splash-up" ) >"$box/out" 2>&1
    echo "$?" >"$box/rc"
}
run_up()   { seed_models_json; _run_up "$@"; }
rerun_up() { _run_up "$@"; }

# row_ctx <id> — the row's contextWindow as a string, or NOROW/None.
row_ctx() {
    python3 -c "
import json,sys
cfg = json.load(open(sys.argv[1]))
rows = cfg['providers']['Splash']['models']
print(next((str(m.get('contextWindow')) for m in rows if m['id'] == sys.argv[2]), 'NOROW'))" \
        "$box/agent/models.json" "$1"
}

WITH_CTX="a/WithCtx:Q4"
NO_CTX="b/NoCtx:Q4"

echo "== C32: the table answers, and the served window lands =="
run_up MODEL="$WITH_CTX" FAKE_STATUS_MODEL="$WITH_CTX" FAKE_SERVED_CTX=262144
last_ctx=$(tail -1 "$box/ctx.log" 2>/dev/null)
[ "$last_ctx" = "262144" ] \
    && ok "the menu's ctx column answers a bare start (256K -> 262144)" \
    || bad "table: ctx.log last=[$last_ctx] out=$(cat "$box/out")"
[ "$(row_ctx "$WITH_CTX")" = "262144" ] \
    && ok "…and the served window lands in the row that names the served id" \
    || bad "row-write: row ctx=$(row_ctx "$WITH_CTX")"

echo "== C32: the explicit export beats the table =="
run_up MODEL="$WITH_CTX" CTX=128K FAKE_STATUS_MODEL="$WITH_CTX" FAKE_SERVED_CTX=131072
last_ctx=$(tail -1 "$box/ctx.log" 2>/dev/null)
[ "$last_ctx" = "131072" ] \
    && ok "an explicit CTX beats the table (128K -> 131072, not 262144)" \
    || bad "explicit-vs-table: ctx.log last=[$last_ctx]"

echo "== C32: a ctx-less entry and a pasted id answer nothing =="
run_up MODEL="$NO_CTX" FAKE_STATUS_MODEL="$NO_CTX" FAKE_SERVED_CTX=524288
last_ctx=$(tail -1 "$box/ctx.log" 2>/dev/null)
[ -z "$last_ctx" ] \
    && ok "a ctx-less entry exports nothing (the tune.local fallback stands)" \
    || bad "ctx-less: ctx.log last=[$last_ctx]"
[ "$(row_ctx "$NO_CTX")" = "524288" ] \
    && ok "…the served window still lands (the row-write is context-independent)" \
    || bad "row-write (ctx-less): row ctx=$(row_ctx "$NO_CTX")"

run_up MODEL="x/Pasted:Q1" FAKE_STATUS_MODEL="x/Pasted:Q1" FAKE_SERVED_CTX=131072
last_ctx=$(tail -1 "$box/ctx.log" 2>/dev/null)
[ -z "$last_ctx" ] \
    && ok "a pasted id the menu does not name answers nothing" \
    || bad "pasted id: ctx.log last=[$last_ctx]"

echo "== C32: a raw-token table value passes through =="
printf '%s | raw tokens | 512000\n' "$WITH_CTX" >"$box/models.list"
run_up MODEL="$WITH_CTX" FAKE_STATUS_MODEL="$WITH_CTX" FAKE_SERVED_CTX=512000
last_ctx=$(tail -1 "$box/ctx.log" 2>/dev/null)
[ "$last_ctx" = "512000" ] \
    && ok "a raw-token ctx value passes through (512000)" \
    || bad "raw tokens: ctx.log last=[$last_ctx]"

echo "== C40: the M spelling parses like K (1M = 1024·1024) =="
run_up MODEL="$WITH_CTX" CTX=1M FAKE_STATUS_MODEL="$WITH_CTX" FAKE_SERVED_CTX=1048576
last_ctx=$(tail -1 "$box/ctx.log" 2>/dev/null)
rc=$(cat "$box/rc")
if [ "$last_ctx" = "1048576" ] && [ "$rc" = "0" ]; then
    ok "1M -> 1048576: the M spelling parses and the mismatch check agrees"
else
    bad "M spelling: ctx.log last=[$last_ctx] rc=$rc out=$(cat "$box/out")"
fi

echo "== C32: an agreeing served window writes nothing =="
printf '%s | the ctx table entry | 256K\n' "$WITH_CTX" >"$box/models.list"
run_up MODEL="$WITH_CTX" FAKE_STATUS_MODEL="$WITH_CTX" FAKE_SERVED_CTX=262144
before=$(shasum "$box/agent/models.json" | cut -d' ' -f1)
rerun_up MODEL="$WITH_CTX" FAKE_STATUS_MODEL="$WITH_CTX" FAKE_SERVED_CTX=262144
after=$(shasum "$box/agent/models.json" | cut -d' ' -f1)
if [ "$before" = "$after" ] && grep -q "untouched" "$box/out"; then
    ok "a second up leaves an agreeing row byte-identical"
else
    bad "idempotent: before=$before after=$after out=$(cat "$box/out")"
fi

echo "== C32: a limit the server does not honor restarts, then dies =="
run_up MODEL="$WITH_CTX" CTX=128K FAKE_STATUS_MODEL="$WITH_CTX" FAKE_SERVED_CTX=999999
if grep -q "restart" "$box/ctl.log" && [ "$(cat "$box/rc")" != "0" ]; then
    ok "a live server at another limit is restarted, and the mismatch still dies"
else
    bad "mismatch: ctl.log=$(cat "$box/ctl.log") rc=$(cat "$box/rc") out=$(cat "$box/out")"
fi
[ "$(row_ctx "$WITH_CTX")" = "None" ] \
    && ok "…and the row-write never ran (the die precedes it)" \
    || bad "row-write after die: row ctx=$(row_ctx "$WITH_CTX")"

echo
[ "$fail" -eq 0 ] && echo "ALL PASS" || echo "FAILED"
exit "$fail"