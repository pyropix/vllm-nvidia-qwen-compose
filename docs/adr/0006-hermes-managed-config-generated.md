# Hermes gateway: managed config generated from the Model registry

When it starts the Hermes gateway, `vllm-serve.sh` writes a Hermes managed config: the default model, its Context window and reasoning levels, the vLLM address, and the listener Hermes Desktop connects to. The values come from the Model registry and `VLLM_ADDR`, whose host is replaced by vLLM's name on the internal network (ADR 0007). Hermes gives this file precedence over its own `config.yaml`, key by key, so the default model always follows the served Model ID and every other setting stays with the user.

ADR 0003 decided against generating the vLLM address for a handful of fixed literals. This file differs: its content changes with every model switch, so it can't be a checked-in literal. It is written at runtime, like the Prometheus scrape target, and not checked in.

## Considered options

- Edit Hermes' own `config.yaml` on every start. Hermes and Hermes Desktop write that file too, so this risks overwriting the user's changes.
- Write the default once, at setup. It goes stale at the first model switch.
- A static managed config with `${VAR}` references. Hermes expands values but not keys, and per-model settings are keyed by Model ID.

## Consequences

- A different permanent default model can't be saved in Hermes. Switching within a session is still meant to work.
- A model switch recreates the gateway container, which interrupts a task in progress.
