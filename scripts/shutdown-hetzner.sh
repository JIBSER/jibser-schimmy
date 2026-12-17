#!/usr/bin/env bash
set -euo pipefail

# Run on Hetzner before taking a Snapshot and Deleting the server.
# Stops the Vast.ai tunnel and shuts down ARTEX + PostgreSQL cleanly so no data is corrupted.

echo "==> Closing Vast.ai SSH tunnel..."
tmux kill-session -t vast-tunnel 2>/dev/null || true

if [ -d /opt/artex ]; then
  echo "==> Stopping ARTEX and PostgreSQL cleanly..."
  cd /opt/artex
  docker compose down
fi

echo "==> Stopping any remaining ARTEX worker/egress containers and flushing disk..."
docker ps -q | xargs -r docker stop
sync

echo ""
echo "================================================================"
echo "CLEAN SHUTDOWN COMPLETE ON HETZNER. NOW FINISH IN YOUR BROWSER:"
echo "1. Vast.ai -> Instances -> DESTROY (trash icon, NOT Stop) -> \$0/hr"
echo "2. Hetzner -> Server -> Snapshots -> Take Snapshot (optional, ~EUR 0.0143/GB/mo)"
echo "3. Hetzner -> Server -> Delete (powered-off servers STILL bill in Hetzner!)"
echo "4. Hetzner -> Primary IPs & Volumes -> verify nothing unattached remains"
echo "================================================================"
