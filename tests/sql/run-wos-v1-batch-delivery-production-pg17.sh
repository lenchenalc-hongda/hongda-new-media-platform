#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONTAINER="${WOS_PG_DOCKER_CONTAINER:-}"
DB="${WOS_PG_BATCH_DELIVERY_DATABASE:-wos_v1_batch_delivery_production_ci}"
UPGRADE_DB="${WOS_PG_BATCH_DELIVERY_UPGRADE_DATABASE:-wos_v1_batch_delivery_upgrade_ci}"

fail() {
  printf 'WOS_V1_BATCH_DELIVERY_PRODUCTION_PG17_FAILED=%s\n' "$1" >&2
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
  if [[ "${WOS_BATCH_DELIVERY_KEEP_DB:-0}" = '1' ]]; then
    printf 'WOS_V1_BATCH_DELIVERY_DB_RETAINED=%s\n' "$DB"
    exit "$status"
  fi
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
} | psql_db "$DB" -q

psql_db "$DB" -q < "$ROOT/tests/sql/wos-v1-batch-delivery-production-pg17-assertions.sql"

psql_db postgres -q -c "DROP DATABASE IF EXISTS \"$UPGRADE_DB\" WITH (FORCE)"
psql_db postgres -q -c "CREATE DATABASE \"$UPGRADE_DB\""
psql_db "$UPGRADE_DB" -q \
  < "$ROOT/tests/sql/wos-v1-batch-delivery-production-pg17-fixture.sql"

BEFORE_FINGERPRINT="$(psql_db "$UPGRADE_DB" -qAt -c "
  SELECT md5(jsonb_build_object(
    'orders', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_production_orders row
    ),
    'batches', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_production_order_batches row
    ),
    'baselines', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_visual_baselines row
    ),
    'machines', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_production_machines row
    )
  )::text)
")"
[[ "$BEFORE_FINGERPRINT" =~ ^[a-f0-9]{32}$ ]] \
  || fail 'UPGRADE_PRE_FINGERPRINT_INVALID'

{
  printf "SET wos_v1.batch_delivery_production_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205160000_wos_v1_batch_delivery_production.sql"
} | psql_db "$UPGRADE_DB" -q

AFTER_FINGERPRINT="$(psql_db "$UPGRADE_DB" -qAt -c "
  SELECT md5(jsonb_build_object(
    'orders', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_production_orders row
    ),
    'batches', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_production_order_batches row
    ),
    'baselines', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_visual_baselines row
    ),
    'machines', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_production_machines row
    )
  )::text)
")"
[[ "$AFTER_FINGERPRINT" = "$BEFORE_FINGERPRINT" ]] \
  || fail 'UPGRADE_CHANGED_RELEASED_BUSINESS_DATA'

[[ "$(psql_db "$UPGRADE_DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_production_tasks
")" = '1' ]] || fail 'UPGRADE_DEFAULT_TASK_COUNT_INVALID'

[[ "$(psql_db "$UPGRADE_DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_task_runs
")" = '0' ]] || fail 'UPGRADE_CREATED_FAKE_RUN'

echo 'WOS_V1_BATCH_DELIVERY_PRODUCTION_PG17=PASS'
echo 'WOS_V1_BATCH_DELIVERY_UPGRADE_WITH_RELEASED_DATA=PASS'
