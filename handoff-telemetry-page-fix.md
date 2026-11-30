<!-- budget: ≤ 160 lines / 12 KB — one-time review handoff, designed to be deleted with the
     review it documents. Dies when the branch is merged or the review is done; never a
     standing doc. At 98 / 5.0 KB → ok. Check: ~/.pi/scripts/doc-budget -->

# telemetry-page-fix — handoff for the main box

One branch, one commit, review it as a unit:

- branch `telemetry-page-fix` → https://github.com/0x45455844/splash-tel/pull/new/telemetry-page-fix
- commit `7d7c0e4` — "telemetry page: recent rates, real reset, one tick in flight"
- files: `splash-tel`, `splash-webui`, `tests/graph-reset.sh` (new)

This session only touched `~/.tools/splash-tel`. It did not restart the live
webui (it serves the page from memory — restart `splash-webui` for the fixes
to take effect), and the live server is unchanged.

## What it fixes and why

Three defects in the telemetry page, all found by inspection of the
`/status` lifetime counters and the page's derived series:

1. **The graph plotted a lifetime average.** The decode/prefill sparklines
   plotted the engine's lifetime aggregate
   (`decode_tokens_per_second` = total tokens / total wall ms) — a value
   that decays as the engine ages, so the "last ≈ 10 min" graph was a
   smooth droop, not the recent rate. The graph now plots a client-side
   recent rate — tokens advanced between two polls ÷ the gap between them
   (`rateBetween`) — honestly labeled by the canvas captions
   ("recent rate between polls"). mem/kv still plot their absolute level.
   The aggregate lines in the grid keep the engine's lifetime values,
   labeled "aggregate", as api.md documents them.
2. **Derived series survived a reset.** On a restart the engine's counters
   reset, but the page's sparklines/prefill cursor kept the old lifetime —
   the graph never re-converged without F5. The page now resets its derived
   series when the lifetime moves: a decreased `prefill_input_tokens` /
   `decode_output_tokens`, a changed `webui.pid`, a page suspended past the
   anchor gap (a suspended page's next interval is not a rate), or a
   weights release (`weights.released` flipping true — the idle-release
   path, the engine does not reset its own counters on release).
3. **Ticks overlapped.** `setInterval(tick, 1000)` fired regardless of a
   tick still awaiting `/api/status` (up to 2 s of timeout); completions
   landed out of order and painted staggered/stale points — the other
   part of the "F5 fixes it" observation. A `ticking` guard skips a tick
   while one is in flight.

Plus: the telemetry brief names the model (splash-tel header line and the
webui's meta line), so a catch-up does not need `splash-ctl status`.

## How to verify

- `npm test` in `~/.tools/splash-tel` — all suites incl. the new
  `tests/graph-reset.sh` (python header check + node checks of the rate
  contract, every reset detector, the clear, under the same node-harness
  pattern as `tests/prefill-line.sh`). ~420 checks.
- Page syntax: `node --check` on the extracted `<script>` block.
- Live: restart `splash-webui`, watch decode/prefill graphs re-converge on
  a restart or idle-release without F5.

## What is NOT in this branch — the open work

The reset knob and the auto-reset of the **aggregate** counters are NOT in
this branch. The aggregate lines come from the engine's in-memory counters,
and the engine has no reset path (no frame, no route, nothing in
`NativeRuntime` / `RuntimeMetrics`). The page now clears *its own* derived
series on weights release, but the grid will still show the same lifetime
totals after an idle release — that is the remaining work, and it belongs
to splash-src, not splash-tel:

- splash-src (upstream `paperniuk/splash`): add a `TelemetryReset` frame +
  `POST /v1/telemetry/reset` + reset the metrics in the weights-release
  paths (`releaseIdleWeights`, `handleRelease`) — mirroring the
  `ReleaseRequestFrame` / `POST /v1/memory/release` precedent. Splash-ctl's
  knob is then a five-line POST.
- Blunt fallback (not implemented, deliberate): a `splash-ctl reset`
  alias for restart — kills live work, misleading under a "reset" name.

The two options and the review-time decision are flagged in the reply to
the session; the reviewer should not assume the knob exists.

## Known edges

- Mirror mode (`--server-host`): the page has no `webui.pid`, so the pid
  detector is inert there — the counter-decrease and suspended-page
  detectors still work.
- The suspended-page reset is a deliberate re-baseline, not a rate.
- `CAP=600` @ 1 Hz still bounds the graphs at 10 minutes.

## Where things live

- `splash-webui` — page template + embedded JS: `rateBetween`,
  `telemetryResetDetected`, `clearDerivedSeries`, `ticking` guard,
  `weightsReleased` clear, model in the meta line (search "recent rate").
- `splash-tel` — `render()`: the header line gains the model (search
  `model_name`).
- `tests/graph-reset.sh` — the page-logic harness (search
  `telemetryResetDetected`).

Dies when this branch merges or the review is done; delete the file then.
