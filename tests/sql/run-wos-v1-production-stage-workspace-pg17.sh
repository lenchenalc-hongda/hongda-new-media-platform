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
  if docker exec "$CONTAINER" pg_isready -h 127.0.0.1 -U postgres -d fixture \
    >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
docker exec "$CONTAINER" pg_isready -h 127.0.0.1 -U postgres -d fixture >/dev/null

PSQL=(docker exec -i "$CONTAINER" psql -U postgres -d fixture -v ON_ERROR_STOP=1)

"${PSQL[@]}" \
  -f /work/tests/sql/wos-v1-qa-canonical-fixture-pg17-schema.sql \
  | tee "$LOG_DIR/schema.log"
"${PSQL[@]}" \
  -f /work/supabase/migrations/20261204180000_workshop_order_system_production_stage_workspace.sql \
  | tee "$LOG_DIR/forward.log"
"${PSQL[@]}" \
  -f /work/supabase/migrations/20261205100000_workshop_order_system_production_stage_origin_fix.sql \
  | tee "$LOG_DIR/corrective.log"
"${PSQL[@]}" \
  -f /work/tests/sql/wos-v1-production-stage-workspace-pg17-assertions.sql \
  | tee "$LOG_DIR/assertions.log"

function_snapshot() {
  docker exec "$CONTAINER" psql -U postgres -d "$1" -qAt -c "
    SELECT md5(COALESCE(string_agg(
      signature || '|' || definition || '|' || COALESCE(acl, ''),
      '||' ORDER BY signature
    ), ''))
    FROM (
      SELECT
        oid::regprocedure::text AS signature,
        pg_get_functiondef(oid) AS definition,
        proacl::text AS acl
      FROM pg_proc
      WHERE proname IN (
        'wos_v1_production_order_workspace',
        'wos_v1_production_stage_origins',
        'wos_v1_production_stage_key'
      )
      AND pronamespace = 'public'::regnamespace
    ) functions
  "
}

business_snapshot() {
  docker exec "$CONTAINER" psql -U postgres -d "$1" -qAt -c "
    SELECT md5(
      (SELECT count(*)::text FROM public.wos_production_orders)
      || '|' || (
        SELECT COALESCE(string_agg(to_jsonb(orders)::text, ',' ORDER BY id), '')
        FROM public.wos_production_orders orders
      )
      || '|' || (
        SELECT COALESCE(string_agg(to_jsonb(history)::text, ',' ORDER BY id), '')
        FROM public.wos_status_history history
      )
    )
  "
}

deny_rollback() {
  local name="$1"
  shift
  set +e
  "$@" > "$LOG_DIR/rollback-$name.log" 2>&1
  local status=$?
  set -e
  if [[ "$status" -eq 0 ]] \
    || ! grep -q 'WOS_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_REQUIRES_AUTHORIZATION' \
      "$LOG_DIR/rollback-$name.log"; then
    echo "ROLLBACK_DENIAL_${name^^}=FAIL"
    cat "$LOG_DIR/rollback-$name.log"
    exit 1
  fi
}

FUNCTIONS_BEFORE_DENIAL="$(function_snapshot fixture)"
BUSINESS_BEFORE_DENIAL="$(business_snapshot fixture)"

deny_rollback unset \
  docker exec -i "$CONTAINER" psql -U postgres -d fixture -v ON_ERROR_STOP=1 \
    -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_NOT_AUTHORIZED.sql
deny_rollback empty \
  docker exec -i "$CONTAINER" psql -U postgres -d fixture -v ON_ERROR_STOP=1 \
    -c "SET wos_v1.production_stage_workspace_rollback_authorized=''" \
    -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_NOT_AUTHORIZED.sql
deny_rollback no \
  docker exec -i "$CONTAINER" psql -U postgres -d fixture -v ON_ERROR_STOP=1 \
    -c "SET wos_v1.production_stage_workspace_rollback_authorized='no'" \
    -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_NOT_AUTHORIZED.sql

[[ "$(function_snapshot fixture)" = "$FUNCTIONS_BEFORE_DENIAL" ]] \
  || { echo 'ROLLBACK_DENIAL_FUNCTIONS_CHANGED=FAIL'; exit 1; }
[[ "$(business_snapshot fixture)" = "$BUSINESS_BEFORE_DENIAL" ]] \
  || { echo 'ROLLBACK_DENIAL_BUSINESS_CHANGED=FAIL'; exit 1; }

docker exec "$CONTAINER" createdb -U postgres fixture_rollback_mismatch
set +e
docker exec -i "$CONTAINER" psql -U postgres -d fixture_rollback_mismatch \
  -v ON_ERROR_STOP=1 \
  -c "SET wos_v1.production_stage_workspace_rollback_authorized='yes'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_NOT_AUTHORIZED.sql \
  > "$LOG_DIR/rollback-target-mismatch.log" 2>&1
MISMATCH_STATUS=$?
set -e
if [[ "$MISMATCH_STATUS" -eq 0 ]] \
  || ! grep -q 'WOS_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_TARGET_MISMATCH' \
    "$LOG_DIR/rollback-target-mismatch.log"; then
  echo 'ROLLBACK_TARGET_MISMATCH=FAIL'
  cat "$LOG_DIR/rollback-target-mismatch.log"
  exit 1
fi

ROLLBACK_COUNT_BEFORE="$(business_snapshot fixture)"
"${PSQL[@]}" \
  -c "SET wos_v1.production_stage_workspace_rollback_authorized='yes'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_NOT_AUTHORIZED.sql \
  | tee "$LOG_DIR/rollback.log"
ROLLBACK_COUNT_AFTER="$(business_snapshot fixture)"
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
[[ "$(business_snapshot fixture)" = "$ROLLBACK_COUNT_BEFORE" ]] \
  || { echo 'ROLLBACK_SUCCESS_BUSINESS_CHANGED=FAIL'; exit 1; }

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
ROLLBACK_UNSET_DENIED=PASS
ROLLBACK_EMPTY_DENIED=PASS
ROLLBACK_NO_DENIED=PASS
ROLLBACK_REJECTION_PRESERVES_FUNCTIONS=PASS
ROLLBACK_REJECTION_BUSINESS_PRESERVED=PASS
ROLLBACK_TARGET_MISMATCH_DENIED=PASS
ROLLBACK_YES_ALLOWED_IN_TEMP_DB=PASS
ROLLBACK_BUSINESS_DATA_PRESERVED=PASS
RESULT
