#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
IMAGE="${PG17_IMAGE:-postgres:17-alpine}"
CONTAINER="wos-production-stage-workspace-pg17-$$"
LOG_DIR="${LOG_DIR:-/tmp/wos-production-stage-workspace-pg17}"
mkdir -p "$LOG_DIR"

cleanup() {
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

docker info >/dev/null
docker run -d \
  --name "$CONTAINER" \
  -e POSTGRES_PASSWORD=fixture \
  -e POSTGRES_DB=fixture \
  -v "$ROOT:/work:ro" \
  "$IMAGE" >/dev/null

for _ in $(seq 1 60); do
  if docker exec "$CONTAINER" pg_isready -U postgres -d fixture \
    >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
docker exec "$CONTAINER" pg_isready -U postgres -d fixture >/dev/null

PSQL=(docker exec -i "$CONTAINER" psql -U postgres -d fixture -v ON_ERROR_STOP=1)

"${PSQL[@]}" \
  -f /work/tests/sql/wos-v1-qa-canonical-fixture-pg17-schema.sql \
  | tee "$LOG_DIR/schema.log"
"${PSQL[@]}" \
  -f /work/supabase/migrations/20261204180000_workshop_order_system_production_stage_workspace.sql \
  | tee "$LOG_DIR/forward.log"
"${PSQL[@]}" \
  -f /work/tests/sql/wos-v1-production-stage-workspace-pg17-assertions.sql \
  | tee "$LOG_DIR/assertions.log"

ROLLBACK_COUNT_BEFORE=$(
  docker exec "$CONTAINER" psql -U postgres -d fixture -qAt \
    -c 'SELECT count(*) FROM public.wos_production_orders'
)
"${PSQL[@]}" \
  -c "SET wos_v1.production_stage_workspace_rollback_authorized='yes'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_NOT_AUTHORIZED.sql \
  | tee "$LOG_DIR/rollback.log"
ROLLBACK_COUNT_AFTER=$(
  docker exec "$CONTAINER" psql -U postgres -d fixture -qAt \
    -c 'SELECT count(*) FROM public.wos_production_orders'
)
[[ "$ROLLBACK_COUNT_BEFORE" = "$ROLLBACK_COUNT_AFTER" ]] \
  || { echo 'ROLLBACK_DATA_PRESERVATION=FAIL'; exit 1; }
ROLLBACK_FUNCTION_COUNT=$(
  docker exec "$CONTAINER" psql -U postgres -d fixture -qAt \
    -c "SELECT count(*) FROM pg_proc WHERE proname IN (
      'wos_v1_production_order_workspace',
      'wos_v1_production_stage_origins',
      'wos_v1_production_stage_key'
    )"
)
[[ "$ROLLBACK_FUNCTION_COUNT" = '0' ]] \
  || { echo 'ROLLBACK_FUNCTION_REMOVAL=FAIL'; exit 1; }

cat <<'RESULT' | tee "$LOG_DIR/result.txt"
PG17_SERVER=17
WORKSPACE_SECURITY=SECURITY_INVOKER
WORKSPACE_ACL=PASS
WORKSPACE_STAGE_MAPPING=PASS
WORKSPACE_HISTORY_ANCHOR=PASS
WORKSPACE_COUNTS=PASS
WORKSPACE_PAGINATION_OVER_50=PASS
WORKSPACE_SALES_SCOPE=PASS
WORKSPACE_VIEWER_DENIAL=PASS
WORKSPACE_READ_ONLY=PASS
WORKSPACE_ROLLBACK_DATA_RETAINED=PASS
RESULT
