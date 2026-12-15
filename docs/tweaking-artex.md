# Tweaking ARTEX Yourself

There are two ways to customize ARTEX on this harness: quick skill/prompt edits (no rebuild) and full Go/UI code changes (via your own GitHub fork).

## 1. Quick tweaks without rebuilding Docker: Custom Skills

`docker-compose.yml` mounts `./skills` directly into `/app/skills` inside the ARTEX container.
Any edit you make under `/opt/artex/skills/` on the Hetzner server takes effect without rebuilding the image.

## 2. Full code tweaks (Go engine, prompts, worker tools, Next.js UI)

1. **Fork** `https://github.com/BaaRai/ARTEX` into your own GitHub account.
2. Clone your fork locally, create a branch for your tweaks, and push your changes.
3. Point Hetzner at your fork:
   - On a **new** Hetzner server:
     ```bash
     ARTEX_REPO="https://github.com/<your-user>/ARTEX.git" ARTEX_BRANCH="main" ./scripts/setup-hetzner.sh
     ```
   - On an **existing** Hetzner server (`/opt/artex`):
     ```bash
     cd /opt/artex
     git remote set-url origin https://github.com/<your-user>/ARTEX.git
     git pull
     docker compose build artex artex-runner
     docker compose --profile build-only build artex-worker artex-egress-proxy
     docker compose up -d
     ```

## 3. Useful `llama-server` tuning flags (`scripts/start-vast-qwen4.sh`)

- **Stop old thinking chains from filling context:** add `--no-reasoning-preserve` to `llama-server` if long worker sessions hit the context limit quickly.
- **Bigger context on 24 GB GPU:** pass `SLOTS=2 CTX_TOTAL=131072` (gives **64K per slot** instead of 32K, best when running 1 active ARTEX task).
- **Higher quant on 40 to 48 GB GPU (A100 40GB / L40S / A6000):**
  ```bash
  ./scripts/start-vast-qwen4.sh <VAST_HOST> <VAST_PORT> UD-Q4_K_XL 4 262144
  ```
  Then raise **Context window** in ARTEX UI (`System -> LLM`) from `26` to `60`.
