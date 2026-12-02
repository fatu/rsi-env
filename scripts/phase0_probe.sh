#!/usr/bin/env bash
# Phase 0 probe: can this server install the tools, reach the model API from
# the host, and reach it from inside a container?
#
# Re-runnable. Never exits early on a failed check; the last screen is a
# summary meant to be photographed.
#
# Configuration comes only from environment variables (see README.md).
# URLs and keys are never printed, only whether they are set.

set -u

# Non-interactive SSH sessions often lack the directory uv and gh install into.
export PATH="$HOME/.local/bin:$PATH"

REPO2RLENV_VERSION="${RSI_REPO2RLENV_VERSION:-0.9.7}"
HARBOR_VERSION="${RSI_HARBOR_VERSION:-0.26.0}"
VENV_DIR="${RSI_VENV_DIR:-$HOME/.rsi-env/venv}"
PROBE_IMAGE="${RSI_PROBE_IMAGE:-curlimages/curl:8.11.1}"
TIMEOUT="${RSI_PROBE_TIMEOUT:-60}"
MIN_FREE_GB="${RSI_MIN_FREE_GB:-60}"

OPENAI_BASE="${RSI_OPENAI_BASE_URL:-}"      # includes /v1, e.g. http://host:8000/v1
OPENAI_MODEL="${RSI_OPENAI_MODEL:-}"
OPENAI_KEY="${RSI_OPENAI_API_KEY:-}"
ANTHROPIC_BASE="${RSI_ANTHROPIC_BASE_URL:-}" # without /v1, e.g. http://host:8001
ANTHROPIC_MODEL="${RSI_ANTHROPIC_MODEL:-}"
ANTHROPIC_KEY="${RSI_ANTHROPIC_API_KEY:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_DIR="${RSI_LOG_DIR:-$HOME/.rsi-env/logs}"
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/phase0_$(date +%Y%m%d_%H%M%S).log"

RESULTS=()
record() { # name status detail
  RESULTS+=("$(printf '%-26s %-5s %s' "$1" "$2" "$3")")
  printf '[%s] %s: %s\n' "$2" "$1" "$3" >>"$LOG"
}
isset() { if [ -n "$1" ]; then echo "set"; else echo "unset"; fi; }
have() { command -v "$1" >/dev/null 2>&1; }

OPENAI_BODY() { printf '{"model":"%s","max_tokens":8,"messages":[{"role":"user","content":"Reply with the word ok."}]}' "$OPENAI_MODEL"; }
ANTHROPIC_BODY() { printf '{"model":"%s","max_tokens":8,"messages":[{"role":"user","content":"Reply with the word ok."}]}' "$ANTHROPIC_MODEL"; }

# Prints "<http_code> <seconds>"; body goes to the log.
http_probe() { # curl args...
  local out body
  body="$(mktemp "${TMPDIR:-/tmp}/rsi_probe.XXXXXX")"
  out="$(curl -sS -m "$TIMEOUT" -o "$body" -w '%{http_code} %{time_total}' "$@" 2>>"$LOG")" || out="000 0"
  { echo "--- response body:"; head -c 600 "$body" 2>/dev/null; echo; } >>"$LOG"
  rm -f "$body"
  echo "$out"
}
judge_http() { # name "<code> <secs>"
  local code="${2%% *}" secs="${2##* }"
  if [ "$code" = "200" ]; then record "$1" PASS "http 200 in ${secs}s"
  else record "$1" FAIL "http $code (see log)"; fi
}

echo "phase0 probe running; log: $LOG"

# ---------------------------------------------------------------- host basics
GIT_SHA="$(git -C "$SCRIPT_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
GIT_DIRTY="$(git -C "$SCRIPT_DIR" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"

CORES="$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo '?')"
MEM_GB="$(free -g 2>/dev/null | awk '/^Mem:/{print $2}')"
[ -n "$MEM_GB" ] || MEM_GB="$(sysctl -n hw.memsize 2>/dev/null | awk '{printf "%d", $1/1073741824}')"
MEM_GB="${MEM_GB:-?}"

DOCKER_ROOT=""
if have docker && docker info >/dev/null 2>&1; then
  DOCKER_ROOT="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null)"
  record "docker daemon" PASS "v$(docker info --format '{{.ServerVersion}}' 2>/dev/null), root $DOCKER_ROOT"
else
  record "docker daemon" FAIL "docker missing or not usable by $(id -un)"
fi

DISK_PATH="${DOCKER_ROOT:-/}"; [ -d "$DISK_PATH" ] || DISK_PATH="/"
FREE_GB="$(df -Pk "$DISK_PATH" 2>/dev/null | awk 'NR==2{printf "%d", $4/1048576}')"; FREE_GB="${FREE_GB:-0}"
if [ "$FREE_GB" -ge "$MIN_FREE_GB" ]; then record "disk free" PASS "${FREE_GB} GB at $DISK_PATH (min $MIN_FREE_GB)"
else record "disk free" FAIL "${FREE_GB} GB at $DISK_PATH (min $MIN_FREE_GB)"; fi

if have nvidia-smi; then
  GPU="$(nvidia-smi --query-gpu=name,memory.used,memory.total --format=csv,noheader 2>/dev/null | head -1)"
  record "gpu" PASS "${GPU:-present}"
else record "gpu" SKIP "no nvidia-smi"; fi

# ------------------------------------------------------------ outside network
for target in "github https://github.com" "pypi https://pypi.org/simple/pip/" "dockerhub https://registry-1.docker.io/v2/"; do
  name="${target%% *}"; url="${target##* }"
  code="$(curl -sS -m 20 -o /dev/null -w '%{http_code}' "$url" 2>>"$LOG" || echo 000)"
  # Docker Hub answers 401 without a token; that still proves reachability.
  if [ "$code" = "200" ] || [ "$code" = "401" ]; then record "net $name" PASS "http $code"
  else record "net $name" FAIL "http $code"; fi
done

if have gh; then
  if gh auth status >/dev/null 2>&1; then record "gh auth" PASS "logged in"
  else record "gh auth" FAIL "gh installed, not logged in (needed for PR mining)"; fi
else record "gh auth" FAIL "gh CLI not installed (needed for PR mining)"; fi

# --------------------------------------------------------------- tool install
PY_OK=0
if have uv; then
  if [ ! -x "$VENV_DIR/bin/python" ]; then uv venv --python 3.12 "$VENV_DIR" >>"$LOG" 2>&1; fi
  if [ -x "$VENV_DIR/bin/python" ]; then
    uv pip install --python "$VENV_DIR/bin/python" \
      "repo2rlenv==$REPO2RLENV_VERSION" "harbor==$HARBOR_VERSION" >>"$LOG" 2>&1 && PY_OK=1
  fi
  if [ "$PY_OK" = 1 ]; then
    GOT_R2E="$("$VENV_DIR/bin/python" -c 'import importlib.metadata as m; print(m.version("repo2rlenv"))' 2>>"$LOG")"
    GOT_HARBOR="$("$VENV_DIR/bin/python" -c 'import importlib.metadata as m; print(m.version("harbor"))' 2>>"$LOG")"
    record "install tools" PASS "repo2rlenv $GOT_R2E, harbor $GOT_HARBOR"
    if "$VENV_DIR/bin/repo2rlenv" pipelines list >>"$LOG" 2>&1; then record "repo2rlenv cli" PASS "pipelines list ok"
    else record "repo2rlenv cli" FAIL "pipelines list failed (see log)"; fi
  else
    record "install tools" FAIL "uv venv/pip failed (see log)"
  fi
else
  record "install tools" FAIL "uv not installed (https://docs.astral.sh/uv/)"
fi

# ------------------------------------------------------- model API, from host
if [ -n "$OPENAI_BASE" ] && [ -n "$OPENAI_MODEL" ]; then
  judge_http "llm openai (host)" "$(http_probe -X POST "${OPENAI_BASE%/}/chat/completions" \
    -H 'Content-Type: application/json' -H "Authorization: Bearer ${OPENAI_KEY:-none}" -d "$(OPENAI_BODY)")"
else record "llm openai (host)" SKIP "RSI_OPENAI_BASE_URL / RSI_OPENAI_MODEL unset"; fi

if [ -n "$ANTHROPIC_BASE" ] && [ -n "$ANTHROPIC_MODEL" ]; then
  judge_http "llm anthropic (host)" "$(http_probe -X POST "${ANTHROPIC_BASE%/}/v1/messages" \
    -H 'Content-Type: application/json' -H 'anthropic-version: 2023-06-01' \
    -H "x-api-key: ${ANTHROPIC_KEY:-none}" -d "$(ANTHROPIC_BODY)")"
else record "llm anthropic (host)" SKIP "RSI_ANTHROPIC_BASE_URL / RSI_ANTHROPIC_MODEL unset"; fi

# The same calls through LiteLLM with the exact arguments repo2rlenv passes
# (model "<provider>/<name>", api_base, api_key). This is the route generation uses.
litellm_probe() { # check-name provider base model key
  if [ "$PY_OK" != 1 ] || [ -z "$3" ] || [ -z "$4" ]; then
    record "$1" SKIP "needs install + $2 settings"; return
  fi
  if RSI_P="$2" RSI_B="$3" RSI_M="$4" RSI_K="${5:-none}" "$VENV_DIR/bin/python" - >>"$LOG" 2>&1 <<'PY'
import os, litellm
r = litellm.completion(model=os.environ["RSI_P"] + "/" + os.environ["RSI_M"],
                       api_base=os.environ["RSI_B"], api_key=os.environ["RSI_K"],
                       max_tokens=16, timeout=60, num_retries=0,
                       messages=[{"role": "user", "content": "Reply with the word ok."}])
print("litellm reply:", r.choices[0].message.content)
PY
  then record "$1" PASS "$2/<model> + api_base works"
  else record "$1" FAIL "see log"; fi
}
litellm_probe "litellm openai" openai "$OPENAI_BASE" "$OPENAI_MODEL" "$OPENAI_KEY"
litellm_probe "litellm anthropic" anthropic "$ANTHROPIC_BASE" "$ANTHROPIC_MODEL" "$ANTHROPIC_KEY"

# -------------------------------------------------- model API, from container
case "$OPENAI_BASE$ANTHROPIC_BASE" in
  *localhost*|*127.0.0.1*) record "container url" FAIL "URL uses localhost; containers cannot reach it" ;;
esac

if [ -n "$DOCKER_ROOT" ]; then
  if docker pull -q "$PROBE_IMAGE" >>"$LOG" 2>&1; then
    if [ -n "$OPENAI_BASE" ] && [ -n "$OPENAI_MODEL" ]; then
      out="$(docker run --rm -e K="${OPENAI_KEY:-none}" -e U="${OPENAI_BASE%/}/chat/completions" -e B="$(OPENAI_BODY)" -e T="$TIMEOUT" "$PROBE_IMAGE" sh -c \
        'curl -sS -m "$T" -o /dev/null -w "%{http_code} %{time_total}" -X POST "$U" -H "Content-Type: application/json" -H "Authorization: Bearer $K" -d "$B"' 2>>"$LOG" || echo '000 0')"
      judge_http "llm openai (container)" "$out"
    else record "llm openai (container)" SKIP "openai settings unset"; fi

    if [ -n "$ANTHROPIC_BASE" ] && [ -n "$ANTHROPIC_MODEL" ]; then
      out="$(docker run --rm -e K="${ANTHROPIC_KEY:-none}" -e U="${ANTHROPIC_BASE%/}/v1/messages" -e B="$(ANTHROPIC_BODY)" -e T="$TIMEOUT" "$PROBE_IMAGE" sh -c \
        'curl -sS -m "$T" -o /dev/null -w "%{http_code} %{time_total}" -X POST "$U" -H "Content-Type: application/json" -H "anthropic-version: 2023-06-01" -H "x-api-key: $K" -d "$B"' 2>>"$LOG" || echo '000 0')"
      judge_http "llm anthropic (container)" "$out"
    else record "llm anthropic (container)" SKIP "anthropic settings unset"; fi

    # Control: with networking off, nothing should be reachable.
    code="$(docker run --rm --network none "$PROBE_IMAGE" sh -c \
      "curl -sS -m 8 -o /dev/null -w '%{http_code}' https://pypi.org/simple/pip/" 2>/dev/null || true)"
    if [ "${code:-000}" = "000" ] || [ -z "$code" ]; then record "container offline mode" PASS "--network none blocks egress"
    else record "container offline mode" FAIL "got http $code with --network none"; fi
  else
    record "container probes" FAIL "cannot pull $PROBE_IMAGE"
  fi
else
  record "container probes" SKIP "docker not usable"
fi

# -------------------------------------------------------------------- summary
PASS_N=0; FAIL_N=0; SKIP_N=0
for r in "${RESULTS[@]}"; do
  case "$r" in *" PASS "*) PASS_N=$((PASS_N+1));; *" FAIL "*) FAIL_N=$((FAIL_N+1));; *" SKIP "*) SKIP_N=$((SKIP_N+1));; esac
done

echo
echo "==================== rsi-env phase0 probe ===================="
echo "host $(hostname)  $(date '+%Y-%m-%d %H:%M')  commit $GIT_SHA (dirty files: $GIT_DIRTY)"
echo "cores $CORES  mem ${MEM_GB} GB  free disk ${FREE_GB} GB"
echo "pins: repo2rlenv=$REPO2RLENV_VERSION harbor=$HARBOR_VERSION image=$PROBE_IMAGE"
echo "knobs: timeout=${TIMEOUT}s min_free=${MIN_FREE_GB}GB venv=$VENV_DIR"
echo "openai:    url $(isset "$OPENAI_BASE")  key $(isset "$OPENAI_KEY")  model ${OPENAI_MODEL:-unset}"
echo "anthropic: url $(isset "$ANTHROPIC_BASE")  key $(isset "$ANTHROPIC_KEY")  model ${ANTHROPIC_MODEL:-unset}"
echo "--------------------------------------------------------------"
for r in "${RESULTS[@]}"; do echo "$r"; done
echo "--------------------------------------------------------------"
echo "PASS $PASS_N  FAIL $FAIL_N  SKIP $SKIP_N   log: $LOG"
echo "=============================================================="
[ "$FAIL_N" -eq 0 ]
