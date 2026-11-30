#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${PG17_IMAGE:-postgres:17-alpine}"
CONTAINER="${WOS_PG_INCOMING_MATERIAL_CONTAINER:-codex-wos-incoming-material-pg17-$$}"
DATABASE="wos_prod_bootstrap_ci"
MIGRATION="supabase/migrations/20261129200000_wos_v1_incoming_material_and_spec_ux.sql"
ROLLBACK="docs/workshop-order-system/production-readiness/sql/WOS_V1_INCOMING_MATERIAL_AND_SPEC_UX_ROLLBACK_NOT_AUTHORIZED.sql"

fail() {
  printf 'WOS_V1_INCOMING_MATERIAL_PG17_FAILED=%s\n' "$1" >&2
  exit 1
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

[[ "$CONTAINER" =~ ^codex-wos-incoming-material-pg17-[A-Za-z0-9_.-]+$ ]] \
  || fail 'CONTAINER_NAME_NOT_OWNED'

docker run -d \
  --name "$CONTAINER" \
  --network none \
  -v "$ROOT:/work:ro" \
  --label com.hongda.wos.disposable-pg17=true \
  --label com.hongda.wos.test-purpose=wos-v1-incoming-material-spec-ux \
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

install_baseline() {
  local database="$1"
  apply_file "$database" tests/sql/wos_production_bootstrap_fixture.sql
  psql_db "$database" -q -1 \
    -f /work/supabase/production-bootstrap/20261123_app_schema.sql
  psql_db "$database" -q -1 \
    -c "SET wos_v1.production_migration_authorized = 'yes'" \
    -f /work/supabase/migrations/20261014102000_workshop_order_system_foundation.sql \
    -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_FOUNDATION_CONTAINMENT_NOT_AUTHORIZED.sql
  apply_file "$database" docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_P7_INSTALL.sql
  apply_file "$database" docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_P7_SERVICE_PROOF_SQL.sql
  apply_file "$database" docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_RUNTIME_FORWARD_NOT_AUTHORIZED.sql
  apply_file "$database" docs/workshop-order-system/production-readiness/sql/V1_APP_01_PROOF_RENEWAL_NOT_AUTHORIZED.sql
  apply_file "$database" supabase/migrations/20261126090000_wos_v1_production_m2_signoff.sql
  apply_file "$database" supabase/migrations/20261129170000_wos_manufacturing_project_library.sql
  apply_file "$database" tests/sql/wos-v1-manufacturing-project-library-pg17-assertions.sql
  psql_db "$database" -q \
    -c "SET wos_v1.auto_order_version_migration_authorized = 'YES'" \
    -f /work/supabase/migrations/20261129193000_wos_v1_auto_order_business_version.sql
}

function_sha() {
  local database="$1"
  psql_db "$database" -qAt -c "
    SELECT md5(string_agg(
      p.oid::regprocedure::text || ':' || md5(pg_get_functiondef(p.oid)),
      '|' ORDER BY p.oid::regprocedure::text
    ))
    FROM pg_proc p
    JOIN pg_namespace namespace ON namespace.oid = p.pronamespace
    WHERE namespace.nspname = 'public'
      AND p.oid::regprocedure::text IN (
        'wos_create_production_order(uuid,jsonb)',
        'wos_office_save_correction(uuid,integer,uuid,jsonb,text,boolean)',
        'wos_office_save_correction(uuid,integer,uuid,jsonb,text)',
        'wos_v1_manufacturing_spec_save(uuid,integer,boolean,text,text,text,text,text,text,text,integer,text,text,text,text,text,uuid)',
        'wos_v1_m2_spec_digest(uuid)',
        'wos_v1_manufacturing_order_list(uuid,uuid,text,text,date,date,text,integer,integer)',
        'wos_v1_manufacturing_order_get(uuid)',
        'wos_v1_manufacturing_project_get(uuid)'
      )
  "
}

function_acl_sha() {
  local database="$1"
  psql_db "$database" -qAt -c "
    SELECT md5(string_agg(
      p.oid::regprocedure::text || ':' || p.proowner::text || ':'
        || COALESCE(p.proacl::text, 'NULL'),
      '|' ORDER BY p.oid::regprocedure::text
    ))
    FROM pg_proc p
    JOIN pg_namespace namespace ON namespace.oid = p.pronamespace
    WHERE namespace.nspname = 'public'
      AND p.oid::regprocedure::text IN (
        'wos_create_production_order(uuid,jsonb)',
        'wos_office_save_correction(uuid,integer,uuid,jsonb,text,boolean)',
        'wos_office_save_correction(uuid,integer,uuid,jsonb,text)',
        'wos_v1_manufacturing_spec_save(uuid,integer,boolean,text,text,text,text,text,text,text,integer,text,text,text,text,text,uuid)',
        'wos_v1_m2_spec_digest(uuid)',
        'wos_v1_manufacturing_order_list(uuid,uuid,text,text,date,date,text,integer,integer)',
        'wos_v1_manufacturing_order_get(uuid)',
        'wos_v1_manufacturing_project_get(uuid)'
      )
  "
}

psql_db postgres -q -c "CREATE DATABASE $DATABASE"
install_baseline "$DATABASE"
BEFORE_MIGRATION_FUNCTIONS="$(function_sha "$DATABASE")"
BEFORE_MIGRATION_ACL="$(function_acl_sha "$DATABASE")"
LEGACY_ORDER_ID="$(psql_db "$DATABASE" -qAt -c "
  SELECT id::text
  FROM public.wos_production_orders
  ORDER BY created_at, id
  LIMIT 1
")"
[[ -n "$LEGACY_ORDER_ID" ]] || fail 'LEGACY_ORDER_FIXTURE_MISSING'
BEFORE_LEGACY_DIGEST="$(psql_db "$DATABASE" -qAt -c "
  SELECT public.wos_v1_m2_spec_digest('$LEGACY_ORDER_ID'::uuid)
")"
set +e
psql_db "$DATABASE" -q -f "/work/$MIGRATION" \
  >/tmp/wos-incoming-material-unauthorized.log 2>&1
UNAUTHORIZED_STATUS=$?
set -e
[[ "$UNAUTHORIZED_STATUS" -ne 0 ]] || fail 'MIGRATION_GUARD_NOT_ENFORCED'
grep -q 'WOS_INCOMING_MATERIAL_MIGRATION_NOT_AUTHORIZED' \
  /tmp/wos-incoming-material-unauthorized.log \
  || fail 'MIGRATION_GUARD_ERROR_MISSING'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM information_schema.columns
  WHERE table_schema='public'
    AND table_name='wos_production_orders'
    AND column_name='incoming_material_quantity'
")" = '0' ]] || fail 'UNAUTHORIZED_MIGRATION_CHANGED_SCHEMA'
psql_db "$DATABASE" -q \
  -c "SET wos_v1.incoming_material_migration_authorized = 'YES'" \
  -f "/work/$MIGRATION"
apply_file "$DATABASE" tests/sql/wos-v1-incoming-material-spec-ux-pg17-assertions.sql
AFTER_LEGACY_DIGEST="$(psql_db "$DATABASE" -qAt -c "
  SELECT public.wos_v1_m2_spec_digest('$LEGACY_ORDER_ID'::uuid)
")"
[[ "$AFTER_LEGACY_DIGEST" = "$BEFORE_LEGACY_DIGEST" ]] \
  || fail 'LEGACY_M2_DIGEST_CHANGED'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT has_function_privilege(
    'service_role',
    'public.wos_create_production_order(uuid,jsonb)',
    'EXECUTE'
  ) AND NOT has_function_privilege(
    'anon',
    'public.wos_create_production_order(uuid,jsonb)',
    'EXECUTE'
  ) AND has_function_privilege(
    'authenticated',
    'public.wos_create_production_order(uuid,jsonb)',
    'EXECUTE'
  )
")" = 't' ]] || fail 'CREATE_ORDER_ACL_MISMATCH'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT NOT (
      has_table_privilege('authenticated', 'public.wos_reference_images', 'INSERT')
      OR has_table_privilege('authenticated', 'public.wos_reference_images', 'UPDATE')
      OR has_table_privilege('authenticated', 'public.wos_reference_images', 'DELETE')
      OR has_table_privilege('authenticated', 'public.wos_reference_images', 'TRUNCATE')
      OR has_table_privilege('anon', 'public.wos_reference_images', 'INSERT')
      OR has_table_privilege('anon', 'public.wos_reference_images', 'UPDATE')
      OR has_table_privilege('anon', 'public.wos_reference_images', 'DELETE')
      OR has_table_privilege('anon', 'public.wos_reference_images', 'TRUNCATE')
    )
")" = 't' ]] || fail 'REFERENCE_IMAGE_DIRECT_WRITE_NOT_CONTAINED'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT NOT has_table_privilege(
    'authenticated',
    'public.wos_production_orders',
    'INSERT'
  ) AND NOT has_table_privilege(
    'anon',
    'public.wos_production_orders',
    'INSERT'
  )
")" = 't' ]] || fail 'DIRECT_ORDER_INSERT_ACL_NOT_CONTAINED'

PATRICK_VARIANT_ID="$(psql_db "$DATABASE" -qAt -c "
  SELECT variant.id
  FROM public.wos_manufacturing_product_variants variant
  JOIN public.wos_manufacturing_projects project
    ON project.id = variant.project_id
  WHERE project.project_name = '牙刷 TB315'
    AND variant.product_name = '派大星'
  LIMIT 1
")"
[[ -n "$PATRICK_VARIANT_ID" ]] || fail 'CONCURRENT_SPEC_VARIANT_MISSING'
set +e
psql_db "$DATABASE" -q -v variant_id="$PATRICK_VARIANT_ID" \
  -f /work/tests/sql/wos-v1-incoming-material-spec-concurrent-a.sql \
  >/tmp/wos-incoming-material-spec-a.log 2>&1 &
PID_A=$!
psql_db "$DATABASE" -q -v variant_id="$PATRICK_VARIANT_ID" \
  -f /work/tests/sql/wos-v1-incoming-material-spec-concurrent-b.sql \
  >/tmp/wos-incoming-material-spec-b.log 2>&1 &
PID_B=$!
wait "$PID_A"
STATUS_A=$?
wait "$PID_B"
STATUS_B=$?
set -e
if [[ "$STATUS_A" -eq 0 && "$STATUS_B" -ne 0 ]] \
  || [[ "$STATUS_A" -ne 0 && "$STATUS_B" -eq 0 ]]; then
  :
else
  fail 'CONCURRENT_SPEC_CAS_NOT_SERIALIZED'
fi
grep -Eq 'MANUFACTURING_SPEC_REVISION_CONFLICT' \
  /tmp/wos-incoming-material-spec-a.log \
  /tmp/wos-incoming-material-spec-b.log \
  || fail 'CONCURRENT_SPEC_CAS_LOSER_NOT_REJECTED'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM public.wos_manufacturing_spec_revisions
  WHERE variant_id = '$PATRICK_VARIANT_ID'::uuid
    AND revision_number = 2
")" = '1' ]] || fail 'CONCURRENT_SPEC_CAS_DUPLICATE_REVISION'

set +e
psql_db "$DATABASE" -q -v variant_id="$PATRICK_VARIANT_ID" \
  -f /work/tests/sql/wos-v1-incoming-material-spec-same-request.sql \
  >/tmp/wos-incoming-material-spec-same-a.log 2>&1 &
PID_A=$!
psql_db "$DATABASE" -q -v variant_id="$PATRICK_VARIANT_ID" \
  -f /work/tests/sql/wos-v1-incoming-material-spec-same-request.sql \
  >/tmp/wos-incoming-material-spec-same-b.log 2>&1 &
PID_B=$!
wait "$PID_A"
STATUS_A=$?
wait "$PID_B"
STATUS_B=$?
set -e
[[ "$STATUS_A" -eq 0 && "$STATUS_B" -eq 0 ]] \
  || fail 'CONCURRENT_SPEC_SAME_REQUEST_FAILED'
grep -q '"status": "SAVED"' \
  /tmp/wos-incoming-material-spec-same-a.log \
  /tmp/wos-incoming-material-spec-same-b.log \
  || fail 'CONCURRENT_SPEC_SAME_REQUEST_NOT_SAVED'
grep -q '"status": "REPLAYED"' \
  /tmp/wos-incoming-material-spec-same-a.log \
  /tmp/wos-incoming-material-spec-same-b.log \
  || fail 'CONCURRENT_SPEC_SAME_REQUEST_NOT_REPLAYED'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM public.wos_manufacturing_project_events
  WHERE request_id = '58300000-0000-4000-8000-000000000003'::uuid
")" = '1' ]] || fail 'CONCURRENT_SPEC_SAME_REQUEST_DUPLICATE_EVENT'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM public.wos_manufacturing_spec_revisions
  WHERE variant_id = '$PATRICK_VARIANT_ID'::uuid
    AND revision_number = 3
")" = '1' ]] || fail 'CONCURRENT_SPEC_SAME_REQUEST_DUPLICATE_REVISION'

SAME_REQUEST_ID='58400000-0000-4000-8000-000000000001'
set +e
psql_db "$DATABASE" -q \
  -v request_id="$SAME_REQUEST_ID" -v incoming_quantity=92 \
  -f /work/tests/sql/wos-v1-incoming-material-create-concurrent.sql \
  >/tmp/wos-incoming-material-create-same-a.log 2>&1 &
PID_A=$!
psql_db "$DATABASE" -q \
  -v request_id="$SAME_REQUEST_ID" -v incoming_quantity=92 \
  -f /work/tests/sql/wos-v1-incoming-material-create-concurrent.sql \
  >/tmp/wos-incoming-material-create-same-b.log 2>&1 &
PID_B=$!
wait "$PID_A"
STATUS_A=$?
wait "$PID_B"
STATUS_B=$?
set -e
[[ "$STATUS_A" -eq 0 && "$STATUS_B" -eq 0 ]] \
  || fail 'CONCURRENT_SAME_REQUEST_FAILED'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM public.wos_order_create_receipts
  WHERE request_id = '$SAME_REQUEST_ID'::uuid
")" = '1' ]] || fail 'CONCURRENT_SAME_REQUEST_DUPLICATE_RECEIPT'

DIFFERENT_REQUEST_ID='58400000-0000-4000-8000-000000000002'
set +e
psql_db "$DATABASE" -q \
  -v request_id="$DIFFERENT_REQUEST_ID" -v incoming_quantity=92 \
  -f /work/tests/sql/wos-v1-incoming-material-create-concurrent.sql \
  >/tmp/wos-incoming-material-create-diff-a.log 2>&1 &
PID_A=$!
psql_db "$DATABASE" -q \
  -v request_id="$DIFFERENT_REQUEST_ID" -v incoming_quantity=93 \
  -f /work/tests/sql/wos-v1-incoming-material-create-concurrent.sql \
  >/tmp/wos-incoming-material-create-diff-b.log 2>&1 &
PID_B=$!
wait "$PID_A"
STATUS_A=$?
wait "$PID_B"
STATUS_B=$?
set -e
if [[ "$STATUS_A" -eq 0 && "$STATUS_B" -ne 0 ]] \
  || [[ "$STATUS_A" -ne 0 && "$STATUS_B" -eq 0 ]]; then
  :
else
  fail 'CONCURRENT_IDEMPOTENCY_CONFLICT_NOT_SERIALIZED'
fi
grep -Eq 'IDEMPOTENCY_CONFLICT' \
  /tmp/wos-incoming-material-create-diff-a.log \
  /tmp/wos-incoming-material-create-diff-b.log \
  || fail 'CONCURRENT_IDEMPOTENCY_LOSER_NOT_REJECTED'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM public.wos_order_create_receipts
  WHERE request_id = '$DIFFERENT_REQUEST_ID'::uuid
")" = '1' ]] || fail 'CONCURRENT_IDEMPOTENCY_CREATED_DUPLICATE_RECEIPT'

set +e
psql_db "$DATABASE" -q \
  -c "SET wos_v1.incoming_material_rollback_authorized = 'YES'" \
  -f "/work/$ROLLBACK" \
  >/tmp/wos-incoming-material-populated-rollback.log 2>&1
POPULATED_ROLLBACK_STATUS=$?
set -e
[[ "$POPULATED_ROLLBACK_STATUS" -ne 0 ]] \
  || fail 'POPULATED_ROLLBACK_WAS_ALLOWED'
grep -q 'WOS_INCOMING_MATERIAL_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION' \
  /tmp/wos-incoming-material-populated-rollback.log \
  || fail 'POPULATED_ROLLBACK_GUARD_MISSING'

NO_CHANGE_ORDER_ID="$(psql_db "$DATABASE" -qAt -c "
  SELECT order_id::text
  FROM public.wos_office_no_change_receipts
  ORDER BY created_at, request_id
  LIMIT 1
")"
[[ -n "$NO_CHANGE_ORDER_ID" ]] || fail 'NO_CHANGE_RECEIPT_FIXTURE_MISSING'
psql_db "$DATABASE" -q -c "
  UPDATE public.wos_production_orders
  SET incoming_material_quantity = NULL
      ,incoming_material_arrival_date = NULL
      ,incoming_material_arrival_status = NULL
      ,film_quantity = NULL
      ,film_quantity_unit = NULL
      ,film_arrival_date = NULL
      ,film_arrival_status = NULL
      ,fixture_arrival_status = NULL
      ,fixture_expected_date = NULL
      ,roller_required = false
      ,roller_arrival_status = NULL
      ,roller_expected_date = NULL
  WHERE incoming_material_quantity IS NOT NULL;
  ALTER TABLE public.wos_production_order_batches
    DISABLE TRIGGER wos_production_order_batches_no_update;
  DELETE FROM public.wos_production_order_batches;
  ALTER TABLE public.wos_production_order_batches
    ENABLE TRIGGER wos_production_order_batches_no_update;
  DELETE FROM public.wos_additional_image_receipts;
" >/dev/null
set +e
psql_db "$DATABASE" -q \
  -c "SET wos_v1.incoming_material_rollback_authorized = 'YES'" \
  -f "/work/$ROLLBACK" \
  >/tmp/wos-incoming-material-no-change-rollback.log 2>&1
NO_CHANGE_ROLLBACK_STATUS=$?
set -e
[[ "$NO_CHANGE_ROLLBACK_STATUS" -ne 0 ]] \
  || fail 'NO_CHANGE_RECEIPT_ROLLBACK_WAS_ALLOWED'
grep -q 'WOS_INCOMING_MATERIAL_ROLLBACK_NO_CHANGE_RECEIPTS_REQUIRE_DECISION' \
  /tmp/wos-incoming-material-no-change-rollback.log \
  || fail 'NO_CHANGE_RECEIPT_ROLLBACK_GUARD_MISSING'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT to_regclass('public.wos_production_orders') IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM information_schema.columns
      WHERE table_schema='public'
        AND table_name='wos_production_orders'
        AND column_name='incoming_material_quantity'
    )
")" = 't' ]] || fail 'FAILED_ROLLBACK_DROPPED_PRODUCTION_COLUMN'

psql_db postgres -q -c "DROP DATABASE $DATABASE WITH (FORCE)"
psql_db postgres -q -c "CREATE DATABASE $DATABASE"
install_baseline "$DATABASE"
BEFORE_RESTORE_FUNCTIONS="$(function_sha "$DATABASE")"
BEFORE_RESTORE_ACL="$(function_acl_sha "$DATABASE")"
[[ "$BEFORE_RESTORE_FUNCTIONS" = "$BEFORE_MIGRATION_FUNCTIONS" ]] \
  || fail 'BASELINE_FUNCTION_SHA_CHANGED'
[[ "$BEFORE_RESTORE_ACL" = "$BEFORE_MIGRATION_ACL" ]] \
  || fail 'BASELINE_FUNCTION_ACL_CHANGED'
psql_db "$DATABASE" -q \
  -c "SET wos_v1.incoming_material_migration_authorized = 'YES'" \
  -f "/work/$MIGRATION"
psql_db "$DATABASE" -q \
  -c "SET wos_v1.incoming_material_rollback_authorized = 'YES'" \
  -f "/work/$ROLLBACK"
AFTER_ROLLBACK_FUNCTIONS="$(function_sha "$DATABASE")"
AFTER_ROLLBACK_ACL="$(function_acl_sha "$DATABASE")"
[[ "$AFTER_ROLLBACK_FUNCTIONS" = "$BEFORE_RESTORE_FUNCTIONS" ]] \
  || fail 'ROLLBACK_FUNCTION_RESTORE_NOT_EXACT'
[[ "$AFTER_ROLLBACK_ACL" = "$BEFORE_RESTORE_ACL" ]] \
  || fail 'ROLLBACK_FUNCTION_ACL_RESTORE_NOT_EXACT'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM information_schema.columns
  WHERE table_schema='public'
    AND table_name='wos_production_orders'
    AND column_name='incoming_material_quantity'
")" = '0' ]] || fail 'ROLLBACK_LEFT_INCOMING_COLUMN'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT to_regclass('public.wos_incoming_material_migration_snapshots') IS NULL
")" = 't' ]] || fail 'ROLLBACK_LEFT_SNAPSHOT_TABLE'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT to_regclass('public.wos_office_no_change_receipts') IS NULL
")" = 't' ]] || fail 'ROLLBACK_LEFT_NO_CHANGE_RECEIPTS'

psql_db "$DATABASE" -q \
  -c "SET wos_v1.incoming_material_migration_authorized = 'YES'" \
  -f "/work/$MIGRATION"
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM information_schema.columns
  WHERE table_schema='public'
    AND table_name='wos_production_orders'
    AND column_name='incoming_material_quantity'
")" = '1' ]] || fail 'ROLLBACK_REINSTALL_FAILED'

echo 'WOS_V1_INCOMING_MATERIAL_SPEC_UX_PG17=PASS'
echo 'WOS_V1_ORDER_QUANTITY_AND_INCOMING_PERSISTENCE=PASS'
echo 'WOS_V1_CREATE_AND_REVISION_IDEMPOTENCY=PASS'
echo 'WOS_V1_SPEC_NO_CHANGE_AND_CAS=PASS'
echo 'WOS_V1_INCOMING_MATERIAL_DATA_RETAINING_ROLLBACK=PASS'
