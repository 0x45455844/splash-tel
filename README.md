# splash-tel

The Splash + pi toolchain for Apple silicon Macs: a local
[Qwen3.8-27B](https://huggingface.co/unsloth/Qwen3.8-27B-GGUF) server with
DFlash 2 speculative decoding, managed by three small scripts and wired
into `pi`.

Runs on:

- **M3 / M4 / M5 (macOS 26.4+)** — the native `splash` engine (brew tap),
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

`setup.sh` installs the scripts into `~/.local/bin`, then the engine for
this chip (brew tap on M3+, release installer on M2), checks PATH and `pi`,
and prints the next step. Idempotent — re-run after a `git pull`.

## Daily use

```sh
splash-up                # start the server if needed, wire pi to it, exec pi
splash-up CTX=128K       # same, at a 128K context limit
THINKING=high splash-up  # more thinking budget
splash-ctl status        # is the server up? (default port 8100)
splash-ctl stop          # graceful stop: SIGINT -> TERM -> KILL
splash-ctl restart       # stop + up
splash-ctl logs          # tail the serve log
splash-ctl key           # print the per-port API key
splash-ctl webui         # is the telemetry page up? (http://127.0.0.1:8101)
splash-ctl webui stop    # kill the telemetry page (next `up` relaunches it)
splash-tel               # live dashboard: prefill/decode tok/s, memory, KV
splash-tel --once        # single snapshot
splash-tel --prometheus  # raw /metrics
```

## Webui (telemetry page)

`splash-ctl up` launches **splash-webui** best-effort once the server is
ready: a dark, monospace, dependency-free page on `http://127.0.0.1:<port+1>`
(same telemetry as `splash-tel`, plus sparklines and a log tail), with
**Stop** and **Restart** buttons. Loopback-only, no auth — page-token auth is
the documented extension point if this Mac ever gains a second account.

- **No Start button.** Restart while DOWN is the de-facto start (it re-runs
  `splash-ctl restart`, which handles the down state).
- **Survives `splash-ctl stop`:** the page flips to DOWN with a last-seen
  timestamp and stays up until `splash-ctl webui stop` or reboot. There is
  no LaunchAgent — after a reboot the page is gone until the next `up`
  (connection refused is the accepted end state).
- **Env inheritance:** the webui inherits the environment of the launching
  `splash-ctl up`, so a Restart-from-page re-runs `up` with that env —
  `CTX=128K splash-up` followed by a page-restart keeps 128K. Intentional.
- **Port convention:** webui port = server port + 1, so two servers must run
  on ports that differ by **≥ 2** (8100 and 8101 collide: 8101 would be both
  server B and webui A).
- If the webui can't bind (port taken, …), `up` warns and continues — the
  server is the product, the webui is garnish.

`splash-up` without `MODEL` in the environment asks on a tty:

1. `huihui-ai/Huihui-Qwen3.8-27B-abliterated-GGUF:UD-Q6_K_XL` (default, uncensored)
2. `unsloth/Qwen3.8-27B-GGUF:UD-Q6_K_XL` (stock)
3. `peculiar-ragdoll/Nail-Qwen3.6-35B-A3B-GGUF:UD-Q6_K_XL` (MoE 35B, fastest decode; first start pulls a ~27 GB download)
4. or paste any `owner/repo[:variant]` HF id

The first `up` downloads the model + DFlash 2 draft and can take a while;
`splash-ctl up` waits up to 15 minutes. The server outlives the terminal
that started it — manage it with `splash-ctl`, not the terminal.

## Tuning (env vars, understood by splash-ctl / passed through splash-up)

| Var | Default here | Meaning |
| --- | --- | --- |
| `MODEL` | abliterated Q6_K_XL | HF repo id `owner/repo[:variant]`; on a tty the picker offers 1 = abliterated, 2 = stock, 3 = Nail 35B-A3B |
| `PORT` | 8100 | server port |
| `HOST` | 0.0.0.0 | bind address; `127.0.0.1` keeps the server local-only |
| `ALLOWED_HOSTS` | — | space-separated extra Host names to accept (`--allowed-host`), e.g. the tailscale node name; not needed for IP clients |
| `CTX` / `MAX_CONTEXT` | engine default | context limit, `128K` = 128·1024 tokens; `splash-up` restarts the server if the live limit differs |
| `SPLASH_CMD` | auto: `splash`, else `splash-m1` | engine launcher override |
| `DISABLE_ANE` | 1 | the M2 engine kept restarting itself without this |
| `PREFILL_BOUND_MS` | 500 | prefill chunk bound; display-stall aborts halve it further (engine default 2000) |
| `DECODE_SHARE` | 0 | alternate one GPU command each so the display never stalls during decode |
| `MAX_MEMORY` | auto | e.g. `96G` |
| `PREFILL_MODE` | engine default | `bounded` \| `full` |
| `IDLE_RELEASE` | engine default | e.g. `30m` |
| `KV_FORMAT` | engine default | `int8` \| `f16` |
| `REASONING_EFFORT` | engine default | `none`…`max` |
| `TEMPERATURE` / `TOP_P` / `TOP_K` / `MIN_P` / `PRESENCE_PENALTY` / `FREQUENCY_PENALTY` | 1.0 / 0.95 / engine defaults | sampling keys, written into pi's `models.json` by `splash-up` |
| `THINKING` | medium | pi thinking level |

Big-RAM note (128 GB): the engine sizes memory automatically; for the full
context window just `CTX=256K splash-up`, and pin model memory with
`MAX_MEMORY` if you ever need to.

## Remote access (tailnet)

The server binds `0.0.0.0` by default, so other tailnet machines can call it
directly. Every route but `/health` and `/ready` requires the per-port API
key, so tailnet exposure is safe:

```sh
splash-ctl key               # the key the client must send (bearer token)
```

On the other Mac, point whatever client you use (e.g. pi's `models.json`
provider `baseUrl` + `apiKey`) at `http://100.90.65.49:8100/v1` with that
key (this host's tailnet IP: `100.90.65.49` / `dykzei-macbook-23`). If the
client connects by tailscale **name** instead of IP, allow that name here
first: `ALLOWED_HOSTS=dykzei-macbook-23 splash-up`. To go local
again: `HOST=127.0.0.1 splash-ctl up`. The webui telemetry page always
stays bound to 127.0.0.1.

## Layout & state

| Path | What |
| --- | --- |
| `~/Library/Logs/splash/serve-<port>.log` | server output |
| `~/Library/Logs/splash/serve-<port>.pid` | pid, written by `up`, removed by `stop` |
| `~/Library/Logs/splash/serve-<port>.webui.log` / `.webui.pid` | telemetry page (port + 1): launched best-effort by `up`, survives `stop`, killed by `splash-ctl webui stop` |
| `~/Library/Application Support/Splash/api-keys/<port>` | per-port API key (generated once, `splash-ctl key`) |
| `~/Library/Application Support/Splash/runtime/serve-<port>.lock` | which model the live server serves (`splash-up` checks this before reusing a running server) |
| `~/.pi/agent/models.json` | the `Splash:<port>` provider entry + per-model samplingParams, maintained by `splash-up` (first edit keeps a `.bak`) |
| `~/.tools/splash/` | splash-m1 program tree (M2 boxes only; `SPLASH_M1_HOME`) |

`status`/`stop` do not trust the pid file alone: the port listener is the
ground truth, so an orphaned server from a crashed terminal is still
manageable. Same pattern for the webui's pid file.

## Repo contents

- `setup.sh` — one-shot install / update (engine + scripts) for a fresh Mac
- `splash-ctl` — server control: up / status / stop / restart / logs / key
- `splash-up` — the everyday launcher: server + models.json + `exec pi`
- `splash-tel` — live /status + /metrics dashboard
- `splash-webui` — loopback-only telemetry page (port + 1): the same fields
  as `splash-tel` plus sparklines, a log tail, and Stop/Restart buttons
- `migrate-splash-home.sh` — one-off (2025-10-15): moved the splash-m1
  program tree from `~/Library/Application Support/Splash-M1` to
  `~/.tools/splash`; history, superseded by `setup.sh`
