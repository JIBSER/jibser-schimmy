#!/usr/bin/env bash
set -euo pipefail

# Run on your local laptop/PC to open the ARTEX web UI privately.
# Usage: ./connect-ui.sh <HETZNER_IP>

if [ $# -lt 1 ]; then
  echo "Usage: $0 <HETZNER_IP>"
  exit 1
fi

HETZNER_IP="$1"
echo "==> Forwarding http://localhost:8787 to ${HETZNER_IP}:8787 (keep this terminal open)..."
exec ssh -o ServerAliveInterval=30 -L 8787:127.0.0.1:8787 "root@${HETZNER_IP}"
