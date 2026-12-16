#!/bin/sh
# tests/tags.sh — the tag gate: spike/row/round ids are commit-message
# receipts, never comment text. The retired roadmap left its rows and
# decisions' cites behind across this repo's files; the families were
# evicted — the adjacent concept name or the guard test is each cite's
# home. This suite pins the eviction, so the next dead row cannot leave
# its cites behind: a tag pattern in a scanned file turns the gate red.
#
# Scanned: every file in the tree, tracked or not. Exempt: this gate
# itself (it documents the families it forbids), the per-box state files
# (tune.local, models.list, models.local — this box's own writing, not
# citations, and not portable across boxes), and .scratch/ (session
# scratch, never for git — a brief quoting a round is a receipt, and
# scratch is removed, not pinned). No keep-list: the repo carries no
# append-only log where a tag would be the fact, and the fixtures are
# recorded engine surfaces, verified tag-free.
set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")

python3 - "$repo" <<'PY'
import os, re, sys
from pathlib import Path

repo = Path(sys.argv[1])

# The evicted families, pinned wholesale: the roadmap's rows and
# decisions — the SU launch units, the TN schema chain, the WB stop-grace
# rows, the LM recorder row, the P spike rows, the C plan family — and
# the review-round R family with its -F/-N suffixes. No bare F or T pin:
# this repo's dtype comments (F16/F32) and the LM1 sub-rows (T2b) are
# collision classes, not families — their one-off cites were evicted
# inline.
TAG = re.compile(r"\b(?:C|SU|TN|WB|LM|P)[0-9]+[a-z]?\b|\bR[0-9]+(?:-F[0-9]+|-N[0-9]+)?\b")

EXEMPT = {"tests/tags.sh", "tune.local", "models.list", "models.local"}
SKIP_DIRS = {".git", "__pycache__", ".scratch"}

hits = []
for root, dirs, files in os.walk(repo):
    dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
    for name in sorted(files):
        path = Path(root) / name
        rel = str(path.relative_to(repo))
        if rel in EXEMPT:
            continue
        try:
            text = path.read_text()
        except (UnicodeDecodeError, OSError):
            continue
        for n, line in enumerate(text.splitlines(), 1):
            if TAG.search(line):
                hits.append(f"{rel}:{n}: {line.strip()}")

if hits:
    print("FAIL: dead-row tags in the tree — spike/row ids are commit-message "
          "receipts, never comment text:", file=sys.stderr)
    for h in hits:
        print("  " + h, file=sys.stderr)
    sys.exit(1)
print("ok: no dead-row tags in the tree — the evicted families stay evicted")
PY
