# rsi-env

Tools for turning code repositories into verified coding-agent tasks and environments,
on a single machine with local Docker and a self-hosted model endpoint.

Generation is done by [Repo2RLEnv](https://github.com/huggingface/Repo2RLEnv); tasks run
under [Harbor](https://github.com/harbor-framework/harbor). This repository adds the parts
needed to run them on one box and to check the generated tasks locally.

Status: early. Only the phase 0 probe exists.

## Phase 0 — probe the server

Checks that the server can install the tools, reach the model API from the host, and
reach it from inside a container. Re-runnable; ends with a one-screen summary.

```bash
git clone https://github.com/fatu/rsi-env.git && cd rsi-env   # later: git pull
export RSI_OPENAI_BASE_URL=...      # OpenAI-compatible endpoint, including /v1
export RSI_OPENAI_MODEL=...
export RSI_ANTHROPIC_BASE_URL=...   # Anthropic-compatible endpoint, without /v1
export RSI_ANTHROPIC_MODEL=...
bash scripts/phase0_probe.sh
```

Requirements: Docker, `curl`, [`uv`](https://docs.astral.sh/uv/), and the GitHub CLI
(`gh auth login`) for PR mining.

### Settings

All settings are environment variables. Endpoint URLs and keys are never printed; the
summary shows only whether each is set.

| Variable | Default | Meaning |
|---|---|---|
| `RSI_OPENAI_BASE_URL` | unset | OpenAI-compatible endpoint, including `/v1` |
| `RSI_OPENAI_MODEL` | unset | Model name for that endpoint |
| `RSI_OPENAI_API_KEY` | unset | Key, if the endpoint needs one |
| `RSI_ANTHROPIC_BASE_URL` | unset | Anthropic-compatible endpoint, without `/v1` |
| `RSI_ANTHROPIC_MODEL` | unset | Model name for that endpoint |
| `RSI_ANTHROPIC_API_KEY` | unset | Key, if the endpoint needs one |
| `RSI_REPO2RLENV_VERSION` | `0.9.7` | Pinned Repo2RLEnv version |
| `RSI_HARBOR_VERSION` | `0.26.0` | Pinned Harbor version |
| `RSI_VENV_DIR` | `~/.rsi-env/venv` | Where the tools are installed |
| `RSI_LOG_DIR` | `~/.rsi-env/logs` | Full logs |
| `RSI_MIN_FREE_GB` | `60` | Disk-free threshold for the `disk free` check |
| `RSI_PROBE_TIMEOUT` | `60` | Seconds allowed per model request |
| `RSI_PROBE_IMAGE` | `curlimages/curl:8.11.1` | Image used for in-container requests |

A check that cannot run because a setting is missing is reported as `SKIP`, not `PASS`.
The script exits non-zero if any check fails.
