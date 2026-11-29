#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONTAINER="${WOS_PG_DOCKER_CONTAINER:-}"
DB="${WOS_PG_WORKER_ROLES_DATABASE:-wos_v1_worker_roles_v1_ci}"

fail() {
  printf 'WOS_V1_WORKER_ROLES_PG17_FAILED=%s\n' "$1" >&2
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

cleanup() {
  local status=$?
  trap - EXIT INT TERM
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

psql_db "$DB" -q <<'SQL'
INSERT INTO public.wos_production_orders(
  id, organization_id, order_number, workflow_status, version, version_label,
  customer_id, customer_name_snapshot, product_name, product_material,
  requested_quantity, current_batch_quantity
) VALUES (
  '66666666-6666-4666-8666-666666666666',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'WOS-ROLE-INVALID-PRIMARY',
  'WAITING_MATERIAL', 1, 'V1', NULL, '岗位测试客户',
  '岗位测试产品', '岗位测试材料', 10, 10
);
SQL

psql_db "$DB" -q < "$ROOT/tests/sql/wos-v1-worker-roles-pg17-assertions.sql"

[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM pg_trigger
  WHERE tgname IN (
    'wos_assignment_primary_role_guard',
    'wos_worker_primary_role_guard'
  ) AND tgenabled = 'O'
")" = '2' ]] || fail 'ROLE_GUARD_TRIGGERS_MISSING'

{
  printf "SET wos_v1.workshop_worker_roles_rollback_authorized='yes';\n"
  cat "$ROOT/docs/workshop-order-system/production-readiness/sql/WOS_V1_WORKER_ROLE_CATALOG_ROLLBACK_NOT_AUTHORIZED.sql"
} | psql_db "$DB" -q

[[ "$(psql_db "$DB" -qAt -c "
  SELECT (SELECT count(*) FROM public.wos_workshop_workers) = 7
    AND (SELECT count(*) FROM public.wos_production_assignment_history) = 1
    AND (SELECT count(*) FROM public.wos_workshop_worker_events) >= 10
    AND (SELECT count(*) FROM pg_trigger
         WHERE tgname IN (
           'wos_assignment_primary_role_guard',
           'wos_worker_primary_role_guard'
         )) = 0
    AND pg_get_constraintdef(
      (SELECT oid FROM pg_constraint
       WHERE conrelid='public.wos_workshop_workers'::regclass
         AND conname='wos_workshop_workers_worker_role_check')
    ) NOT LIKE '%WORKSHOP_SUPERVISOR%';
")" = 't' ]] || fail 'DATA_RETAINING_ROLE_ROLLBACK_FAILED'

{
  printf "SET wos_v1.workshop_worker_roles_migration_authorized='yes';\n"
  cat "$ROOT/supabase/migrations/20261129133000_wos_worker_role_catalog.sql"
} | psql_db "$DB" -q

[[ "$(psql_db "$DB" -qAt -c "
  SELECT (SELECT count(*) FROM public.wos_workshop_workers) = 7
    AND (SELECT count(*) FROM public.wos_production_assignment_history) = 1
    AND pg_get_constraintdef(
      (SELECT oid FROM pg_constraint
       WHERE conrelid='public.wos_workshop_workers'::regclass
         AND conname='wos_workshop_workers_worker_role_check')
    ) LIKE '%QUALITY_INSPECTOR%'
")" = 't' ]] || fail 'ROLE_REINSTALL_FAILED'

echo 'WOS_V1_WORKER_ROLES_PG17=PASS'
echo 'WOS_V1_WORKER_ROLES_PRIMARY_GUARD=PASS'
echo 'WOS_V1_WORKER_ROLES_DATA_RETAINING_ROLLBACK=PASS'
echo 'WOS_V1_WORKER_ROLES_NO_CLOUD_CONNECTION=PASS'
