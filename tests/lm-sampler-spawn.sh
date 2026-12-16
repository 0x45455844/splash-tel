#!/bin/sh
# tests/lm-sampler-spawn.sh — the recorder-spawn gate: splash-up spawns the recorder.
#
# The ruling: the sampler is local to the *-up runs. splash-up is the splash
# side's spawn — once the engine is verified, the sampler is spawned detached,
# on EVERY verified up including the common no-op, because the sampler guards
# itself (a lock beside the observation file, one per engine+port) and the
# spawn is what makes the recorder active from the first session back. The
# gates here: the spawn happens with the right argv, the launch's exit and
# output are untouched by the passenger (a dying sampler cannot fail the
# up), a MISSING sampler is a note on stderr and never a launch failure, and
# a mutated launcher whose spawn never fires is red for the right reason.
#
# Nothing here touches a real engine, key store, or models.json: splash-ctl
# and curl are fakes in a fixture bin (the fake curl answers NOTHING — every
# ask is connection-refused, so the engine state is exactly what the lock
# fixture says and no live port can leak into a verdict), HOME /
# PI_CODING_AGENT_DIR / MODEL_LIST point into the fixture, and the sampler is
# a fake that records its argv. The port is a fixture port with a fake curl
# in front of it — a real curl never runs, so the box's resident engine on
# :8100 is structurally unreachable from this suite.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/lm-sampler-spawn.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok   — $1"; }
bad() { echo "  FAIL — $1"; fails=$((fails + 1)); }

box=$scratch/box
runtime="$box/home/Library/Application Support/Splash/runtime"
mkdir -p "$runtime" "$box/home/Library/Application Support/Splash/api-keys" \
         "$box/agent" "$box/bin"
cp "$repo/splash-up" "$box/bin/splash-up"

printf 'a/Cold:V1 | the fixture default\n' >"$box/models.list"

cat >"$box/bin/splash-ctl" <<'EOF'
#!/bin/sh
# fake splash-ctl: records every call; emulates the runtime lock honestly —
# `up` writes the lock only when nothing is resident, `restart` always does.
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
    up)
        if [ ! -f "$lock" ]; then
            printf '{"pid": 4242, "model": "%s", "port": %s}\n' "${MODEL:-}" "${PORT:-8100}" >"$lock"
        fi
        exit 0 ;;
    restart)
        printf '{"pid": 4243, "model": "%s", "port": %s}\n' "${MODEL:-}" "${PORT:-8100}" >"$lock"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat >"$box/bin/curl" <<'EOF'
#!/bin/sh
# fake curl: nobody home — every ask is connection-refused (curl's own code
# for it), so the engine state is exactly what the lock fixture says.
exit 7
EOF

cat >"$box/bin/fake-lm-sampler" <<'EOF'
#!/bin/sh
# the recorder stand-in: records the argv it was spawned with, one run per line
printf '%s\n' "$*" >>"$SAMPLER_LOG"
exit 0
EOF

chmod +x "$box/bin/splash-ctl" "$box/bin/curl" "$box/bin/fake-lm-sampler"

PORT=8199
lock_path() { printf '%s/serve-%s.lock' "$runtime" "$PORT"; }
live_up() { printf '{"pid": 4242, "model": "%s", "port": %s}\n' "$1" "$PORT" >"$(lock_path)"; }
no_live() { rm -f "$(lock_path)"; }

# The spawn is detached — the fake writes AFTER splash-up exits, so an
# assertion that reads the log immediately races the child (measured: the
# first run of this suite read '' and blamed the launcher, while a previous
# case's late write landed under the next case's rm). Two rules keep it
# honest: every case gets its OWN log path (a late write can never land in
# another case's file), and presence is an OBSERVED wait, never a sleep.
SAMPLER_LOG="$box/sampler-default.log"
wait_for_sampler() {
    i=0
    while [ ! -s "$SAMPLER_LOG" ] && [ "$i" -lt 40 ]; do sleep 0.05; i=$((i + 1)); done
}

# run — the unattended path (no tty), the fixture's own environment only
LM_SAMPLER="$box/bin/fake-lm-sampler"
SUS="$box/bin/splash-up"
run() {
    rm -f "$box/ctl.log" "$SAMPLER_LOG"
    env -i PATH="$box/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$box/home" \
        PI_CODING_AGENT_DIR="$box/agent" MODEL_LIST="$box/models.list" \
        CTL_LOG="$box/ctl.log" SAMPLER_LOG="$SAMPLER_LOG" \
        PORT="$PORT" MODEL="$MODEL" LM_SAMPLER="$LM_SAMPLER" \
        sh "$SUS" </dev/null 2>&1
}
verbs() { [ -f "$box/ctl.log" ] && cat "$box/ctl.log"; }
sampler_log() { [ -f "$SAMPLER_LOG" ] && cat "$SAMPLER_LOG" || true; }

echo "== A: a cold up spawns the recorder with the right argv =="
MODEL="a/Cold:V1"; LM_SAMPLER="$box/bin/fake-lm-sampler"; SAMPLER_LOG="$box/sampler-a.log"; no_live
out=$(run); rc=$?
[ "$rc" -eq 0 ] && ok "exit 0" || bad "exit $rc: $out"
case "$out" in *"is up and serving"*) ok "the launch still stops at the engine";; *) bad "output changed: $out";; esac
verbs | grep -q '^up '"$PORT" && ok "the engine came up first (the spawn rides a verified up)" \
                              || bad "no up verb: $(verbs | tr '\n' ';')"
wait_for_sampler
[ "$(sampler_log)" = "--engine splash --port $PORT" ] \
    && ok "spawned with engine+port (the argv the sampler's own contract pins)" \
    || bad "sampler argv: '$(sampler_log)'"

echo "== B: the verified no-op spawns too — the guard is what makes duplicates impossible =="
MODEL="a/Cold:V1"; LM_SAMPLER="$box/bin/fake-lm-sampler"; SAMPLER_LOG="$box/sampler-b.log"; live_up "a/Cold:V1"
out=$(run); rc=$?
[ "$rc" -eq 0 ] && ok "exit 0 on the no-op path" || bad "exit $rc: $out"
verbs | grep -q '^restart' && bad "the no-op restarted: $(verbs | tr '\n' ';')" \
                           || ok "no restart verb"
wait_for_sampler
[ "$(sampler_log)" = "--engine splash --port $PORT" ] \
    && ok "spawned anyway — the sampler's lock dedups, not this script's branching" \
    || bad "no spawn on the no-op path: '$(sampler_log)'"

echo "== C: a missing sampler is a note, never a launch failure =="
MODEL="a/Cold:V1"; LM_SAMPLER="$box/no-such-sampler"; SAMPLER_LOG="$box/sampler-c.log"; no_live
out=$(run); rc=$?
[ "$rc" -eq 0 ] && ok "the engine still came up (the note did not fail the launch)" \
                || bad "exit $rc: $out"
case "$out" in *"recorder not spawned"*) ok "the note names what is missing and that the engine is unaffected";; *) bad "no note: $out";; esac
# This case's own path: the note branch spawns nothing, so it is never written
# — and a previous case's late write lands in THAT case's file, never here.
[ ! -f "$SAMPLER_LOG" ] && ok "no sampler ran" || bad "a sampler log exists for a missing sampler"

echo "== D: a sampler that dies at birth cannot fail the launch =="
cat >"$box/bin/dying-sampler" <<'EOF'
#!/bin/sh
exit 7
EOF
chmod +x "$box/bin/dying-sampler"
MODEL="a/Cold:V1"; LM_SAMPLER="$box/bin/dying-sampler"; SAMPLER_LOG="$box/sampler-d.log"; no_live
out=$(run); rc=$?
[ "$rc" -eq 0 ] && ok "exit 0 — the passenger died, the engine is fine" || bad "exit $rc: $out"
case "$out" in *"is up and serving"*) ok "the launch finished normally";; *) bad "output changed: $out";; esac

echo "== E: mutation — a launcher whose spawn never fires is red =="
sed 's/\[ -x "\$LM_SAMPLER" \]/[ -x "$LM_SAMPLER-mutated" ]/' "$repo/splash-up" >"$box/bin/splash-up-mutated"
chmod +x "$box/bin/splash-up-mutated"
cmp -s "$repo/splash-up" "$box/bin/splash-up-mutated" \
    && bad "the mutation changed nothing — a green here would be an alibi" \
    || ok "the mutation applied (the spawn's door never opens)"
MODEL="a/Cold:V1"; LM_SAMPLER="$box/bin/fake-lm-sampler"; SUS="$box/bin/splash-up-mutated"; SAMPLER_LOG="$box/sampler-e.log"; no_live
out=$(run); rc=$?
[ "$rc" -eq 0 ] && ok "the mutated launcher still launches (the defect is silent by design)" || bad "exit $rc: $out"
[ ! -f "$SAMPLER_LOG" ] \
    && ok "nothing was spawned — case A's pin fails on exactly this, for the right reason" \
    || bad "the mutated launcher spawned anyway: '$(sampler_log)'"

echo
if [ "$fails" -eq 0 ]; then
    echo "lm-sampler-spawn: ALL PASS"
else
    echo "lm-sampler-spawn: $fails FAILURE(S)" >&2
    exit 1
fi
