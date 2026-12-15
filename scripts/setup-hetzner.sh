#!/usr/bin/env bash
set -euo pipefail

# Run on a fresh Ubuntu 24.04 Hetzner Cloud server (recommended: CPX42 or CX43).
# Optional override to use your own forked ARTEX repo:
#   ARTEX_REPO=https://github.com/<you>/ARTEX.git ./setup-hetzner.sh

ARTEX_REPO="${ARTEX_REPO:-https://github.com/BaaRai/ARTEX.git}"
ARTEX_BRANCH="${ARTEX_BRANCH:-main}"
ARTEX_DIR="${ARTEX_DIR:-/opt/artex}"

echo "==> Installing prerequisites (git, tmux, curl)..."
apt-get update -qq
apt-get install -y -qq git tmux curl openssl

if ! command -v docker >/dev/null 2>&1; then
  echo "==> Installing Docker Engine + Compose v2 + Buildx..."
  curl -fsSL https://get.docker.com | sh
fi
docker --version
docker compose version
docker buildx version

if [ ! -f /root/.ssh/id_ed25519 ]; then
  echo "==> Generating Hetzner SSH key for Vast.ai..."
  mkdir -p /root/.ssh && chmod 700 /root/.ssh
  ssh-keygen -t ed25519 -N "" -f /root/.ssh/id_ed25519
fi

echo ""
echo "================================================================"
echo "ADD THIS PUBLIC KEY TO VAST.AI -> ACCOUNT -> SSH KEYS:"
cat /root/.ssh/id_ed25519.pub
echo "================================================================"
echo ""

if [ ! -d "$ARTEX_DIR/.git" ]; then
  echo "==> Cloning ARTEX ($ARTEX_REPO, branch $ARTEX_BRANCH) into $ARTEX_DIR..."
  git clone --branch "$ARTEX_BRANCH" "$ARTEX_REPO" "$ARTEX_DIR"
else
  echo "==> ARTEX already exists at $ARTEX_DIR (pulling latest)..."
  git -C "$ARTEX_DIR" pull --ff-only
fi

cd "$ARTEX_DIR"

if [ ! -f .env ]; then
  echo "==> Generating /opt/artex/.env with fresh random secrets..."
  cat > .env <<EOF
ARTEX_BIND_ADDR=127.0.0.1
POSTGRES_USER=artex
POSTGRES_PASSWORD=$(openssl rand -hex 20)
POSTGRES_DB=artex
ARTEX_RUNNER_TOKEN=$(openssl rand -hex 32)

ARTEX_LLM_PROVIDER=openai
ARTEX_LLM_BASE_URL=http://host.docker.internal:8000/v1
ARTEX_LLM_MODEL=qwen4-abliterated
OPENAI_API_KEY=$(openssl rand -hex 24)
ARTEX_LLM_PRIVATE_ENDPOINTS=host.docker.internal:8000
ARTEX_NOISE_PROFILE=balanced
EOF
  chmod 600 .env
else
  echo "==> Keeping existing $ARTEX_DIR/.env"
fi

echo "==> Building ARTEX panel, runner, worker sandbox, and egress proxy images..."
docker compose build artex artex-runner
docker compose --profile build-only build artex-worker artex-egress-proxy

echo "==> Starting ARTEX stack..."
docker compose up -d

echo "==> Waiting for ARTEX health endpoint..."
for _ in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:8787/api/health >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

echo ""
docker compose ps
echo -n "Health: "
curl -sS http://127.0.0.1:8787/api/health
echo ""
echo "==> First-time Setup Token (keep private):"
docker compose logs artex | grep -i "Setup token" || true
