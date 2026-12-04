#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${PG17_IMAGE:-postgres:17-alpine}"
CONTAINER="${WOS_PG_AUTO_VERSION_CONTAINER:-codex-wos-auto-order-version-pg17-$$}"
DATABASE="wos_prod_bootstrap_ci"

fail() {
  printf 'WOS_V1_AUTO_ORDER_VERSION_PG17_FAILED=%s\n' "$1" >&2
  exit 1
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

[[ "$CONTAINER" =~ ^codex-wos-auto-order-version-pg17-[A-Za-z0-9_.-]+$ ]] \
  || fail 'CONTAINER_NAME_NOT_OWNED'

docker run -d \
  --name "$CONTAINER" \
  --network none \
  -v "$ROOT:/work:ro" \
  --label com.hongda.wos.disposable-pg17=true \
  --label com.hongda.wos.test-purpose=wos-v1-auto-order-version \
  -e POSTGRES_PASSWORD=postgres \
  "$IMAGE" >/dev/null

for _ in {1..30}; do
  if docker exec "$CONTAINER" pg_isready -U postgres >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
docker exec "$CONTAINER" pg_isready -U postgres >/dev/null 2>&1 \
  || fail 'POSTGRES_NOT_READY'

psql_db() {
  local database="$1"
  shift
  docker exec -i "$CONTAINER" psql \
    -X -v ON_ERROR_STOP=1 -U postgres -d "$database" "$@"
}

apply_file() {
  local database="$1"
  local file="$2"
  psql_db "$database" -q -f "/work/$file"
}

psql_db postgres -q -c "CREATE DATABASE $DATABASE"
apply_file "$DATABASE" tests/sql/wos_production_bootstrap_fixture.sql
psql_db "$DATABASE" -q -1 \
  -f /work/supabase/production-bootstrap/20261123_app_schema.sql
psql_db "$DATABASE" -q -1 \
  -c "SET wos_v1.production_migration_authorized = 'yes'" \
  -f /work/supabase/migrations/20261014102000_workshop_order_system_foundation.sql \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_FOUNDATION_CONTAINMENT_NOT_AUTHORIZED.sql
apply_file "$DATABASE" docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_P7_INSTALL.sql
apply_file "$DATABASE" docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_P7_SERVICE_PROOF_SQL.sql
apply_file "$DATABASE" docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_RUNTIME_FORWARD_NOT_AUTHORIZED.sql
apply_file "$DATABASE" docs/workshop-order-system/production-readiness/sql/V1_APP_01_PROOF_RENEWAL_NOT_AUTHORIZED.sql
apply_file "$DATABASE" supabase/migrations/20261126090000_wos_v1_production_m2_signoff.sql
apply_file "$DATABASE" supabase/migrations/20261129170000_wos_manufacturing_project_library.sql
apply_file "$DATABASE" tests/sql/wos-v1-manufacturing-project-library-pg17-assertions.sql
psql_db "$DATABASE" -q \
  -c "SET wos_v1.auto_order_version_migration_authorized = 'YES'" \
  -f /work/supabase/migrations/20261129193000_wos_v1_auto_order_business_version.sql
psql_db "$DATABASE" -q \
  -c "SET wos_v1.operator_optional_notes_authorized = 'YES'" \
  -f /work/supabase/migrations/20261204170000_wos_operator_optional_notes.sql
apply_file "$DATABASE" tests/sql/wos-v1-auto-order-business-version-pg17-assertions.sql

REQUEST_A='56000000-0000-4000-8000-000000000001'
REQUEST_B='56000000-0000-4000-8000-000000000002'
set +e
psql_db "$DATABASE" -q -v request_id="$REQUEST_A" \
  -f /work/tests/sql/wos-v1-auto-order-concurrent.sql \
  >/tmp/wos-auto-order-concurrent-a.log 2>&1 &
PID_A=$!
psql_db "$DATABASE" -q -v request_id="$REQUEST_B" \
  -f /work/tests/sql/wos-v1-auto-order-concurrent.sql \
  >/tmp/wos-auto-order-concurrent-b.log 2>&1 &
PID_B=$!
wait "$PID_A"
STATUS_A=$?
wait "$PID_B"
STATUS_B=$?
set -e
[[ "$STATUS_A" -eq 0 && "$STATUS_B" -eq 0 ]] \
  || fail 'CONCURRENT_CREATE_FAILED'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(DISTINCT receipt.response_json->>'orderNumber')::text
  FROM public.wos_order_create_receipts receipt
  WHERE receipt.request_id IN ('$REQUEST_A'::uuid, '$REQUEST_B'::uuid)
")" = '2' ]] || fail 'CONCURRENT_ORDER_NUMBER_DUPLICATE'

set +e
psql_db "$DATABASE" -q \
  -c "SET wos_v1.auto_order_version_rollback_authorized = 'YES'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_AUTO_ORDER_BUSINESS_VERSION_ROLLBACK_NOT_AUTHORIZED.sql \
  >/tmp/wos-auto-order-rollback.log 2>&1
ROLLBACK_STATUS=$?
set -e
[[ "$ROLLBACK_STATUS" -ne 0 ]] || fail 'ROLLBACK_ACCEPTED_NEW_BUSINESS_DATA'
grep -q 'WOS_AUTO_ORDER_VERSION_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION' \
  /tmp/wos-auto-order-rollback.log \
  || fail 'ROLLBACK_DATA_GUARD_WRONG_ERROR'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM public.wos_auto_order_version_migration_snapshots
")" != '0' ]] || fail 'FAILED_ROLLBACK_DESTROYED_SNAPSHOT'

RESTORE_DATABASE='wos_v1_rollback_ci'
psql_db postgres -q -c "CREATE DATABASE $RESTORE_DATABASE"
apply_file "$RESTORE_DATABASE" tests/sql/wos_production_bootstrap_fixture.sql
psql_db "$RESTORE_DATABASE" -q -1 \
  -f /work/supabase/production-bootstrap/20261123_app_schema.sql
psql_db "$RESTORE_DATABASE" -q -1 \
  -c "SET wos_v1.production_migration_authorized = 'yes'" \
  -f /work/supabase/migrations/20261014102000_workshop_order_system_foundation.sql \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_FOUNDATION_CONTAINMENT_NOT_AUTHORIZED.sql
apply_file "$RESTORE_DATABASE" docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_P7_INSTALL.sql
apply_file "$RESTORE_DATABASE" docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_P7_SERVICE_PROOF_SQL.sql
psql_db "$RESTORE_DATABASE" -q \
  -c "SET wos_v1.production_migration_authorized = 'yes'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_RUNTIME_FORWARD_NOT_AUTHORIZED.sql
psql_db "$RESTORE_DATABASE" -q \
  -c "SET wos_v1.production_migration_authorized = 'yes'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/V1_APP_01_PROOF_RENEWAL_NOT_AUTHORIZED.sql
apply_file "$RESTORE_DATABASE" supabase/migrations/20261126090000_wos_v1_production_m2_signoff.sql
psql_db "$RESTORE_DATABASE" -q \
  -c "SET wos_v1.manufacturing_projects_migration_authorized = 'yes'" \
  -f /work/supabase/migrations/20261129170000_wos_manufacturing_project_library.sql

BEFORE_FUNCTIONS="$(psql_db "$RESTORE_DATABASE" -qAt -c "
  SELECT md5(string_agg(
    p.oid::regprocedure::text || ':' || md5(pg_get_functiondef(p.oid)),
    '|' ORDER BY p.oid::regprocedure::text
  ))
  FROM pg_proc p
  JOIN pg_namespace namespace ON namespace.oid = p.pronamespace
  WHERE namespace.nspname = 'public'
    AND p.oid::regprocedure::text IN (
      'wos_create_production_order(uuid,jsonb)',
      'wos_office_save_correction(uuid,integer,uuid,jsonb,text)',
      'wos_office_resubmit_order(uuid,integer,uuid,text)',
      'wos_v1_m2_spec_digest(uuid)'
    )
")"
psql_db "$RESTORE_DATABASE" -q \
  -c "SET wos_v1.auto_order_version_migration_authorized = 'YES'" \
  -f /work/supabase/migrations/20261129193000_wos_v1_auto_order_business_version.sql
psql_db "$RESTORE_DATABASE" -q \
  -c "SET wos_v1.auto_order_version_rollback_authorized = 'YES'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_AUTO_ORDER_BUSINESS_VERSION_ROLLBACK_NOT_AUTHORIZED.sql
AFTER_FUNCTIONS="$(psql_db "$RESTORE_DATABASE" -qAt -c "
  SELECT md5(string_agg(
    p.oid::regprocedure::text || ':' || md5(pg_get_functiondef(p.oid)),
    '|' ORDER BY p.oid::regprocedure::text
  ))
  FROM pg_proc p
  JOIN pg_namespace namespace ON namespace.oid = p.pronamespace
  WHERE namespace.nspname = 'public'
    AND p.oid::regprocedure::text IN (
      'wos_create_production_order(uuid,jsonb)',
      'wos_office_save_correction(uuid,integer,uuid,jsonb,text)',
      'wos_office_resubmit_order(uuid,integer,uuid,text)',
      'wos_v1_m2_spec_digest(uuid)'
    )
")"
[[ "$BEFORE_FUNCTIONS" = "$AFTER_FUNCTIONS" ]] \
  || fail 'ROLLBACK_FUNCTION_RESTORE_NOT_EXACT'
[[ "$(psql_db "$RESTORE_DATABASE" -qAt -c "
  SELECT to_regclass('public.wos_auto_order_version_migration_snapshots') IS NULL
")" = 't' ]] || fail 'ROLLBACK_LEFT_SNAPSHOT_TABLE'

echo 'WOS_V1_AUTO_ORDER_VERSION_PG17=PASS'
echo 'WOS_V1_ORDER_NUMBER_CONCURRENCY_AND_IDEMPOTENCY=PASS'
echo 'WOS_V1_BUSINESS_VERSION_NO_CHANGE_AND_CAS=PASS'
echo 'WOS_V1_WORKFLOW_VERSION_SEPARATION=PASS'
echo 'WOS_V1_LEGACY_AND_IMAGE_EVIDENCE_COMPAT=PASS'
