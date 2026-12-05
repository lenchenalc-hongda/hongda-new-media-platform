#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONTAINER="${WOS_PG_DOCKER_CONTAINER:-}"
DB="${WOS_PG_BATCH_DELIVERY_CORRECTIVE_DATABASE:-wos_v1_batch_delivery_corrective_ci}"
UPGRADE_DB="${DB}_upgrade"

fail() {
  printf 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_PG17_FAILED=%s\n' "$1" >&2
  exit 1
}

if ! command -v rg >/dev/null 2>&1; then
  rg() {
    grep -E "$@"
  }
fi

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

state() {
  psql_db "$DB" -qAt -c "
    SELECT value
    FROM public.wos_qa_batch_concurrency_state
    WHERE name = '$1'
  "
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  if [[ "${WOS_BATCH_DELIVERY_CORRECTIVE_KEEP_DB:-0}" = '1' ]]; then
    printf 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_DB_RETAINED=%s\n' "$DB"
    printf 'SESSION_A_LOG=%s\n' "${SESSION_A_LOG:-}"
    printf 'SESSION_B_LOG=%s\n' "${SESSION_B_LOG:-}"
    exit "$status"
  fi
  rm -f "${SESSION_A_LOG:-}" "${SESSION_B_LOG:-}"
  psql_db postgres -q -c "DROP DATABASE IF EXISTS \"$DB\" WITH (FORCE)" \
    >/dev/null 2>&1 || true
  psql_db postgres -q -c "DROP DATABASE IF EXISTS \"$UPGRADE_DB\" WITH (FORCE)" \
    >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

psql_db postgres -q -c "DROP DATABASE IF EXISTS \"$DB\" WITH (FORCE)"
psql_db postgres -q -c "CREATE DATABASE \"$DB\""
psql_db "$DB" -q < "$ROOT/tests/sql/wos-v1-batch-delivery-production-pg17-fixture.sql"

{
  printf "SET wos_v1.batch_delivery_production_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205160000_wos_v1_batch_delivery_production.sql"
  printf "SET wos_v1.batch_delivery_corrective_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205170000_wos_v1_batch_delivery_corrective.sql"
  printf "SET wos_v1.batch_delivery_corrective_r2_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205180000_wos_v1_batch_delivery_corrective_r2.sql"
  printf "SET wos_v1.batch_delivery_corrective_r3_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205190000_wos_v1_batch_delivery_corrective_r3.sql"
  printf "SET wos_v1.batch_delivery_actual_workers_finish_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205200000_wos_v1_batch_delivery_finish_workers.sql"
  printf "SET wos_v1.batch_delivery_finish_replay_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205210000_wos_v1_batch_delivery_finish_replay.sql"
  cat "$ROOT/supabase/migrations/20261205220000_wos_v1_trigger_execute_lockdown.sql"
} | psql_db "$DB" -q

psql_db "$DB" -q \
  < "$ROOT/tests/sql/wos-v1-batch-delivery-production-pg17-assertions.sql"
psql_db "$DB" -q \
  < "$ROOT/tests/sql/wos-v1-batch-delivery-corrective-pg17-assertions.sql"
psql_db "$DB" -q \
  < "$ROOT/tests/sql/wos-trigger-execute-lockdown-pg17-assertions.sql"

psql_db postgres -q -c "DROP DATABASE IF EXISTS \"$UPGRADE_DB\" WITH (FORCE)"
psql_db postgres -q -c "CREATE DATABASE \"$UPGRADE_DB\""
psql_db "$UPGRADE_DB" -q \
  < "$ROOT/tests/sql/wos-v1-batch-delivery-production-pg17-fixture.sql"
{
  printf "SET wos_v1.batch_delivery_production_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205160000_wos_v1_batch_delivery_production.sql"
  printf "SET wos_v1.batch_delivery_corrective_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205170000_wos_v1_batch_delivery_corrective.sql"
  printf "SET wos_v1.batch_delivery_corrective_r2_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205180000_wos_v1_batch_delivery_corrective_r2.sql"
  printf "SET wos_v1.batch_delivery_corrective_r3_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205190000_wos_v1_batch_delivery_corrective_r3.sql"
} | psql_db "$UPGRADE_DB" -q
psql_db "$UPGRADE_DB" -q \
  < "$ROOT/tests/sql/wos-v1-batch-delivery-r4-upgrade-fixture.sql"
{
  printf "SET wos_v1.batch_delivery_actual_workers_finish_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205200000_wos_v1_batch_delivery_finish_workers.sql"
  printf "SET wos_v1.batch_delivery_finish_replay_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205210000_wos_v1_batch_delivery_finish_replay.sql"
  cat "$ROOT/supabase/migrations/20261205220000_wos_v1_trigger_execute_lockdown.sql"
} | psql_db "$UPGRADE_DB" -q
psql_db "$UPGRADE_DB" -q \
  < "$ROOT/tests/sql/wos-v1-batch-delivery-r4-upgrade-assertions.sql"
psql_db "$UPGRADE_DB" -q \
  < "$ROOT/tests/sql/wos-trigger-execute-lockdown-pg17-assertions.sql"
echo 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_R4_UPGRADE=PASS'

psql_db "$DB" -q \
  < "$ROOT/tests/sql/wos-v1-batch-delivery-corrective-concurrency-fixture.sql"

run_concurrent_sessions() {
  local sql_a="$1"
  local sql_b="$2"
  SESSION_A_LOG="$(mktemp)"
  SESSION_B_LOG="$(mktemp)"
  set +e
  docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
    -U postgres -d "$DB" >"$SESSION_A_LOG" 2>&1 <<<"$sql_a" &
  local pid_a=$!
  sleep 0.5
  docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
    -U postgres -d "$DB" >"$SESSION_B_LOG" 2>&1 <<<"$sql_b" &
  local pid_b=$!
  wait "$pid_a"
  local status_a=$?
  wait "$pid_b"
  local status_b=$?
  set -e
  STATUS_A="$status_a"
  STATUS_B="$status_b"
}

CLOSE_FIRST_A="
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '30000000-0000-4000-8000-000000000001',
  true
);
SELECT public.wos_v1_task_close_order(
  gen_random_uuid(),
  '46000000-0000-4000-8000-000000000001'::uuid,
  'Concurrent close commits before correction.'
);
SELECT pg_sleep(2);
COMMIT;
"
CLOSE_FIRST_B="
SELECT set_config(
  'request.jwt.claim.sub',
  '30000000-0000-4000-8000-000000000001',
  false
);
SELECT public.wos_v1_task_shipment_correct(
  gen_random_uuid(),
  '46000000-0000-4000-8000-000000000006'::uuid,
  10,
  'Correction waits for close and must be denied.'
);
"
run_concurrent_sessions "$CLOSE_FIRST_A" "$CLOSE_FIRST_B"
[[ "$STATUS_A" -eq 0 && "$STATUS_B" -ne 0 ]] \
  || fail 'CLOSE_FIRST_SESSION_OUTCOME_INVALID'
rg -q 'WOS_TASK_ORDER_NOT_WRITABLE' "$SESSION_B_LOG" \
  || fail 'CLOSE_FIRST_CORRECTION_ERROR_NOT_OBSERVED'
[[ "$(psql_db "$DB" -qAt -c "
  SELECT workflow_status
  FROM public.wos_production_orders
  WHERE id='46000000-0000-4000-8000-000000000001'
")" = 'CLOSED' ]] || fail 'CLOSE_FIRST_ORDER_NOT_CLOSED'
[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_task_order_closures
  WHERE order_id='46000000-0000-4000-8000-000000000001'
")" = '1' ]] || fail 'CLOSE_FIRST_CLOSURE_MISSING'
[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_task_shipment_corrections
  WHERE shipment_item_id='46000000-0000-4000-8000-000000000006'
")" = '0' ]] || fail 'CLOSE_FIRST_CORRECTION_WROTE'

CORRECTION_FIRST_A="
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '30000000-0000-4000-8000-000000000001',
  true
);
SELECT public.wos_v1_task_shipment_correct(
  gen_random_uuid(),
  '47000000-0000-4000-8000-000000000006'::uuid,
  10,
  'Concurrent correction commits before close.'
);
SELECT pg_sleep(2);
COMMIT;
"
CORRECTION_FIRST_B="
SELECT set_config(
  'request.jwt.claim.sub',
  '30000000-0000-4000-8000-000000000001',
  false
);
SELECT public.wos_v1_task_close_order(
  gen_random_uuid(),
  '47000000-0000-4000-8000-000000000001'::uuid,
  'Close waits for correction and must re-check delivery.'
);
"
run_concurrent_sessions "$CORRECTION_FIRST_A" "$CORRECTION_FIRST_B"
[[ "$STATUS_A" -eq 0 && "$STATUS_B" -ne 0 ]] \
  || fail 'CORRECTION_FIRST_SESSION_OUTCOME_INVALID'
rg -q 'WOS_TASK_ORDER_CLOSE_BLOCKED' "$SESSION_B_LOG" \
  || fail 'CORRECTION_FIRST_CLOSE_ERROR_NOT_OBSERVED'
[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_task_order_closures
  WHERE order_id='47000000-0000-4000-8000-000000000001'
")" = '0' ]] || fail 'CORRECTION_FIRST_CLOSURE_WROTE'
[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_task_shipment_corrections correction
  JOIN public.wos_task_shipment_items item
    ON item.id=correction.shipment_item_id
  WHERE item.id='47000000-0000-4000-8000-000000000006'
")" = '1' ]] || fail 'CORRECTION_FIRST_CORRECTION_MISSING'

WORKER_A_TASK="$(state worker_a_task)"
WORKER_B_TASK="$(state worker_b_task)"
WORKER_A_MACHINE="$(state worker_a_machine)"
WORKER_B_MACHINE="$(state worker_b_machine)"
WORKER_A_PREVIEW="$(state worker_a_preview)"
WORKER_B_PREVIEW="$(state worker_b_preview)"
WORKER_PRIMARY="$(state worker_b_primary)"
WORKER_ASSISTANT="$(state worker_b_assistant)"
WORKER_BC_TASK="$(state worker_bc_task)"
WORKER_C_TASK="$(state worker_c_task)"
WORKER_BC_MACHINE="$(state worker_bc_machine)"
WORKER_C_MACHINE="$(state worker_c_machine)"
WORKER_BC_PREVIEW="$(state worker_bc_preview)"
WORKER_BC_ASSISTANT="$(state worker_bc_assistant)"
WORKER_C_PREVIEW="$(state worker_c_preview)"
WORKER_C_ASSISTANT="$(state worker_c_assistant)"

WORKER_PUBLISH_A="
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '30000000-0000-4000-8000-000000000001',
  true
);
SELECT public.wos_v1_task_schedule_publish(
  gen_random_uuid(),
  '$WORKER_A_PREVIEW'::uuid,
  '$WORKER_A_TASK'::uuid,
  '$WORKER_A_MACHINE'::uuid,
  1,
  '2028-06-01 07:30:00+08',
  '$WORKER_PRIMARY'::uuid,
  ARRAY[]::uuid[],
  'Concurrent worker set A publication.'
);
SELECT pg_sleep(2);
COMMIT;
"
WORKER_PUBLISH_B="
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '30000000-0000-4000-8000-000000000001',
  true
);
SELECT public.wos_v1_task_schedule_publish(
  gen_random_uuid(),
  '$WORKER_B_PREVIEW'::uuid,
  '$WORKER_B_TASK'::uuid,
  '$WORKER_B_MACHINE'::uuid,
  1,
  '2028-06-01 07:30:00+08',
  '$WORKER_PRIMARY'::uuid,
  ARRAY['$WORKER_ASSISTANT'::uuid],
  'Concurrent worker set A plus B publication.'
);
SELECT pg_sleep(2);
COMMIT;
"
run_concurrent_sessions "$WORKER_PUBLISH_A" "$WORKER_PUBLISH_B"
[[ $((STATUS_A + STATUS_B)) -ne 0 ]] \
  || fail 'WORKER_SET_CONCURRENT_PUBLISH_BOTH_SUCCEEDED'
rg -q 'WOS_TASK_SCHEDULE_CONFLICT' "$SESSION_A_LOG" "$SESSION_B_LOG" \
  || fail 'WORKER_SET_CONCURRENT_PUBLISH_CONFLICT_NOT_OBSERVED'
[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_production_tasks
  WHERE id IN ('$WORKER_A_TASK', '$WORKER_B_TASK')
    AND status='SCHEDULED'
")" = '1' ]] || fail 'WORKER_SET_CONCURRENT_PUBLISH_WINNER_INVALID'

WORKER_PUBLISH_BC="
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '30000000-0000-4000-8000-000000000001',
  true
);
SELECT public.wos_v1_task_schedule_publish(
  gen_random_uuid(),
  '$WORKER_BC_PREVIEW'::uuid,
  '$WORKER_BC_TASK'::uuid,
  '$WORKER_BC_MACHINE'::uuid,
  1,
  '2028-06-20 07:30:00+08',
  '$WORKER_PRIMARY'::uuid,
  ARRAY['$WORKER_BC_ASSISTANT'::uuid],
  'Concurrent worker set A plus B publication.'
);
SELECT pg_sleep(2);
COMMIT;
"
WORKER_PUBLISH_C="
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '30000000-0000-4000-8000-000000000001',
  true
);
SELECT public.wos_v1_task_schedule_publish(
  gen_random_uuid(),
  '$WORKER_C_PREVIEW'::uuid,
  '$WORKER_C_TASK'::uuid,
  '$WORKER_C_MACHINE'::uuid,
  1,
  '2028-06-20 07:30:00+08',
  '$WORKER_ASSISTANT'::uuid,
  ARRAY['$WORKER_C_ASSISTANT'::uuid],
  'Concurrent worker set B plus C publication.'
);
SELECT pg_sleep(2);
COMMIT;
"
run_concurrent_sessions "$WORKER_PUBLISH_BC" "$WORKER_PUBLISH_C"
[[ $((STATUS_A + STATUS_B)) -ne 0 ]] \
  || fail 'WORKER_SET_BC_CONCURRENT_PUBLISH_BOTH_SUCCEEDED'
rg -q 'WOS_TASK_SCHEDULE_CONFLICT' "$SESSION_A_LOG" "$SESSION_B_LOG" \
  || fail 'WORKER_SET_BC_CONCURRENT_PUBLISH_CONFLICT_NOT_OBSERVED'
[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_production_tasks
  WHERE id IN ('$WORKER_BC_TASK', '$WORKER_C_TASK')
    AND status='SCHEDULED'
")" = '1' ]] || fail 'WORKER_SET_BC_CONCURRENT_PUBLISH_WINNER_INVALID'

START_A_TASK="$(state start_a_task)"
START_B_TASK="$(state start_b_task)"
START_A_RELEASE="$(state start_a_release)"
START_B_RELEASE="$(state start_b_release)"
START_PRIMARY="$(state start_primary)"
START_ASSISTANT="$(state start_assistant)"

ACTUAL_START_A="
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '30000000-0000-4000-8000-000000000002',
  true
);
SELECT public.wos_v1_task_start(
  gen_random_uuid(),
  '$START_A_TASK'::uuid,
  '$START_A_RELEASE'::uuid,
  clock_timestamp(),
  'Concurrent actual start A.'
);
SELECT pg_sleep(2);
COMMIT;
"
ACTUAL_START_B="
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '30000000-0000-4000-8000-000000000002',
  true
);
SELECT public.wos_v1_task_start(
  gen_random_uuid(),
  '$START_B_TASK'::uuid,
  '$START_B_RELEASE'::uuid,
  clock_timestamp(),
  'Concurrent actual start B.'
);
SELECT pg_sleep(2);
COMMIT;
"
run_concurrent_sessions "$ACTUAL_START_A" "$ACTUAL_START_B"
[[ $((STATUS_A + STATUS_B)) -ne 0 ]] \
  || fail 'ACTUAL_WORKER_CONCURRENT_START_BOTH_SUCCEEDED'
rg -q 'WOS_TASK_START_ELIGIBILITY_FAILED:ACTUAL_RESOURCE_OCCUPIED' \
  "$SESSION_A_LOG" "$SESSION_B_LOG" \
  || fail 'ACTUAL_WORKER_CONCURRENT_START_CONFLICT_NOT_OBSERVED'
[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_task_runs run
  WHERE run.task_id IN ('$START_A_TASK', '$START_B_TASK')
    AND run.ended_at IS NULL
    AND run.actual_workers_held=true
    AND '$START_PRIMARY'=ANY(
      ARRAY[run.primary_worker_id] || run.assistant_worker_ids
    )
")" = '1' ]] || fail 'ACTUAL_WORKER_CONCURRENT_START_WINNER_INVALID'

echo 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_MULTI_SESSION_PG17=PASS'
echo 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_CLOSE_CORRECTION_SERIES=PASS'
echo 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_WORKER_SET_CONCURRENCY=PASS'
echo 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_ACTUAL_WORKER_CONCURRENCY=PASS'
echo 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_R2=PASS'
echo 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_R3=PASS'
echo 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_R4_FINISH_RELEASES_ACTUAL_WORKERS=PASS'
echo 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_R5_TERMINAL_REPLAY=PASS'
