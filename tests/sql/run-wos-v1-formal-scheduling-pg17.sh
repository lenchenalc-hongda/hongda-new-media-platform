#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONTAINER="${WOS_PG_DOCKER_CONTAINER:-}"
DB="${WOS_PG_FORMAL_SCHEDULING_DATABASE:-wos_v1_formal_scheduling_v1_ci}"
EMPTY_DB="${WOS_PG_FORMAL_SCHEDULING_EMPTY_ROLLBACK_DATABASE:-wos_v1_formal_scheduling_empty_rollback_ci}"

fail() {
  printf 'WOS_V1_FORMAL_SCHEDULING_PG17_FAILED=%s\n' "$1" >&2
  exit 1
}

[[ -n "$CONTAINER" ]] || fail 'CONTAINER_REQUIRED'
[[ "$CONTAINER" =~ ^codex-wos-prod-readiness-pg17-[A-Za-z0-9_.-]+$ ]] \
  || fail 'CONTAINER_NAME_NOT_OWNED'
[[ "$(docker inspect --format '{{.State.Running}}' "$CONTAINER")" = 'true' ]] \
  || fail 'CONTAINER_NOT_RUNNING'
[[ "$(docker inspect --format '{{.Config.Image}}' "$CONTAINER")" = 'postgres:17-alpine' ]] \
  || fail 'POSTGRES17_ALPINE_REQUIRED'

psql_db() {
  local database="$1"
  shift
  docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
    -U postgres -d "$database" "$@"
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  if [[ "${WOS_FORMAL_SCHEDULING_KEEP_DB:-0}" = '1' ]]; then
    printf 'WOS_V1_FORMAL_SCHEDULING_DB_RETAINED=%s\n' "$DB"
    exit "$status"
  fi
  psql_db postgres -q -c "DROP DATABASE IF EXISTS \"$DB\" WITH (FORCE)" \
    >/dev/null 2>&1 || true
  psql_db postgres -q -c "DROP DATABASE IF EXISTS \"$EMPTY_DB\" WITH (FORCE)" \
    >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

psql_db postgres -q -c "DROP DATABASE IF EXISTS \"$DB\" WITH (FORCE)"
psql_db postgres -q -c "CREATE DATABASE \"$DB\""
psql_db "$DB" -q < "$ROOT/tests/sql/wos-v1-production-m2-pg17-fixture.sql"
psql_db "$DB" -q -c "ALTER TABLE public.profiles ADD COLUMN full_name text;"

{
  printf "SET wos_v1.workshop_assignment_migration_authorized='yes';\n"
  cat "$ROOT/supabase/migrations/20261129110000_wos_workshop_worker_assignment.sql"
} | psql_db "$DB" -q

{
  printf "SET wos_v1.workshop_worker_roles_migration_authorized='yes';\n"
  cat "$ROOT/supabase/migrations/20261129133000_wos_worker_role_catalog.sql"
} | psql_db "$DB" -q

{
  printf "SET wos_v1.primary_producer_all_roles_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261204160000_wos_primary_producer_all_roles.sql"
} | psql_db "$DB" -q

psql_db "$DB" -q < "$ROOT/supabase/migrations/20261126090000_wos_v1_production_m2_signoff.sql"

{
  printf "SET wos_v1.formal_scheduling_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205113000_wos_v1_formal_scheduling.sql"
} | psql_db "$DB" -q

{
  printf "SET wos_v1.formal_scheduling_corrective_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205130000_wos_v1_formal_scheduling_corrective.sql"
} | psql_db "$DB" -q

# Reapplying the forward migration on the installed schema must remain safe.
{
  printf "SET wos_v1.formal_scheduling_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205113000_wos_v1_formal_scheduling.sql"
} | psql_db "$DB" -q >/dev/null

{
  printf "SET wos_v1.formal_scheduling_corrective_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205130000_wos_v1_formal_scheduling_corrective.sql"
} | psql_db "$DB" -q >/dev/null

{
  printf "SET wos_v1.multi_window_crossday_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205140000_wos_v1_multi_window_crossday_scheduling.sql"
} | psql_db "$DB" -q
psql_db "$DB" -q \
  < "$ROOT/supabase/migrations/20261205150000_wos_v1_schedule_preview_binding.sql"

psql_db "$DB" -q < "$ROOT/tests/sql/wos-v1-formal-scheduling-pg17-assertions.sql"
psql_db "$DB" -q < "$ROOT/tests/sql/wos-v1-formal-scheduling-concurrency-setup.sql"
psql_db "$DB" -q \
  < "$ROOT/tests/sql/wos-v1-multi-window-crossday-pg17-assertions.sql"

MACHINE_ID="$(psql_db "$DB" -qAt -c "
  SELECT id
  FROM public.wos_production_machines
  WHERE machine_code='QA-PRESS-A'
")"
WORKER_ID='60000000-0000-4000-8000-000000000001'
CONCURRENT_A_LOG="$(mktemp)"
CONCURRENT_B_LOG="$(mktemp)"
cleanup_logs() {
  rm -f "$CONCURRENT_A_LOG" "$CONCURRENT_A_LOG".* "$CONCURRENT_B_LOG"
  if [[ -n "${STOP_WRITE_A_LOG:-}" ]]; then
    rm -f "$STOP_WRITE_A_LOG"
  fi
  rm -f "${WORKER_DEACTIVATE_A_LOG:-}" \
    "${WORKER_DEACTIVATE_B_LOG:-}" \
    "${WORKER_ASSIGN_A_LOG:-}" \
    "${WORKER_ASSIGN_B_LOG:-}" \
    "${WORKER_PUBLISH_A_LOG:-}" \
    "${WORKER_PUBLISH_B_LOG:-}"
}
trap 'cleanup_logs; cleanup' EXIT INT TERM

set +e
docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
  -U postgres -d "$DB" \
  -v machine_id="$MACHINE_ID" -v worker_id="$WORKER_ID" \
  < "$ROOT/tests/sql/wos-v1-formal-scheduling-concurrent-a.sql" \
  >"$CONCURRENT_A_LOG" 2>&1 &
PID_A=$!
docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
  -U postgres -d "$DB" \
  -v machine_id="$MACHINE_ID" -v worker_id="$WORKER_ID" \
  < "$ROOT/tests/sql/wos-v1-formal-scheduling-concurrent-b.sql" \
  >"$CONCURRENT_B_LOG" 2>&1 &
PID_B=$!
wait "$PID_A"
STATUS_A=$?
wait "$PID_B"
STATUS_B=$?
set -e

[[ $((STATUS_A + STATUS_B)) -ne 0 ]] \
  || fail 'CONCURRENT_RESOURCE_CONFLICT_BOTH_SUCCEEDED'
rg -q 'WOS_V1_SCHEDULE_(MACHINE_TIME_CONFLICT|CONCURRENT_CONFLICT)' \
  "$CONCURRENT_A_LOG" "$CONCURRENT_B_LOG" \
  || fail 'CONCURRENT_RESOURCE_CONFLICT_ERROR_NOT_OBSERVED'

[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_production_orders
  WHERE id IN (
    '33333333-3333-4333-8333-333333333335',
    '33333333-3333-4333-8333-333333333336'
  )
    AND workflow_status='SCHEDULED'
")" = '1' ]] || fail 'CONCURRENT_CONFLICT_DID_NOT_PRODUCE_ONE_WINNER'

[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_production_schedule_resources resource
  JOIN public.wos_production_schedule_revisions revision
    ON revision.id=resource.schedule_revision_id
  WHERE revision.order_id IN (
    '33333333-3333-4333-8333-333333333335',
    '33333333-3333-4333-8333-333333333336'
  )
    AND resource.status='ACTIVE'
")" = '2' ]] || fail 'CONCURRENT_CONFLICT_RESOURCE_COUNT_INVALID'

READY_ORDER_ID="$(psql_db "$DB" -qAt -c "
  SELECT id
  FROM public.wos_production_orders
  WHERE id IN (
    '33333333-3333-4333-8333-333333333335',
    '33333333-3333-4333-8333-333333333336'
  )
    AND workflow_status='READY_TO_SCHEDULE'
  LIMIT 1
")"
[[ -n "$READY_ORDER_ID" ]] || fail 'WORKER_CONCURRENCY_READY_ORDER_MISSING'
psql_db "$DB" -q \
  < "$ROOT/tests/sql/wos-v1-multi-window-crossday-publish-pg17.sql"
VARIANCE_MACHINE_ID="$(psql_db "$DB" -qAt -c "
  SELECT id FROM public.wos_production_machines WHERE machine_code='QA-PRESS-A'
")"

psql_db "$DB" -q -c "
  INSERT INTO public.wos_workshop_workers (
    id, organization_id, employee_name, employee_code, worker_role,
    is_active, created_by_profile_id, updated_by_profile_id
  ) VALUES
    ('60000000-0000-4000-8000-000000000103',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     'QA Waiting Assistant', 'QA-103', 'TEMPORARY', true,
     '88888888-8888-4888-8888-888888888888',
     '88888888-8888-4888-8888-888888888888'),
    ('60000000-0000-4000-8000-000000000104',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     'QA Assignment Assistant', 'QA-104', 'TEMPORARY', true,
     '88888888-8888-4888-8888-888888888888',
     '88888888-8888-4888-8888-888888888888'),
    ('60000000-0000-4000-8000-000000000105',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
     'QA Publish Lock Worker', 'QA-105', 'TEMPORARY', true,
     '88888888-8888-4888-8888-888888888888',
     '88888888-8888-4888-8888-888888888888');
" >/dev/null

WORKER_DEACTIVATE_A_LOG="$(mktemp)"
WORKER_DEACTIVATE_B_LOG="$(mktemp)"
docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
  -U postgres -d "$DB" >"$WORKER_DEACTIVATE_A_LOG" 2>&1 <<'SQL' &
BEGIN;
UPDATE public.wos_workshop_workers
SET is_active=false
WHERE id='60000000-0000-4000-8000-000000000103';
SELECT pg_sleep(2);
COMMIT;
SQL
PID_DEACTIVATE_A=$!
sleep 0.2
if docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
  -U postgres -d "$DB" >"$WORKER_DEACTIVATE_B_LOG" 2>&1 <<'SQL'
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SELECT public.wos_v1_workshop_assignment_save(
  '33333333-3333-4333-8333-333333333333',
  19,
  'V1',
  1,
  '60000000-0000-4000-8000-000000000001',
  ARRAY['60000000-0000-4000-8000-000000000103']::uuid[],
  'Concurrent deactivation must reject assignment.',
  '66000000-0000-4000-8000-000000000001'
);
SQL
then
  fail 'DEACTIVATION_FIRST_ASSIGNMENT_WAS_ALLOWED'
fi
wait "$PID_DEACTIVATE_A"
grep -q 'WOS_V1_ASSIGNMENT_WORKER_NOT_ACTIVE_OR_CROSS_ORG' \
  "$WORKER_DEACTIVATE_B_LOG" \
  || fail 'DEACTIVATION_FIRST_ASSIGNMENT_WRONG_ERROR'
[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*) FROM public.wos_production_assignment_history
  WHERE order_id='33333333-3333-4333-8333-333333333333'
")" = '1' ]] || fail 'DEACTIVATION_FIRST_ASSIGNMENT_HALF_WRITE'

WORKER_ASSIGN_A_LOG="$(mktemp)"
WORKER_ASSIGN_B_LOG="$(mktemp)"
docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
  -U postgres -d "$DB" >"$WORKER_ASSIGN_A_LOG" 2>&1 <<'SQL' &
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SELECT public.wos_v1_workshop_assignment_save(
  '33333333-3333-4333-8333-333333333333',
  19,
  'V1',
  1,
  '60000000-0000-4000-8000-000000000001',
  ARRAY['60000000-0000-4000-8000-000000000104']::uuid[],
  'Assignment wins before concurrent deactivation.',
  '66000000-0000-4000-8000-000000000002'
);
SELECT pg_sleep(2);
COMMIT;
SQL
PID_ASSIGN_A=$!
sleep 0.2
if docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
  -U postgres -d "$DB" >"$WORKER_ASSIGN_B_LOG" 2>&1 <<'SQL'
UPDATE public.wos_workshop_workers
SET is_active=false
WHERE id='60000000-0000-4000-8000-000000000104';
SQL
then
  fail 'ACTIVE_ASSIGNMENT_WORKER_DEACTIVATION_WAS_ALLOWED'
fi
wait "$PID_ASSIGN_A"
grep -q 'WOS_ASSIGNMENT_WORKER_STILL_ASSIGNED' "$WORKER_ASSIGN_B_LOG" \
  || fail 'ACTIVE_ASSIGNMENT_DEACTIVATION_WRONG_ERROR'

WORKER_PUBLISH_A_LOG="$(mktemp)"
WORKER_PUBLISH_B_LOG="$(mktemp)"
docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
  -U postgres -d "$DB" -v order_id="$READY_ORDER_ID" \
  -v machine_id="$VARIANCE_MACHINE_ID" >"$WORKER_PUBLISH_A_LOG" 2>&1 <<'SQL' &
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SELECT public.wos_v1_publish_schedule_revision(
  :'order_id'::uuid,
  16,
  '66000000-0000-4000-8000-000000000003',
  :'machine_id'::uuid,
  (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 10)::timestamp
    + time '09:00') AT TIME ZONE 'Asia/Shanghai',
  (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 10)::timestamp
    + time '10:00') AT TIME ZONE 'Asia/Shanghai',
  '60000000-0000-4000-8000-000000000105',
  ARRAY[]::uuid[],
  100,
  NULL
);
SELECT pg_sleep(2);
COMMIT;
SQL
PID_PUBLISH_A=$!
sleep 0.2
if docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
  -U postgres -d "$DB" >"$WORKER_PUBLISH_B_LOG" 2>&1 <<'SQL'
UPDATE public.wos_workshop_workers
SET is_active=false
WHERE id='60000000-0000-4000-8000-000000000105';
SQL
then
  fail 'PUBLISH_LOCK_WORKER_DEACTIVATION_WAS_ALLOWED'
fi
wait "$PID_PUBLISH_A"
grep -q 'WOS_ASSIGNMENT_WORKER_STILL_ASSIGNED' "$WORKER_PUBLISH_B_LOG" \
  || fail 'PUBLISH_LOCK_DEACTIVATION_WRONG_ERROR'
[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_production_schedule_workers worker
  JOIN public.wos_production_schedule_revisions revision
    ON revision.id=worker.schedule_revision_id
  WHERE revision.order_id='$READY_ORDER_ID'
    AND revision.status='CURRENT'
    AND worker.worker_id='60000000-0000-4000-8000-000000000105'
")" = '1' ]] || fail 'PUBLISH_WORKER_SET_INCONSISTENT'

data_fingerprint() {
  psql_db "$DB" -qAt -c "
    SELECT md5(jsonb_build_object(
      'orders', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
                 FROM public.wos_production_orders row),
      'assignments', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
                      FROM public.wos_production_assignments row),
      'machines', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
                   FROM public.wos_production_machines row),
      'acceptances', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
                      FROM public.wos_v1_scheduling_acceptances row),
      'revisions', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
                    FROM public.wos_production_schedule_revisions row),
      'segments', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
                   FROM public.wos_production_schedule_segments row),
      'resources', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
                    FROM public.wos_production_schedule_resources row),
      'receipts', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.request_id)
                   FROM public.wos_v1_scheduling_receipts row)
    )::text)
  "
}

EMPTY_ROLLBACK_FILE="$ROOT/docs/workshop-order-system/production-readiness/sql/WOS_V1_FORMAL_SCHEDULING_EMPTY_DATA_ROLLBACK_V2_NOT_AUTHORIZED.sql"

BEFORE_ROLLBACK_FINGERPRINT="$(data_fingerprint)"
if {
  printf "SET wos_v1.formal_scheduling_rollback_authorized='YES';\n"
  printf "SET wos_v1.formal_scheduling_rollback_target='xulmpqaknlwqqculbsek';\n"
  cat "$EMPTY_ROLLBACK_FILE"
} | psql_db "$DB" -q >"$CONCURRENT_A_LOG.rollback-with-data" 2>&1; then
  fail 'WITH_DATA_ROLLBACK_WAS_ALLOWED'
fi
grep -q 'WOS_V1_FORMAL_SCHEDULING_ROLLBACK_WITH_DATA_REJECTED' \
  "$CONCURRENT_A_LOG.rollback-with-data" \
  || fail 'WITH_DATA_ROLLBACK_WRONG_REJECTION'
[[ "$(data_fingerprint)" = "$BEFORE_ROLLBACK_FINGERPRINT" ]] \
  || fail 'WITH_DATA_ROLLBACK_CHANGED_DATA'

# Concurrency: a business transaction holding the write gate defers stop-write
# until completion; subsequent receipt writes must then fail.
psql_db "$DB" -q -c "
  UPDATE public.wos_v1_scheduling_write_gate
  SET enabled=true
  WHERE gate_name='FORMAL_SCHEDULING_V1';
" >/dev/null
STOP_WRITE_A_LOG="$(mktemp)"
set +e
docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
  -U postgres -d "$DB" >"$STOP_WRITE_A_LOG" 2>&1 <<'SQL' &
BEGIN;
SELECT public.wos_v1_require_formal_scheduling_writes();
SELECT pg_sleep(2);
INSERT INTO public.wos_v1_scheduling_receipts (
  request_id, organization_id, operation, actor_profile_id,
  payload_fingerprint, result_json
) VALUES (
  '65000000-0000-4000-8000-000000000001',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'SAVE_MACHINE',
  '88888888-8888-4888-8888-888888888888',
  repeat('a',64),
  '{"status":"SAVED"}'
);
COMMIT;
SQL
PID_STOP_A=$!
sleep 0.2
STOP_START_SECONDS="$SECONDS"
{
  printf "SET wos_v1.formal_scheduling_stop_write_authorized='YES';\n"
  printf "SET wos_v1.formal_scheduling_stop_write_target='xulmpqaknlwqqculbsek';\n"
  cat "$ROOT/docs/workshop-order-system/production-readiness/sql/WOS_V1_FORMAL_SCHEDULING_STOP_WRITE_WITH_DATA_NOT_AUTHORIZED.sql"
} | psql_db "$DB" -q
STOP_DURATION=$((SECONDS - STOP_START_SECONDS))
wait "$PID_STOP_A"
STATUS_STOP_A=$?
set -e
[[ "$STATUS_STOP_A" -eq 0 ]] || fail 'STOP_WRITE_ACTIVE_TRANSACTION_FAILED'
[[ "$STOP_DURATION" -ge 1 ]] || fail 'STOP_WRITE_DID_NOT_SERIALIZE'
if psql_db "$DB" -q -c "
  INSERT INTO public.wos_v1_scheduling_receipts (
    request_id, organization_id, operation, actor_profile_id,
    payload_fingerprint, result_json
  ) VALUES (
    '65000000-0000-4000-8000-000000000002',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'SAVE_MACHINE',
    '88888888-8888-4888-8888-888888888888',
    repeat('a',64),
    '{\"status\":\"SAVED\"}'
  );
" >"$CONCURRENT_A_LOG.stop-write" 2>&1; then
  fail 'STOP_WRITE_ALLOWED_POST_STOP_MUTATION'
fi
grep -q 'WOS_V1_SCHEDULING_WRITES_STOPPED' "$CONCURRENT_A_LOG.stop-write" \
  || fail 'STOP_WRITE_WRONG_REJECTION'

STOP_WRITE_RPC_FINGERPRINT="$(data_fingerprint)"
if ! psql_db "$DB" -q >"$CONCURRENT_A_LOG.stop-write-rpc" 2>&1 <<'SQL'; then
SELECT set_config(
  'request.jwt.claim.sub',
  '80808080-8080-4080-8080-808080808080',
  false
);
DO $$
BEGIN
  BEGIN
    PERFORM public.wos_v1_schedule_save_machine(
      NULL,
      'QA blocked after stop-write',
      'QA-STOPPED',
      true,
      100,
      ARRAY[1, 2, 3, 4, 5]::smallint[],
      '09:00'::time,
      '18:00'::time,
      '65000000-0000-4000-8000-000000000003'
    );
    RAISE EXCEPTION 'STOP_WRITE_BUSINESS_RPC_WAS_ALLOWED';
  EXCEPTION
    WHEN SQLSTATE 'PT409' THEN
      IF SQLERRM <> 'WOS_V1_SCHEDULING_WRITES_STOPPED' THEN
        RAISE;
      END IF;
  END;
END;
$$;
SQL
  cat "$CONCURRENT_A_LOG.stop-write-rpc" >&2
  fail 'STOP_WRITE_BUSINESS_RPC_HARNESS_FAILED'
fi
[[ "$(data_fingerprint)" = "$STOP_WRITE_RPC_FINGERPRINT" ]] \
  || fail 'STOP_WRITE_BUSINESS_RPC_CHANGED_DATA'

# Empty-data rollback guard and restoration test.
psql_db postgres -q -c "DROP DATABASE IF EXISTS \"$EMPTY_DB\" WITH (FORCE)"
psql_db postgres -q -c "CREATE DATABASE \"$EMPTY_DB\""
psql_db "$EMPTY_DB" -q < "$ROOT/tests/sql/wos-v1-production-m2-pg17-fixture.sql"
psql_db "$EMPTY_DB" -q -c "ALTER TABLE public.profiles ADD COLUMN full_name text;"
{
  printf "SET wos_v1.workshop_assignment_migration_authorized='yes';\n"
  cat "$ROOT/supabase/migrations/20261129110000_wos_workshop_worker_assignment.sql"
} | psql_db "$EMPTY_DB" -q
{
  printf "SET wos_v1.workshop_worker_roles_migration_authorized='yes';\n"
  cat "$ROOT/supabase/migrations/20261129133000_wos_worker_role_catalog.sql"
} | psql_db "$EMPTY_DB" -q
{
  printf "SET wos_v1.primary_producer_all_roles_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261204160000_wos_primary_producer_all_roles.sql"
} | psql_db "$EMPTY_DB" -q
psql_db "$EMPTY_DB" -q \
  < "$ROOT/supabase/migrations/20261126090000_wos_v1_production_m2_signoff.sql"
{
  printf "SET wos_v1.formal_scheduling_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205113000_wos_v1_formal_scheduling.sql"
} | psql_db "$EMPTY_DB" -q
{
  printf "SET wos_v1.formal_scheduling_corrective_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205130000_wos_v1_formal_scheduling_corrective.sql"
} | psql_db "$EMPTY_DB" -q

# Exercise the real stop-write -> empty-data rollback transition in the same DB.
{
  printf "SET wos_v1.formal_scheduling_stop_write_authorized='YES';\n"
  printf "SET wos_v1.formal_scheduling_stop_write_target='xulmpqaknlwqqculbsek';\n"
  cat "$ROOT/docs/workshop-order-system/production-readiness/sql/WOS_V1_FORMAL_SCHEDULING_STOP_WRITE_WITH_DATA_NOT_AUTHORIZED.sql"
} | psql_db "$EMPTY_DB" -q

[[ "$(psql_db "$EMPTY_DB" -qAt -c "
  SELECT NOT enabled
  FROM public.wos_v1_scheduling_write_gate
  WHERE gate_name='FORMAL_SCHEDULING_V1'
")" = 't' ]] || fail 'EMPTY_ROLLBACK_STOP_WRITE_SETUP_FAILED'

empty_rollback_state() {
  psql_db "$EMPTY_DB" -qAt -c "
    SELECT md5(jsonb_build_object(
      'order', (SELECT to_jsonb(row) FROM public.wos_production_orders row
                WHERE id='33333333-3333-4333-8333-333333333333'),
      'acceptances', (SELECT count(*) FROM public.wos_v1_scheduling_acceptances),
      'revisions', (SELECT count(*) FROM public.wos_production_schedule_revisions),
      'saveMachineAcl', has_function_privilege(
        'authenticated',
        'public.wos_v1_schedule_save_machine(uuid,text,text,boolean,integer,smallint[],time,time,uuid)',
        'EXECUTE'
      ),
      'startBypassTrigger', EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgname='wos_v1_block_unscheduled_start_release'
          AND NOT tgisinternal
      ),
      'writeGateEnabled', (
        SELECT enabled FROM public.wos_v1_scheduling_write_gate
        WHERE gate_name='FORMAL_SCHEDULING_V1'
      )
    )::text)
  "
}

EMPTY_STATE_BEFORE="$(empty_rollback_state)"
for authorization in absent empty invalid; do
  if [[ "$authorization" = 'absent' ]]; then
    prelude=""
  elif [[ "$authorization" = 'empty' ]]; then
    prelude="SET wos_v1.formal_scheduling_rollback_authorized='';\n"
  else
    prelude="SET wos_v1.formal_scheduling_rollback_authorized='NO';\n"
  fi
  prelude="${prelude}SET wos_v1.formal_scheduling_rollback_target='xulmpqaknlwqqculbsek';\n"
  if {
    printf "%b" "$prelude"
    cat "$EMPTY_ROLLBACK_FILE"
  } | psql_db "$EMPTY_DB" -q >"$CONCURRENT_A_LOG.empty-$authorization" 2>&1; then
    fail "EMPTY_ROLLBACK_ACCEPTED_${authorization}"
  fi
  grep -q 'WOS_V1_FORMAL_SCHEDULING_ROLLBACK_NOT_AUTHORIZED' \
    "$CONCURRENT_A_LOG.empty-$authorization" \
    || fail "EMPTY_ROLLBACK_WRONG_${authorization}_REJECTION"
  [[ "$(empty_rollback_state)" = "$EMPTY_STATE_BEFORE" ]] \
    || fail "EMPTY_ROLLBACK_MUTATED_${authorization}"
done

{
  printf "SET wos_v1.formal_scheduling_rollback_authorized='YES';\n"
  printf "SET wos_v1.formal_scheduling_rollback_target='xulmpqaknlwqqculbsek';\n"
  cat "$EMPTY_ROLLBACK_FILE"
} | psql_db "$EMPTY_DB" -q

[[ "$(psql_db "$EMPTY_DB" -qAt -c "
  SELECT NOT has_function_privilege(
    'authenticated',
    'public.wos_v1_schedule_save_machine(uuid,text,text,boolean,integer,smallint[],time,time,uuid)',
    'EXECUTE'
  )
    AND NOT EXISTS (
      SELECT 1 FROM pg_trigger
      WHERE tgname='wos_v1_block_unscheduled_start_release'
        AND NOT tgisinternal
    )
    AND (SELECT count(*) FROM public.wos_v1_scheduling_acceptances)=0
    AND (SELECT count(*) FROM public.wos_production_schedule_revisions)=0
    AND (SELECT enabled FROM public.wos_v1_scheduling_write_gate
         WHERE gate_name='FORMAL_SCHEDULING_V1')
    AND EXISTS (
      SELECT 1 FROM pg_trigger
      WHERE tgname='wos_v1_assignment_active_worker_set_guard'
        AND NOT tgisinternal
    )
")" = 't' ]] || fail 'EMPTY_ROLLBACK_RESTORATION_INVALID'

echo 'WOS_V1_FORMAL_SCHEDULING_PG17_FRESH_UPGRADE=PASS'
echo 'WOS_V1_FORMAL_SCHEDULING_CONCURRENCY=PASS'
echo 'WOS_V1_FORMAL_SCHEDULING_WORKER_DEACTIVATION_CONCURRENCY=PASS'
echo 'WOS_V1_FORMAL_SCHEDULING_WITH_DATA_ROLLBACK_REJECT=PASS'
echo 'WOS_V1_FORMAL_SCHEDULING_CONCURRENT_STOP_WRITE=PASS'
echo 'WOS_V1_FORMAL_SCHEDULING_EMPTY_ROLLBACK=PASS'
echo 'WOS_V1_FORMAL_SCHEDULING_ROLLBACK_FILE_PRESENT=PASS'
