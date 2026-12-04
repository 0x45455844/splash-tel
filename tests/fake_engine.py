#!/usr/bin/env python3
"""tests/fake_engine.py — a Splash-shaped server for the tests that need one.

One copy for the whole suite: three tests need a server that answers on a real
socket, and a fake that drifts from the real shape is how a fixture starts
passing for the wrong reason. The shape that matters:

  GET /ready        200 with NO key. /ready is one of the two routes that need
                    no key (splash-ctl's own HOST docs), so it answers for
                    whoever holds the port and says nothing about which weights
                    are behind it. Measured on 1.7.2: 200 with no key.
  GET /v1/models    401 unless the bearer is --key; otherwise a model row whose
                    id is --model. This is the only route that answers the
                    question "which model is served here".
  GET /status       keyed the same way (measured on 1.7.2: 200 with the box
                    key, 401 without): {"instance": {"model": M}} — the read
                    splash-up's live_model() makes. A port whose key file is
                    absent meets its REFUSAL here: 401 to the empty bearer.

Flags:
  --port P --key K --model M
  --gate FILE     /ready answers 200 only once FILE exists, 503 before it: the
                  "still loading" window (the real incident started there)
  --ready-blocked-pidfile F
                  /ready stays 503 while the pid in F is ALIVE. This is how a
                  test makes "the port turned ready" and "the launcher's child is
                  gone" one event instead of a race: no poll timing can put the
                  child on the wrong side of the check.
  --models-late SECS
                  /v1/models answers 503 for the first SECS after the process
                  starts, then normally: the lag between "the port answers
                  /ready" and "the port can name its model", which the launcher
                  has to survive instead of refusing a healthy launch
  --models WHAT   what /v1/models answers WITH the right key: "200" (a row),
                  "empty" ({"data": []}), "badrow" ({"data": ["a string"]} —
                  a body that parses and is shaped unexpectedly, which must
                  read as UNANSWERED and never as REFUSED), or an HTTP code
                  such as 500
  --signal-log F  install REAL handlers for SIGINT/SIGTERM that append
                  "sig <num> <hh:mm:ss>" to F and exit: the proof that a stop
                  signal landed, or that none did. Needed because a child
                  backgrounded by a NON-INTERACTIVE shell inherits SIGINT as
                  SIG_IGN, and CPython leaves an inherited ignore in place — so
                  the default fixture cannot see SIGINT at all (measured: it sat
                  out the whole 15 s window and died only on SIGTERM). Handlers
                  are installed only when this flag is given, so a test that
                  does not ask for them gets the old process.

Usage: python3 fake_engine.py --port 8199 --key K --model owner/repo:VARIANT
"""
import argparse, json, os, signal, time
from http.server import BaseHTTPRequestHandler, HTTPServer

ap = argparse.ArgumentParser()
ap.add_argument("--port", type=int, required=True)
ap.add_argument("--key", default="")
ap.add_argument("--model", default="")
ap.add_argument("--gate", default="")
ap.add_argument("--ready-blocked-pidfile", default="")
ap.add_argument("--models", default="200")
ap.add_argument("--models-late", type=float, default=0.0)
ap.add_argument("--signal-log", default="")
a = ap.parse_args()
STARTED = time.time()   # the clock --models-late measures against

if a.signal_log:
    def _signed(num, _frame):
        with open(a.signal_log, "a") as fh:
            fh.write("sig %d %s\n" % (num, time.strftime("%H:%M:%S")))
        os._exit(0)   # the way an engine leaves after its clean stop: gone

    for _num in (signal.SIGINT, signal.SIGTERM):
        signal.signal(_num, _signed)


def pid_alive(path):
    """Is the pid written in PATH still running? Missing/garbage file = not."""
    try:
        pid = int(open(path).read().strip())
    except Exception:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def ready_now():
    if a.gate and not os.path.exists(a.gate):
        return False
    if a.ready_blocked_pidfile and pid_alive(a.ready_blocked_pidfile):
        return False
    return True


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, payload):
        body = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/ready":
            if ready_now():
                self._send(200, b"ok")
            else:
                self._send(503, b"loading")
            return
        if self.path == "/status":
            if self.headers.get("Authorization") != "Bearer " + a.key:
                self._send(401, {"error": "invalid api key"})
                return
            self._send(200, {"instance": {"model": a.model}})
            return
        if self.path.startswith("/v1/models"):
            if a.models_late and (time.time() - STARTED) < a.models_late:
                self._send(503, {"error": "not serving a model yet"})
                return
            if self.headers.get("Authorization") != "Bearer " + a.key:
                self._send(401, {"error": "invalid api key"})
                return
            if a.models == "200":
                self._send(200, {"object": "list", "data": [{"id": a.model}]})
            elif a.models == "empty":
                self._send(200, {"object": "list", "data": []})
            elif a.models == "badrow":
                self._send(200, {"object": "list", "data": ["not-a-model-row"]})
            else:
                self._send(int(a.models), {"error": "engine says no"})
            return
        self._send(404, {"error": "no route"})

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", a.port), Handler).serve_forever()
