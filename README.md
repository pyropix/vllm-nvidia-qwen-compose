# vLLM NVidia Qwen Compose

Runs Qwen3.x and Qwen4 models as an OpenAI-compatible inference server with [vLLM](https://github.com/vllm-project/vllm) on DGX Spark (NVIDIA GPU, ARM64/aarch64). `./vllm-serve.sh` downloads the selected model variant from Hugging Face and serves it on the local GPU.

## Prerequisites

- Docker Engine 28 or later with the NVIDIA Container Toolkit configured
- An NVIDIA GPU. The project is tested on the GB10 DGX Spark platform.
- A Hugging Face account with access to the model
- The Hugging Face CLI (`hf`), installed and authenticated (see below)

## Setup

1. Copy `.env.vllm.example` to `.env.vllm` and set your `HF_TOKEN` so the script can download model weights.
2. Install the Hugging Face CLI. Run `./setup-cli.sh` without arguments for an interactive menu.

   ```bash
   ./setup-cli.sh hf-install
   ```

   You log in later, when `./vllm-serve.sh download` runs `hf auth login`.
3. Pick a model variant and start the server. Run `./vllm-serve.sh` without arguments for an interactive menu.

   ```bash
   ./vllm-serve.sh select    # pick the model variant
   ./vllm-serve.sh download  # download model weights
   ./vllm-serve.sh start     # pull image and start the container
   ```

## Configuration

`docker-compose.yml` holds the service configuration. Each `MODEL_ID` in `models.json` has its own compose service and profile, prefixed `vllm-`. [docs/profiles.md](docs/profiles.md) lists the launch flags and per-model differences. The server listens on port `8000` and serves an OpenAI-compatible API.

Only this machine can reach the API, and the vLLM containers can't reach the host, your network or the internet ([ADR 0007](docs/adr/0007-isolate-gateway-and-vllm.md)). To use it from another machine, open an SSH tunnel there: `ssh -L 8000:localhost:8000 <host>`. Because vLLM has no internet access, send images in a request as base64 data instead of a URL. pi is not isolated: it runs directly on this machine as your user, with access to your files and keys.

```bash
curl http://localhost:8000/v1/models
```

```bash
curl http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "model": "nvidia/Qwen3.8-27B-NVFP4",
    "messages": [{"role": "user", "content": "Hello!"}],
    "max_tokens": 64
  }'
```

`./vllm-serve.sh stop` and `logs` act on the running model, even if you have selected another one since.

`./vllm-serve.sh pi` starts the pi agent against the local server. You can also run `pi --model ${MODEL_ID}` directly.

## Models

[`models.json`](models.json) defines the models that `./vllm-serve.sh select` offers, one entry per `id`. Each entry has:

- `service`, the compose service name.
- `context`, the context window in tokens.
- Optional `variants`, a list of `{"name", "service"}` objects. Each variant is a separate service for the same model.
- An optional `draft` model for speculative decoding.
- An optional `thinkingLevelMap`, for a model that rejects some thinking levels; pi and the Hermes gateway use it (see [docs/profiles.md](docs/profiles.md)).

`select` writes `MODEL_ID`, `MODEL_VARIANT`, `DRAFT_MODEL_ID` and `MAX_MODEL_LEN` to `.env.vllm`. Compose passes `MAX_MODEL_LEN` as `--max-model-len`, and the pi extension reads `context` for its `contextWindow` and passes `thinkingLevelMap` on to pi. `download` also fetches the draft model. The script needs `jq` to read `models.json`.

To add a model or variant, add an entry with its `service` and `context` to `models.json`, and add a matching service and profile to `docker-compose.yml`.

| Variant                      | Hugging Face                                                                          | Notes                                              |
| ---------------------------- | ------------------------------------------------------------------------------------- | -------------------------------------------------- |
| **Qwen3.6** 35B-A3B (nvidia) | [nvidia/Qwen3.6-35B-A3B-NVFP4](https://huggingface.co/nvidia/Qwen3.6-35B-A3B-NVFP4)   | triton speculative backend, `--async-scheduling`   |
| **Qwen3.6** 27B (nvidia)     | [nvidia/Qwen3.6-27B-NVFP4](https://huggingface.co/nvidia/Qwen3.6-27B-NVFP4)           | `marlin` MoE backend, `qwen3_coder` tool parser    |
| **Qwen3.8** 27B (nvidia)     | [nvidia/Qwen3.8-27B-NVFP4](https://huggingface.co/nvidia/Qwen3.8-27B-NVFP4)           | DFlash2 speculative decoding                       |
| **Qwen3.8** 27B (nvidia, `:instanttensor`) | [nvidia/Qwen3.8-27B-NVFP4](https://huggingface.co/nvidia/Qwen3.8-27B-NVFP4) | same as above on `eugr/spark-vllm`, `instanttensor` loader |
| **Qwen3.8** 27B (unsloth)    | [unsloth/Qwen3.8-27B-NVFP4](https://huggingface.co/unsloth/Qwen3.8-27B-NVFP4)         | DSpark speculative decoding, YaRN context extension    |
| **Qwen4** 35B-A3B (nvidia)   | [nvidia/Qwen4-35B-A3B-NVFP4](https://huggingface.co/nvidia/Qwen4-35B-A3B-NVFP4)       | built-in MTP, pinned `eugr/spark-vllm` image |

### Start times

How long it took from `start` until the model answered, with the weights and the image already downloaded. Each value is a single measurement on a DGX Spark (2027-01-02), so treat it as an estimate.

| Service                          | First start | Later starts |
| -------------------------------- | ----------- | ------------ |
| Qwen3.6 35B-A3B (nvidia)         | –           | 1.5–2 min    |
| Qwen3.6 27B (nvidia)             | –           | 1.5 min      |
| Qwen3.8 27B (nvidia)             | **16 min**  | 1.5 min      |
| Qwen3.8 27B (nvidia, `:instanttensor`) | **17 min** | 1.5–2 min |
| Qwen3.8 27B (unsloth)            | –           | 2 min        |
| Qwen4 35B-A3B (nvidia)           | –           | 1.5 min      |

On a slow first start, vLLM tunes its GPU kernels and saves the result in `~/.cache/flashinfer`. It isn't stuck: `./vllm-serve.sh logs` shows the progress as `Tuning fp4_gemm`. An update of the image may cause this again. "–" means not measured, because saved results from earlier runs may have been in use; the first start can take longer.

[docs/profiles.md](docs/profiles.md#qwen4-35b-a3b) covers the Qwen4 service's pinned image, memory budget and the limits of its published benchmarks.

## Hermes gateway

Optionally, a [Hermes Agent](https://github.com/NousResearch/hermes-agent) gateway runs alongside the model, so that Hermes Desktop on another machine can use it. It is off by default.

> [!WARNING]
> Use it only on a network you trust, and never forward its port to the internet. The connection is unencrypted HTTP. Docker opens the port itself, so `ufw` rules don't apply to it. Anyone who signs in can run agent commands and read the API keys stored in Hermes. The commands run inside the gateway's container and can reach only the model and what you allow under **Internet access** below.

```bash
./vllm-serve.sh hermes on    # starts right away if a model is running
./vllm-serve.sh status       # shows the gateway's state and URL
```

The first `hermes on` prints a user name and password once and stores them in `.env.hermes`. In Hermes Desktop, open **Settings → Machines → Add connection → Remote machine**, enter the URL from `status` (`http://<host>:9120`), choose **Sign in** and use them.

- **Model:** the served model is always the default, with reasoning effort `high`. You can add other providers in Hermes once their domains are allowed, but not save a different default model. Switching models restarts the gateway, which interrupts a task in progress.
- **Start and stop:** `start` also starts the gateway. `stop` keeps it running, so you can still read your sessions. `stop --all` and `hermes off` remove the container. `hermes logs` follows its logs.
- **Internet access:** none at first, so web search, package installs and other model providers fail. To allow a domain, add it to `hermes-proxy/allowlist` and run `hermes on` again. Only HTTPS works. `hermes logs` shows refused domains as `TCP_DENIED`. Add as few as possible: a web page or file can trick the agent into sending your data to any allowed domain that accepts uploads, such as `github.com`. A domain behind a shared CDN, such as Cloudflare, also opens other sites on that CDN ([#84](https://github.com/pyropix/vllm-nvidia-qwen-compose/issues/84)).
- **Data:** sessions, settings and API keys are in `~/.hermes-vllm`, separate from a Hermes install in `~/.hermes`. Nothing here deletes them.
- **Change the password:** edit `.env.hermes` (put a value with special characters in single quotes), then run `hermes on` again. This signs everyone out.
- **Upgrade:** the image version is pinned in `docker-compose.yml`. Stop the gateway with `hermes off` and back up `~/.hermes-vllm` before changing it, because a new version may convert the data. Then run `hermes on`.

[ADR 0006](docs/adr/0006-hermes-managed-config-generated.md) explains how the gateway gets its model settings, and [ADR 0007](docs/adr/0007-isolate-gateway-and-vllm.md) how it is isolated.

## Observability

`docker-compose.yml` starts `prometheus` and `grafana` with every vLLM profile. The setup follows vLLM's [Prometheus/Grafana example](https://github.com/vllm-project/vllm/tree/main/examples/observability/prometheus_grafana).

- Prometheus runs at `http://localhost:9090` and scrapes vLLM's `/metrics`.
- Grafana runs at `http://localhost:3000` with the default login `admin`/`admin`. It loads its dashboards from `monitoring/`, so you don't need to set anything up. Change the password under **Profile → Change password**.

Both accept connections from this machine only. To view Grafana from another machine, open an SSH tunnel there: `ssh -L 3000:localhost:3000 <host>`.

The Docker volumes `vllm-prometheus-data` and `vllm-grafana-data` hold the metrics history. Prometheus keeps 15 days, up to 2 GB. The history survives `./vllm-serve.sh stop`, model switches and restarts. `stop` leaves Prometheus and Grafana running, so you can still browse a finished Run. `stop --all` stops them too, along with the Hermes gateway.

Every `start` begins a new Run. Its `run` label holds the start time, Model ID and Variant. The dashboards have a Run selector, so you can overlay Runs to compare them. `./vllm-serve.sh reset-metrics` deletes all history.

## License

MIT License, Copyright (c) 2026 M. R. Hartmann
