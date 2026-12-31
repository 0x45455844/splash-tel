<!-- budget: ≤ 400 lines / 15 KB (raised 14 → 15 KB on dykzei's word, for the
     pull_qwen4.py bullet) — read whole by whoever adopts or debugs a box: the
     adoption path, the judgment the scripts' -h cannot carry, and where state
     lives — interface detail belongs to the scripts' own help. At 167 / 11.4 KB
     → ok, ~3.6 KB of headroom. Check: ~/.pi/scripts/doc-budget -->

# splash-tel

The Splash + pi toolchain for Apple silicon Macs: a local
[Qwen3.8-27B](https://huggingface.co/unsloth/Qwen3.8-27B-GGUF) server with
DFlash 2 speculative decoding, managed by three small scripts and wired
into `pi`.

Runs on:

- **M3 / M4 / M5** — the native `splash` engine (brew tap),
  ~74 tok/s decode on 48 GB-class hardware.
- **M2** — the `splash-m1` port (release installer).

The engine launcher is **auto-detected** (`splash`, else `splash-m1`); set
`SPLASH_CMD` to override.

## Install

```sh
git clone git@github.com:0x45455844/splash-tel.git
cd splash-tel
./setup.sh
```

`setup.sh` symlinks the scripts into `$PIBAR_CTL` (default `~/.local/bin`),
then installs the engine for this chip (brew tap on M3+, release installer
on M2), checks PATH and `pi`, and prints the next step. Idempotent — re-run
after a `git pull`.

## Daily use

```sh
splash-up                # engine up + verified; prints the pi line, then exits
CTX=128K splash-up       # same, at a 128K context limit
splash-up --continue     # ANY argument also execs pi, with your args
splash-ctl status        # is the server up? (default port 8100)
splash-ctl stop          # graceful: SIGINT (engine drains its SSD cache) -> TERM -> KILL
splash-ctl restart       # stop + up
splash-ctl logs          # tail the serve log
splash-ctl key           # print the per-port API key
splash-ctl key --list    # every key file and which provider references it
splash-ctl tuning        # the tuning values this box runs (env + tune.local)
splash-ctl webui         # is the telemetry page up? (http://127.0.0.1:8101)
splash-ctl webui stop    # kill the telemetry page (next `up` relaunches it)
splash-ctl hygiene       # name cache generations; --apply reclaims DEAD, --delete <hash> a named CANDIDATE
splash-tel               # live dashboard: prefill/decode tok/s, memory, KV
                         # engine down at cold start: prints splash-ctl status, exits (no hang)
splash-tel --once        # single snapshot
splash-tel --prometheus  # raw /metrics
```

The first `up` downloads the model + DFlash 2 draft and can take a while;
`splash-ctl up` waits up to 15 minutes. The server outlives the terminal
that started it — manage it with `splash-ctl`, not the terminal.

## Webui (telemetry page)

`splash-ctl up` launches **splash-webui** best-effort once the server is
ready: a dark, monospace, dependency-free page on `http://127.0.0.1:<port+1>`
(same telemetry as `splash-tel`, plus sparklines and a log tail), with
**Stop** and **Restart** buttons. Loopback-only, no auth — page-token auth is
the documented extension point if this Mac ever gains a second account.

- **Env inheritance:** the webui inherits the environment of the launching
  `splash-ctl up`, so a Restart-from-page re-runs `up` with that env —
  `CTX=128K splash-up` followed by a page-restart keeps 128K. Intentional.
- **Port convention:** webui port = server port + 1, so two servers must run
  on ports that differ by **≥ 2** (8100 and 8101 collide: 8101 would be both
  server B and webui A).

## Serving a model

`splash-up` without `MODEL` in the environment asks on a tty, listing this
box's **local menu** — `models.list`, next to the scripts in the repo checkout
and **gitignored**: hardware differs per box, so the menu does too. One entry
per line, `owner/repo[:variant] | label [| ctx]`; blank/`#` lines are comments and the
**first entry is the box default**. The optional `ctx` column is the box's
context table: the window the model is served at, in the K dialect
(`256K` = 256·1024 tokens; M and raw tokens also pass). Precedence: explicit
`CTX`, then the answering entry's ctx, then
tune.local `MAX_CONTEXT` (box fallback), then the engine default — and after a
verified up the SERVED window (`/status maximum_context_tokens`) lands in the
row's `contextWindow`, so pi's compaction never disagrees with the engine's cap.
With no list (fresh clone) and no tty, the fallback is the stock
Qwen3.8-27B (`MODEL_STOCK` in `splash-up`) — first start pulls and runs. With the engine **already up** and no `MODEL`, an unattended `splash-up`
keeps the resident model rather than restarting onto the default (an unnamed
model is not a switch request). `-h`/`--help` prints usage, touches nothing.
At the prompt, paste any HF id.

An id can also be served from weights this box already holds: `models.local`
(gitignored, beside `models.list`) maps them to a directory — format in
`splash-ctl help`.

## Tuning (env vars, understood by splash-ctl / passed through splash-up)

| Var | When unset | Meaning |
| --- | --- | --- |
| `MODEL` | `splash-up`: resident model if the engine is up, else first `models.list` entry, else stock · `splash-ctl`: last served model, else first entry, else stock | HF repo id `owner/repo[:variant]` |
| `MODEL_LIST` | `<repo checkout>/models.list` | per-box model menu file (gitignored; format above) |
| `MODEL_DIR` / `MODEL_LOCAL` / `MMPROJ` | — · `<repo checkout>/models.local` · — | serve an id from weights this box already holds, projector and all — one entry per line, format in `splash-ctl help` (it is the same text the script enforces). Without a projector a GGUF served from a directory is text only. `splash-ctl model` prints what would start, from where, with what projector |
| `PORT` | 8100 | server port |
| `HOST` | 0.0.0.0 | bind address; `127.0.0.1` keeps the server local-only |
| `ALLOWED_HOSTS` | — | space-separated extra Host names to accept (`--allowed-host`), e.g. the tailscale node name; not needed for IP clients |
| `CTX` / `MAX_CONTEXT` | engine default | context limit, `128K` = 128·1024 tokens; `splash-up` restarts the server if the live limit differs. Unset: in both tools (export is the active hand; splash-up applies the menu and restarts the stale server, splash-ctl applies it to every start it hands the engine): the menu entry's ctx column answers, else tune.local `MAX_CONTEXT` (box fallback) |
| `SPLASH_CMD` | auto: `splash`, else `splash-m1` | engine launcher override |
| `DISABLE_ANE` | 0 | ANE prefill on; set `1` to keep the FFN on the GPU if the engine ever restarts on its own |
| `PREFILL_BOUND_MS` | engine default (2000) | prefill chunk bound; the flag exists only on `splash-m1`, native splash has none |
| `DECODE_SHARE` | engine default (0.5) | decode time owed per unit of prefill time; `0` alternates one GPU command each — re-measure before pinning |
| `MAX_MEMORY` | auto | e.g. `96G` |
| `PREFILL_MODE` | engine default | `bounded` \| `full` |
| `IDLE_RELEASE` | engine default | e.g. `30m` |
| `KV_FORMAT` | engine default `int8` | `int8` \| `bf16`; 16-bit KV is the only float option the engine has, and `int8` costs KV precision |
| `REASONING_EFFORT` | engine default | `none`…`max` |
| `PERSISTENT_CACHE` | 0 | `1` keeps the SSD cache across restarts of the same model; off it lives in `$TMPDIR` and macOS reaps it in 3 days. Refused with `MAX_CACHE_DISK` at zero (the engine refuses that pair), unset is fine; `0`/`1` only |
| `MAX_CACHE_DISK` | engine `auto` (≤32G) | SSD quota for cached KV pages and states, e.g. `128G`; `0` disables. One quota covers every model, so the `auto` cap is what makes two models evict each other |
| `CACHE_HISTORY_SPACING` | engine default (8K) | token count, from 4K up: how far apart the SSD cache writes the restore points of a conversation's earlier turns, so where a resume can pick it back up — a prompt ending between two points recomputes from the nearer one. Smaller recomputes less, writes more. Refused with `MAX_CACHE_DISK` at zero (the restore points *are* SSD cache files) |
| `CACHE_DIR` | engine `~/Library/Caches/Splash/prefix-cache` | where `PERSISTENT_CACHE` keeps its files (`~` works). One directory is one prefix-cache namespace, so a directory of its own is how a run gets a cache nothing else shares — and the shared root's `MAX_CACHE_DISK` is what makes them evict each other. Needs `PERSISTENT_CACHE=1`; refused without it |
| `PLE_MEMORY` | engine `auto` | RAM row cache of the PLE n-gram table of a Flash-Next GGUF, e.g. `4G`; the rest streams from the SSD |
| `ACTIVATIONS` | engine `auto` | `auto` = 8-bit activations where the GPU doubles that (M5+); `bf16` for evaluations and bf16 parity. Not in `/status` |
| `VERIFY_ROWS` | engine `auto` | `all` makes greedy and seeded outputs repeat run to run; `auto` is faster. Not in `/status` |
| `tune.local` *(a file, not a var)* | `<repo checkout>/tune.local`, gitignored | **the per-box values**: one `NAME=value` per line for the engine knobs above, read *after* the environment — a non-empty export beats the file line for every knob: the export is this run's ask, the file the standing default beneath it. Not settable from it: the model selectors (their own files, their own format) and `HOST` / `ALLOWED_HOSTS` — who can reach this server is the environment's, so `HOST=127.0.0.1 splash-ctl up` always wins. To start without it once, move it aside (`mv tune.local tune.local.off`); there is no path override. `splash-ctl tuning` prints what is in effect; `splash-ctl help` has the format |

## Remote access (tailnet)

The server binds `0.0.0.0` by default, so other tailnet machines can call it
directly. Every route but `/health` and `/ready` requires the per-port API
key, so tailnet exposure is safe:

```sh
splash-ctl key               # the key the client must send (bearer token)
```

On the other Mac, point whatever client you use at `http://<this-box-tailnet-ip>:8100/v1`
with that key. If the client connects by tailscale **name** instead of IP,
allow that name here first: `ALLOWED_HOSTS=<tailnet-name> splash-up`. To go
local again: `HOST=127.0.0.1 splash-ctl up`.

## Layout & state

| Path | What |
| --- | --- |
| `~/Library/Logs/splash/serve-<port>.log` | server output |
| `~/Library/Logs/splash/serve-<port>.pid` | pid, written by `up`, removed by `stop` |
| `~/Library/Logs/splash/serve-<port>.webui.log` / `.webui.pid` | telemetry page (port + 1): launched best-effort by `up`, survives `stop`, killed by `splash-ctl webui stop` |
| `~/Library/Application Support/Splash/api-keys/<port>` | per-port API key (generated once, `splash-ctl key`) |
| `~/Library/Application Support/Splash/runtime/serve-<port>.lock` | the model the last `splash-ctl up` asked for — `splash-up` asks the live engine's `/status` first and reads this only when nothing answers, because nothing re-writes the lock when the engine changes what it holds |
| `~/.pi/agent/models.json` | the `Splash` provider entry and its ONE model row: `splash-up` keeps the row's `id` on what it serves and writes nothing else — sampling stays yours (first edit keeps a `.bak`) |
| `~/.tools/splash/` | splash-m1 program tree (M2 boxes only; `SPLASH_M1_HOME`) |

## Repo contents

- `cache.md` — the persistent cache's behavior — read before debugging any cold resume
- `setup.sh` — one-shot install / update (engine + scripts) for a fresh Mac
- `splash-ctl` — server control: up / model / status / stop / restart / logs / key
- `splash-up` — the everyday launcher: server + models.json; execs pi only when
  it is given arguments
- `splash-tel` — live /status + /metrics dashboard
- `splash-webui` — loopback-only telemetry page (port + 1): the same fields
  as `splash-tel` plus sparklines, a log tail, and Stop/Restart buttons
- `pull_qwen4.py` — resumable, sha256-verified HF quant pull into the cache
  splash reads (`--list`, `--repo`); stdlib only
- `migrate-splash-home.sh` — one-off, superseded by `setup.sh`: moved the
  splash-m1 program tree to `~/.tools/splash`
