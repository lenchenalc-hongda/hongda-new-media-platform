#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONTAINER="${WOS_PG_DOCKER_CONTAINER:-}"
DB="${WOS_PG_WORKSHOP_ASSIGNMENT_DATABASE:-wos_v1_workshop_assignment_v1_ci}"

fail() {
  printf 'WOS_V1_WORKSHOP_ASSIGNMENT_PG17_FAILED=%s\n' "$1" >&2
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
  if [[ "$status" -eq 0 && "${WOS_WORKSHOP_ASSIGNMENT_KEEP_DB:-0}" = '1' ]]; then
    printf 'WOS_V1_WORKSHOP_ASSIGNMENT_DB_RETAINED=%s\n' "$DB"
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

psql_db "$DB" -q < "$ROOT/tests/sql/wos-v1-workshop-assignment-pg17-assertions.sql"

{
  printf "SET wos_v1.workshop_assignment_rollback_authorized='yes';\n"
  cat "$ROOT/docs/workshop-order-system/production-readiness/sql/WOS_V1_WORKSHOP_ASSIGNMENT_ROLLBACK_NOT_AUTHORIZED.sql"
} | psql_db "$DB" -q

[[ "$(psql_db "$DB" -qAt -c "
  SELECT to_regprocedure('public.wos_v1_workshop_assignment_get(uuid)') IS NULL
    AND to_regprocedure('public.wos_v1_workshop_assignment_save(uuid,integer,text,integer,uuid,uuid[],text,uuid)') IS NULL
    AND (SELECT count(*) FROM public.wos_production_assignments)=2
    AND (SELECT count(*) FROM public.wos_production_assignment_history)=2
    AND to_regprocedure('public.wos_v1_reject_immutable_assignment_history()') IS NOT NULL
    AND (SELECT count(*) FROM pg_trigger
         WHERE tgname IN (
           'wos_assignment_history_no_update',
           'wos_worker_event_no_update'
         )) = 2
")" = 't' ]] || fail 'DATA_RETAINING_ROLLBACK_FAILED'

if psql_db "$DB" -q -c "
  UPDATE public.wos_production_assignment_history
  SET change_reason='rollback-tamper'
  WHERE request_id='81000000-0000-4000-8000-000000000015'
" >/dev/null 2>&1; then
  fail 'ROLLBACK_REMOVED_HISTORY_IMMUTABILITY'
fi

{
  printf "SET wos_v1.workshop_assignment_migration_authorized='yes';\n"
  cat "$ROOT/supabase/migrations/20261129110000_wos_workshop_worker_assignment.sql"
} | psql_db "$DB" -q

[[ "$(psql_db "$DB" -qAt -c "
  SELECT to_regprocedure('public.wos_v1_workshop_assignment_get(uuid)') IS NOT NULL
    AND (SELECT count(*) FROM public.wos_production_assignment_history)=2
")" = 't' ]] || fail 'ROLLBACK_REINSTALL_FAILED'

echo 'WOS_V1_WORKSHOP_ASSIGNMENT_PG17=PASS'
echo 'WOS_V1_WORKSHOP_ASSIGNMENT_ROLLBACK_RETAINS_DATA=PASS'
echo 'WOS_V1_WORKSHOP_ASSIGNMENT_NO_CLOUD_CONNECTION=PASS'
