#!/usr/bin/env bash
# Phase 1 baseline: run Repo2RLEnv's stable pipelines unchanged on public
# repositories, then run the two controls (reference solution should score 1,
# a no-op agent should score 0). The point is to measure yield and failure
# reasons on this machine with this model, before writing any new code.
#
# Re-runnable: a finished generation or control job is not repeated. Remove
# its directory under the run dir to redo it, or set RSI_P1_FORCE=1.
#
# Run scripts/phase0_probe.sh first; this script uses the tools it installs.

set -u

# Non-interactive SSH sessions often lack the directory uv and gh install into.
export PATH="$HOME/.local/bin:$PATH"

REPOS="${RSI_P1_REPOS:-pallets/click encode/httpx}"
PIPELINES="${RSI_P1_PIPELINES:-pr_runtime commit_runtime}"
LIMIT="${RSI_P1_LIMIT:-30}"
SINCE_DAYS="${RSI_P1_SINCE_DAYS:-180}"
FRESH_STAGES="${RSI_P1_FRESH_STAGES:-auto}"     # pr_runtime only: auto | true | false
GEN_TIMEOUT_MIN="${RSI_P1_GEN_TIMEOUT_MIN:-120}" # per repo x pipeline
MAX_SPEND_USD="${RSI_P1_MAX_SPEND_USD:-200}"     # Repo2RLEnv spend cap per generate call; 0 = no cap
CONTROLS="${RSI_P1_CONTROLS:-1}"                 # 1 = run oracle and nop
CONCURRENCY="${RSI_P1_CONCURRENCY:-4}"
FORCE="${RSI_P1_FORCE:-0}"
DRY_RUN="${RSI_P1_DRY_RUN:-0}"                   # 1 = print commands only
MIN_FREE_GB="${RSI_MIN_FREE_GB:-60}"
VENV_DIR="${RSI_VENV_DIR:-$HOME/.rsi-env/venv}"
RUN_DIR="${RSI_P1_RUN_DIR:-$HOME/.rsi-env/runs/phase1}"

# Which API format generation uses: openai | anthropic | auto.
# auto prefers anthropic when it is configured: the spend cap only works when the model
# client knows the model's price, and it knows Claude models under the anthropic provider.
LLM_API="${RSI_P1_LLM_API:-auto}"
if [ "$LLM_API" = "auto" ]; then
  if [ -n "${RSI_ANTHROPIC_BASE_URL:-}" ] && [ -n "${RSI_ANTHROPIC_MODEL:-}" ]; then LLM_API="anthropic"; else LLM_API="openai"; fi
fi
if [ "$LLM_API" = "anthropic" ]; then
  LLM_BASE="${RSI_ANTHROPIC_BASE_URL:-}"; LLM_MODEL="${RSI_ANTHROPIC_MODEL:-}"
  LLM_KEY="${RSI_ANTHROPIC_API_KEY:-}"; LLM_KEY_VAR="RSI_ANTHROPIC_API_KEY"
else
  LLM_BASE="${RSI_OPENAI_BASE_URL:-}"; LLM_MODEL="${RSI_OPENAI_MODEL:-}"
  LLM_KEY="${RSI_OPENAI_API_KEY:-}"; LLM_KEY_VAR="RSI_OPENAI_API_KEY"
fi
# Generation needs a stronger model than the one-word probe does, so phase 1 has its own
# model setting. Set RSI_P1_MODEL to an empty string to fall back to the probe's model.
P1_MODEL="${RSI_P1_MODEL-claude-sonnet-5-5}"
[ -n "$P1_MODEL" ] && LLM_MODEL="$P1_MODEL"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
R2E="$VENV_DIR/bin/repo2rlenv"
HARBOR="$VENV_DIR/bin/harbor"
PY="$VENV_DIR/bin/python"

isset() { if [ -n "$1" ]; then echo "set"; else echo "unset"; fi; }
have() { command -v "$1" >/dev/null 2>&1; }
free_gb() {
  local root=""
  # A dry run must not wait on a Docker daemon that may not be running.
  [ "$DRY_RUN" = 1 ] || root="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null)"
  [ -d "${root:-}" ] || root="/"
  df -Pk "$root" 2>/dev/null | awk 'NR==2{printf "%d", $4/1048576}'
}
since_date() {
  date -u -d "-${SINCE_DAYS} days" +%Y-%m-%d 2>/dev/null || date -u -v-"${SINCE_DAYS}"d +%Y-%m-%d
}
run_with_timeout() { # minutes cmd...
  local minutes="$1"; shift
  if have timeout; then timeout "$((minutes * 60))" "$@"; else "$@"; fi
}

# ------------------------------------------------------------------ preflight
STOP=""
[ -x "$R2E" ] && [ -x "$HARBOR" ] || STOP="tools not installed in $VENV_DIR; run scripts/phase0_probe.sh first"
case "$LLM_API" in openai|anthropic) ;; *) STOP="${STOP:+$STOP; }RSI_P1_LLM_API must be openai, anthropic or auto" ;; esac
[ -n "$LLM_BASE" ] && [ -n "$LLM_MODEL" ] || STOP="${STOP:+$STOP; }no model endpoint: set RSI_OPENAI_* or RSI_ANTHROPIC_* (base URL and model)"
if [ "$DRY_RUN" != 1 ]; then
  docker info >/dev/null 2>&1 || STOP="${STOP:+$STOP; }docker not usable"
fi
if [ -n "$STOP" ] && [ "$DRY_RUN" != 1 ]; then
  echo "phase1 cannot start: $STOP"
  exit 2
fi

mkdir -p "$RUN_DIR"
export R2E_CACHE_DIR="$RUN_DIR/bootstrap"   # per-repo environment images are cached here
export COLUMNS=300 NO_COLOR=1               # keep the result table on single lines in the log
SINCE="$(since_date)"
FREE_START="$(free_gb)"; FREE_START="${FREE_START:-0}"
T_START="$(date +%s)"
GIT_SHA="$(git -C "$SCRIPT_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
GIT_DIRTY="$(git -C "$SCRIPT_DIR" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
DISK_STOP=""

# fresh_validation_stages exists only in Repo2RLEnv releases after 0.9.7. "auto" turns it
# on when the installed version has it, and the summary says which case applied.
if [ "$FRESH_STAGES" = "auto" ]; then
  if "$PY" -c 'import sys; from repo2rlenv.spec.options import PRRuntimeOptions as O; sys.exit(0 if "fresh_validation_stages" in O.model_fields else 1)' 2>/dev/null
  then FRESH_STAGES="true"; else FRESH_STAGES="unsupported"; fi
fi

LLM_ARGS=(--llm "$LLM_API/$LLM_MODEL" --llm-endpoint "$LLM_BASE" --max-spend-usd "$MAX_SPEND_USD")
[ -n "$LLM_KEY" ] && LLM_ARGS+=(--llm-key-env "$LLM_KEY_VAR")

echo "phase1 baseline: repos [$REPOS] pipelines [$PIPELINES] since $SINCE; run dir $RUN_DIR"

# ----------------------------------------------------------------------- runs
for repo in $REPOS; do
  for pipeline in $PIPELINES; do
    cell="$RUN_DIR/${repo//\//_}__${pipeline}"
    tasks="$cell/tasks"; meta="$cell/meta.env"
    mkdir -p "$cell"

    now_free="$(free_gb)"; now_free="${now_free:-0}"
    if [ "$DRY_RUN" != 1 ] && [ "$now_free" -lt "$MIN_FREE_GB" ]; then
      DISK_STOP="stopped before $repo/$pipeline: ${now_free} GB free < ${MIN_FREE_GB} GB"
      echo "$DISK_STOP"
      break 2
    fi

    GEN_CMD=("$R2E" generate --repo "$repo" --pipeline "$pipeline"
      --pipeline-opt "limit=$LIMIT" --pipeline-opt "since=$SINCE")
    if [ "$pipeline" = "pr_runtime" ] && [ "$FRESH_STAGES" != "unsupported" ]; then
      GEN_CMD+=(--pipeline-opt "fresh_validation_stages=$FRESH_STAGES")
    fi
    GEN_CMD+=("${LLM_ARGS[@]}" --out "$tasks")

    if [ "$DRY_RUN" = 1 ]; then
      # The endpoint URL is a setting we never print.
      printf 'would run:'
      for arg in "${GEN_CMD[@]}"; do
        if [ -n "$LLM_BASE" ] && [ "$arg" = "$LLM_BASE" ]; then printf ' <endpoint>'; else printf ' %q' "$arg"; fi
      done
      echo
      continue
    fi

    if [ "$FORCE" = 1 ]; then rm -rf "$tasks" "$cell/jobs" "$cell/gen.done"; fi

    if [ -f "$cell/gen.done" ]; then
      echo "[$repo $pipeline] generation already done, skipping"
    else
      echo "[$repo $pipeline] generating (log: $cell/gen.log)"
      t0="$(date +%s)"
      run_with_timeout "$GEN_TIMEOUT_MIN" "${GEN_CMD[@]}" >"$cell/gen.log" 2>&1
      rc=$?
      minutes="$(( ($(date +%s) - t0 + 30) / 60 ))"
      case "$rc" in
        0) status="ok" ;;
        124) status="timeout" ;;
        *) status="exit$rc" ;;
      esac
      { echo "repo=$repo"; echo "pipeline=$pipeline"; echo "gen_status=$status"
        echo "gen_minutes=$minutes"; echo "controls=skipped"; } >"$meta"
      # A timeout or crash is a result too, but it is not marked done, so a re-run retries it.
      [ "$rc" = 0 ] && touch "$cell/gen.done"
      echo "[$repo $pipeline] generation $status in ${minutes} min"
    fi

    n_tasks="$(find "$tasks" -mindepth 2 -maxdepth 2 -name task.toml 2>/dev/null | wc -l | tr -d ' ')"
    if [ "$CONTROLS" = 1 ] && [ "$n_tasks" -gt 0 ]; then
      for control in oracle nop; do
        if [ -f "$cell/jobs/$control.done" ]; then
          echo "[$repo $pipeline] control $control already done, skipping"; continue
        fi
        echo "[$repo $pipeline] control $control on $n_tasks tasks (log: $cell/$control.log)"
        rm -rf "$cell/jobs/$control"
        "$HARBOR" run -p "$tasks" -a "$control" --env docker -o "$cell/jobs" \
          --job-name "$control" -n "$CONCURRENCY" -q -y >"$cell/$control.log" 2>&1 \
          && touch "$cell/jobs/$control.done"
      done
      sed -i.bak 's/^controls=.*/controls=ran/' "$meta" && rm -f "$meta.bak"
    elif [ "$n_tasks" -eq 0 ] && [ -f "$meta" ]; then
      sed -i.bak 's/^controls=.*/controls=no-tasks/' "$meta" && rm -f "$meta.bak"
    fi
  done
done

# -------------------------------------------------------------------- summary
FREE_END="$(free_gb)"; FREE_END="${FREE_END:-0}"
TOTAL_MIN="$(( ($(date +%s) - T_START + 30) / 60 ))"

echo
echo "=================== rsi-env phase1 baseline ==================="
echo "host $(hostname)  $(date '+%Y-%m-%d %H:%M')  commit $GIT_SHA (dirty files: $GIT_DIRTY)  total ${TOTAL_MIN} min"
echo "repos: $REPOS"
echo "pipelines: $PIPELINES   limit=$LIMIT since=$SINCE (${SINCE_DAYS}d) fresh_stages=$FRESH_STAGES"
echo "knobs: gen_timeout=${GEN_TIMEOUT_MIN}min max_spend=$MAX_SPEND_USD controls=$CONTROLS concurrency=$CONCURRENCY force=$FORCE dry_run=$DRY_RUN"
echo "model: $LLM_API/${LLM_MODEL:-unset}  url $(isset "$LLM_BASE")  key $(isset "$LLM_KEY")  (RSI_P1_LLM_API=${RSI_P1_LLM_API:-auto})"
echo "disk free: ${FREE_START} GB -> ${FREE_END} GB (stop below ${MIN_FREE_GB} GB)"
[ -n "$DISK_STOP" ] && echo "!! $DISK_STOP"
echo "---------------------------------------------------------------"
if [ "$DRY_RUN" = 1 ]; then
  echo "dry run: nothing was executed"
  [ -n "$STOP" ] && echo "would not start: $STOP"
else
  PYBIN="$PY"; [ -x "$PYBIN" ] || PYBIN="python3"
  "$PYBIN" "$SCRIPT_DIR/phase1_summary.py" "$RUN_DIR"
fi
echo "---------------------------------------------------------------"
echo "oracle=1: reference solution scored 1.  nop=0: untouched task scored 0.  both: usable so far."
echo "run dir: $RUN_DIR"
echo "==============================================================="
