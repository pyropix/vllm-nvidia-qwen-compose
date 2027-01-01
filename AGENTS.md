# vLLM

Serves Qwen3.x and Qwen4 models (see `models.json`) via `docker-compose.yml` on NVIDIA GB10 (sm_121a).
OpenAI-compatible API: `http://localhost:8000`. Quickstart: `README.md`; launch flags per model: `docker-compose.yml` (details: `docs/profiles.md`).

## Workflow

- `./vllm-serve.sh` — select/download/start/stop vLLM (run with no args for a menu, or see `--help`)
- `./setup-cli.sh` — install/manage the `hf` and pi CLIs and `jq`
- `./tests/run.sh` — test `vllm-serve.sh` and `setup-cli.sh` against a fake HF cache and stub `docker`/`hf`/`curl`/`pi` (needs `jq`)

## Git

- Conventional commits: `type(scope): description` (feat, fix, chore, docs, refactor, test, perf)
- Do NOT add an author to commit messages
- Work on each issue in its own worktree; the main checkout may be in use by another session.

## Agent skills

### Issue tracker

Issues live in GitHub Issues (`pyropix/vllm-nvidia-qwen-compose`, via the `gh` CLI). See `docs/agents/issue-tracker.md`.

### Triage labels

Default five-label vocabulary (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `CONTEXT.md` + `docs/adr/` at the repo root. See `docs/agents/domain.md`.
