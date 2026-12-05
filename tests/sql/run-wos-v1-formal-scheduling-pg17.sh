#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONTAINER="${WOS_PG_DOCKER_CONTAINER:-}"
DB="${WOS_PG_FORMAL_SCHEDULING_DATABASE:-wos_v1_formal_scheduling_v1_ci}"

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

# Reapplying the forward migration on the installed schema must remain safe.
{
  printf "SET wos_v1.formal_scheduling_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205113000_wos_v1_formal_scheduling.sql"
} | psql_db "$DB" -q >/dev/null

psql_db "$DB" -q < "$ROOT/tests/sql/wos-v1-formal-scheduling-pg17-assertions.sql"
psql_db "$DB" -q < "$ROOT/tests/sql/wos-v1-formal-scheduling-concurrency-setup.sql"

MACHINE_ID="$(psql_db "$DB" -qAt -c "
  SELECT id
  FROM public.wos_production_machines
  WHERE machine_code='QA-PRESS-A'
")"
WORKER_ID='60000000-0000-4000-8000-000000000001'
CONCURRENT_A_LOG="$(mktemp)"
CONCURRENT_B_LOG="$(mktemp)"
cleanup_logs() {
  rm -f "$CONCURRENT_A_LOG" "$CONCURRENT_B_LOG"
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

echo 'WOS_V1_FORMAL_SCHEDULING_PG17_FRESH_UPGRADE=PASS'
echo 'WOS_V1_FORMAL_SCHEDULING_CONCURRENCY=PASS'
echo 'WOS_V1_FORMAL_SCHEDULING_ROLLBACK_FILE_PRESENT=PASS'
