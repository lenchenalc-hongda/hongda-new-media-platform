#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONTAINER="${WOS_PG_DOCKER_CONTAINER:-}"
DB="${WOS_PG_WORKSHOP_ASSIGNMENT_CONCURRENCY_DATABASE:-wos_v1_workshop_assignment_concurrency_v1_ci}"
ORDER1='44444444-4444-4444-8444-444444444441'
ORDER2='44444444-4444-4444-8444-444444444442'
ORDER3='44444444-4444-4444-8444-444444444443'
ORDER4='44444444-4444-4444-8444-444444444444'
ORDER5='44444444-4444-4444-8444-444444444445'
WORKER_A='55555555-5555-4555-8555-555555555551'
WORKER_C='55555555-5555-4555-8555-555555555553'
WORKER_D='55555555-5555-4555-8555-555555555554'
WORKER_E='55555555-5555-4555-8555-555555555555'
WORKER_F='55555555-5555-4555-8555-555555555556'
WORKER_G='55555555-5555-4555-8555-555555555557'
OPERATOR_USER='20202020-2020-4020-8020-202020202020'
OPERATOR_PROFILE='22222222-2222-4222-8222-222222222222'

fail() {
  printf 'WOS_V1_WORKSHOP_ASSIGNMENT_CONCURRENCY_FAILED=%s\n' "$1" >&2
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
  docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
    -U postgres -d "$1" "${@:2}"
}

LOG_DIR="$(mktemp -d)"
cleanup() {
  local status=$?
  trap - EXIT INT TERM
  rm -rf "$LOG_DIR"
  psql_db postgres -q -c "DROP DATABASE IF EXISTS \"$DB\" WITH (FORCE)" \
    >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

operator_sql() {
  psql_db "$DB" -q <<SQL
SELECT set_config('request.jwt.claim.sub','$OPERATOR_USER',false);
SET ROLE authenticated;
$1
RESET ROLE;
SQL
}

setup_order() {
  local order_id="$1"
  local number="$2"
  psql_db "$DB" -q <<SQL
INSERT INTO public.wos_production_orders(
  id,organization_id,order_number,workflow_status,version,version_label,
  customer_id,customer_name_snapshot,product_name,product_material,
  requested_quantity,current_batch_quantity
) VALUES(
  '$order_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','$number',
  'WAITING_MATERIAL',1,'V1',NULL,'并发测试客户','并发测试产品','并发材料',10,10
);
SQL
}

setup_worker() {
  local worker_id="$1"
  local code="$2"
  psql_db "$DB" -q <<SQL
INSERT INTO public.wos_workshop_workers(
  id,organization_id,employee_name,employee_code,worker_role,is_active,
  created_by_profile_id,updated_by_profile_id
) VALUES(
  '$worker_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '$code','$code','MACHINE_OPERATOR',true,
  '$OPERATOR_PROFILE','$OPERATOR_PROFILE'
);
SQL
}

psql_db postgres -q -c "DROP DATABASE IF EXISTS \"$DB\" WITH (FORCE)"
psql_db postgres -q -c "CREATE DATABASE \"$DB\""
psql_db "$DB" -q < "$ROOT/tests/sql/wos-v1-production-m2-pg17-fixture.sql"
psql_db "$DB" -q -c "ALTER TABLE public.profiles ADD COLUMN full_name text;"
{
  printf "SET wos_v1.workshop_assignment_migration_authorized='yes';\n"
  cat "$ROOT/supabase/migrations/20261129110000_wos_workshop_worker_assignment.sql"
} | psql_db "$DB" -q

setup_order "$ORDER1" 'WOS-ASSIGN-RACE-1'
setup_order "$ORDER2" 'WOS-ASSIGN-RACE-2'
setup_order "$ORDER3" 'WOS-ASSIGN-IDEMPOTENT'
setup_order "$ORDER4" 'WOS-ASSIGN-CAS'
setup_order "$ORDER5" 'WOS-ASSIGN-IDEMPOTENCY-CONFLICT'
setup_worker "$WORKER_A" 'RACE-WORKER-A'
setup_worker "$WORKER_C" 'RACE-WORKER-C'
setup_worker "$WORKER_D" 'RACE-WORKER-D'
setup_worker "$WORKER_E" 'RACE-WORKER-E'
setup_worker "$WORKER_F" 'RACE-WORKER-F'
setup_worker "$WORKER_G" 'RACE-WORKER-G'

# A obtains worker FOR SHARE first. B must wait and then reject deactivation.
operator_sql "
BEGIN;
SELECT public.wos_v1_workshop_assignment_save(
  '$ORDER1',1,'V1',0,'$WORKER_A',ARRAY[]::uuid[],
  '分派先获得锁的并发测试',
  '82000000-0000-4000-8000-000000000001'
);
SELECT pg_sleep(2);
COMMIT;
" >"$LOG_DIR/assignment-first.log" 2>&1 &
FIRST_PID=$!
sleep 0.4
operator_sql "
BEGIN;
SELECT public.wos_v1_workshop_worker_save(
  '$WORKER_A','RACE-WORKER-A','RACE-WORKER-A','MACHINE_OPERATOR',false,
  '停用先发生场景','82000000-0000-4000-8000-000000000002'
);
COMMIT;
" >"$LOG_DIR/deactivation-second.log" 2>&1 &
SECOND_PID=$!
set +e
wait "$FIRST_PID"; FIRST_STATUS=$?
wait "$SECOND_PID"; SECOND_STATUS=$?
set -e
[[ "$FIRST_STATUS" -eq 0 && "$SECOND_STATUS" -ne 0 ]] \
  || fail 'ASSIGNMENT_FIRST_LOCK_ORDER_FAILED'
grep -q 'WOS_ASSIGNMENT_WORKER_STILL_ASSIGNED' \
  "$LOG_DIR/deactivation-second.log" \
  || fail 'ASSIGNMENT_FIRST_DID_NOT_REJECT_DEACTIVATION'

# B obtains worker FOR UPDATE first. A must wait and then reject the assignment.
operator_sql "
BEGIN;
SELECT public.wos_v1_workshop_worker_save(
  '$WORKER_C','RACE-WORKER-C','RACE-WORKER-C','MACHINE_OPERATOR',false,
  '停用先获得锁的并发测试',
  '82000000-0000-4000-8000-000000000003'
);
SELECT pg_sleep(2);
COMMIT;
" >"$LOG_DIR/deactivation-first.log" 2>&1 &
FIRST_PID=$!
sleep 0.4
operator_sql "
BEGIN;
SELECT public.wos_v1_workshop_assignment_save(
  '$ORDER2',1,'V1',0,'$WORKER_C',ARRAY[]::uuid[],
  '停用先发生场景',
  '82000000-0000-4000-8000-000000000004'
);
COMMIT;
" >"$LOG_DIR/assignment-second.log" 2>&1 &
SECOND_PID=$!
set +e
wait "$FIRST_PID"; FIRST_STATUS=$?
wait "$SECOND_PID"; SECOND_STATUS=$?
set -e
[[ "$FIRST_STATUS" -eq 0 && "$SECOND_STATUS" -ne 0 ]] \
  || fail 'DEACTIVATION_FIRST_LOCK_ORDER_FAILED'
grep -q 'WOS_ASSIGNMENT_WORKER_DEACTIVATED_CONCURRENTLY' \
  "$LOG_DIR/assignment-second.log" \
  || fail 'DEACTIVATION_FIRST_DID_NOT_REJECT_ASSIGNMENT'

# Same request ID and same payload must produce one write and one replay.
operator_sql "
BEGIN;
SELECT public.wos_v1_workshop_assignment_save(
  '$ORDER3',1,'V1',0,'$WORKER_D',ARRAY[]::uuid[],
  '相同请求并发测试',
  '82000000-0000-4000-8000-000000000005'
);
SELECT pg_sleep(1);
COMMIT;
" >"$LOG_DIR/idempotent-a.log" 2>&1 &
FIRST_PID=$!
sleep 0.2
operator_sql "
BEGIN;
SELECT public.wos_v1_workshop_assignment_save(
  '$ORDER3',1,'V1',0,'$WORKER_D',ARRAY[]::uuid[],
  '相同请求并发测试',
  '82000000-0000-4000-8000-000000000005'
);
SELECT pg_sleep(1);
COMMIT;
" >"$LOG_DIR/idempotent-b.log" 2>&1 &
SECOND_PID=$!
set +e
wait "$FIRST_PID"; FIRST_STATUS=$?
wait "$SECOND_PID"; SECOND_STATUS=$?
set -e
[[ "$FIRST_STATUS" -eq 0 && "$SECOND_STATUS" -eq 0 ]] \
  || fail 'IDEMPOTENT_CONCURRENT_REQUEST_FAILED'
grep -q 'REPLAYED' "$LOG_DIR/idempotent-a.log" "$LOG_DIR/idempotent-b.log" \
  || fail 'IDEMPOTENT_REPLAY_NOT_OBSERVED'

# Different request IDs but the same expected revision: one CAS winner only.
operator_sql "
BEGIN;
SELECT public.wos_v1_workshop_assignment_save(
  '$ORDER4',1,'V1',0,'$WORKER_E',ARRAY[]::uuid[],
  '两个不同请求同时修改分派',
  '82000000-0000-4000-8000-000000000006'
);
SELECT pg_sleep(1);
COMMIT;
" >"$LOG_DIR/cas-a.log" 2>&1 &
FIRST_PID=$!
sleep 0.2
operator_sql "
BEGIN;
SELECT public.wos_v1_workshop_assignment_save(
  '$ORDER4',1,'V1',0,'$WORKER_E',ARRAY[]::uuid[],
  '两个不同请求同时修改分派',
  '82000000-0000-4000-8000-000000000007'
);
SELECT pg_sleep(1);
COMMIT;
" >"$LOG_DIR/cas-b.log" 2>&1 &
SECOND_PID=$!
set +e
wait "$FIRST_PID"; FIRST_STATUS=$?
wait "$SECOND_PID"; SECOND_STATUS=$?
set -e
[[ "$FIRST_STATUS" -eq 0 || "$SECOND_STATUS" -eq 0 ]] \
  || fail 'NO_CAS_WINNER'
[[ "$FIRST_STATUS" -ne 0 || "$SECOND_STATUS" -ne 0 ]] \
  || fail 'BOTH_CAS_REQUESTS_SUCCEEDED'
grep -q 'ASSIGNMENT_REVISION_CONFLICT' "$LOG_DIR/cas-a.log" "$LOG_DIR/cas-b.log" \
  || fail 'CAS_CONFLICT_NOT_OBSERVED'

# Same request ID with different payload: exactly one winner and one conflict.
operator_sql "
BEGIN;
SELECT public.wos_v1_workshop_assignment_save(
  '$ORDER5',1,'V1',0,'$WORKER_F',ARRAY[]::uuid[],
  '相同请求号但不同载荷 A',
  '82000000-0000-4000-8000-000000000008'
);
SELECT pg_sleep(1);
COMMIT;
" >"$LOG_DIR/idempotency-conflict-a.log" 2>&1 &
FIRST_PID=$!
sleep 0.2
operator_sql "
BEGIN;
SELECT public.wos_v1_workshop_assignment_save(
  '$ORDER5',1,'V1',0,'$WORKER_G',ARRAY[]::uuid[],
  '相同请求号但不同载荷 B',
  '82000000-0000-4000-8000-000000000008'
);
SELECT pg_sleep(1);
COMMIT;
" >"$LOG_DIR/idempotency-conflict-b.log" 2>&1 &
SECOND_PID=$!
set +e
wait "$FIRST_PID"; FIRST_STATUS=$?
wait "$SECOND_PID"; SECOND_STATUS=$?
set -e
[[ "$FIRST_STATUS" -eq 0 || "$SECOND_STATUS" -eq 0 ]] \
  || fail 'NO_IDEMPOTENCY_CONFLICT_WINNER'
[[ "$FIRST_STATUS" -ne 0 || "$SECOND_STATUS" -ne 0 ]] \
  || fail 'DIFFERENT_IDEMPOTENCY_PAYLOADS_BOTH_SUCCEEDED'
grep -q 'WOS_ASSIGNMENT_IDEMPOTENCY_CONFLICT' \
  "$LOG_DIR/idempotency-conflict-a.log" \
  "$LOG_DIR/idempotency-conflict-b.log" \
  || fail 'IDEMPOTENCY_CONFLICT_NOT_OBSERVED'

# No active assignment may point at an inactive worker.
INVALID_COUNT="$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_production_assignments assignment
  JOIN public.wos_workshop_workers worker
    ON worker.id=assignment.primary_worker_id
  WHERE assignment.status='ACTIVE' AND worker.is_active=false
")"
[[ "$INVALID_COUNT" = '0' ]] || fail 'ACTIVE_ASSIGNMENT_REFERENCES_INACTIVE_WORKER'

ACTIVE_DUPLICATES="$(psql_db "$DB" -qAt -c "
  SELECT count(*) FROM (
    SELECT order_id FROM public.wos_production_assignments
    WHERE status='ACTIVE'
    GROUP BY order_id HAVING count(*) > 1
  ) duplicate_orders
")"
[[ "$ACTIVE_DUPLICATES" = '0' ]] || fail 'DUPLICATE_ACTIVE_ASSIGNMENT'

REPLAY_HISTORY="$(psql_db "$DB" -qAt -c "
  SELECT count(*) FROM public.wos_production_assignment_history
  WHERE request_id='82000000-0000-4000-8000-000000000005'
")"
[[ "$REPLAY_HISTORY" = '1' ]] || fail 'IDEMPOTENT_HISTORY_DUPLICATED'

echo 'WOS_V1_WORKSHOP_ASSIGNMENT_TWO_SESSION=PASS'
echo 'WOS_V1_WORKSHOP_ASSIGNMENT_DEACTIVATION_RACE_PASS=YES'
echo 'WOS_V1_WORKSHOP_ASSIGNMENT_CONCURRENT_IDEMPOTENCY=PASS'
echo 'WOS_V1_WORKSHOP_ASSIGNMENT_CAS=PASS'
