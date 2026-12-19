#!/bin/sh
# tests/tel-down-fallback.sh — a cold splash-tel against a DOWN engine must
# not hang: it exits at once, says "cannot reach", and hands the question to
# `splash-ctl status` (same repo, same stem) so the truth — no listener, no
# live pid file — is printed instead of ~2 minutes of blank screen. A 401 is
# NOT a down engine (it answers), so it keeps the API-key hint and gets no
# status handoff. The live loop's retry AFTER the first frame draws is the
# restart-tolerance path and stays as it was; this gate pins the cold path.
#
# Fakes stand in for everything: a fake splash-ctl beside a scratch copy of
# splash-tel, and tests/fake_engine.py for the 401 case. Nothing starts,
# stops, or touches a resident engine.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/tel-down-fallback.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0

cat >"$scratch/check.py" <<'PY'
import os, shutil, socket, subprocess, sys, tempfile, time

repo, work = sys.argv[1], sys.argv[2]

fails = 0
def check(name, cond):
    global fails
    if cond:
        print(f"  ok {name}")
    else:
        print(f"  FAIL {name}")
        fails += 1

def closed_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p

# splash-tel resolves splash-ctl beside ITSELF (Path(__file__).resolve()
# .parent), so the copy in the scratch dir carries a fake ctl that marks
# every call: the marker's presence/absence IS the assertion.
FAKE_CTL = '#!/bin/sh\necho "port :$2  not running (fake ctl)"\necho FAKE-CTL-RAN "$2"\n'

def repo_copy():
    d = tempfile.mkdtemp(dir=work)
    shutil.copy(os.path.join(repo, "splash-tel"), os.path.join(d, "splash-tel"))
    ctl = os.path.join(d, "splash-ctl")
    with open(ctl, "w") as f:
        f.write(FAKE_CTL)
    os.chmod(ctl, 0o755)
    env = dict(os.environ, PYTHONPATH=repo, PYTHONDONTWRITEBYTECODE="1")
    return d, env

def run(d, env, extra, timeout=20):
    t0 = time.time()
    try:
        proc = subprocess.run([sys.executable, os.path.join(d, "splash-tel"), *extra],
                              capture_output=True, text=True, timeout=timeout, env=env)
        return proc, time.time() - t0
    except subprocess.TimeoutExpired:
        return None, time.time() - t0

# --- cold live mode against a down engine: status handoff, no hang ---
# The old behavior spun silently for ~120 failures (~2 min); the 20 s
# subprocess timeout makes a regression read as a FAIL, never as a hung gate.
port = closed_port()
d, env = repo_copy()
proc, elapsed = run(d, env, ["--port", str(port)])
check("live cold start does not hang", proc is not None and elapsed < 10)
if proc is not None:
    check("live cold start exits 1", proc.returncode == 1)
    check("live cold start says cannot reach", "cannot reach" in proc.stderr)
    check("live cold start hands off to splash-ctl status", "FAKE-CTL-RAN" in proc.stdout)

# --- --once against a down engine: the same handoff ---
proc, elapsed = run(d, env, ["--port", str(port), "--once"])
check("--once cold start exits 1 fast",
      proc is not None and proc.returncode == 1 and elapsed < 10)
if proc is not None:
    check("--once hands off to splash-ctl status", "FAKE-CTL-RAN" in proc.stdout)

# --- 401 is not a down engine: the key is wrong, the engine answers ---
# fake_engine's /status answers 401 to any bearer that is not --key.
eport = closed_port()
engine = subprocess.Popen(
    [sys.executable, os.path.join(repo, "tests", "fake_engine.py"),
     "--port", str(eport), "--key", "right-key", "--model", "fake/model:v1"],
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    deadline = time.time() + 10
    while time.time() < deadline:
        try:
            socket.create_connection(("127.0.0.1", eport), timeout=0.5).close()
            break
        except OSError:
            time.sleep(0.1)
    d, env = repo_copy()
    env["SPLASH_API_KEY"] = "wrong-key"
    proc, elapsed = run(d, env, ["--port", str(eport)])
    check("401 does not hang", proc is not None and elapsed < 10)
    if proc is not None:
        check("401 exits 1", proc.returncode == 1)
        check("401 carries the API-key hint", "API key" in proc.stderr)
        check("401 gets no status handoff (the engine is up)",
              "FAKE-CTL-RAN" not in proc.stdout)
finally:
    engine.terminate()
    try:
        engine.wait(timeout=5)
    except subprocess.TimeoutExpired:
        engine.kill()
        engine.wait(timeout=5)

sys.exit(1 if fails else 0)
PY

python3 "$scratch/check.py" "$repo" "$scratch" || fails=$((fails + 1))

echo
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
else
    echo "FAILURES ($fails)"
    exit 1
fi
