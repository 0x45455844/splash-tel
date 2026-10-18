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
splash-tel               # live dashboard: prefill/decode tok/s, memory, KV
splash-tel --once        # single snapshot
splash-tel --prometheus  # raw /metrics
```

`splash-up` without `MODEL` in the environment asks on a tty:

1. `huihui-ai/Huihui-Qwen3.8-27B-abliterated-GGUF:UD-Q6_K_XL` (default, uncensored)
2. `unsloth/Qwen3.8-27B-GGUF:UD-Q6_K_XL` (stock)
3. or paste any `owner/repo[:variant]` HF id

The first `up` downloads the model + DFlash 2 draft and can take a while;
`splash-ctl up` waits up to 15 minutes. The server outlives the terminal
that started it — manage it with `splash-ctl`, not the terminal.

## Tuning (env vars, understood by splash-ctl / passed through splash-up)

| Var | Default here | Meaning |
| --- | --- | --- |
| `MODEL` | abliterated Q6_K_XL | HF repo id `owner/repo[:variant]` |
| `PORT` | 8100 | server port |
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

## Layout & state

| Path | What |
| --- | --- |
| `~/Library/Logs/splash/serve-<port>.log` | server output |
| `~/Library/Logs/splash/serve-<port>.pid` | pid, written by `up`, removed by `stop` |
| `~/Library/Application Support/Splash/api-keys/<port>` | per-port API key (generated once, `splash-ctl key`) |
| `~/Library/Application Support/Splash/runtime/serve-<port>.lock` | which model the live server serves (`splash-up` checks this before reusing a running server) |
| `~/.pi/agent/models.json` | the `Splash:<port>` provider entry + per-model samplingParams, maintained by `splash-up` (first edit keeps a `.bak`) |
| `~/.tools/splash/` | splash-m1 program tree (M2 boxes only; `SPLASH_M1_HOME`) |

`status`/`stop` do not trust the pid file alone: the port listener is the
ground truth, so an orphaned server from a crashed terminal is still
manageable.

## Repo contents

- `setup.sh` — one-shot install / update (engine + scripts) for a fresh Mac
- `splash-ctl` — server control: up / status / stop / restart / logs / key
- `splash-up` — the everyday launcher: server + models.json + `exec pi`
- `splash-tel` — live /status + /metrics dashboard
- `migrate-splash-home.sh` — one-off (2025-10-15): moved the splash-m1
  program tree from `~/Library/Application Support/Splash-M1` to
  `~/.tools/splash`; history, superseded by `setup.sh`
