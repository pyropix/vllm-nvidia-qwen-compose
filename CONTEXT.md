# Context

## Glossary

**Model ID**: The Hugging Face repository identifier of the weights being served (e.g. `nvidia/Qwen3.8-27B-NVFP4`).

**Variant**: An alternative way of serving the same Model ID (e.g. `instanttensor`), listed under that Model ID in the Model registry. Each Variant has its own Service and shares its Model ID's Draft model.

**Service**: One docker-compose entry (and profile) that serves a Model ID, optionally for a Variant.

**Selection**: The Model ID, optionally with a Variant, chosen to be served next, written `MODEL_ID[:variant]`. The running Service can differ from it: a new Selection takes effect at the next start, while stopping and following logs act on the running Service.

**Hermes gateway**: The optional agent backend that runs alongside a Service, uses that Service's Model ID and Context window as its default model, and accepts Hermes Desktop connections. It is not itself a Service, because it serves no Model ID. It outlives a Run: without a running Service its sessions stay readable, but it cannot answer.

**Allowlist**: The internet domains the Hermes gateway may reach, chosen by the operator. It starts empty, and everything not on it is refused. It doesn't apply to a Service, which has no internet access at all.

**Draft model**: A separate Hugging Face repository (e.g. `z-lab/Qwen3.8-27B-DFlash2`) whose weights are served only to accelerate other Model IDs' Services through speculative decoding. A Draft model is never selected on its own and is not itself a Model ID that gets a Service. Several Model IDs may share the same Draft model. Not every Service has one (some rely on speculation built into the model).

**Download**: Fetching everything a Model ID needs to be served: its weights plus its Draft model, if it has one. The Draft model is mandatory, not optional. A Download belongs to a Model ID, not a Variant; all Variants of a Model ID share one Download. A Download is complete only when both the Model ID's weights and its Draft model are present; a Service must not start from an incomplete Download. A Draft model shared by several Model IDs is fetched once and serves all of them.

**Partial blob**: A file in a repository's `blobs/` directory of the local Hugging Face cache whose name ends in `.incomplete`, left by the hf CLI while it downloads that blob, or after that download was interrupted. Both naming forms count: `<blob>.incomplete` (older hf) and `<blob>.<uuid8>.incomplete` (hf 2.0.0). A partial blob of a blob the revision links to always makes the Download incomplete; one no link points to counts only when it is at least as new as `refs/main` (ADR 0004).

**Context window**: The maximum number of tokens (prompt plus output) a Service accepts for a Model ID, declared once per Model ID in the Model registry as `context`. All Variants of a Model ID share it. vLLM's `--max-model-len`, the pi provider's `contextWindow` and the Hermes gateway's default model all take their value from it; none holds a copy.

**Run**: One continuous stretch of serving a single Service, from its start to its stop. A Run is identified by its Model ID, Variant (if any) and start time. Runs are the unit of performance comparison: metrics are recorded per Run, so one Run can be compared against another (different Model IDs, different Variants of one Model ID, or the same Service started at different times). Metric history outlives a Run; it is discarded only by an explicit reset.

**Model registry**: The single list of selectable Model IDs, with each one's Service name, Context window, Variants (each with its own Service name), optional Draft model and optional thinking level map (pi's thinking levels to the `reasoning_effort` values the Service accepts). It is the only place the Model ID to Draft model pairing and the Context window are configured; other files only describe or read them.
