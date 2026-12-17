<!-- budget: ≤ 81 lines / 4.9 KB — the cache's whole outward behavior, read whole by whoever
     debugs a cold resume or adopts a box. Cap is dykzei's: 10% above the 73-line / 4.4 KB
     factual body at landing; lines 80 -> 81 on his word. At 81 / 4.9 KB → ok.
     Check: ~/.pi/scripts/doc-budget -->

# Splash persistent cache — the behavior behind the knobs

The knobs (`PERSISTENT_CACHE`, `MAX_CACHE_DISK`, `CACHE_DIR`, `CACHE_HISTORY_SPACING`,
`KV_FORMAT`) are the README's Tuning table. This file is what the cache does once it is
on: what makes a resume cold, and what is already ruled out. From 23 days of
`serve-8100.log` plus an engine-side trace — the conclusions, not the re-derivation.

## One directory per identity — every identity change orphans a generation

- The persistent cache is one directory per **identity** = (weights commit, engine
  version, draft model, KV format). Any of the four changing orphans the whole
  generation: the first boot under the new identity takes back 0.
- Splash follows a model's default branch at every start (installed ≠ HEAD → reinstall),
  so an upstream re-push silently orphans the cache — weights-only, script-only: a new
  identity is a new directory. Under active development this is the norm, not an
  incident.
- The orphan can land mid-work: a 99.8%-reuse session went cold when the repo moved
  under it.
- Rollback is not cache-safe either: an older install starts the older identity's
  generation, and quota pressure (below) deletes it wholesale.

## One quota covers every generation — an over-committed root is a deletion machine

- `MAX_CACHE_DISK` is one quota for every model and generation; an over-committed root
  is bulk-deleted until it fits. The unit is the whole identity directory, every KV
  page and restore point at once — no page-level trim: a hash removed twice is one
  regrown from zero.
- Quota deletes only caches nobody holds — a running engine's own namespace is never
  quota-deleted, it trims its own from inside. "Oldest" picks which unheld directory
  goes; a just-stopped warm cache is a prime target, not the last one saved.
- The cold-return chain: root near quota → the engine stops (swap, restart, identity
  change) → the next boot deletes the now-unheld namespace → return cold. A busy day
  with no stop never fires it; a stop with headroom never fires it.

## Three ways a resume goes cold mid-session, ranked by cost

1. **Effort/thinking toggle re-keys the body** — client-side, deterministic, full cost.
   The conversation body is keyed by reasoning effort; toggling it (pi omits
   `reasoning_effort` when thinking is off) drops reuse to the ~9.5K-token head and
   re-prefills the whole body.
   Every toggle costs one full body re-prefill; a leg resuming at a different effort
   than its parent is cold by construction.
2. **Host-claim cache yields** — engine-side. A RAM claim (`host claim needs X MiB: met,
   took cache Y`) strips the KV/state window mid-uptime. TTFT carries a claim-wait; the
   next request disk-reads, or re-prefills if the lookup also missed. Deep sessions live
   on a moving RAM window.
3. **The restart-path lookup seam** — engine-side, rare, self-healing. Within one
   generation, after a stop/restart the lookup occasionally misses what the stop
   delivered (the recurrent state at the resume point is gone while its KV survives).
   No deep mid-uptime miss without a client change or a restart. First measured miss:
   a restart-resume re-prefilled 281K; the next swap hit. Parked on the owner's
   ruling: upstream PR when, not today; no
   local fork (pi-home `94ea0c0`); trace in pi-home git `abf61cd`.

**Do not re-derive** (the same logs):

- **Storage:** the same cache directory is restored across restarts within a generation.
- **Stop timing:** longer settle does not help — there is no drain window to widen.
- **Rendering drift within a day:** the toolset hash flips only at pi updates, one-shot.
- **Big appends:** old prefix fully reused + a huge new message is correct behavior,
  not a collapse — it only looks like one under a ratio-only reading.
- **Startup race:** cold and warm resumes land at the same delay after `Ready`.

## Measuring a collapse

- Criterion: `cached < 0.8 × prev.inp` — the ratio alone lies in both directions.
- Source: `~/Library/Logs/splash/serve-<port>.log` — per-request reuse counts, boot
  take-backs, `host claim` events. `reuse ended:` names where reuse stopped.

## Upstream asks (parked, not owed)

- Lookup-index visibility on the restart path (mechanism 3).
- Cache compatibility or migration across engine versions and KV formats — or an
  orphan-GC that spares the most recent generations.
- The over-committed root as a standing deletion machine.
- Local answer: `splash-ctl hygiene` — names generations (HELD/KEEP/DEAD/
  CANDIDATE) from lsof + serve logs; `--apply`/`--delete <hash>` reclaim, logged.