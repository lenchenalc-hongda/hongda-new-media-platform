#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${PG17_IMAGE:-postgres:17-alpine}"
CONTAINER="${WOS_WORKSHOP_REVIEW_DOCUMENTS_CONTAINER:-codex-wos-review-documents-pg17-$$}"
DATABASE="wos_prod_bootstrap_ci"
RESTORE_DATABASE="wos_v1_rollback_ci"

fail() {
  printf 'WOS_WORKSHOP_REVIEW_DOCUMENTS_PG17_FAILED=%s\n' "$1" >&2
  exit 1
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

[[ "$CONTAINER" =~ ^codex-wos-review-documents-pg17-[A-Za-z0-9_.-]+$ ]] \
  || fail 'CONTAINER_NAME_NOT_OWNED'

docker run -d \
  --name "$CONTAINER" \
  --network none \
  -v "$ROOT:/work:ro" \
  --label com.hongda.wos.disposable-pg17=true \
  --label com.hongda.wos.test-purpose=wos-review-documents \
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

setup_database() {
  local database="$1"
  psql_db "$database" -q \
    -f /work/tests/sql/wos_production_bootstrap_fixture.sql
  psql_db "$database" -q -1 \
    -f /work/supabase/production-bootstrap/20261123_app_schema.sql
  psql_db "$database" -q -1 \
    -c "SET wos_v1.production_migration_authorized = 'yes'" \
    -f /work/supabase/migrations/20261014102000_workshop_order_system_foundation.sql \
    -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_FOUNDATION_CONTAINMENT_NOT_AUTHORIZED.sql
  apply_file "$database" \
    docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_P7_INSTALL.sql
  apply_file "$database" \
    docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_P7_SERVICE_PROOF_SQL.sql
  psql_db "$database" -q \
    -c "SET wos_v1.production_migration_authorized = 'yes'" \
    -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_RUNTIME_FORWARD_NOT_AUTHORIZED.sql
  psql_db "$database" -q \
    -c "SET wos_v1.production_migration_authorized = 'yes'" \
    -f /work/supabase/migrations/20261128162000_wos_v1_proof_renewal_v2plus.sql
  apply_file "$database" \
    supabase/migrations/20261126090000_wos_v1_production_m2_signoff.sql
}

psql_db postgres -q -c "CREATE DATABASE $DATABASE"
setup_database "$DATABASE"

BEFORE_PROTECTED_FUNCTIONS="$(psql_db "$DATABASE" -qAt -c "
  SELECT md5(string_agg(
    function_row.oid::regprocedure::text || ':' ||
      md5(pg_get_functiondef(function_row.oid)),
    '|' ORDER BY function_row.oid::regprocedure::text
  ))
  FROM pg_proc function_row
  WHERE function_row.oid::regprocedure::text IN (
    'wos_create_production_order(uuid,jsonb)',
    'wos_submit_production_order(uuid,integer,text,uuid)',
    'wos_operator_review_correction(uuid,integer,uuid,text)',
    'wos_v1_m2_action(uuid,integer,uuid,text,jsonb)',
    'wos_v1_authorize_production_start(uuid,integer,uuid,uuid,text)'
  )
")"

psql_db "$DATABASE" -q \
  -c "SET wos_v1.workshop_review_to_material_authorized = 'YES'" \
  -f /work/supabase/migrations/20261201090000_workshop_order_system_review_documents.sql
psql_db "$DATABASE" -q \
  -c "SET wos_v1.operator_accept_note_optional_authorized = 'YES'" \
  -f /work/supabase/migrations/20261204150000_wos_operator_accept_note_optional.sql

AFTER_PROTECTED_FUNCTIONS="$(psql_db "$DATABASE" -qAt -c "
  SELECT md5(string_agg(
    function_row.oid::regprocedure::text || ':' ||
      md5(pg_get_functiondef(function_row.oid)),
    '|' ORDER BY function_row.oid::regprocedure::text
  ))
  FROM pg_proc function_row
  WHERE function_row.oid::regprocedure::text IN (
    'wos_create_production_order(uuid,jsonb)',
    'wos_submit_production_order(uuid,integer,text,uuid)',
    'wos_operator_review_correction(uuid,integer,uuid,text)',
    'wos_v1_m2_action(uuid,integer,uuid,text,jsonb)',
    'wos_v1_authorize_production_start(uuid,integer,uuid,uuid,text)'
  )
")"
[[ "$BEFORE_PROTECTED_FUNCTIONS" = "$AFTER_PROTECTED_FUNCTIONS" ]] \
  || fail 'PROTECTED_M2_OR_REVISION_FUNCTION_CHANGED'

apply_file "$DATABASE" \
  tests/sql/wos-v1-workshop-review-material-pg17-assertions.sql

set +e
psql_db "$DATABASE" -q \
  -c "SET wos_v1.workshop_review_to_material_rollback_authorized = 'YES'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_WORKSHOP_REVIEW_TO_MATERIAL_ROLLBACK_NOT_AUTHORIZED.sql \
  >/tmp/wos-review-documents-rollback.log 2>&1
ROLLBACK_STATUS=$?
set -e
[[ "$ROLLBACK_STATUS" -ne 0 ]] || fail 'ROLLBACK_ACCEPTED_NEW_REVIEW_DATA'
grep -q \
  'WOS_WORKSHOP_REVIEW_TO_MATERIAL_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION' \
  /tmp/wos-review-documents-rollback.log \
  || fail 'ROLLBACK_DATA_GUARD_WRONG_ERROR'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT to_regclass(
    'public.wos_operator_review_documents_migration_snapshots'
  ) IS NOT NULL
")" = 't' ]] || fail 'FAILED_ROLLBACK_DESTROYED_SNAPSHOT'

psql_db postgres -q -c "CREATE DATABASE $RESTORE_DATABASE"
setup_database "$RESTORE_DATABASE"
psql_db "$RESTORE_DATABASE" -q \
  -c "SET wos_v1.workshop_review_to_material_authorized = 'YES'" \
  -f /work/supabase/migrations/20261201090000_workshop_order_system_review_documents.sql

BEFORE_ROLLBACK_FUNCTION="$(psql_db "$RESTORE_DATABASE" -qAt -c "
  SELECT pg_get_functiondef(
    'public.wos_operator_review_correction(uuid,integer,uuid,text)'::regprocedure
  ) || pg_get_functiondef(
    'public.wos_v1_m2_action(uuid,integer,uuid,text,jsonb)'::regprocedure
  )
")"
psql_db "$RESTORE_DATABASE" -q \
  -c "SET wos_v1.workshop_review_to_material_rollback_authorized = 'YES'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_WORKSHOP_REVIEW_TO_MATERIAL_ROLLBACK_NOT_AUTHORIZED.sql
AFTER_ROLLBACK_FUNCTION="$(psql_db "$RESTORE_DATABASE" -qAt -c "
  SELECT pg_get_functiondef(
    'public.wos_operator_review_correction(uuid,integer,uuid,text)'::regprocedure
  ) || pg_get_functiondef(
    'public.wos_v1_m2_action(uuid,integer,uuid,text,jsonb)'::regprocedure
  )
")"
[[ "$BEFORE_ROLLBACK_FUNCTION" = "$AFTER_ROLLBACK_FUNCTION" ]] \
  || fail 'ROLLBACK_CHANGED_PROTECTED_FUNCTION'

[[ "$(psql_db "$RESTORE_DATABASE" -qAt -c "
  SELECT to_regclass(
    'public.wos_operator_review_documents_migration_snapshots'
  ) IS NULL
  AND pg_get_constraintdef((
    SELECT constraint_row.oid
    FROM pg_constraint constraint_row
    WHERE constraint_row.conrelid =
      'public.wos_operator_action_receipts'::regclass
      AND constraint_row.conname =
        'wos_operator_action_receipts_action_check'
  )) = 'CHECK ((action = ANY (ARRAY[''ACCEPT''::text, ''RETURN_FOR_INFORMATION''::text])))'
")" = 't' ]] || fail 'ROLLBACK_DID_NOT_RESTORE_CONSTRAINT'

echo 'WOS_WORKSHOP_REVIEW_DOCUMENTS_PG17=PASS'
echo 'WOS_WORKSHOP_REVIEW_DOCUMENTS_NO_CLOUD_CONNECTION=PASS'
echo 'WOS_WORKSHOP_REVIEW_DOCUMENTS_DATA_RETAINING_ROLLBACK=PASS'
