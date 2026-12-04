#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONTAINER="${WOS_PG_DOCKER_CONTAINER:-}"
DB="${WOS_PG_WORKER_ROLES_DATABASE:-wos_v1_worker_roles_v1_ci}"
ROLLBACK_LOG="$(mktemp)"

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
  rm -f "$ROLLBACK_LOG"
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

if {
  printf "SET wos_v1.primary_producer_all_roles_rollback_authorized='YES';\n"
  cat "$ROOT/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRIMARY_PRODUCER_ALL_ROLES_ROLLBACK_NOT_AUTHORIZED.sql"
} | psql_db "$DB" -q >"$ROLLBACK_LOG" 2>&1
then
  fail 'NON_MACHINE_ACTIVE_PRIMARY_ROLLBACK_NOT_REJECTED'
fi
if ! grep -q 'WOS_PRIMARY_PRODUCER_ALL_ROLES_ROLLBACK_REQUIRES_MANUAL_DECISION' \
  "$ROLLBACK_LOG"
then
  fail 'PRIMARY_PRODUCER_ROLLBACK_WRONG_REFUSAL'
fi

psql_db "$DB" -q <<'SQL'
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SET ROLE authenticated;
DO $reconcile$
DECLARE
  v_view jsonb;
BEGIN
  v_view := public.wos_v1_workshop_assignment_get(
    '33333333-3333-4333-8333-333333333333'
  );
  PERFORM public.wos_v1_workshop_worker_save(
    (v_view->'assignment'->'primaryWorker'->>'id')::uuid,
    v_view->'assignment'->'primaryWorker'->>'employeeName',
    NULLIF(v_view->'assignment'->'primaryWorker'->>'employeeCode', ''),
    'MACHINE_OPERATOR',
    true,
    '回滚前按受控流程恢复兼容主生产人岗位',
    '83000000-0000-4000-8000-000000000018'
  );
END;
$reconcile$;
RESET ROLE;
SQL

{
  printf "SET wos_v1.primary_producer_all_roles_rollback_authorized='YES';\n"
  cat "$ROOT/docs/workshop-order-system/production-readiness/sql/WOS_V1_PRIMARY_PRODUCER_ALL_ROLES_ROLLBACK_NOT_AUTHORIZED.sql"
} | psql_db "$DB" -q

[[ "$(psql_db "$DB" -qAt -c "
  SELECT pg_get_functiondef(
    'public.wos_v1_enforce_assignment_primary_role()'::regprocedure
  ) LIKE '%v_worker_role <> ''MACHINE_OPERATOR''%'
    AND (SELECT count(*) FROM public.wos_production_assignment_history
         WHERE order_id='33333333-3333-4333-8333-333333333333') = 8
")" = 't' ]] || fail 'PRIMARY_PRODUCER_PROTECTED_ROLLBACK_FAILED'

psql_db "$DB" -q <<'SQL'
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SET ROLE authenticated;
DO $reconcile_roles$
DECLARE
  v_worker record;
BEGIN
  FOR v_worker IN
    SELECT
      worker.value->>'id' AS id,
      worker.value->>'employeeName' AS employee_name
    FROM jsonb_array_elements(
      public.wos_v1_workshop_roster_list(NULL, true)->'workers'
    ) AS worker(value)
    WHERE worker.value->>'workerRole' IN (
      'WORKSHOP_SUPERVISOR',
      'QC_SUPERVISOR',
      'QUALITY_INSPECTOR'
    )
    ORDER BY worker.value->>'id'
  LOOP
    PERFORM public.wos_v1_workshop_worker_save(
      v_worker.id::uuid,
      v_worker.employee_name,
      NULL,
      'PRODUCTION_WORKER',
      true,
      '角色目录回滚前按受控流程调整到兼容岗位',
      gen_random_uuid()
    );
  END LOOP;
END;
$reconcile_roles$;
RESET ROLE;
SQL

psql_db "$DB" -q -c "
  UPDATE public.wos_production_assignments
  SET status = 'SUPERSEDED', updated_at = clock_timestamp()
  WHERE order_id = '33333333-3333-4333-8333-333333333333'
    AND status = 'ACTIVE'
"

{
  printf "SET wos_v1.workshop_worker_roles_rollback_authorized='yes';\n"
  cat "$ROOT/docs/workshop-order-system/production-readiness/sql/WOS_V1_WORKER_ROLE_CATALOG_ROLLBACK_NOT_AUTHORIZED.sql"
} | psql_db "$DB" -q

[[ "$(psql_db "$DB" -qAt -c "
  SELECT (SELECT count(*) FROM public.wos_workshop_workers
          WHERE organization_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') = 8
    AND (SELECT count(*) FROM public.wos_production_assignment_history) = 8
    AND (SELECT count(*) FROM public.wos_workshop_worker_events) >= 12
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
  SELECT (SELECT count(*) FROM public.wos_workshop_workers
          WHERE organization_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') = 8
    AND (SELECT count(*) FROM public.wos_production_assignment_history) = 8
    AND pg_get_constraintdef(
      (SELECT oid FROM pg_constraint
       WHERE conrelid='public.wos_workshop_workers'::regclass
         AND conname='wos_workshop_workers_worker_role_check')
    ) LIKE '%QUALITY_INSPECTOR%'
")" = 't' ]] || fail 'ROLE_REINSTALL_FAILED'

{
  printf "SET wos_v1.primary_producer_all_roles_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261204160000_wos_primary_producer_all_roles.sql"
} | psql_db "$DB" -q

[[ "$(psql_db "$DB" -qAt -c "
  SELECT pg_get_functiondef(
    'public.wos_v1_enforce_assignment_primary_role()'::regprocedure
  ) LIKE '%QUALITY_INSPECTOR%'
    AND (SELECT count(*) FROM public.wos_production_assignment_history) = 8
")" = 't' ]] || fail 'PRIMARY_PRODUCER_REINSTALL_FAILED'

echo 'WOS_V1_WORKER_ROLES_PG17=PASS'
echo 'WOS_V1_WORKER_ROLES_PRIMARY_GUARD=PASS'
echo 'WOS_V1_PRIMARY_PRODUCER_ALL_ROLES=PASS'
echo 'WOS_V1_PRIMARY_PRODUCER_PROTECTED_ROLLBACK=PASS'
echo 'WOS_V1_WORKER_ROLES_DATA_RETAINING_ROLLBACK=PASS'
echo 'WOS_V1_WORKER_ROLES_NO_CLOUD_CONNECTION=PASS'
