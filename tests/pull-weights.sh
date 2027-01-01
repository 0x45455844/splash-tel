#!/bin/sh
# tests/pull-weights.sh — pull_weights.py resolves its three shapes against
# a fake HF API: an explicit repo-relative file path (root AND nested —
# a nested path must not fall into quant resolution), and a folder quant
# by name. No network: the API and the resolve endpoint are a python3
# server in the scratch dir; HF_HOME points into the scratch dir too.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/pull-weights.XXXXXX")
trap 'rm -rf "$scratch"; [ -n "${server_pid:-}" ] && kill "$server_pid" 2>/dev/null' EXIT INT TERM

fails=0
ok() { echo "  ok   — $1"; }
bad() { echo "  FAIL — $1"; fails=$((fails + 1)); }

SHA=0123456789abcdef0123456789abcdef01234567

cat >"$scratch/fake_hf.py" <<'PY'
import hashlib, json, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

SHA = "0123456789abcdef0123456789abcdef01234567"
PAYLOADS = {
    "nested/model.safetensors": b"nested-payload",
    "root.gguf": b"root-payload",
    "UD-Q4_K_XL/model.gguf": b"folder-payload",
}
def entry(path):
    return {"path": path, "type": "file",
            "oid": hashlib.sha1(path.encode()).hexdigest(), "size": len(PAYLOADS[path])}

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _json(self, obj):
        body = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        p = urlsplit(self.path).path
        if p == "/api/models/fake/repo":
            return self._json({"sha": SHA})
        if p == "/api/models/fake/repo/tree/main":
            return self._json([entry(x) for x in PAYLOADS])
        if p.startswith("/api/models/fake/repo/tree/main/"):
            sub = p[len("/api/models/fake/repo/tree/main/"):]
            return self._json([entry(x) for x in PAYLOADS if x.startswith(sub + "/")])
        if p.startswith("/fake/repo/resolve/main/"):
            path = p[len("/fake/repo/resolve/main/"):]
            if path in PAYLOADS:
                body = PAYLOADS[path]
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                return self.wfile.write(body)
        self.send_response(404); self.end_headers()

srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(srv.server_address[1]))
srv.serve_forever()
PY

python3 "$scratch/fake_hf.py" "$scratch/port" &
server_pid=$!
i=0
while [ ! -s "$scratch/port" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$scratch/port" ] || { echo "  FAIL — fake HF server did not start"; exit 1; }
port=$(cat "$scratch/port")
export HF_ENDPOINT="http://127.0.0.1:$port"
export HF_HOME="$scratch/hf"

snap="$HF_HOME/hub/models--fake--repo/snapshots/$SHA"

pull() { # pull <arg> <expected snapshot path> <expected content>
    if python3 "$repo/pull_weights.py" --repo fake/repo "$1" >"$scratch/out.log" 2>&1; then
        if [ -f "$snap/$2" ] && [ "$(cat "$snap/$2")" = "$3" ]; then
            ok "pull $1 -> $2"
        else
            bad "pull $1: snapshot $2 missing or wrong content"
            sed -n '1,5p' "$scratch/out.log"
        fi
    else
        bad "pull $1 exited non-zero"
        sed -n '1,5p' "$scratch/out.log"
    fi
}

pull "nested/model.safetensors" "nested/model.safetensors" "nested-payload"
pull "root.gguf" "root.gguf" "root-payload"
pull "q4_k_xl" "UD-Q4_K_XL/model.gguf" "folder-payload"

[ "$fails" -eq 0 ] || exit 1
echo "pull-weights: all green"
