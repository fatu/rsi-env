# rsi-env

Tools for turning code repositories into verified coding-agent tasks and environments,
on a single machine with local Docker and an internal model endpoint (a self-hosted
server or a company gateway; OpenAI or Anthropic API format).

Generation is done by [Repo2RLEnv](https://github.com/huggingface/Repo2RLEnv); tasks run
under [Harbor](https://github.com/harbor-framework/harbor). This repository adds the parts
needed to run them on one box and to check the generated tasks locally.

Status: early. Phase 0 (probe) and phase 1 (baseline) scripts exist; phase 1 has not
been run on a real server yet.

## Phase 0 — probe the server

Checks that the server can install the tools, reach the model API from the host, and
reach it from inside a container. Re-runnable; ends with a one-screen summary.

```bash
git clone https://github.com/fatu/rsi-env.git && cd rsi-env   # later: git pull
export RSI_OPENAI_BASE_URL=...      # the URL that /chat/completions is appended to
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
| `RSI_OPENAI_BASE_URL` | unset | OpenAI-format base: requests go to `<base>/chat/completions`. Usually ends in `/v1`; some gateways have no `/v1` |
| `RSI_OPENAI_MODEL` | unset | Model name for that endpoint |
| `RSI_OPENAI_API_KEY` | unset | Key, if the endpoint needs one |
| `RSI_ANTHROPIC_BASE_URL` | unset | Anthropic-format base: requests go to `<base>/v1/messages` |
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

## Phase 1 — baseline on public repositories

Runs Repo2RLEnv's two stable pipelines (`pr_runtime`, `commit_runtime`) unchanged on
public repositories, then runs the two controls on every generated task: the reference
solution should score 1 and a no-op agent should score 0. The output is the yield and
the reasons candidates were dropped, on this machine with this model.

```bash
git pull
bash scripts/phase1_baseline.sh            # same RSI_* variables as phase 0
RSI_P1_DRY_RUN=1 bash scripts/phase1_baseline.sh   # print the commands only
```

It uses the Anthropic-format endpoint when `RSI_ANTHROPIC_*` is set, otherwise the
OpenAI-format one; `RSI_P1_LLM_API=openai|anthropic` forces one. The spend cap relies on
the model client knowing the model's price; the summary prints the cost it estimated, and
`$0.0` there after a real run means the cap was not in effect.
Building a repository's environment is the hard part for the model, so use the strongest
model the endpoint offers. Finished steps are not repeated on a
re-run. Expect a long run: building each repository's environment takes many model calls.

| Variable | Default | Meaning |
|---|---|---|
| `RSI_P1_LLM_API` | `auto` | `openai`, `anthropic`, or `auto` (Anthropic format if set, else OpenAI) |
| `RSI_P1_MODEL` | `claude-sonnet-5-5` | Model used for generation (environment build and problem statements). Set to an empty string to use `RSI_ANTHROPIC_MODEL` / `RSI_OPENAI_MODEL` |
| `RSI_P1_REPOS` | `pallets/click encode/httpx` | Space-separated `owner/name` list |
| `RSI_P1_PIPELINES` | `pr_runtime commit_runtime` | Pipelines to run for each repository |
| `RSI_P1_LIMIT` | `30` | Candidates (PRs or commits) examined per run |
| `RSI_P1_SINCE_DAYS` | `180` | Only candidates newer than this many days |
| `RSI_P1_FRESH_STAGES` | `auto` | `pr_runtime` validation in fresh containers; `auto` uses it when the installed version supports it |
| `RSI_P1_GEN_TIMEOUT_MIN` | `120` | Time allowed for one repository and pipeline |
| `RSI_P1_MAX_SPEND_USD` | `200` | Repo2RLEnv spend cap for each generate call (one repository and pipeline); `0` means no cap |
| `RSI_P1_CONTROLS` | `1` | `0` skips the oracle and no-op runs |
| `RSI_P1_CONCURRENCY` | `4` | Parallel control trials |
| `RSI_P1_FORCE` | `0` | `1` discards earlier results and redoes everything |
| `RSI_P1_RUN_DIR` | `~/.rsi-env/runs/phase1` | Logs, tasks, control results, environment cache |
| `RSI_MIN_FREE_GB` | `60` | The run stops before a step when free disk is below this |
