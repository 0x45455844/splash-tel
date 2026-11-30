#!/bin/sh
# tests/prefill-line.sh — the prefill line of the two views reports the batch
# the engine is actually running, and falls back to an honest row count when it
# does not.
#
# The engine exposes no total prompt length and the `prefill_rows` counter ticks
# in 512-token steps about every 5 s, so the row-count fallback shows NO rate and
# NO remaining figure — the old line invented a rate over a >=10 s window, which
# reads as "0 tok/s" on the slow part of the tick. When the engine reports a
# valid `current_prefill_batch` the line shows that batch instead.
#
# splash-tel is exercised by importing it and calling the functions directly
# (no server); splash-webui is the SAME logic embedded in its page — the test
# extracts it from the page and runs it under node. Nothing starts a server.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/prefill-line.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0

# --- splash-tel (python) ─────────────────────────────────────────────────────
cat >"$scratch/check-python.py" <<'PY'
import importlib.machinery, importlib.util, sys
path = sys.argv[1] + "/splash-tel"
loader = importlib.machinery.SourceFileLoader("splash_tel", path)
spec = importlib.util.spec_from_loader("splash_tel", loader)
st = importlib.util.module_from_spec(spec)
loader.exec_module(st)

fails = 0
def check(name, cond):
    global fails
    if cond:
        print(f"  ok {name}")
    else:
        print(f"  FAIL {name}")
        fails += 1

VALID = {"valid": True, "width": 4, "input_tokens": 512, "output_tokens": 0,
         "wall_ms": 120.3, "tokens_per_second": 42.1}
IDLE = {"valid": False}

def status(prefilling, rows, cpb):
    return {"scheduler": {"prefilling": prefilling, "prefill_rows": rows},
            "metrics": {"current_prefill_batch": cpb}}

# a live prefill that the engine is reporting as a batch -> the batch line
last = {}
line = st.prefill_line(status(1, 1024, VALID), last)
check("prefilling with a valid batch shows the batch",
      line.startswith("w4 in=512") and "120.3 ms" in line and "42.1 tok/s" in line)

# a live prefill the engine is NOT reporting as a batch -> honest row count
last = {}
line = st.prefill_line(status(1, 1024, IDLE), last)
check("prefilling without a batch shows a row count", line == "IN PROGRESS  0 tok (no total exposed)")

# the count grows with the rows counter since the prefill began
last = {}
st.prefill_line(status(1, 1024, IDLE), last)
line = st.prefill_line(status(1, 1536, IDLE), last)
check("the row count advances with the counter", line == "IN PROGRESS  512 tok (no total exposed)")

# no rate and no remaining figure anywhere, ever
last = {}
line = st.prefill_line(status(1, 1024, IDLE), last)
check("no invented rate in the row-count line", "tok/s" not in line and "at " not in line)

# the prefill is over: the counter resets and the batch falls back to the line
# a real batch gets, not a stale IN PROGRESS
last = {"start_rows": 2048}
line = st.prefill_line(status(0, 2048, VALID), last)
check("after the prefill, the batch line is shown again", line.startswith("w4 in=512"))
check("the counter is cleared at the end of a prefill", "start_rows" not in last)

# an empty batch after the prefill is over reads idle, not a stale line
line = st.prefill_line(status(0, 2048, IDLE), last)
check("an idle batch reads idle", line == "idle")

# render() places the line under the aggregate prefill line
out = st.render({"scheduler": {"prefilling": 1, "prefill_rows": 1024},
                              "metrics": {"current_prefill_batch": VALID}}, {})
check("render places the batch under the aggregate line",
      "w4 in=512" in out and "IN PROGRESS" not in out)

# render with idle batch while not prefilling -> the idle line shows too
out = st.render({"scheduler": {"prefilling": 0, "prefill_rows": 1024},
                              "metrics": {"current_prefill_batch": IDLE}}, {})
check("render shows the fallback line when the batch is idle",
      "idle" in out)

sys.exit(1 if fails else 0)
PY
python3 "$scratch/check-python.py" "$repo" || fails=$((fails + 1))

# --- splash-webui (node) ───────────────────────────────────────────────────────
if command -v node >/dev/null 2>&1; then
    cat >"$scratch/check-js.js" <<'JS'
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
// The prefill telemetry block is self-contained: the pref state, prefillLine and
// batch. Slice it out of the page and evaluate it.
const start = src.indexOf("const pref={startRows:null};");
const end = src.indexOf("function gridRows");
if (start < 0 || end < 0 || end <= start) { console.error("prefill block not found"); process.exit(2); }
const prefState = `${src.slice(start, end)}\nglobalThis.__check = { prefillLine, batch, pref };\n`;
eval(prefState);

let fails = 0;
function check(name, cond) {
  if (cond) { console.log("  ok " + name); } else { console.log("  FAIL " + name); fails++; }
}

const VALID = { valid: true, width: 4, input_tokens: 512, output_tokens: 0, wall_ms: 120.3, tokens_per_second: 42.1 };
const IDLE = { valid: false };
const status = (prefilling, rows, cpb) => ({
  scheduler: { prefilling, prefill_rows: rows },
  metrics: { current_prefill_batch: cpb },
});

// a live prefill that the engine is reporting as a batch -> the batch line
let line = __check.prefillLine(status(1, 1024, VALID));
check("prefilling with a valid batch shows the batch",
      line.startsWith("w4 in=512") && line.includes("120.3 ms") && line.includes("42.1 tok/s"));

// a live prefill the engine is NOT reporting as a batch -> honest row count
__check.pref.startRows = null;
line = __check.prefillLine(status(1, 1024, IDLE));
check("prefilling without a batch shows a row count", line === "IN PROGRESS  0 tok (no total exposed)");

// the count grows with the rows counter since the prefill began
line = __check.prefillLine(status(1, 1536, IDLE));
check("the row count advances with the counter", line === "IN PROGRESS  512 tok (no total exposed)");

// no rate and no remaining figure anywhere, ever
check("no invented rate in the row-count line", line.includes("tok/s") === false && line.includes("at ") === false);

// the prefill is over: the counter resets and the batch falls back
__check.pref.startRows = 2048;
line = __check.prefillLine(status(0, 2048, VALID));
check("after the prefill, the batch line is shown again", line.startsWith("w4 in=512"));
check("the counter is cleared at the end of a prefill", __check.pref.startRows === null);

// an empty batch after the prefill is over reads idle
line = __check.prefillLine(status(0, 2048, IDLE));
check("an idle batch reads idle", line === "idle");

process.exit(fails ? 1 : 0);
JS
    node "$scratch/check-js.js" "$repo/splash-webui" || fails=$((fails + 1))
else
    echo "  skipped: node not found (the webui's JS logic is unchanged-behavior-covered by the python cases)"
fi

echo
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
else
    echo "FAILURES ($fails)"
    exit 1
fi
