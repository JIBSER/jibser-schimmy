#!/usr/bin/env bash
set -euo pipefail

# Read-only status check for ARTEX agents, LLM profiles, active tasks, recent activity,
# and Vast.ai GPU timings. Safe to share output: skips API keys, tokens, and passwords.
#
# Run on the Hetzner server:
#   bash scripts/check-agents.sh [VAST_HOST] [VAST_PORT]
# If VAST_HOST/VAST_PORT are omitted, auto-detects them from the running vast-tunnel SSH process.

ARTEX_DIR="${ARTEX_DIR:-/opt/artex}"
VAST_HOST="${1:-}"
VAST_PORT="${2:-}"

cd "$ARTEX_DIR"

echo "=== LLM PROFILES & HEALTH ==="
docker compose exec -T postgres psql -U artex -d artex \
  -c "SELECT p.id, p.name, p.format, p.model, p.is_default, p.context_window_k AS ctx_k, p.thinking_type, p.reasoning_effort, p.max_tokens, p.streaming, p.pool_exclude, h.fails, h.trips, left(h.last_error, 80) AS last_err FROM llm_profiles p LEFT JOIN llm_profile_health h ON h.profile_id = p.id ORDER BY p.id;"

echo "=== AGENT BINDINGS ==="
docker compose exec -T postgres psql -U artex -d artex \
  -c "SELECT a.key, a.role, a.enabled, COALESCE(p.name, '(task default)') AS profile, a.max_turns, a.run_seconds FROM agents a LEFT JOIN llm_profiles p ON p.id = a.llm_profile_id ORDER BY a.id;"

echo "=== KEY SETTINGS ==="
docker compose exec -T postgres psql -U artex -d artex \
  -c "SELECT key, left(value, 80) AS value FROM settings WHERE key IN ('workers','task_concurrency_enabled','task_concurrency_limit','traffic_capture','agent_traffic_binding','llm_pool_enabled','llm_pool_bind_fallback','llm_record') ORDER BY key;"

echo "=== TASKS & NODE STATES ==="
docker compose exec -T postgres psql -U artex -d artex \
  -c "SELECT t.id, left(t.name, 30) AS name, t.status, t.paused, COALESCE(p.name, '(default)') AS active_profile, t.llm_rotate, t.target_gate, t.turbo FROM tasks t LEFT JOIN llm_profiles p ON p.id = COALESCE(t.active_llm_profile_id, t.llm_profile_id) WHERE t.deleted_at IS NULL ORDER BY t.id DESC LIMIT 8;" \
  -c "SELECT t.id AS task_id, n.kind, n.state, count(*) FROM tasks t JOIN exploration_nodes n ON n.exploration_id = t.exploration_id WHERE t.deleted_at IS NULL GROUP BY t.id, n.kind, n.state ORDER BY t.id, n.kind, n.state;"

echo "=== ACTIVITY (LAST 15 MIN) ==="
docker compose exec -T postgres psql -U artex -d artex \
  -c "SELECT worker, count(*) FILTER (WHERE kind='usage') AS llm_calls, count(*) FILTER (WHERE is_error) AS errs, round(avg(input_tokens)) AS avg_in, round(avg(output_tokens)) AS avg_out, round(avg(cache_read_tokens)) AS avg_cache FROM activity WHERE created_at > now() - interval '15 minutes' GROUP BY worker ORDER BY llm_calls DESC;" \
  -c "SELECT to_char(created_at, 'HH24:MI:SS') AS t, exploration_id AS exp, worker, kind, is_error AS err, input_tokens AS in_t, output_tokens AS out_t, left(summary, 75) AS summary FROM activity ORDER BY id DESC LIMIT 15;" \
  -c "SELECT to_char(created_at, 'HH24:MI:SS') AS t, exploration_id AS exp, worker, kind, left(summary, 120) AS err FROM activity WHERE is_error = true ORDER BY id DESC LIMIT 5;"

if [ -z "$VAST_HOST" ] || [ -z "$VAST_PORT" ]; then
  TUNNEL_LINE=$(ps -ef | grep -E 'ssh .*8000:127\.0\.0\.1:8000' | grep -v grep | head -n 1 || true)
  if [ -n "$TUNNEL_LINE" ]; then
    VAST_PORT=$(echo "$TUNNEL_LINE" | sed -nE 's/.* -p ([0-9]+).*/\1/p')
    VAST_HOST=$(echo "$TUNNEL_LINE" | sed -nE 's/.* root@([^ ]+).*/\1/p')
  fi
fi

if [ -n "$VAST_HOST" ] && [ -n "$VAST_PORT" ]; then
  echo "=== VAST.AI GPU & LLAMA-SERVER ($VAST_HOST:$VAST_PORT) ==="
  ssh -p "$VAST_PORT" "root@${VAST_HOST}" \
    "pgrep -af llama-server | sed 's/--api-key [^ ]*/--api-key REDACTED/' && nvidia-smi --query-gpu=name,memory.used,memory.total,utilization.gpu,temperature.gpu --format=csv && echo '--- RECENT TIMINGS ---' && grep 'print_timing' /opt/llama/server.log | tail -n 8 || true"
else
  echo "=== VAST.AI: no active vast-tunnel found (pass VAST_HOST VAST_PORT to check GPU) ==="
fi
