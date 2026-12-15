#!/usr/bin/env bash
set -euo pipefail

# Applies the verified hybrid ARTEX agent split on Hetzner and restarts artex so
# cached llm_profiles (context_window_k, reasoning_effort, streaming) take effect.
#
# Run on the Hetzner server when no worker intents are mid-flight:
#   bash scripts/set-hybrid-agents.sh [FAST_PROFILE] [GPU_PROFILE] [GPU_CTX_K] [FAST_EFFORT]
#
# Defaults:
#   FAST_PROFILE = "Openrouter Deepseek"  (goals, planner, mainagent, reporter, auto)
#   GPU_PROFILE  = "Qwen 4 Abliberated"   (worker, retester)
#   GPU_CTX_K    = 56                     (for 2 x 64K slots on 24 GB GPU; use 26 for 4 x 32K)
#   FAST_EFFORT  = "low"                  (caps OpenRouter reasoning tokens; "" to leave default)

ARTEX_DIR="${ARTEX_DIR:-/opt/artex}"
FAST_PROFILE="${1:-Openrouter Deepseek}"
GPU_PROFILE="${2:-Qwen 4 Abliberated}"
GPU_CTX_K="${3:-56}"
FAST_EFFORT="${4:-low}"

cd "$ARTEX_DIR"

FAST_ID=$(docker compose exec -T postgres psql -U artex -d artex -At -v ON_ERROR_STOP=1 -v name="$FAST_PROFILE" <<'SQL'
SELECT id FROM llm_profiles WHERE name = :'name';
SQL
)
GPU_ID=$(docker compose exec -T postgres psql -U artex -d artex -At -v ON_ERROR_STOP=1 -v name="$GPU_PROFILE" <<'SQL'
SELECT id FROM llm_profiles WHERE name = :'name';
SQL
)

if [ -z "$FAST_ID" ]; then
  echo "ERROR: LLM profile not found in ARTEX: '$FAST_PROFILE'"
  docker compose exec -T postgres psql -U artex -d artex -c "SELECT id, name, model FROM llm_profiles ORDER BY id;"
  exit 1
fi
if [ -z "$GPU_ID" ]; then
  echo "ERROR: LLM profile not found in ARTEX: '$GPU_PROFILE'"
  docker compose exec -T postgres psql -U artex -d artex -c "SELECT id, name, model FROM llm_profiles ORDER BY id;"
  exit 1
fi

echo "==> Binding goals/planner/mainagent/reporter/auto -> '$FAST_PROFILE' (#$FAST_ID)..."
echo "==> Binding worker/retester -> '$GPU_PROFILE' (#$GPU_ID, ctx=${GPU_CTX_K}K)..."

docker compose exec -T postgres psql -U artex -d artex -v ON_ERROR_STOP=1 \
  -v fast_id="$FAST_ID" -v gpu_id="$GPU_ID" -v gpu_ctx="$GPU_CTX_K" -v fast_effort="$FAST_EFFORT" <<'SQL'
UPDATE agents SET llm_profile_id = :fast_id, updated_at = now()
 WHERE key IN ('goals','planner','mainagent','reporter','auto');
UPDATE agents SET llm_profile_id = :gpu_id, updated_at = now()
 WHERE key IN ('worker','retester');
UPDATE llm_profiles SET context_window_k = :gpu_ctx, updated_at = now()
 WHERE id = :gpu_id;
UPDATE llm_profiles SET streaming = true, reasoning_effort = :'fast_effort', updated_at = now()
 WHERE id = :fast_id;
SQL

echo "==> Restarting artex container so cached llm_profiles reload..."
docker compose restart artex
sleep 3
curl -fsS http://127.0.0.1:8787/api/health
echo ""

docker compose exec -T postgres psql -U artex -d artex \
  -c "SELECT id, name, model, context_window_k AS ctx_k, streaming, reasoning_effort FROM llm_profiles ORDER BY id;" \
  -c "SELECT a.key, a.role, COALESCE(p.name, '(task default)') AS profile FROM agents a LEFT JOIN llm_profiles p ON p.id = a.llm_profile_id ORDER BY a.id;"

echo "==> Done! In the UI, keep 1 task active at a time (workers=2 matches 2 Vast.ai slots), then Pause -> Resume any stalled task."
