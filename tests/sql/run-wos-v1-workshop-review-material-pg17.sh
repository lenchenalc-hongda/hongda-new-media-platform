#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${PG17_IMAGE:-postgres:17-alpine}"
CONTAINER="${WOS_WORKSHOP_REVIEW_DOCUMENTS_CONTAINER:-codex-wos-review-documents-pg17-$$}"
DATABASE="wos_prod_bootstrap_ci"
RESTORE_DATABASE="wos_v1_rollback_ci"
SHORT_NOTE_DATABASE="wos_p8_replay_ci"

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

psql_db "$DATABASE" -q \
  -c "SET wos_v1.operator_optional_notes_authorized = 'YES'" \
  -f /work/supabase/migrations/20261204170000_wos_operator_optional_notes.sql

apply_file "$DATABASE" \
  tests/sql/wos-v1-workshop-review-material-pg17-assertions.sql

set +e
psql_db "$DATABASE" -q \
  -c "SET wos_v1.operator_optional_notes_rollback_authorized = 'YES'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_OPERATOR_OPTIONAL_NOTES_ROLLBACK_NOT_AUTHORIZED.sql \
  >/tmp/wos-operator-optional-notes-rollback.log 2>&1
OPTIONAL_ROLLBACK_STATUS=$?
set -e
[[ "$OPTIONAL_ROLLBACK_STATUS" -ne 0 ]] \
  || fail 'OPTIONAL_NOTES_ROLLBACK_ACCEPTED_NEW_NO_NOTE_HISTORY'
grep -q \
  'WOS_OPERATOR_OPTIONAL_NOTES_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION' \
  /tmp/wos-operator-optional-notes-rollback.log \
  || fail 'OPTIONAL_NOTES_ROLLBACK_DATA_GUARD_WRONG_ERROR'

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
psql_db "$RESTORE_DATABASE" -q \
  -c "SET wos_v1.operator_optional_notes_authorized = 'YES'" \
  -f /work/supabase/migrations/20261204170000_wos_operator_optional_notes.sql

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

psql_db "$RESTORE_DATABASE" -q \
  -c "SET wos_v1.operator_optional_notes_rollback_authorized = 'YES'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_OPERATOR_OPTIONAL_NOTES_ROLLBACK_NOT_AUTHORIZED.sql

[[ "$(psql_db "$RESTORE_DATABASE" -qAt -c "
  SELECT count(*) = 2
    AND bool_and(
      pg_get_functiondef(to_regprocedure(snapshot.object_name))
      = snapshot.definition
    )
  FROM public.wos_operator_optional_note_migration_snapshots snapshot
  WHERE snapshot.object_name LIKE 'wos_%'
")" = 't' ]] || fail 'OPTIONAL_NOTES_ROLLBACK_FUNCTION_NOT_EXACT'

psql_db postgres -q -c "CREATE DATABASE $SHORT_NOTE_DATABASE"
setup_database "$SHORT_NOTE_DATABASE"
psql_db "$SHORT_NOTE_DATABASE" -q \
  -c "SET wos_v1.workshop_review_to_material_authorized = 'YES'" \
  -f /work/supabase/migrations/20261201090000_workshop_order_system_review_documents.sql
psql_db "$SHORT_NOTE_DATABASE" -q \
  -c "SET wos_v1.operator_optional_notes_authorized = 'YES'" \
  -f /work/supabase/migrations/20261204170000_wos_operator_optional_notes.sql
psql_db "$SHORT_NOTE_DATABASE" -q <<'SQL'
INSERT INTO public.organizations (id, name)
VALUES (
  '10000000-0000-4000-8000-000000000099',
  'Optional Note Guard Org'
);

INSERT INTO auth.users (id, email)
VALUES (
  '21000000-0000-4000-8000-000000000099',
  'optional-note-guard@example.test'
);

INSERT INTO public.profiles (
  id,
  user_id,
  org_id,
  full_name,
  email,
  role,
  is_active
) VALUES (
  '20000000-0000-4000-8000-000000000099',
  '21000000-0000-4000-8000-000000000099',
  '10000000-0000-4000-8000-000000000099',
  'Optional Note Guard Operator',
  'optional-note-guard@example.test',
  'operator',
  true
);
SQL

SHORT_WRITER_LOG='/tmp/wos-operator-optional-notes-short-writer.log'
SHORT_ROLLBACK_LOG='/tmp/wos-operator-optional-notes-short-rollback.log'
psql_db "$SHORT_NOTE_DATABASE" -q >"$SHORT_WRITER_LOG" 2>&1 <<'SQL' &
BEGIN;
SELECT pg_advisory_xact_lock_shared(
  hashtextextended('wos-operator-optional-notes-v1.2', 0)
);
INSERT INTO public.wos_status_history (
  organization_id,
  entity_type,
  entity_id,
  previous_status,
  next_status,
  actor_profile_id,
  actor_role,
  reason_code,
  note,
  metadata
) VALUES (
  '10000000-0000-4000-8000-000000000099',
  'PRODUCTION_ORDER',
  '81000000-0000-4000-8000-000000000099',
  'WORKSHOP_REVIEW',
  'WAITING_MATERIAL',
  '20000000-0000-4000-8000-000000000099',
  'operator',
  'P2_OPERATOR_REVIEW_DOCUMENTS',
  '短',
  '{"syntheticShortOptionalNote":true}'::jsonb
);
SELECT pg_sleep(2);
COMMIT;
SQL
SHORT_WRITER_PID=$!
sleep 0.4
set +e
psql_db "$SHORT_NOTE_DATABASE" -q \
  -c "SET wos_v1.operator_optional_notes_rollback_authorized = 'YES'" \
  -f /work/docs/workshop-order-system/production-readiness/sql/WOS_V1_OPERATOR_OPTIONAL_NOTES_ROLLBACK_NOT_AUTHORIZED.sql \
  >"$SHORT_ROLLBACK_LOG" 2>&1
SHORT_ROLLBACK_STATUS=$?
wait "$SHORT_WRITER_PID"
SHORT_WRITER_STATUS=$?
set -e
[[ "$SHORT_WRITER_STATUS" -eq 0 ]] \
  || fail 'SHORT_NOTE_RACE_WRITER_FAILED'
[[ "$SHORT_ROLLBACK_STATUS" -ne 0 ]] \
  || fail 'OPTIONAL_NOTES_ROLLBACK_ACCEPTED_SHORT_NOTE_HISTORY'
grep -q \
  'WOS_OPERATOR_OPTIONAL_NOTES_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION' \
  "$SHORT_ROLLBACK_LOG" \
  || fail 'OPTIONAL_NOTES_SHORT_ROLLBACK_GUARD_WRONG_ERROR'
[[ "$(psql_db "$SHORT_NOTE_DATABASE" -qAt -c "
  SELECT count(*)
  FROM public.wos_status_history
  WHERE reason_code = 'P2_OPERATOR_REVIEW_DOCUMENTS'
    AND note = '短'
")" = '1' ]] || fail 'SHORT_NOTE_RACE_HISTORY_MISSING'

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
echo 'WOS_OPERATOR_OPTIONAL_NOTES_PG17=PASS'
echo 'WOS_OPERATOR_OPTIONAL_NOTES_ROLLBACK_GUARD=PASS'
