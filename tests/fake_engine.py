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

Flags:
  --port P --key K --model M
  --gate FILE     /ready answers 200 only once FILE exists, 503 before it: the
                  "still loading" window (the real incident started there)
  --models WHAT   what /v1/models answers WITH the right key: "200" (a row),
                  "empty" ({"data": []}), or an HTTP code such as 500

Usage: python3 fake_engine.py --port 8199 --key K --model owner/repo:VARIANT
"""
import argparse, json, os
from http.server import BaseHTTPRequestHandler, HTTPServer

ap = argparse.ArgumentParser()
ap.add_argument("--port", type=int, required=True)
ap.add_argument("--key", default="")
ap.add_argument("--model", default="")
ap.add_argument("--gate", default="")
ap.add_argument("--models", default="200")
a = ap.parse_args()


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
            if a.gate and not os.path.exists(a.gate):
                self._send(503, b"loading")
            else:
                self._send(200, b"ok")
            return
        if self.path.startswith("/v1/models"):
            if self.headers.get("Authorization") != "Bearer " + a.key:
                self._send(401, {"error": "invalid api key"})
                return
            if a.models == "200":
                self._send(200, {"object": "list", "data": [{"id": a.model}]})
            elif a.models == "empty":
                self._send(200, {"object": "list", "data": []})
            else:
                self._send(int(a.models), {"error": "engine says no"})
            return
        self._send(404, {"error": "no route"})

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", a.port), Handler).serve_forever()
