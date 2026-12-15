<!-- budget: ≤ 81 lines / 4.9 KB — the cache's whole outward behavior, read whole by whoever
     debugs a cold resume or adopts a box. Cap is dykzei's: 10% above the 73-line / 4.4 KB
     factual body at landing; lines 80 -> 81 on his word. At 79 / 4.9 KB → ok.
     Check: ~/.pi/scripts/doc-budget -->

# Splash persistent cache — the behavior behind the knobs

The knobs (`PERSISTENT_CACHE`, `MAX_CACHE_DISK`, `CACHE_DIR`, `CACHE_HISTORY_SPACING`,
`KV_FORMAT`) are the README's Tuning table. This file is what the cache does once it is
on: what makes a resume cold, and what is already ruled out. From 23 days of
`serve-8100.log` (93,200 lines, 380 runs) plus an engine-side trace — the conclusions, not the
re-derivation.

## One directory per identity — every identity change orphans a generation

- The persistent cache is one directory per **identity** = (weights commit, engine
  version, draft model, KV format). Any of the four changing orphans the whole
  generation: the first boot under the new identity takes back 0.
- Splash follows a model's default branch at every start (installed ≠ HEAD → reinstall),
  so an upstream re-push silently orphans the cache — weights-only, script-only, it does
  not matter: a new identity is a new directory. Qwen4 Q8 burned six generations in 4.5
  days; under active development this is the norm, not an incident.
- The orphan can land mid-work: a session at 271K tokens / 99.8% reuse went cold because
  the repo moved under it.
- Rollback is not cache-safe either: repointing to an older install starts the older
  identity's generation, and quota pressure (below) deletes it wholesale.

## One quota covers every generation — an over-committed root is a deletion machine

- `MAX_CACHE_DISK` is one quota for every model and every generation. When the root is
  over-committed the engine bulk-deletes orphans until the quota fits — 25 deletions /
  902 GiB in one observed episode.
- So before debugging a cold resume: check the root's headroom against what the siblings
  hold. An engine that cannot fit its own generation evicts while it works.

## Three ways a resume goes cold mid-session, ranked by cost

1. **Effort/thinking toggle re-keys the body** — client-side, deterministic, full cost.
   The conversation body is keyed by reasoning effort; toggling it (pi omits
   `reasoning_effort` when thinking is off) drops reuse to the ~9.5K-token head —
   system+tools are not effort-keyed, the body is — and re-prefills the whole body.
   Every toggle costs one full body re-prefill; a leg resuming at a different effort
   than its parent is cold by construction.
2. **Host-claim cache yields** — engine-side. A RAM claim (`host claim needs X MiB: met,
   took cache Y`) strips the KV/state window mid-uptime — 237 events / 112 GiB taken in
   the observed 23 days. TTFT carries a claim-wait; the next request disk-reads, or
   re-prefills if the lookup also missed. Deep sessions live on a moving RAM window.
3. **The restart-path lookup seam** — engine-side, rare, self-healing. Within one
   generation, after a stop/restart the lookup occasionally misses what the stop
   delivered (the recurrent state at the resume point is gone while its KV survives).
   No deep mid-uptime lookup miss appeared in 23 days without a client change or a
   restart. First measured miss: a restart-resume re-prefilled 281K (109.2s TTFT);
   the next swap hit. Parked on the owner's ruling: upstream PR when, not today; no
   local fork (pi-home `94ea0c0`); trace in pi-home git `abf61cd`.

**Ruled out — do not re-derive** (same 23 days of logs):

- **Storage:** the same cache directory is restored across restarts within a generation.
- **Stop timing:** longer settle does not help — collapse runs ~42% at gap ≤10 s, ~45%
  at >10 s. There is no drain window to widen.
- **Rendering drift within a day:** the toolset hash flips only at pi updates, one-shot.
- **Big appends:** old prefix fully reused + a huge new message is correct behavior,
  not a collapse — it only looks like one under a ratio-only reading.
- **Startup race:** cold and warm resumes land at the same delay after `Ready`; 7 of 19
  same-conversation collapses had no engine stop between the pair.

## Measuring a collapse

- Criterion: `cached < 0.8 × prev.inp` — the ratio alone lies in both directions.
- Source: `~/Library/Logs/splash/serve-<port>.log` — per-request reuse counts, boot
  take-backs, `host claim` events. `reuse ended:` names where reuse stopped.

## Upstream asks (parked, not owed)

- Lookup-index visibility on the restart path (mechanism 3).
- Cache compatibility or migration across engine versions and KV formats — or an
  orphan-GC that spares the most recent generations.
- The over-committed root as a standing deletion machine.
- Local answer landed: `splash-ctl hygiene` — names generations (HELD/KEEP/DEAD/
  CANDIDATE) from lsof + serve logs; `--apply`/`--delete <hash>` reclaim, logged.