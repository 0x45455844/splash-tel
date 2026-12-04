#!/bin/sh
# tests/splash-ctl-up.sh — `up` claims success only for the engine it verified.
#
# Gate for roadmap id SU4. `do_up()`'s only success test used to be a keyless
# `GET /ready` — "does this port answer" — and it never asked "does it answer
# for the model I was told to serve"; its own child was checked with `kill -0`
# only on the NOT-ready branch. Live, a `kill -9` left the 27B loading on
# :8100; the next `up` launched a second engine, the orphan became ready first,
# and the serve log put both lines in the same second — `Ready · …Q6_K_XL` from
# the orphan, `error: Splash is already serving (PID 10197, …)` from this child
# — while `up` printed `server ready on :8100` for a model it never served.
#
# The fixture is a FAKE engine on a REAL socket, because the bug is exactly that
# two questions have two answers: /ready (no key, answers for whoever holds the
# port) and /v1/models (keyed, names the weights). Stubbing the probe would stub
# the thing under test. Nothing here touches a real engine, the real key store,
# or ~/Library/Logs/splash: HOME points into the fixture and SPLASH_CMD at a
# fake launcher.
#
# The last group gates roadmap id WB2 and is about `stop`, not `up`: it needs a
# LIVE pid to point a bad SPLASH_STOP_GRACE at, and the holder this file already
# builds is exactly that. It is here rather than in a file of its own because the
# fixture is the expensive part, and one engine-shaped server that drifts between
# two files is how a fixture starts passing for the wrong reason.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/splash-ctl-up.XXXXXX")
box=$scratch/box
runtime="$box/home/Library/Application Support/Splash/runtime"
keys="$box/home/Library/Application Support/Splash/api-keys"
logdir="$box/home/Library/Logs/splash"
pidfile="$logdir/serve-port.pid"   # rewritten below once PORT is known
mkdir -p "$runtime" "$keys" "$box/bin" "$logdir"

cleanup() {
    [ -f "$scratch/all.pids" ] && while read -r p; do kill -KILL "$p" 2>/dev/null; done <"$scratch/all.pids"
    rm -rf "$scratch"
}
trap 'cleanup' EXIT INT TERM

t0=$(date +%s)
group() { echo "== [+$(( $(date +%s) - t0 ))s] $* =="; }
fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails + 1)); }

OURS="unsloth/OurModel-GGUF:UD-Q4_K_XL"
THEIRS="bob/ForeignModel-GGUF:UD-Q6_K_XL"
OUR_KEY="0123456789abcdef0123456789abcdef"
THEIR_KEY="ffffffffffffffffffffffffffffffff"

cp "$repo/splash-ctl" "$box/bin/splash-ctl"

# A free port, so the fixture never collides with a live engine on this box.
PORT=$(python3 -c 'import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
printf '%s\n' "$OUR_KEY" >"$keys/$PORT"
printf '%s\n' "$THEIR_KEY" >"$keys/99999"   # a stray file must never be read for this port
pidfile="$logdir/serve-$PORT.pid"

# The fake engine is the shared one (tests/fake_engine.py): /ready answers with
# no key, /v1/models does not. That asymmetry IS the fixture — the bug is exactly
# that these two questions have two different answers. Stubbing the probe would
# stub the thing under test, so this runs a real server on a real port.
FAKE_ENGINE="$here/fake_engine.py"

# ------------------------------------------------- fake engine launcher (child)
cat >"$box/bin/fake-splash" <<'EOF'
#!/bin/sh
# What `up` starts, in place of `splash`. Records the argv it was handed — the
# model, the port, the API key — because the claim under test is "the engine I
# started serves what I told it to, on the key I gave it".
#   FAKE_CHILD_MODE=serve   bind the port, answer for the model it was given
#   FAKE_CHILD_MODE=refuse  the port is taken: print the engine's refusal and
#                           bind nothing (the live incident's second log line)
#   FAKE_CHILD_LIFE=SECS     how long the child stays alive afterwards
#   FAKE_CHILD_GATE_DELAY=S  sleep before touching the gate (so the wait loop
#                            gets at least one iteration before the port turns
#                            ready — otherwise `up` breaks out at once and the
#                            child is still alive at the check)
#   FAKE_CHILD_GATE=FILE    touch FILE first (flips a waiting fake engine ready)
#   FAKE_CHILD_PIDFILE=F      write the child's own pid there (a fake engine can
#                             then block /ready until this child is GONE, which
#                             turns "the port turned ready" and "the child died"
#                             into ONE event instead of a race)
printf '%s\n' "$*" >>"$CHILD_LOG"
printf 'pid\t%s\n' "$$" >>"$CHILD_LOG"
[ -z "${FAKE_CHILD_PIDFILE:-}" ] || printf '%s\n' "$$" >"$FAKE_CHILD_PIDFILE"
# `splash serve --help` is a CAPABILITY PROBE (splash-ctl's engine_supports
# greps its output), not a launch: print usage and exit. A fake that treats it
# as a launch runs the whole child behaviour once per probed flag — measured:
# the suite sat in `sleep 600` for ten minutes and looked like a hung engine.
case " $* " in
    *" --help "*|*" -h "*)
        printf 'usage: fake-splash serve [--model M] [--port P] [--api-key K] %s\n' \
            "${FAKE_ENGINE_FLAGS:- --host --allowed-host}"
        exit 0 ;;
esac
model=""; port=""; key=""
while [ $# -gt 0 ]; do
    case "$1" in
        --model)   model=$2; shift 2 ;;
        --port)    port=$2;  shift 2 ;;
        --api-key) key=$2;   shift 2 ;;
        *) shift ;;
    esac
done
printf 'resolved\tmodel=%s\tport=%s\tkey=%s\n' "$model" "$port" "$key" >>"$CHILD_LOG"
[ -z "${FAKE_CHILD_GATE_DELAY:-}" ] || sleep "$FAKE_CHILD_GATE_DELAY"
[ -z "${FAKE_CHILD_GATE:-}" ] || : >"$FAKE_CHILD_GATE"
case "${FAKE_CHILD_MODE:-refuse}" in
    serve)
        set -- --port "$port" --key "$key" --model "$model"
        [ -z "${FAKE_CHILD_LATE:-}" ] || set -- "$@" --models-late "$FAKE_CHILD_LATE"
        if [ -n "${FAKE_CHILD_LIFE:-}" ]; then
            # The POST-READY crash: the port answers, and then the process `up`
            # started dies. Serve mode otherwise execs, so the child could never
            # die on its own and that path was untestable (R2-F1).
            python3 "$FAKE_ENGINE" "$@" & eng=$!
            sleep "$FAKE_CHILD_LIFE"
            kill -KILL "$eng" 2>/dev/null
            echo "error: engine went away after ready (fake crash)" >&2
            exit 1
        fi
        # exec, so the pid `up` recorded IS the server: a wrapper that leaves the
        # engine as its own child would keep the port open after `stop_child`.
        exec python3 "$FAKE_ENGINE" "$@" ;;
    refuse) echo "error: Splash is already serving (PID 99999, model $model, port $port, host 0.0.0.0, phase ready); stop it with Ctrl+C first, or serve on another --port" >&2 ;;
esac
sleep "${FAKE_CHILD_LIFE:-600}"
exit 1
EOF
chmod +x "$box/bin/fake-splash"

note_pid() { printf '%s\n' "$1" >>"$scratch/all.pids"; }
port_free() {
    ! python3 -c "import socket; socket.create_connection(('127.0.0.1',$PORT),0.5).close()" 2>/dev/null
}
wait_port_open() {
    i=0
    until python3 -c "import socket; socket.create_connection(('127.0.0.1',$PORT),1).close()" 2>/dev/null; do
        i=$((i + 1))
        if [ $i -gt 60 ]; then
            echo "fixture: nothing listening on :$PORT; fake engine said:" >&2
            tail -5 "$scratch/engine.log" >&2
            exit 1
        fi
        sleep 0.1
    done
}
wait_port_closed() {
    i=0
    until port_free; do
        i=$((i + 1)); [ $i -gt 60 ] && { echo "fixture: :$PORT never closed" >&2; exit 1; }
        sleep 0.2
    done
}

# hold <model> <key> [gate] [models] [ready-blocked-pidfile] — put a fake engine
# on the port. SIGNAL_LOG (when exported) makes it RECORD the stop signals it
# gets — see fake_engine.py --signal-log, and the WB2 group for why a backgrounded
# child needs that flag to see SIGINT at all.
hold() {
    rm -f "$scratch/held.pid"
    python3 "$FAKE_ENGINE" --port "$PORT" --key "$2" --model "$1" \
        ${3:+--gate "$3"} ${4:+--models "$4"} ${5:+--ready-blocked-pidfile "$5"} \
        ${SIGNAL_LOG:+--signal-log "$SIGNAL_LOG"} \
        >>"$scratch/engine.log" 2>&1 &
    echo $! >"$scratch/held.pid"; note_pid "$(cat "$scratch/held.pid")"
    wait_port_open
}
kill_pid() {
    [ -n "${1:-}" ] && kill -KILL "$1" 2>/dev/null
}
# release — the holder is gone and the port is free again
release() {
    kill_pid "$(cat "$scratch/held.pid" 2>/dev/null)"
    rm -f "$scratch/held.pid"
    wait_port_closed
}
held_alive() { kill -0 "$(cat "$scratch/held.pid" 2>/dev/null)" 2>/dev/null; }

# run — `splash-ctl up $PORT` in an empty environment, fixture HOME. Knobs come
# from the group's exported MODEL / FAKE_CHILD_* (exported, never inline: an
# assignment-only command line persists in this shell).
run() {
    rm -f "$box/child.log" "$pidfile"
    env -i PATH="$box/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$box/home" \
        CHILD_LOG="$box/child.log" FAKE_ENGINE="$FAKE_ENGINE" \
        SPLASH_CMD=fake-splash PORT="$PORT" MODEL_LIST="$box/models.list" \
        ${SPLASH_CMD_OVERRIDE:+SPLASH_CMD="$SPLASH_CMD_OVERRIDE"} \
        ${FAKE_CHILD_LATE:+FAKE_CHILD_LATE="$FAKE_CHILD_LATE"} \
        ${MODEL:+MODEL="$MODEL"} \
        ${FAKE_CHILD_MODE:+FAKE_CHILD_MODE="$FAKE_CHILD_MODE"} \
        ${FAKE_CHILD_LIFE:+FAKE_CHILD_LIFE="$FAKE_CHILD_LIFE"} \
        ${FAKE_CHILD_GATE_DELAY:+FAKE_CHILD_GATE_DELAY="$FAKE_CHILD_GATE_DELAY"} \
        ${FAKE_CHILD_PIDFILE:+FAKE_CHILD_PIDFILE="$FAKE_CHILD_PIDFILE"} \
        ${FAKE_CHILD_GATE:+FAKE_CHILD_GATE="$FAKE_CHILD_GATE"} \
        sh "$box/bin/splash-ctl" up "$PORT" 2>&1
}
# run_stop <grace> — `splash-ctl stop $PORT` in the same fixture environment as
# run(). `-` for the grace means LEAVE IT UNSET (the default 15); passing an empty
# one would not test the same thing, because `STOP_GRACE="${SPLASH_STOP_GRACE:-15}"`
# turns an empty value into 15 before the guard ever sees it.
run_stop() {
    grace=$1
    if [ "$grace" = "-" ]; then
        env -i PATH="$box/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$box/home" \
            PORT="$PORT" MODEL_LIST="$box/models.list" \
            sh "$box/bin/splash-ctl" stop "$PORT" 2>&1
    else
        env -i PATH="$box/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$box/home" \
            PORT="$PORT" MODEL_LIST="$box/models.list" SPLASH_STOP_GRACE="$grace" \
            sh "$box/bin/splash-ctl" stop "$PORT" 2>&1
    fi
}

served_now() {   # what the port answers for, read with OUR key
    python3 -c 'import json,sys,urllib.request
r = urllib.request.Request("http://127.0.0.1:%s/v1/models" % sys.argv[1],
                           headers={"Authorization": "Bearer " + sys.argv[2]})
print((json.load(urllib.request.urlopen(r, timeout=3)).get("data") or [{}])[0].get("id", ""))' \
        "$PORT" "$OUR_KEY" 2>/dev/null
}
log_text() { cat "$logdir/serve-$PORT.log" 2>/dev/null; }
# the engine `up` started itself (only the serve-path groups leave one behind)
stop_child() {
    [ -f "$pidfile" ] && kill_pid "$(cat "$pidfile" 2>/dev/null)"
    rm -f "$pidfile"
    port_free || wait_port_closed
}

group "a launch that gets the model it asked for says so"
export MODEL="$OURS" FAKE_CHILD_MODE=serve
unset FAKE_CHILD_LIFE FAKE_CHILD_GATE FAKE_CHILD_GATE_DELAY
out=$(run); rc=$?
echo "$out" | tail -3 | sed 's/^/  | /'
[ "$rc" -eq 0 ] && ok "exit 0" || bad "exit $rc: $out"
case "$out" in *"server ready on :$PORT"*) ok "success line printed";; *) bad "no success line: $out";; esac
case "$out" in *"$OURS"*) ok "the success line names the model it verified";; *) bad "success line does not name the model: $out";; esac
[ "$(served_now)" = "$OURS" ] && ok "and the port really answers /v1/models for it" \
                              || bad "port answers for '$(served_now)'"
grep -q "key=$OUR_KEY" "$box/child.log" \
    && ok "the child was handed the per-port key, so the read can authenticate" \
    || bad "child argv: $(cat "$box/child.log")"
stop_child

group "an already-ready port held by ANOTHER id is not a success"
# The SU4 fixture proper: the port answers /ready (no key needed) AND
# /v1/models — for somebody else's weights. `up` must print no ready line, and
# must not "fix" it by restarting: that engine is not this launch's to switch.
export MODEL="$OURS"
unset FAKE_CHILD_MODE FAKE_CHILD_LIFE FAKE_CHILD_GATE FAKE_CHILD_GATE_DELAY
hold "$THEIRS" "$OUR_KEY"
out=$(run); rc=$?
echo "$out" | tail -3 | sed 's/^/  | /'
[ "$rc" -ne 0 ] && ok "exit non-zero ($rc) — a port answering for another id is a refusal" \
                || bad "exit 0: up claimed success for '$OURS' on a port serving '$THEIRS'"
case "$out" in *"server ready on :$PORT"*) bad "printed a SUCCESS LINE for a foreign engine: $out";; *) ok "no success line";; esac
case "$out" in *"$THEIRS"*) : ;; *) bad "does not name what is served: $out";; esac
case "$out" in *"$OURS"*) : ;; *) bad "does not name what was asked: $out";; esac
held_alive && ok "NO RESTART VERB: the foreign engine is still alive" \
             || bad "up killed/restarted the engine that was holding the port"
[ "$(served_now)" = "$THEIRS" ] && ok "and it still answers for the same model afterwards" \
                                || bad "the foreign engine was swapped: now answers '$(served_now)'"
case "$out" in *"starting fake-splash"*) bad "it started a second engine on a held port";; *) ok "no second engine was started";; esac
release

group "REFUSED is not UNANSWERED: a port that will not authenticate"
# SU3's distinction, on the success test: the engine IS there and answering, and
# our key is not its key — a server started by hand, or one launched before its
# key file existed. Calling that "nothing answered" sends the caller to start
# another engine onto a live port.
export MODEL="$OURS"
hold "$THEIRS" "$THEIR_KEY"
out=$(run); rc=$?
echo "$out" | tail -2 | sed 's/^/  | /'
[ "$rc" -ne 0 ] && ok "exit non-zero ($rc)" || bad "exit 0 on a port that refuses our key: $out"
case "$out" in *"server ready on :$PORT"*) bad "printed a success line it cannot verify";; *) ok "no success line";; esac
case "$out" in *refus*) ok "says it was REFUSED (not 'nobody is there')";; *) bad "does not name the refusal: $out";; esac
case "$out" in *"did not answer /v1/models"*) bad "called a refusal 'unanswered' — the SU3 conflation";; *) ok "does not conflate refusal with an empty port";; esac
held_alive && ok "still no restart verb" || bad "up touched the foreign engine"
release

group "splash-up on a refusing port: refused, with no default and no verb (SU5b)"
# The gate, on a REAL socket: the engine answers /status and 401s the ask while
# the key file is ABSENT (a server started by hand, or one launched before its
# key file existed). splash-up's own reads used to fold that refusal into
# "nothing resident": the no-tty path resolved the box default, re-pointed this
# box's models.json row at it, and step 2 held out the restart verb. The
# fixture's key file is removed for the duration and restored after — every
# later group needs OUR key in the store.
cp "$repo/splash-up" "$box/bin/splash-up"
MODEL_STOCK_ID="unsloth/Qwen3.8-27B-GGUF:UD-Q6_K_XL"   # what splash-up serves with no models.list
hold "$THEIRS" "$THEIR_KEY"
rm -f "$keys/$PORT"
rm -rf "$box/agent"
out=$(env -i PATH="$box/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$box/home" \
    CHILD_LOG="$box/child.log" FAKE_ENGINE="$FAKE_ENGINE" \
    SPLASH_CMD=fake-splash PORT="$PORT" MODEL_LIST="$box/models.list" \
    PI_CODING_AGENT_DIR="$box/agent" \
    sh "$box/bin/splash-up" </dev/null 2>&1); rc=$?
echo "$out" | tail -2 | sed 's/^/  | /'
[ "$rc" -ne 0 ] && ok "exit non-zero ($rc)" || bad "exit 0 while the port refused our key"
case "$out" in *REFUSED*) ok "answers 'refused' distinctly";; *) bad "does not name the refusal: $out";; esac
case "$out" in *"$MODEL_STOCK_ID"*) bad "resolved the box default off a refusal: $out";; *) ok "no box default in sight";; esac
[ ! -f "$box/agent/models.json" ] && ok "no models.json written — no row re-pointed at a model the engine never served" \
                                  || bad "models.json was written off a refusal: $(cat "$box/agent/models.json")"
[ ! -s "$keys/$PORT" ] && ok "no key minted for the refusing engine" || bad "minted a key the answering server was never handed"
held_alive && ok "...and the engine that answered is still alive — no restart verb" \
           || bad "splash-up touched the foreign engine"
# regression containment: if a future version does call up, its child is a
# fake-splash recorded in the pid file — take it out of the port before the
# next group waits on it.
if [ -f "$logdir/serve-$PORT.pid" ]; then
    kill -KILL "$(cat "$logdir/serve-$PORT.pid")" 2>/dev/null
    rm -f "$logdir/serve-$PORT.pid"
fi
release
printf '%s\n' "$OUR_KEY" >"$keys/$PORT"

group "answering /ready with no model row behind it"
# A synthetic state, here for one reason: the third verdict has to be reachable,
# or "refused" and "no answer" collapse back into a single branch.
export MODEL="$OURS"
hold "" "$OUR_KEY" "" 500
out=$(run); rc=$?
echo "$out" | tail -2 | sed 's/^/  | /'
[ "$rc" -ne 0 ] && ok "exit non-zero ($rc)" || bad "exit 0 with no model row: $out"
case "$out" in *"did not answer /v1/models with a model id"*) ok "names the third verdict, in its own words";; *) bad "unexpected verdict: $out";; esac
case "$out" in *refus*) bad "called a no-row answer a refusal";; *) ok "not reported as a refusal";; esac
release

# And the body that PARSES but is shaped unexpectedly (`{"data": ["a string"]}`):
# the same verdict, and it must not arrive wearing the refusal's clothes. A
# mislabelled REFUSED tells the caller a live engine holds this port with the wrong
# key — the one answer that sends it to go and stop somebody's server (R1-F3).
hold "" "$OUR_KEY" "" badrow
out=$(run); rc=$?
echo "$out" | tail -1 | sed 's/^/  | /'
[ "$rc" -ne 0 ] && ok "exit non-zero with an unusable row ($rc)" || bad "exit 0 with an unusable row: $out"
case "$out" in *"did not answer /v1/models with a model id"*) ok "an unexpected row shape is UNANSWERED";; *) bad "unexpected verdict for a bad row: $out";; esac
case "$out" in *refus*) bad "an unexpected row shape was reported as a REFUSAL (R1-F3)";; *) ok "...and not as a refusal";; esac
release

group "the incident: the child dies behind an ANSWERING port"
# The orphan is still loading (/ready 503) when `up` starts, so `up` launches a
# child; the child finds the port taken, prints the engine's refusal, and dies;
# the orphan becomes ready. /ready then answers — and the old `kill -0` lived
# only on the not-ready branch, so a child that died behind an answering port
# was invisible and `up` printed a ready line for weights it never served.
#
# NOT timed, and that is the point of the pidfile: the fake engine holds /ready at
# 503 while the child's pid is alive, so the port can only turn ready once the
# child is gone. The poll-timed version of this group had a 0.5 s margin and could
# fail on correct code on a slow box (R1-F2).
export MODEL="$OURS" FAKE_CHILD_MODE=refuse FAKE_CHILD_LIFE=0.3
child_pidfile=$scratch/child.pid; rm -f "$child_pidfile"
export FAKE_CHILD_PIDFILE="$child_pidfile"
gate=$scratch/ready-gate; rm -f "$gate"
export FAKE_CHILD_GATE="$gate"
hold "$THEIRS" "$OUR_KEY" "$gate" "" "$child_pidfile"
out=$(run); rc=$?
echo "$out" | tail -5 | sed 's/^/  | /'
[ "$rc" -ne 0 ] && ok "exit non-zero ($rc)" || bad "exit 0 — the SU4 lie is still standing: $out"
case "$out" in *"server ready on :$PORT"*) bad "printed the ready line for a port its dead child never served";; *) ok "no success line";; esac
case "$out" in *"is gone"*) ok "says its own child is gone";; *) bad "never mentioned the dead child: $out";; esac
case "$(log_text)" in *"already serving"*) ok "the child's refusal was in the log the whole time";; *) bad "no refusal in the log";; esac
case "$out" in *"already serving"*) ok "and the failure prints it, instead of leaving it unread in the log";; *) bad "the refusal stayed in the log: $out";; esac
held_alive && ok "the engine that was really serving is untouched" || bad "up killed the holder"
case "$out" in *"waiting for ready"*) ok "the wait loop ran (the port was NOT ready when up started)";; *) bad "the loop never waited: $out";; esac
release
unset FAKE_CHILD_MODE FAKE_CHILD_LIFE FAKE_CHILD_GATE FAKE_CHILD_GATE_DELAY FAKE_CHILD_PIDFILE

group "the child alive, the port answering for another id"
export MODEL="$OURS" FAKE_CHILD_MODE=refuse FAKE_CHILD_LIFE=20 FAKE_CHILD_GATE_DELAY=1
gate=$scratch/ready-gate2; rm -f "$gate"
export FAKE_CHILD_GATE="$gate"
hold "$THEIRS" "$OUR_KEY" "$gate"
out=$(run); rc=$?
echo "$out" | tail -3 | sed 's/^/  | /'
[ "$rc" -ne 0 ] && ok "exit non-zero ($rc)" || bad "exit 0 with the port answering for '$THEIRS': $out"
case "$out" in *"server ready on :$PORT"*) bad "printed the ready line while its child never bound the port";; *) ok "no success line";; esac
case "$out" in *"$THEIRS"*) ok "names the id the port answers for";; *) bad "silent about the served id: $out";; esac
case "$out" in *"is gone"*) bad "called a live child dead";; *) ok "the live child is not blamed";; esac
release
stop_child
unset FAKE_CHILD_MODE FAKE_CHILD_LIFE FAKE_CHILD_GATE FAKE_CHILD_GATE_DELAY

group "a ready server is managed with no engine in PATH"
# The engine binary is needed to START a server, and `up` on a ready port starts
# nothing. Resolving it before the ready check refused a working box: server up on
# the port, `splash` no longer resolvable, and `up` exited 1 on a port it had not
# touched — the false-refusal shape, where the cost is a box that works and a
# caller that cannot use it (R1-F4).
export MODEL="$OURS"
unset FAKE_CHILD_MODE FAKE_CHILD_LATE FAKE_CHILD_PIDFILE
hold "$OURS" "$OUR_KEY"
out=$(export SPLASH_CMD_OVERRIDE=no-such-engine-here; run); rc=$?
echo "$out" | tail -2 | sed 's/^/  | /'
[ "$rc" -eq 0 ] && ok "up on a ready port succeeds with no engine in PATH (rc=$rc)" \
                || bad "refused a working box: $out"
case "$out" in *"no engine in PATH"*) bad "the engine lookup ran before the ready check";; *) ok "and it never went looking for the engine";; esac
case "$out" in *"server ready on :$PORT (serving $OURS"*) ok "...and it still prints the verified id";; *) bad "unexpected output: $out";; esac
release

group "an engine that answers /ready before it can name its model"
# The grace window on the UNANSWERED verdict. This state has never been seen on
# this box (measured on 1.7.2: /ready and /v1/models answer together), and the
# fake manufactures it on purpose: a launch whose engine is two seconds from
# naming its model must not be refused for those two seconds. REFUSED and a
# mismatching id are facts and are NOT retried — this wait is only for silence.
export MODEL="$OURS" FAKE_CHILD_MODE=serve FAKE_CHILD_LATE=3
out=$(run); rc=$?
echo "$out" | tail -2 | sed 's/^/  | /'
[ "$rc" -eq 0 ] && ok "a lagging /v1/models does not cost the launch (rc=$rc)" \
                || bad "refused a launch two seconds from healthy: $out"
case "$out" in *"server ready on :$PORT"*) ok "and it ends with the verified success line";; *) bad "no success line: $out";; esac
case "$out" in *"did not answer /v1/models"*) bad "gave up on the lag instead of waiting it out";; *) ok "no premature refusal";; esac
stop_child
unset FAKE_CHILD_MODE FAKE_CHILD_LATE

group "an engine that dies after /ready, while the launcher is still waiting"
# The grace window is exactly where a post-ready crash shows up: the port answered
# /ready and never answers /v1/models. The report must name the death it can see
# (with the log tail) rather than blame the port, and it must not sit out the whole
# 15 s to find that out (R2-F1).
export MODEL="$OURS" FAKE_CHILD_MODE=serve FAKE_CHILD_LATE=999 FAKE_CHILD_LIFE=3
t_crash=$(date +%s)
out=$(run); rc=$?
elapsed=$(( $(date +%s) - t_crash ))   # NOT $t0: that one is the suite's clock for group()
echo "$out" | tail -3 | sed 's/^/  | /'
[ "$rc" -ne 0 ] && ok "exit non-zero for an engine that died after ready ($rc)" \
                || bad "claimed success for a dead engine: $out"
case "$out" in *"is gone"*) ok "names the launch's own dead engine";; *) bad "mislabelled: $out";; esac
case "$out" in *"did not answer /v1/models"*) bad "blamed the port for a death it could see";; *) ok "not reported as a port that will not answer";; esac
case "$out" in *"last log lines"*) ok "and brings the log tail with it";; *) bad "no log tail: $out";; esac
[ "$elapsed" -le 10 ] && ok "gave up after ${elapsed}s, not the full grace window" \
                      || bad "sat out the grace (${elapsed}s) before naming the death"
stop_child
unset FAKE_CHILD_MODE FAKE_CHILD_LATE FAKE_CHILD_LIFE

group "an ask with no variant is answered by the variant the engine picked"
hold "$OURS" "$OUR_KEY"
export MODEL="unsloth/OurModel-GGUF"
out=$(run); rc=$?
[ "$rc" -eq 0 ] && ok "no variant asked, engine named one: still a success (rc=$rc)" \
                || bad "a variant-less ask failed: $out"
release
hold "unsloth/OurModel-GGUF:UD-Q6_K_XL" "$OUR_KEY"
export MODEL="$OURS"
out=$(run); rc=$?
[ "$rc" -ne 0 ] && ok "a DIFFERENT variant is a different file: refused (rc=$rc)" \
                 || bad "Q6_K_XL satisfied an ask for Q4_K_XL: $out"
release

group "nobody named a model: no ask, so nothing to refuse"
# `up` with no MODEL resolves one from the runtime lock. That is an inference,
# not a request, and a lock that disagrees with the engine (SU2's row) must not
# turn a plain `up` on a healthy server into a failure. What gets printed is the
# engine's answer, not the lock's.
printf '{"pid": 4242, "model": "old/LockSaysThis:V1", "port": %s}\n' "$PORT" >"$runtime/serve-$PORT.lock"
export MODEL=""
hold "$THEIRS" "$OUR_KEY"
out=$(run); rc=$?
echo "$out" | tail -2 | sed 's/^/  | /'
[ "$rc" -eq 0 ] && ok "exit 0 (rc=$rc)" || bad "a plain up failed on a stale lock: $out"
case "$out" in *"$THEIRS"*) ok "reports the model the ENGINE answers for";; *) bad "did not report the engine's answer: $out";; esac
case "$out" in *"old/LockSaysThis"*) bad "printed the lock's model as if it were resident";; *) ok "the stale lock did not become the report";; esac
rm -f "$runtime/serve-$PORT.lock"
release

group "a padded SPLASH_STOP_GRACE is refused BEFORE any signal lands"
# WB2. STOP_GRACE feeds two expressions that do not read a number the same way:
# `$(( STOP_GRACE + 45 ))` reads `015` as OCTAL 13 while `[ $i -eq "$STOP_GRACE" ]`
# reads it as DECIMAL 15 (both verified on this box, /bin/sh), so a padded value
# puts SIGKILL two seconds off the SIGTERM bound; and `018` is not a number in
# either base, so the arithmetic dies with "value too great for base" mid-loop —
# AFTER `kill -INT` already landed, skipping the leftover-child sweep, the port
# check, and the PID_FILE removal. The `case` guard in do_stop is the only thing
# between a padded env value and that, and nothing in tests/ pinned it: editing
# the pattern back to the usual `''|*[!0-9]*` failed the whole suite green.
#
# The proof that no signal landed is the holder's own signal log, not a log line:
# fake_engine.py --signal-log installs real SIGINT/SIGTERM handlers that record
# the number and exit. The flag is not decoration — a child backgrounded by a
# non-interactive shell inherits SIGINT as SIG_IGN and CPython leaves an inherited
# ignore in place, so the plain fixture sat out the entire 15 s window and died
# only on SIGTERM (measured, first run of this group): "still alive" proved
# nothing about SIGINT until the handler was installed.
siglog=$scratch/signals.log
export SIGNAL_LOG="$siglog"
for bad_grace in 018 015 007 00; do
    rm -f "$siglog"
    hold "$OURS" "$OUR_KEY"
    printf '%s\n' "$(cat "$scratch/held.pid")" >"$pidfile"
    out=$(run_stop "$bad_grace"); rc=$?
    echo "$out" | head -2 | sed 's/^/  | /'
    [ "$rc" -eq 1 ] && ok "grace '$bad_grace': exit 1 (refused, not run)" \
                    || bad "grace '$bad_grace' exited $rc — expected 1: $out"
    case "$out" in *"leading zero"*) ok "names the leading zero";; *) bad "does not name the leading zero: $out";; esac
    case "$out" in *octal*) ok "says WHY a padded one is dangerous (octal arithmetic)";; *) bad "no octal explanation: $out";; esac
    case "$out" in *"got '$bad_grace'"*) ok "quotes the offending value back";; *) bad "does not quote the value: $out";; esac
    [ -s "$siglog" ] && bad "grace '$bad_grace' SIGNALED the engine ($(cat "$siglog" | tr '\n' ' ')) — the guard ran too late" \
                     || ok "NO SIGNAL LANDED: the engine recorded nothing"
    held_alive && ok "...and is still alive" || bad "the engine died on a refused stop"
    port_free && bad "the port closed — a refused grace still stopped the engine" \
              || ok "...and still holds the port"
    [ -f "$pidfile" ] && ok "the pid file was left alone" || bad "a REFUSED stop removed the pid file (it ran past the guard)"
    case "$out" in *"stopping pid"*) bad "announced the stop before refusing the value: $out";; *) ok "no stop was announced";; esac
    # The drain note is the line AFTER the guard (it asks the engine what it
    # still owes); seeing it here means the guard moved below the first act.
    # Two spaces, which is what the note is printed with — the refusal text
    # itself contains the word "drain" and would match a sloppier pattern.
    case "$out" in *"drain  "*) bad "ran the write-behind report before the guard: $out";; *) ok "...nor the drain note";; esac
    release
done

group "not-a-number is refused on the same arm, just for a different reason"
# `5s` is the `*[!0-9]*` arm: it never reaches arithmetic at all, so it cannot
# corrupt a bound — but it must not be believed either, or `sleep 1` loops
# against a comparison that is always false.
rm -f "$siglog"
hold "$OURS" "$OUR_KEY"
printf '%s\n' "$(cat "$scratch/held.pid")" >"$pidfile"
out=$(run_stop "5s"); rc=$?
echo "$out" | head -1 | sed 's/^/  | /'
[ "$rc" -eq 1 ] && ok "grace '5s': exit 1" || bad "grace '5s' exited $rc: $out"
[ -s "$siglog" ] && bad "a non-numeric grace signalled the engine ($(cat "$siglog" | tr '\n' ' '))" \
                 || ok "engine untouched"
release

group "a plain number still stops the engine"
# The positive control, without which the two groups above prove nothing: a guard
# that refuses EVERY value passes them both, and a `stop` that cannot stop is the
# one failure mode this script's own tuning-file comment calls unacceptable.
rm -f "$siglog"
hold "$OURS" "$OUR_KEY"
held=$(cat "$scratch/held.pid")
printf '%s\n' "$held" >"$pidfile"
out=$(run_stop 2); rc=$?
echo "$out" | tail -3 | sed 's/^/  | /'
[ "$rc" -eq 0 ] && ok "grace 2: exit 0 (rc=$rc)" || bad "a valid grace was refused: $out"
case "$out" in *"stopping pid $held"*) ok "it stopped the pid that holds the port";; *) bad "did not name the live pid: $out";; esac
case "$out" in *"stopped in"*) ok "prints the stop duration (WB1 reads it)";; *) bad "no duration line: $out";; esac
case "$out" in *"drain  "*) ok "and the write-behind note, which the next start's log is read against";; *) bad "no drain note: $out";; esac
grep -q "^sig 2 " "$siglog" 2>/dev/null \
    && ok "the engine recorded SIGINT — a valid grace reaches the first signal" \
    || bad "no SIGINT recorded (signals.log: '$(cat "$siglog" 2>/dev/null | tr '\n' ' ')')"
held_alive && bad "the engine survived a valid stop" || ok "the engine is gone"
port_free || bad "port still occupied after a clean stop"
[ -f "$pidfile" ] && bad "pid file left behind" || ok "pid file removed"

# WB1's other half, pinned as a shape: TERM waits for GRACE, so a stop whose
# SIGINT ran to the engine's own clean stop must report NO escalation.
sig=$(cat "$siglog" 2>/dev/null | tr '\n' ' ')
case "$out" in *"escalated"*) bad "a stop that finished in the window reported escalation ($sig): $out";; *) ok "no escalation reported for an in-window stop";; esac
grep -q "^sig 15 " "$siglog" 2>/dev/null && bad "SIGTERM landed too: $sig" || ok "...and SIGTERM never fired"

# The fixture's own claim, stated where it is used: without --signal-log the
# holder ignores SIGINT, so a group that asserts "no signal landed" without it
# would pass on code that signalled it. Held, signalled by hand, and the log
# shows the number.
rm -f "$siglog"; export SIGNAL_LOG="$siglog"
hold "$OURS" "$OUR_KEY"
kill -INT "$(cat "$scratch/held.pid")" 2>/dev/null
k=0
while [ ! -s "$siglog" ] && [ $k -lt 30 ]; do sleep 0.1; k=$((k + 1)); done
grep -q "^sig 2 " "$siglog" 2>/dev/null \
    && ok "the fixture sees SIGINT (so 'nothing recorded' above means nothing landed)" \
    || bad "the fixture did not record a hand-sent SIGINT ('$siglog': '$(cat "$siglog" 2>/dev/null)')"
release

group "nothing to stop: a garbage grace changes nothing"
# The guard sits AFTER find_pid on purpose. `stop` on an idle port signals nobody,
# and refusing it would turn a typo'd env var into a box that cannot be stopped —
# the same reason a half-bad tune.local still lets `stop` and `status` work.
rm -f "$pidfile" "$siglog"
out=$(run_stop "018"); rc=$?
echo "$out" | head -1 | sed 's/^/  | /'
[ "$rc" -eq 0 ] && ok "exit 0 on an idle port with a padded grace (rc=$rc)" \
                || bad "refused to stop a port that was never running: $out"
case "$out" in *"nothing to stop"*) ok "says there was nothing to stop";; *) bad "unexpected verdict: $out";; esac

group "the default grace is in effect when nothing is exported"
# The `-` arm of run_stop: no SPLASH_STOP_GRACE in the environment at all. Pinned
# because the guard reads the RESOLVED variable — a guard moved above the
# `STOP_GRACE="${SPLASH_STOP_GRACE:-15}"` line, or above tune.local, would police
# an empty string instead of the value the box actually runs on.
rm -f "$siglog"
hold "$OURS" "$OUR_KEY"
printf '%s\n' "$(cat "$scratch/held.pid")" >"$pidfile"
out=$(run_stop "-"); rc=$?
echo "$out" | tail -2 | sed 's/^/  | /'
[ "$rc" -eq 0 ] && ok "unset grace: exit 0 (rc=$rc)" || bad "the default grace was refused: $out"
grep -q "^sig 2 " "$siglog" 2>/dev/null && ok "SIGINT landed on the default window" \
                                        || bad "the default grace sent no SIGINT: '$(cat "$siglog" 2>/dev/null | tr '\n' ' ')'"
held_alive && bad "the engine survived the default stop" || ok "engine stopped on the default 15 s window"
port_free || bad "port still occupied"
unset SIGNAL_LOG

echo
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "FAILURES ($fails)"; exit 1; }
