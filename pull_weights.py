#!/usr/bin/env python3
"""pull_weights.py — resumable pull of HF GGUF quants (or any single file) into the HF cache.

Usage:
  ./pull_weights.py               # default: UD-Q8_K_XL of the default repo
  ./pull_weights.py q4_k_xl       # any quant (case/space-insensitive, UD- optional)
  ./pull_weights.py --list        # list available quants + sizes
  ./pull_weights.py --repo OWNER/REPO model.safetensors   # explicit file path

Stdlib only. Resumable (HTTP Range), sha256-verified, writes the standard
~/.cache/huggingface/hub layout so the hf CLI / splash / llama.cpp see it.
Honors $HF_ENDPOINT (e.g. https://hf-mirror.com) and $HF_HOME.
"""
import argparse
import hashlib
import json
import os
import shutil
import sys
import time
import urllib.error
import urllib.request

REPO_DEFAULT = "unsloth/Qwen4-35B-A3B-GGUF"
QUANT_DEFAULT = "UD-Q8_K_XL"
CHUNK = 1 << 20
UA = "pull_weights/1.0"
# status line interval; append-only log lines, never in-place redraws —
# a flashing window steals the tmux prefix, so this stays calm by design
REFRESH_SECS = float(os.environ.get("PULL_REFRESH_SECS", "15"))


# ---------- formatting ----------

def fmt_bytes(n):
    n = float(n)
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return f"{n:.1f} {unit}" if unit != "B" else f"{int(n)} B"
        n /= 1024


def fmt_dur(s):
    if s is None or s < 0 or s == float("inf"):
        return "--:--"
    s = int(s)
    h, rem = divmod(s, 3600)
    m, sec = divmod(rem, 60)
    return f"{h}:{m:02d}:{sec:02d}" if h else f"{m}:{sec:02d}"


def bar(done, total, width):
    frac = min(1.0, done / total) if total else 0.0
    fill = int(frac * width)
    return "█" * fill + "░" * (width - fill)


# ---------- progress ----------

class Progress:
    def __init__(self, total, tty):
        self.total = total
        self.tty = tty
        self.done = 0        # bytes of the current file
        self.file_done = 0   # bytes of finished files
        self.t0 = time.time()
        self.samples = []    # (t, cumulative bytes) for rolling speed
        self.first = True
        self.label = ""
        self.idx = 0
        self.nfiles = 1
        self.note = ""
        self._last = 0.0
        self._last_log = 0.0

    def add(self, n):
        self.done += n

    def _speed(self):
        now = time.time()
        self.samples.append((now, self.file_done + self.done))
        while self.samples and self.samples[0][0] < now - 60:
            self.samples.pop(0)
        if len(self.samples) < 2:
            return None
        dt = self.samples[-1][0] - self.samples[0][0]
        return (self.samples[-1][1] - self.samples[0][1]) / dt if dt > 0 else None

    def render(self, force=False):
        now = time.time()
        if not force and now - self._last_log < REFRESH_SECS:
            return
        self._last = now
        self._last_log = now
        self._log_line()

    def _log_line(self):
        overall = self.file_done + self.done
        sp = self._speed()
        eta = (self.total - overall) / sp if sp else None
        pct = 100.0 * overall / self.total if self.total else 0.0
        cols = shutil.get_terminal_size((100, 24)).columns
        width = max(16, min(30, cols - 90))
        note = f"  {self.note}" if self.note else ""
        sys.stderr.write(f"[{self.idx}/{self.nfiles}] {self.label} "
                         f"{bar(overall, self.total, width)} {pct:5.1f}% "
                         f"{fmt_bytes(overall)}/{fmt_bytes(self.total)}"
                         f"  {fmt_bytes(sp) + '/s' if sp else '--'}"
                         f"  ETA {fmt_dur(eta)}{note}\n")
        sys.stderr.flush()

    def finish(self):
        if self.tty:
            sys.stderr.write("\n")
            sys.stderr.flush()


# ---------- HF API ----------

def api(endpoint, path):
    req = urllib.request.Request(endpoint + path, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def list_quants(endpoint, repo):
    tree = api(endpoint, f"/api/models/{repo}/tree/main?recursive=true")
    sizes = {}
    for f in tree:
        if f.get("type") != "file":
            continue
        path = f["path"]
        if "/" in path:  # a folder quant: the folder is the unit
            top = path.split("/", 1)[0]
            sizes[top] = sizes.get(top, 0) + f.get("size", 0)
        else:  # a root-level file quant: the file is the unit
            name = os.path.basename(path)
            if name.endswith(".gguf"):
                name = name[: -len(".gguf")]
            sizes[name] = f.get("size", 0)
    return sorted(sizes.items())


def resolve_quant(endpoint, repo, want):
    folders = [name for name, _ in list_quants(endpoint, repo)]
    q = want.strip().upper().replace(" ", "_")
    cands = [q, "UD-" + q]
    for c in cands:
        for f in folders:
            if f.upper() == c:
                return f
    # A repo whose quants are root-level files names them by the full file stem
    # (`Qwen3.8-27B-UD-Q8_K_XL`), so the ask matches as a suffix of the stem —
    # `q8_k_xl` finds it, and so does the full stem itself.
    for c in cands:
        for f in folders:
            if f.upper().endswith(c):
                return f
    sys.exit(f"error: no quant matching '{want}'. Available:\n  "
             + "\n  ".join(folders))


# ---------- download ----------

def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            b = f.read(CHUNK)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def fetch(url, dest, size, sha256_expected, prog, max_attempts=8):
    """Resumable download to `dest`. Verifies size (+ sha256 when known)."""
    last_err = None
    for attempt in range(max_attempts):
        try:
            start = os.path.getsize(dest) if os.path.exists(dest) else 0
            if start > size:
                start = 0
            h = hashlib.sha256()
            if start:  # pre-hash the resumed prefix
                with open(dest, "rb") as f:
                    while True:
                        b = f.read(CHUNK)
                        if not b:
                            break
                        h.update(b)
            headers = {"User-Agent": UA}
            if start:
                headers["Range"] = f"bytes={start}-"
            req = urllib.request.Request(url, headers=headers)
            with urllib.request.urlopen(req, timeout=60) as r:
                status = getattr(r, "status", None) or r.getcode()
                if start and status != 206:  # server ignored Range → restart
                    start, h = 0, hashlib.sha256()
                mode = "ab" if start else "wb"
                with open(dest, mode) as f:
                    while True:
                        b = r.read(CHUNK)
                        if not b:
                            break
                        h.update(b)
                        f.write(b)
                        prog.add(len(b))
                        prog.render()
            if size and os.path.getsize(dest) != size:
                raise OSError(f"size mismatch: {os.path.getsize(dest)} != {size}")
            if sha256_expected and h.hexdigest() != sha256_expected:
                os.remove(dest)
                raise OSError("sha256 mismatch — discarding, will restart")
            return
        except (urllib.error.URLError, OSError, TimeoutError, ConnectionError) as e:
            last_err = e
            have = os.path.getsize(dest) if os.path.exists(dest) else 0
            prog.done = have
            prog.note = f"retry {attempt + 1}/{max_attempts} ({e}) from {fmt_bytes(have)}"
            sys.stderr.write(f"\n  warn: {prog.note}\n")
            time.sleep(min(2 ** attempt, 30))
    raise SystemExit(f"error: giving up on {url}: {last_err}")


# ---------- main ----------

def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("quant", nargs="?", default=QUANT_DEFAULT,
                    help=f"quant name, e.g. q8_k_xl / UD-Q4_K_XL (default {QUANT_DEFAULT})")
    ap.add_argument("--repo", default=REPO_DEFAULT, help="HF repo id")
    ap.add_argument("--list", action="store_true", help="list available quants and exit")
    args = ap.parse_args()

    endpoint = os.environ.get("HF_ENDPOINT", "https://huggingface.co").rstrip("/")
    repo = args.repo

    if args.list:
        print(f"{repo} quants:")
        for name, size in list_quants(endpoint, repo):
            print(f"  {name:<16} {fmt_bytes(size)}")
        return

    info = api(endpoint, f"/api/models/{repo}")
    commit = info["sha"]

    repo_tree = api(endpoint, f"/api/models/{repo}/tree/main?recursive=true")
    root_files = [f for f in repo_tree
                  if f.get("type") == "file" and "/" not in f.get("path", "")]
    explicit = next((f for f in repo_tree
                     if f.get("type") == "file" and f.get("path") == args.quant), None)
    if explicit is not None:
        # An explicit repo-relative file path (a safetensors draft, say) is
        # the unit itself — no quant resolution.
        quant, files = args.quant, [explicit]
    else:
        quant = resolve_quant(endpoint, repo, args.quant)
        # A folder quant lists its own subtree; a root-level file quant has
        # no subtree — the file IS the unit, so the whole-repo tree is filtered
        # to it instead. resolve_quant answers the file STEM (`Qwen3.8-27B-UD-Q8_K_XL`);
        # the repo path carries the `.gguf`.
        stem = quant[: -len(".gguf")] if quant.endswith(".gguf") else quant
        if any(f["path"] == stem + ".gguf" for f in root_files):
            files = [f for f in root_files if f["path"] == stem + ".gguf"]
        else:
            tree = api(endpoint, f"/api/models/{repo}/tree/main/{stem}?recursive=true")
            files = [f for f in tree if f.get("type") == "file"]
    if not files:
        sys.exit(f"error: no files under {quant}/")

    hub = os.path.join(os.environ.get("HF_HOME",
                     os.path.expanduser("~/.cache/huggingface")), "hub")
    cache = os.path.join(hub, "models--" + repo.replace("/", "--"))
    blobs = os.path.join(cache, "blobs")
    snap = os.path.join(cache, "snapshots", commit)
    os.makedirs(blobs, exist_ok=True)
    os.makedirs(snap, exist_ok=True)
    os.makedirs(os.path.join(cache, "refs"), exist_ok=True)
    with open(os.path.join(cache, "refs", "main"), "w") as f:
        f.write(commit + "\n")

    total = sum(f.get("size", 0) for f in files)
    prog = Progress(total, sys.stderr.isatty())
    prog.nfiles = len(files)

    print(f"{repo} · {quant} · {len(files)} file(s) · {fmt_bytes(total)}",
          file=sys.stderr)
    print(f"→ {snap}", file=sys.stderr)

    try:
        for i, f in enumerate(files, 1):
            path = f["path"]
            lfs = f.get("lfs")
            if lfs:
                name, size, sha = lfs["oid"], lfs["size"], lfs["oid"]
            else:  # non-LFS: git blob sha1 names the blob
                name, size, sha = f["oid"], f.get("size", 0), None
            blob = os.path.join(blobs, name)
            link = os.path.join(snap, path)

            if os.path.exists(blob):  # content-addressed: name match ⇒ valid
                prog.file_done += size
                print(f"[{i}/{len(files)}] {os.path.basename(path)} — cached ✓",
                      file=sys.stderr)
            else:
                inc = blob + ".incomplete"
                prog.label = os.path.basename(path)
                prog.idx = i
                prog.done = 0
                prog.note = ""
                have = os.path.getsize(inc) if os.path.exists(inc) else 0
                prog.done = have
                if have:
                    prog.note = f"resuming at {fmt_bytes(have)}"
                prog.render(force=True)
                url = f"{endpoint}/{repo}/resolve/main/{path}"
                fetch(url, inc, size, sha, prog)
                os.replace(inc, blob)
                prog.file_done += size
                prog.done = 0
                prog.note = ""

            if not os.path.lexists(link) or not os.path.exists(link):
                os.makedirs(os.path.dirname(link), exist_ok=True)
                if os.path.lexists(link):
                    os.remove(link)  # dangling — replace
                os.symlink(os.path.relpath(blob, os.path.dirname(link)), link)

        prog.render(force=True)
        prog.finish()
        print(f"\ndone: {fmt_bytes(total)} in {snap}", file=sys.stderr)
    except KeyboardInterrupt:
        prog.finish()
        sys.stderr.write("\ninterrupted — re-run to resume where it left off.\n")
        sys.exit(130)


if __name__ == "__main__":
    main()
