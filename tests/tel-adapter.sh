#!/bin/sh
# tests/tel-adapter.sh — the adapter gate: splash-tel speaks the schema.
#
# The adapter (tel_schema.to_common) turns a /status dict into the 14 common
# fields through the SAME map the schema validator pins — value-for-value against
# fixtures/splash_status.json — and render() carries the native dashboard AND
# the common block. Mutations, both ways: a broken mapped path, a changed
# fixture value, and a render that lost its common block each fail the pins
# for the right reason. No engine, no server: the fixture is the surface.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/tel-adapter.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok   — $1"; }
bad() { echo "  FAIL — $1"; fails=$((fails + 1)); }

cat >"$scratch/check.py" <<'PY'
"""Pin the adapter + render against ROOT. Usage: check.py ROOT
Exit 0 when every pin holds, 1 with one line per broken pin."""
import importlib.machinery, importlib.util, json, sys
from pathlib import Path

sys.dont_write_bytecode = True  # the gate must not leave __pycache__/ in the repo
root = Path(sys.argv[1])

def load(name, filename):
    loader = importlib.machinery.SourceFileLoader(name, str(root / filename))
    spec = importlib.util.spec_from_loader(name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod

st = load("splash_tel", "splash-tel")   # imports tel_schema from ROOT's dir
ts = st.tel_schema
status = json.loads((root / "fixtures" / "splash_status.json").read_text())

# The recorded fixture's values — literals on purpose: the pin is against
# the fixture, not against the adapter's own reading of it.
EXPECTED = {
    "decode_tok_s": 131.6764179,
    "prefill_tok_s": 3357.136457,
    "ttft_ms": 233.884542,
    "cache_hits": 48,
    "cache_reused_tokens": 5446496,
    "memory_current_bytes": 44654018560,
    "memory_limit_bytes": 113139750994,
    "queue_waiting": 0,
    "requests_submitted": 48,
    "requests_completed": 48,
    "requests_failed": 0,
    "decode_tokens_total": 22838,
    "drafted_tokens": 54074,
    "accepted_draft_tokens": 15380,
}

fails = 0
def check(name, cond):
    global fails
    if cond:
        print(f"  ok   — {name}")
    else:
        print(f"  FAIL — {name}")
        fails += 1

common = ts.to_common(status)
check("the adapter emits every spine field", sorted(common) == sorted(ts.FIELD_NAMES))
for field, expected in EXPECTED.items():
    check(f"{field} = {expected} on the recorded fixture", common.get(field) == expected)

out = st.render(status, {})
check("render carries the native view", out.startswith("== splash ·"))
check("render carries the common view", "== common schema" in out)
block = out.split("== common schema", 1)[1] if "== common schema" in out else ""
for field in ts.FIELD_NAMES:
    check(f"the block speaks {field} — schema drift shows up here", field in block)
for pinned in [
    "decode_tok_s 131.68 tok/s  prefill_tok_s 3357.14 tok/s  ttft_ms 233.88 ms",
    "cache_hits 48  cache_reused_tokens 5446496 tok",
    "memory_current_bytes 41.59 G  memory_limit_bytes 105.37 G",
    "queue_waiting 0",
    "requests_submitted 48  requests_completed 48  requests_failed 0",
    "decode_tokens_total 22838 tok  drafted_tokens 54074  accepted_draft_tokens 15380",
]:
    check(f"the common block shows {pinned.split('  ')[0].split(' ')[0]} as pinned", pinned in out)

sys.exit(1 if fails else 0)
PY

echo "== the adapter + render pin against the recorded fixture =="
python3 "$scratch/check.py" "$repo" && ok "all 14 fields and the rendered block" \
    || bad "the pins broke on the unmutated repo"

mutate() {  # mutate NAME FILES... — copy the repo's pinned files, run check, expect RED
    name=$1; shift
    root="$scratch/$name"
    mkdir -p "$root/fixtures"
    cp "$repo/splash-tel" "$repo/tel_schema.py" "$root/"
    cp "$repo/fixtures/splash_status.json" "$root/fixtures/"
}

echo "== a broken mapped path turns the adapter pins red =="
mutate broken-path
python3 - "$scratch/broken-path/tel_schema.py" <<'PY'
import sys
p = sys.argv[1]
src = open(p).read()
assert '"decode_tok_s": {"path": "metrics.decode_tokens_per_second"}' in src
open(p, "w").write(src.replace(
    '"decode_tok_s": {"path": "metrics.decode_tokens_per_second"}',
    '"decode_tok_s": {"path": "metrics.decode_tokens_per_second_BOGUS"}'))
PY
python3 "$scratch/check.py" "$scratch/broken-path" 2>/dev/null \
    && bad "a bogus decode_tok_s path passed the pins" \
    || ok "decode_tok_s pointed at a bogus path: red"

echo "== a changed fixture value turns the value pins red =="
mutate changed-fixture
python3 - "$scratch/changed-fixture/fixtures/splash_status.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["cache"]["hits"] = 49   # the fixture moved; a literal pin must notice
json.dump(d, open(p, "w"))
PY
python3 "$scratch/check.py" "$scratch/changed-fixture" 2>/dev/null \
    && bad "cache.hits 48->49 in the fixture passed the literal pin" \
    || ok "cache.hits moved off the pinned literal: red"

echo "== a render that lost its common block turns the block pins red =="
mutate no-common-block
python3 - "$scratch/no-common-block/splash-tel" <<'PY'
import sys
p = sys.argv[1]
src = open(p).read()
assert '"== common schema",' in src
open(p, "w").write(src.replace('"== common schema",', '"== common schmea",'))
PY
python3 "$scratch/check.py" "$scratch/no-common-block" 2>/dev/null \
    && bad "a render without its common block passed" \
    || ok "the common block renamed away: red"

echo
[ $fails -eq 0 ] && echo "ALL PASS" || echo "FAILURES"
exit $fails
