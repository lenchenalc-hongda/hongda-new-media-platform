#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${PG17_IMAGE:-postgres:17-alpine}"
CONTAINER="${WOS_PG_MANUFACTURING_CONTAINER:-codex-wos-manufacturing-library-pg17-$$}"
DATABASE="wos_prod_bootstrap_ci"
MIGRATION="supabase/migrations/20261129170000_wos_manufacturing_project_library.sql"
ROLLBACK="docs/workshop-order-system/production-readiness/sql/WOS_V1_MANUFACTURING_PROJECT_LIBRARY_ROLLBACK_NOT_AUTHORIZED.sql"

fail() {
  printf 'WOS_V1_MANUFACTURING_PROJECTS_PG17_FAILED=%s\n' "$1" >&2
  exit 1
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

[[ "$CONTAINER" =~ ^codex-wos-manufacturing-library-pg17-[A-Za-z0-9_.-]+$ ]] \
  || fail 'CONTAINER_NAME_NOT_OWNED'

docker run -d \
  --name "$CONTAINER" \
  --network none \
  -v "$ROOT:/work:ro" \
  --label com.hongda.wos.disposable-pg17=true \
  --label com.hongda.wos.test-purpose=wos-v1-manufacturing-project-library \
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

[[ "$(docker inspect --format '{{.Config.Image}}' "$CONTAINER")" = "$IMAGE" ]] \
  || fail 'POSTGRES17_IMAGE_REQUIRED'
[[ "$(docker inspect --format '{{index .Config.Labels "com.hongda.wos.disposable-pg17"}}' "$CONTAINER")" = 'true' ]] \
  || fail 'DISPOSABLE_LABEL_REQUIRED'
[[ "$(docker inspect --format '{{.HostConfig.NetworkMode}}' "$CONTAINER")" = 'none' ]] \
  || fail 'NETWORK_MUST_BE_DISABLED'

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
}

psql_db postgres -q -c "CREATE DATABASE $DATABASE"
install_baseline "$DATABASE"
apply_file "$DATABASE" "$MIGRATION"
apply_file "$DATABASE" tests/sql/wos-v1-manufacturing-project-library-pg17-assertions.sql

VARIANT_ID="$(psql_db "$DATABASE" -qAt -c "
  SELECT variant.id
  FROM public.wos_manufacturing_product_variants variant
  JOIN public.wos_manufacturing_projects project
    ON project.id = variant.project_id
  WHERE project.project_name = '牙刷 TB315'
    AND variant.product_name = '海绵宝宝'
  LIMIT 1
")"
[[ -n "$VARIANT_ID" ]] || fail 'CONCURRENT_SPEC_VARIANT_MISSING'
set +e
psql_db "$DATABASE" -q -v variant_id="$VARIANT_ID" \
  -f /work/tests/sql/wos-v1-manufacturing-project-spec-concurrent-a.sql \
  >/tmp/wos-manufacturing-concurrent-a.log 2>&1 &
PID_A=$!
psql_db "$DATABASE" -q -v variant_id="$VARIANT_ID" \
  -f /work/tests/sql/wos-v1-manufacturing-project-spec-concurrent-b.sql \
  >/tmp/wos-manufacturing-concurrent-b.log 2>&1 &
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
if ! grep -Eq 'MANUFACTURING_SPEC_REVISION_CONFLICT' \
    /tmp/wos-manufacturing-concurrent-a.log \
    /tmp/wos-manufacturing-concurrent-b.log; then
  fail 'CONCURRENT_SPEC_CAS_LOSER_NOT_REJECTED'
fi
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM public.wos_manufacturing_spec_revisions
  WHERE variant_id = '$VARIANT_ID'::uuid
    AND revision_number = 3
")" = '1' ]] || fail 'CONCURRENT_SPEC_CAS_DUPLICATE_REVISION'

if psql_db "$DATABASE" -q \
    -c "SET wos_v1.manufacturing_projects_rollback_authorized = 'yes'" \
    -f "/work/$ROLLBACK" \
    >/tmp/wos-manufacturing-rollback-data.log 2>&1; then
  fail 'ROLLBACK_ACCEPTED_POPULATED_ARCHIVE'
fi
grep -q 'WOS_V1_MANUFACTURING_PROJECTS_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION' \
  /tmp/wos-manufacturing-rollback-data.log \
  || fail 'ROLLBACK_POPULATED_ARCHIVE_WRONG_ERROR'
[[ "$(psql_db "$DATABASE" -qAt -c "SELECT count(*) FROM public.wos_manufacturing_projects")" != '0' ]] \
  || fail 'ROLLBACK_DELETED_RETAINED_ARCHIVE'

psql_db postgres -q -c "DROP DATABASE $DATABASE WITH (FORCE)"
psql_db postgres -q -c "CREATE DATABASE $DATABASE"
install_baseline "$DATABASE"
BEFORE_SHA="$(psql_db "$DATABASE" -qAt -c "SELECT md5(pg_get_functiondef('public.wos_create_production_order(uuid,jsonb)'::regprocedure))")"
apply_file "$DATABASE" "$MIGRATION"
psql_db "$DATABASE" -q \
  -c "SET wos_v1.manufacturing_projects_rollback_authorized = 'yes'" \
  -f "/work/$ROLLBACK"
AFTER_SHA="$(psql_db "$DATABASE" -qAt -c "SELECT md5(pg_get_functiondef('public.wos_create_production_order(uuid,jsonb)'::regprocedure))")"
[[ "$BEFORE_SHA" = "$AFTER_SHA" ]] || fail 'CREATE_ORDER_ROLLBACK_NOT_EXACT'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM information_schema.tables
  WHERE table_schema='public'
    AND table_name LIKE 'wos_manufacturing_%'
")" = '0' ]] || fail 'ROLLBACK_LEFT_MANUFACTURING_TABLES'
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM information_schema.columns
  WHERE table_schema='public'
    AND table_name='wos_production_orders'
    AND column_name LIKE 'manufacturing_%'
")" = '0' ]] || fail 'ROLLBACK_LEFT_MANUFACTURING_COLUMNS'

apply_file "$DATABASE" "$MIGRATION"
[[ "$(psql_db "$DATABASE" -qAt -c "
  SELECT count(*)::text
  FROM information_schema.tables
  WHERE table_schema='public'
    AND table_name IN (
      'wos_manufacturing_projects',
      'wos_manufacturing_product_variants',
      'wos_manufacturing_spec_revisions',
      'wos_manufacturing_project_events',
      'wos_manufacturing_migration_snapshots'
    )
")" = '5' ]] || fail 'POST_ROLLBACK_REINSTALL_FAILED'

echo 'WOS_V1_MANUFACTURING_PROJECTS_PG17=PASS'
echo 'WOS_V1_MANUFACTURING_DATA_RETAINING_ROLLBACK=PASS'
echo 'WOS_V1_MANUFACTURING_ROLLBACK_REINSTALL=PASS'
echo 'WOS_V1_MANUFACTURING_TWO_SESSION_SPEC_CAS=PASS'
echo 'WOS_V1_MANUFACTURING_NO_PRODUCTION_CONNECTION=PASS'
