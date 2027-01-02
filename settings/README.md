# Pi agent example configuration

This directory contains an example configuration for the [Pi](https://pi.dev/) coding agent ([source on GitHub](https://github.com/earendil-works/pi)). It is set up to use the local vLLM server from this repository.

It belongs in the **home directory of a user**. Copy the `.pi` folder to `~`, so the files end up at:

```text
~/.pi/agent/settings.json   # default provider and model
~/.pi/agent/models.json     # vllm-qwen provider and its models
```

## Install

```bash
cp -r settings/.pi ~/
```

If `~/.pi` already exists, merge the files by hand instead so you don't overwrite your own settings.

## Files

- `settings.json` sets the default provider (`vllm-qwen`) and default model.
- `models.json` defines the `vllm-qwen` provider (OpenAI-compatible API at `http://localhost:8000/v1`) and the Qwen models it serves. It deliberately omits `contextWindow`: the context window lives in the repo's `models.json` and is supplied by the project extension in `.pi/extensions/pi-vllm-qwen`. If you use this file without that extension, add a `contextWindow` per model from the registry's `context`.

A model's `thinkingLevelMap` is a copy of the one in the repo's `models.json`. It keeps pi from sending a `reasoning_effort` that the server rejects. If you installed this example before the map was added and use pi without the extension, copy it into your `~/.pi/agent/models.json`.

Adjust `baseUrl` and the model list to match your setup. The server accepts connections from this machine only. When Pi runs inside a container, connect that container to the Compose network `internal` and use `http://vllm:8000/v1`.
