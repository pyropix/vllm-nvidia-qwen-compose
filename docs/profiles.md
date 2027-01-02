# Compose profiles and launch flags

Each `id` in `models.json` names its compose service and profile in its `service` field, for example `vllm-nv-qwen3.6-27B-NVFP4`, `vllm-nv-qwen3.8-27B-NVFP4` or `vllm-us-qwen3.8-27B-NVFP4`. Names must start with `vllm-` and exist in `docker-compose.yml`.

An `id` can list `variants`. Each variant is an object `{"name": "...", "service": "..."}` with its own service name, for example `vllm-nv-qwen3.8-27B-NVFP4-instanttensor`. `select` stores the variant name as `MODEL_VARIANT` in `.env.vllm`. The script looks up service names in the registry and never derives them (ADR-0002).

`select` also stores two more registry fields in `.env.vllm`:

- An optional `draft` becomes `DRAFT_MODEL_ID`. The speculative-decoding services interpolate it into `--speculative-config`.
- `context` becomes `MAX_MODEL_LEN`. Every service interpolates it into `--max-model-len`.

An `id` can also have an optional `thinkingLevelMap`, which the pi provider and the [Hermes gateway](../README.md#hermes-gateway) read. It maps pi's thinking levels to the `reasoning_effort` value to send, and `null` hides a level. Without it, pi uses its defaults. The gateway only offers the levels the map allows. `settings/.pi/agent/models.json` holds a copy of each map, and the tests check that the copy matches.

`./vllm-serve.sh` maps `MODEL_ID` to the matching service and profile. A manual `docker compose` call needs `--profile <service-name>`.

Compose declares `MAX_MODEL_LEN` as required (`${MAX_MODEL_LEN:?...}`). If it is unset or empty, for example because `.env.vllm` is missing or stale, a manual `docker compose` call fails at once with "run ./vllm-serve.sh select". vLLM never receives an empty `--max-model-len`. Compose checks every service, including inactive profiles, so the check applies to every manual command (`ps`, `down` and others), not only `up`. `./vllm-serve.sh` supplies a placeholder for its non-serving commands `stop` and `status`. `start` and `download` have their own guard.

## Shared settings

`x-defaults` in `docker-compose.yml` sets the image, volumes, env file, GPU access and the environment variables `CUTE_DSL_ARCH=sm_121a`, `FLASHINFER_DISABLE_VERSION_CHECK=1` and `VLLM_MARLIN_USE_ATOMIC_ADD=1`. A service with its own `environment` replaces that map, so it merges the variables back with `<<: *default-env`.

Launch flags are set in each service's `command`, so they are shared only by convention:

- All services except [Qwen4-35B-A3B](#qwen4-35b-a3b) pass `--enable-chunked-prefill --enable-prefix-caching`.
- The Qwen3.6 services and the nvidia Qwen3.8 service (without variant) use `--load-format fastsafetensors`.
- The Qwen3.6 services use a `--speculative-config` with MTP, 3 tokens and `moe_backend: triton`.
- The Qwen3.6 services set `--override-generation-config` with the model's recommended sampling defaults `temperature 0.6`, `top_p 0.95`, `top_k 20` and `min_p 0.0`.

The Qwen3.6 services also pass the mounted custom chat template with `--chat-template` (see [Chat template fix](#chat-template-fix)) and `--default-chat-template-kwargs '{"enable_thinking": false, "enable_tool_call": true, "enable_tool_call_streaming": true}'`.

## Per-model differences

- **35B-A3B** uses `--kv-cache-dtype fp8 --attention-backend flashinfer --tool-call-parser qwen3_xml --moe-backend marlin --async-scheduling`.
- **27B** uses `--moe-backend marlin --kv-cache-dtype auto --tool-call-parser qwen3_coder --reasoning-parser qwen3`.
- **Qwen3.8-27B** (nvidia) uses DFlash2 speculative decoding with `--kv-cache-dtype fp8 --async-scheduling --tool-call-parser qwen3_xml --reasoning-parser qwen3`. Its `--speculative-config` sets the draft model `z-lab/Qwen3.8-27B-DFlash2`, 8 tokens and draft TP 1. The context window comes from the registry. The configuration follows the `qwen3.8-27b-nvfp4-dflash2` recipe from spark-vllm-docker (solo, TP=1).
- **Qwen3.8-27B** (nvidia, `instanttensor` variant) has the same configuration with three changes. It runs on `eugr/spark-vllm:latest`, the spark-vllm-docker image, which ships `instanttensor` and a UMA memory-accounting patch. It uses `--load-format instanttensor`. Its command starts with `vllm serve` because that image has no `vllm serve` entrypoint. Select it with the `instanttensor` entry under `nvidia/Qwen3.8-27B-NVFP4` in `models.json`.
- **Qwen3.8-27B** (unsloth) uses `--tool-call-parser qwen3_coder --reasoning-parser qwen3` and DSpark speculative decoding. Its `--speculative-config` sets the draft model `Doopeworld/Qwen3.8-27B-DSpark-vLLM`, 7 tokens and probabilistic draft sampling. It extends the context with YaRN through `--hf-overrides`, the registry `context` as `--max-model-len` and `VLLM_ALLOW_LONG_MAX_MODEL_LEN=1`.

### Qwen4-35B-A3B

The `vllm-nv-qwen4-35B-A3B-NVFP4` service serves `nvidia/Qwen4-35B-A3B-NVFP4`. The flags are based on a standalone launch script that served another checkpoint. Unlike that script, the service uses `0.55` instead of `0.8` for GPU memory utilization, the registry context window instead of `--max-model-len auto`, and a nightly image tag that can be pulled.

- **Image:** pinned to `eugr/spark-vllm:nightly-20270101`, so that Runs don't differ because the image changed. It has no `vllm serve` entrypoint, so the command starts with `vllm serve`.
- **Flags:** `--load-format instanttensor --kv-cache-dtype fp8 --max-num-seqs 4 --max-num-batched-tokens 4096`, `--tokenizer-mode`, `--reasoning-parser` and `--tool-call-parser` all `qwen4`, and `--compilation-config` with `cudagraph_mode` `FULL_AND_PIECEWISE`. Speculation uses the model's built-in MTP layer with 3 tokens, so there is no Draft model. Unlike the other services, it does not pass `--enable-chunked-prefill` or `--enable-prefix-caching`, and its MTP config sets no `moe_backend`.
- **Defaults:** no sampling override, chat-template arguments or custom chat template, so the model's own defaults apply.
- **Thinking levels:** the Service accepts only `low`, `high` and `xhigh` as `reasoning_effort`, plus `none` to turn thinking off (its error message calls this `off`, which the API rejects). pi's default level `medium` therefore fails with a 400, so the registry's `thinkingLevelMap` sends `none` for `off` and hides `minimal` and `medium`. pi raises a hidden level to the next one, so `minimal` runs as `low` and `medium` runs as `high`.
- **Frontend:** `VLLM_USE_RUST_FRONTEND=0` is carried over from the launch script.
- **Memory budget:** `--gpu-memory-utilization 0.55` is about 67 GiB of 121 GiB. The n-gram table (about 19 GiB, estimated from file sizes) is offloaded to CPU memory. On a DGX Spark, `free -g` showed 45 of 121 GiB available with the service ready and idle after a few short requests (8 GiB used before the start), which should leave room to run the Hermes agent in parallel. This was not measured under load. Run only the agent and point it at this service, not a second vLLM.
- **Benchmarks:** NVIDIA's model card reports scores at or near the BF16 base model. They were measured on four GB300 GPUs with a BF16 KV cache and no MTP, so they don't describe this setup.

## Chat template fix

`fix-qwen3.6-chat-template/chat_template.jinja` is a custom chat template. Compose mounts it read-only into every vLLM container at `/root/chat_template.jinja`, and the Qwen3.6 services pass it with `--chat-template`. It fixes a bug in the stock Qwen3.6 template in reasoning mode.

## Network

| Network | Members | Way out |
| --- | --- | --- |
| `internal` | vLLM, `relay`, `hermes-gateway` | none |
| `metrics` | vLLM, `prometheus` | none |
| `hermes` | `hermes-gateway`, `hermes-relay`, `hermes-proxy` | none |
| `monitoring` | `prometheus`, `grafana` | internet |
| `edge` | `relay`, `hermes-relay`, `hermes-proxy` | internet |

- The networks without a way out have no route to the host, the LAN or the internet (ADR 0007). Every vLLM service has the alias `vllm`.
- `relay` (HAProxy) publishes vLLM on `127.0.0.1:8000`. It has no `profiles:`, so it starts with every vLLM profile.
- `hermes-relay` publishes the Hermes gateway on port 9120, and `hermes-proxy` (Squid) is its only way to the internet. Both have the `hermes-gateway` profile, like the gateway.
- Compose doesn't notice a changed file in `relay/` or `hermes-proxy/squid.conf`. Run `docker restart` on the container after editing one.
- `HF_HUB_OFFLINE=1` keeps vLLM on the downloaded revision and from trying to reach Hugging Face. In offline mode vLLM replaces the Model ID with the local snapshot path, so every service also passes `--served-model-name ${MODEL_ID}`. Without it, clients and the `model_name` label in the metrics, which the Grafana dashboards filter on, would get that path.

## Observability details

The `prometheus` and `grafana` services have no `profiles:`, so they start with every vLLM profile. Both are published on `127.0.0.1` only.

- Prometheus scrapes `vllm:8000/metrics`, configured in `monitoring/prometheus.yaml`. The target comes from `monitoring/targets/vllm.json` (`file_sd`, gitignored). `vllm-serve.sh start` rewrites this file for every Run with the labels `model_id`, `variant`, `run_start` and `run`. The `run` label has the form `<yyyymmdd-hhmm> <Model ID>[:<variant>]`, with the start time first so the newest Run sorts first. `stop` removes the file. Prometheus does not scrape a container started with plain `docker compose`, because that bypasses the script.
- Prometheus keeps history in the named volume `vllm-prometheus-data` (`/prometheus`) for 15 days or 2 GB, whichever comes first (`--storage.tsdb.retention.time=15d`, `--storage.tsdb.retention.size=2GB`). Grafana keeps annotations, snapshots and preferences in `vllm-grafana-data` (`/var/lib/grafana`). Only `./vllm-serve.sh reset-metrics` or `docker compose down -v` deletes them. `reset-metrics` refuses while vLLM runs and asks for confirmation unless you pass `--yes`.
- Grafana provisions the Prometheus datasource and three dashboards in the `vLLM` folder from `monitoring/grafana/provisioning/` and `monitoring/grafana/dashboards/`:
  - `vllm.json` is the main dashboard from the [prometheus_grafana example](https://github.com/vllm-project/vllm/tree/main/examples/observability/prometheus_grafana).
  - `performance_statistics.json` shows latency and throughput, and `query_statistics.json` shows request and query statistics. Both come from the [dashboards/grafana example](https://github.com/vllm-project/vllm/tree/main/examples/observability/dashboards/grafana).
- Each dashboard has a multi-select `Run` variable. Every query filters on `run=~"$run"` and keeps `run` in its aggregations, so selecting several Runs overlays them as separate series. Grafana does not save provisioned dashboards from the UI. Edit the JSON under `monitoring/grafana/dashboards/` instead.
