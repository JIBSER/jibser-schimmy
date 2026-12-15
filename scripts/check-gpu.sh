#!/usr/bin/env bash
set -euo pipefail

# Run on Hetzner to inspect Vast.ai GPU utilization and llama-server logs.
# Usage: ./check-gpu.sh <VAST_HOST> <VAST_PORT>

if [ $# -lt 2 ]; then
  echo "Usage: $0 <VAST_HOST> <VAST_PORT>"
  exit 1
fi

VAST_HOST="$1"
VAST_PORT="$2"

ssh -p "$VAST_PORT" "root@${VAST_HOST}" \
  "nvidia-smi --query-gpu=name,memory.used,memory.total,utilization.gpu,temperature.gpu --format=csv && echo '--- RECENT TIMINGS ---' && grep 'print_timing\|release:' /opt/llama/server.log | tail -n 15 && echo '--- REAL ERRORS ---' && grep -iE 'error|exceed|out of memory|failed' /opt/llama/server.log | tail -n 10 || true"
