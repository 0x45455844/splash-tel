#!/bin/sh
# tests/graph-reset.sh — the page's telemetry series: the decode/prefill
# sparklines plot a client-side recent rate (tokens advanced between two
# polls, divided by the gap), the series resets when the lifetime counters
# reset (a decrease, a changed pid, a suspended page), and a tick never
# overlaps a tick that is still in flight.
#
# The page's logic is exercised by extracting the slices from splash-webui's
# page template and running them under node — no server, no DOM.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/graph-reset.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0

# --- splash-tel (python): the header names the model ───────────────────────────
cat >"$scratch/check-python.py" <<'PY'
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
path = sys.argv[1] + "/splash-tel"
loader = importlib.machinery.SourceFileLoader("splash_tel", path)
spec = importlib.util.spec_from_loader("splash_tel", loader)
st = importlib.util.module_from_spec(spec)
loader.exec_module(st)

fails = 0
def check(name, cond):
    global fails
    if cond: print(f"  ok {name}")
    else: print(f"  FAIL {name}"); fails += 1

status = {"ready": True, "memory_pressure": "normal",
          "memory_plan": {"model": {"model_name": "acme/tiny:UD-Q4_K_XL"}}}
out = st.render(status, {})
check("the header names the model", "model acme/tiny:UD-Q4_K_XL" in out.splitlines()[0])

status_without = {"ready": True, "memory_pressure": "normal"}
out = st.render(status_without, {})
check("a status without a model reads '?', never a crash", "model ?" in out.splitlines()[0])

sys.exit(1 if fails else 0)
PY
python3 "$scratch/check-python.py" "$repo" || fails=$((fails + 1))

# --- splash-webui (node) ───────────────────────────────────────────────────────
if command -v node >/dev/null 2>&1; then
    cat >"$scratch/check-js.js" <<'JS'
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const stateStart = src.indexOf("const sparks=");
const stateEnd = src.indexOf("const pref=");
const helpersStart = src.indexOf("function telemetryResetDetected");
const helpersEnd = src.indexOf("function drawSparks");
if (stateStart < 0 || stateEnd < 0 || helpersStart < 0 || helpersEnd < 0) {
  console.error("page slices not found"); process.exit(2);
}
const state = src.slice(stateStart, stateEnd)
  .replace("const $=id=>document.getElementById(id);",
           "const $=()=>({ getContext: () => ({ clearRect(){}, beginPath(){}, moveTo(){}, lineTo(){}, stroke(){} }), width: 600, height: 28 });")
  .replace("const note=t=>{$('note').textContent=t};", "const note=()=>{};");
const helpers = src.slice(helpersStart, helpersEnd);
const harness = `
${state}
const pref={startRows:null};
const drawSparks=()=>{};
${helpers}
globalThis.__check = {
  sparks, live, pref, telemetryResetDetected, rateBetween, clearDerivedSeries,
  releaseClearFired,
  MAX_RATE_GAP_MS,
  get lastWebuiPid() { return lastWebuiPid; },
  set lastWebuiPid(v) { lastWebuiPid = v; },
};
`;
new Function(harness)();
const __check = globalThis.__check;

let fails = 0;
function check(name, cond) {
  if (cond) { console.log("  ok " + name); } else { console.log("  FAIL " + name); fails++; }
}

const c = __check;
const n = 1_000;
const stable = { metrics: { decode_output_tokens: 100, prefill_input_tokens: 100 } };

// a rate is tokens advanced over the gap, in tokens/s
check("rate = tokens advanced / gap",
      Math.abs(c.rateBetween(100, 194, 1000, 2000) - 94) < 1e-9);

// a decreased counter is a reset, never a rate
check("a decreased lifetime counter is no rate",
      c.rateBetween(200, 100, 1000, 2000) === null);

// a page suspended past the gap is a re-baseline, never a fabricated trickle
check("a gap past the anchor limit is no rate",
      c.rateBetween(100, 150, 1000, 1000 + c.MAX_RATE_GAP_MS + 1) === null);

// a decreased counter resets the series
c.live.decodeTokens = 100; c.live.prefillTokens = 100; c.live.at = n;
check("a decreased decode counter resets the series",
      c.telemetryResetDetected({ metrics: { decode_output_tokens: 50, prefill_input_tokens: 100 } }, n) === true);
check("a decreased prefill counter resets the series",
      c.telemetryResetDetected({ metrics: { decode_output_tokens: 100, prefill_input_tokens: 50 } }, n) === true);

// stable counters, fresh anchor, no pid change: no reset
c.live.decodeTokens = 100; c.live.prefillTokens = 100; c.live.at = n - 1000;
check("stable counters do not reset",
      c.telemetryResetDetected(stable, n) === false);

// a changed pid resets the series
c.live.decodeTokens = 100; c.live.prefillTokens = 100; c.live.at = n - 1000;
c.lastWebuiPid = 1111;
check("a changed webui pid resets the series",
      c.telemetryResetDetected({ ...stable, webui: { pid: 2222 } }, n) === true);
c.lastWebuiPid = null;

// a suspended page resets instead of fabricating a rate
c.live.decodeTokens = 100; c.live.prefillTokens = 100; c.live.at = n - c.MAX_RATE_GAP_MS - 10;
check("a suspended page resets the anchor",
      c.telemetryResetDetected(stable, n) === true);

// the weights-release clear: only the loaded -> released transition fires it
check("a weights-release transition fires the clear",
      c.releaseClearFired({ metrics: {}, weights: { released: true } }, false) === true);
check("a steady release does not re-clear",
      c.releaseClearFired({ metrics: {}, weights: { released: true } }, true) === false);
check("a first poll that is already released fires (prev is null)",
      c.releaseClearFired({ metrics: {}, weights: { released: true } }, null) === true);
check("no release never fires",
      c.releaseClearFired({ metrics: {} }, false) === false);
check("an engine that answers weights.released: false never fires",
      c.releaseClearFired({ metrics: {}, weights: { released: false } }, false) === false);

// a weights release clears the series — the page runs clearDerivedSeries on the transition
c.sparks.decode.push(1, 2, 3);
const releaseFired = c.releaseClearFired({ metrics: {}, weights: { released: true } }, false);
if (releaseFired) c.clearDerivedSeries();
check("a weights release fires the clear and the series empties",
      releaseFired && c.sparks.decode.length === 0);

// clearing empties the series, the prefill cursor and the anchor
c.sparks.decode.push(1, 2, 3); c.sparks.prefill.push(7); c.sparks.mem.push(1); c.pref.startRows = 42;
c.clearDerivedSeries();
check("the series is emptied by a reset",
      c.sparks.decode.length === 0 && c.sparks.prefill.length === 0 &&
      c.sparks.mem.length === 0 && c.sparks.kv.length === 0);
check("the prefill cursor is cleared by a reset", c.pref.startRows === null);
check("the rate anchor is dropped by a reset",
      c.live.at === 0 && c.live.decodeTokens === null && c.live.prefillTokens === null);

process.exit(fails ? 1 : 0);
JS
    node "$scratch/check-js.js" "$repo/splash-webui" || fails=$((fails + 1))
else
    echo "  (skip) node not available"
fi

if [ "$fails" -gt 0 ]; then
    echo "graph-reset FAIL" >&2
    exit 1
fi
echo "ALL PASS"
