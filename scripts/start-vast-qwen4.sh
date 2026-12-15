#!/usr/bin/env bash
set -euo pipefail

# Run on the Hetzner server (root@schimmy-one) after renting a Vast.ai GPU container.
# Usage:
#   ./start-vast-qwen4.sh <VAST_HOST> <VAST_PORT> [QUANT] [SLOTS] [CTX_TOTAL]
#
# Examples:
#   # 24 GB GPU (RTX 3090 / 4090, hybrid setup with OpenRouter for non-workers):
#   # 2 slots x 64K context + capped thinking (1536 tokens)
#   ./start-vast-qwen4.sh 79.116.66.129 29962
#
#   # 24 GB GPU (legacy 4 slots x 32K if all roles share the GPU):
#   ./start-vast-qwen4.sh 79.116.66.129 29962 UD-IQ4_XS 4 131072
#
#   # 40-48 GB GPU (A100 40GB / L40S / A6000): higher quality quant, 4 slots x 64K context
#   ./start-vast-qwen4.sh 79.116.66.129 29962 UD-Q4_K_XL 4 262144
#
# Optional env overrides:
#   REASONING_BUDGET=1536   # Cap thinking tokens per turn (-1 = uncapped, 0 = off)
#   REASONING_PRESERVE=0    # 0 = pass --no-reasoning-preserve, 1 = keep old thinking in context

if [ $# -lt 2 ]; then
  echo "Usage: $0 <VAST_HOST> <VAST_PORT> [QUANT=UD-IQ4_XS] [SLOTS=2] [CTX_TOTAL=131072]"
  exit 1
fi

VAST_HOST="$1"
VAST_PORT="$2"
QUANT="${3:-UD-IQ4_XS}"
SLOTS="${4:-2}"
CTX_TOTAL="${5:-131072}"

LLAMA_TAG="${LLAMA_TAG:-b13331}"
HF_REPO="${HF_REPO:-huihui-ai/Huihui-Qwen4-35B-A3B-abliterated-GGUF}"
ARTEX_ENV="${ARTEX_ENV:-/opt/artex/.env}"
REASONING_BUDGET="${REASONING_BUDGET:-1536}"
REASONING_BUDGET_MSG="${REASONING_BUDGET_MSG:-Enough analysis, run the next tool or respond now.}"
REASONING_PRESERVE="${REASONING_PRESERVE:-0}"

if [ ! -f "$ARTEX_ENV" ]; then
  echo "ERROR: $ARTEX_ENV not found. Run setup-hetzner.sh first."
  exit 1
fi

# shellcheck disable=SC1090
source "$ARTEX_ENV"
if [ -z "${OPENAI_API_KEY:-}" ]; then
  echo "ERROR: OPENAI_API_KEY is empty in $ARTEX_ENV"
  exit 1
fi

MODEL_PART1="Qwen4-35B-A3B-${QUANT}-00001-of-00002.gguf"
MODEL_PART2="Qwen4-35B-A3B-${QUANT}-00002-of-00002.gguf"
BASE_URL="https://huggingface.co/${HF_REPO}/resolve/main/unsloth/${QUANT}"

echo "==> Provisioning llama-server ($LLAMA_TAG) and $QUANT ($SLOTS slots, $CTX_TOTAL total ctx, reasoning_budget=$REASONING_BUDGET) on Vast.ai ($VAST_HOST:$VAST_PORT)..."
ssh -o StrictHostKeyChecking=accept-new -p "$VAST_PORT" "root@${VAST_HOST}" bash -s \
  "$LLAMA_TAG" "$BASE_URL" "$MODEL_PART1" "$MODEL_PART2" "$OPENAI_API_KEY" "$SLOTS" "$CTX_TOTAL" \
  "$REASONING_BUDGET" "$REASONING_BUDGET_MSG" "$REASONING_PRESERVE" <<'REMOTE'
set -euo pipefail
LLAMA_TAG="$1"
BASE_URL="$2"
MODEL_PART1="$3"
MODEL_PART2="$4"
API_KEY="$5"
SLOTS="$6"
CTX_TOTAL="$7"
REASONING_BUDGET="$8"
REASONING_BUDGET_MSG="$9"
REASONING_PRESERVE="${10}"

mkdir -p /opt/llama /opt/models

if ! find /opt/llama -name llama-server -type f | grep -q .; then
  cd /opt/llama
  curl -fL -o llama.tar.gz "https://github.com/ggml-org/llama.cpp/releases/download/${LLAMA_TAG}/llama-${LLAMA_TAG}-bin-ubuntu-cuda-12.8-x64.tar.gz"
  curl -fL -o cudart.tar.gz "https://github.com/ggml-org/llama.cpp/releases/download/${LLAMA_TAG}/cudart-llama-${LLAMA_TAG}-bin-ubuntu-cuda-12.8-x64.tar.gz"
  tar -xzf llama.tar.gz
  tar -xzf cudart.tar.gz
fi

cd /opt/models
curl -fL -C - -O "${BASE_URL}/${MODEL_PART1}"
curl -fL -C - -O "${BASE_URL}/${MODEL_PART2}"

pkill -x llama-server || true
sleep 2

LLAMA_BIN=$(find /opt/llama -name llama-server -type f | head -n 1)
LLAMA_DIR=$(dirname "$LLAMA_BIN")
CUDART_DIR=$(dirname "$(find /opt/llama -name 'libcudart.so*' | head -n 1)")

HELP=$(LD_LIBRARY_PATH="${LLAMA_DIR}:${CUDART_DIR}:${LD_LIBRARY_PATH:-}" "$LLAMA_BIN" --help 2>&1 || true)
EXTRA=()
if [ "$REASONING_PRESERVE" = "0" ] && grep -q -- '--no-reasoning-preserve' <<< "$HELP"; then
  EXTRA+=(--no-reasoning-preserve)
fi
if [ "$REASONING_BUDGET" != "-1" ] && grep -qE -- '--reasoning-budget([[:space:],=]|$)' <<< "$HELP"; then
  EXTRA+=(--reasoning-budget "$REASONING_BUDGET")
  if grep -q -- '--reasoning-budget-message' <<< "$HELP"; then
    EXTRA+=(--reasoning-budget-message "$REASONING_BUDGET_MSG")
  fi
fi

LD_LIBRARY_PATH="${LLAMA_DIR}:${CUDART_DIR}:${LD_LIBRARY_PATH:-}" nohup "$LLAMA_BIN" \
  -m "/opt/models/${MODEL_PART1}" \
  --alias qwen4-abliterated \
  --host 127.0.0.1 --port 8000 \
  --api-key "$API_KEY" \
  --load-mode mmap --lazy-mode on \
  -ot 'per_layer_token_embd=CPU' \
  -ngl 99 --jinja \
  --cache-type-k q8_0 --cache-type-v q8_0 \
  --parallel "$SLOTS" --ctx-size "$CTX_TOTAL" \
  "${EXTRA[@]}" \
  > /opt/llama/server.log 2>&1 < /dev/null &
REMOTE

echo "==> Waiting 15s for Qwen4 to load into GPU VRAM..."
sleep 15

DOCKER_GW=$(docker network inspect bridge -f '{{(index .IPAM.Config 0).Gateway}}')
echo "==> Starting encrypted SSH tunnel in tmux (vast-tunnel -> ${DOCKER_GW}:8000)..."
tmux kill-session -t vast-tunnel 2>/dev/null || true
tmux new-session -d -s vast-tunnel \
  "ssh -N -o ServerAliveInterval=30 -o ExitOnForwardFailure=yes -L ${DOCKER_GW}:8000:127.0.0.1:8000 -p ${VAST_PORT} root@${VAST_HOST}"

sleep 3

echo "==> Testing model endpoint through tunnel..."
curl -fsS -H "Authorization: Bearer ${OPENAI_API_KEY}" "http://${DOCKER_GW}:8000/v1/models"
echo ""
SLOT_K=$((CTX_TOTAL / SLOTS / 1024))
if [ "$SLOT_K" -ge 64 ]; then
  REC_CTX=$((SLOT_K - 8))
else
  REC_CTX=$((SLOT_K - 6))
fi
echo "==> Ready! Slot size is ${SLOT_K}K. Set Context window in ARTEX UI (System -> LLM) to ${REC_CTX} (and Concurrent workers to ${SLOTS} for 1 active task)."
