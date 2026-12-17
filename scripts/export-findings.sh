#!/usr/bin/env bash
set -euo pipefail

# Export all ARTEX findings from PostgreSQL into a timestamped folder on Hetzner
# (findings.json compatible with jibser-ops/scripts/bevinding_import.py, plus
# human-readable findings.md and MANIFEST.txt).
#
# Read-only on Postgres; safe while tasks are running.
# Usage (run on the Hetzner server):
#   bash scripts/export-findings.sh [OUT_DIR] [DEFAULT_HOST]
#
# Example:
#   bash scripts/export-findings.sh "" insights.jibser.nl

ARTEX_DIR="${ARTEX_DIR:-/opt/artex}"
STAMP="$(date -u +%Y%m%d-%H%M)"
OUT="${1:-/root/findings-${STAMP}}"
DEFAULT_HOST="${2:-}"

mkdir -p "$OUT"
cd "$ARTEX_DIR"

echo "==> Summary table:"
docker compose exec -T postgres psql -U artex -d artex \
  -c "SELECT id, task_id, severity, status, COALESCE(NULLIF(name,''), vulnclass) AS title, to_char(created_at, 'MM-DD HH24:MI') AS found_at FROM findings ORDER BY CASE severity WHEN 'critical' THEN 1 WHEN 'high' THEN 2 WHEN 'medium' THEN 3 WHEN 'low' THEN 4 ELSE 5 END, id;"

echo "==> Writing $OUT/findings.json (compatible with jibser-ops/scripts/bevinding_import.py)..."
docker compose exec -T postgres psql -U artex -d artex -At -v ON_ERROR_STOP=1 -v default_host="$DEFAULT_HOST" <<'SQL' > "$OUT/findings.json"
SELECT json_build_object(
  'created_at', to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
  'findings', COALESCE(
    (SELECT json_agg(row_to_json(f)) FROM (
      SELECT
        id,
        task_id,
        severity,
        status,
        vulnclass AS vuln_class,
        COALESCE(NULLIF(name, ''), vulnclass) AS title,
        name,
        NULLIF(:'default_host', '') AS host,
        summary,
        evidence,
        report,
        worker,
        created_at
      FROM findings
      ORDER BY CASE severity
        WHEN 'critical' THEN 1
        WHEN 'high' THEN 2
        WHEN 'medium' THEN 3
        WHEN 'low' THEN 4
        ELSE 5
      END, id
    ) f),
    '[]'::json
  )
);
SQL

echo "==> Writing $OUT/findings.md..."
docker compose exec -T postgres psql -U artex -d artex -At -v ON_ERROR_STOP=1 <<'SQL' > "$OUT/findings.md"
SELECT format(
  E'## [#%s] [%s] %s (Task %s, %s)\n\n**Class:** %s | **Found:** %s\n\n### Summary\n%s\n\n### Evidence\n%s\n\n%s\n---\n',
  id,
  upper(severity),
  COALESCE(NULLIF(name, ''), vulnclass),
  task_id,
  status,
  vulnclass,
  to_char(created_at, 'YYYY-MM-DD HH24:MI UTC'),
  summary,
  evidence,
  CASE WHEN report <> '' THEN E'### Full Report\n' || report ELSE '' END
)
FROM findings
ORDER BY CASE severity
  WHEN 'critical' THEN 1
  WHEN 'high' THEN 2
  WHEN 'medium' THEN 3
  WHEN 'low' THEN 4
  ELSE 5
END, id;
SQL

{
  echo "exported_at_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "default_host=${DEFAULT_HOST:-unset}"
  echo "files:"
  (cd "$OUT" && sha256sum findings.json findings.md)
} > "$OUT/MANIFEST.txt"

echo ""
echo "==> Saved export to: $OUT"
echo "    - $OUT/findings.json"
echo "    - $OUT/findings.md"
echo "    - $OUT/MANIFEST.txt"
echo ""
echo "==> Next (run from your LAPTOP or control host, OUTSIDE any git repo):"
echo "    mkdir -p ~/schimmy-exports"
echo "    scp -r root@<HETZNER_IP>:$OUT ~/schimmy-exports/"
echo ""
echo "==> Import into jibser-ops (JB-722, deduplicated, raw PoCs stay outside git):"
echo "    python3 /home/jibser/jibser-ops/scripts/bevinding_import.py ~/schimmy-exports/$(basename "$OUT")/findings.json --bron artex --run artex-$(date -u +%Y-%m-%d)-target"
