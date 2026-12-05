#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONTAINER="${WOS_PG_DOCKER_CONTAINER:-}"
DB="${WOS_PG_FORMAL_SCHEDULING_UPGRADE_DATABASE:-wos_v1_formal_scheduling_upgrade_ci}"

fail() {
  printf 'WOS_V1_FORMAL_SCHEDULING_UPGRADE_PG17_FAILED=%s\n' "$1" >&2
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
  if [[ "${WOS_FORMAL_SCHEDULING_UPGRADE_KEEP_DB:-0}" = '1' ]]; then
    printf 'WOS_V1_FORMAL_SCHEDULING_UPGRADE_DB_RETAINED=%s\n' "$DB"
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
psql_db "$DB" -q -c "
  ALTER TABLE public.profiles ADD COLUMN full_name text;
  ALTER TABLE public.wos_production_orders
    ADD COLUMN project_name_snapshot text;
  UPDATE public.wos_production_orders
  SET project_name_snapshot='PR321 Legacy Project'
  WHERE project_name_snapshot IS NULL;
"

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

# Build the already-released PR #321 stage read-model baseline.
psql_db "$DB" -q \
  < "$ROOT/supabase/migrations/20261204180000_workshop_order_system_production_stage_workspace.sql"
psql_db "$DB" -q \
  < "$ROOT/supabase/migrations/20261205100000_workshop_order_system_production_stage_origin_fix.sql"

psql_db "$DB" -q \
  < "$ROOT/tests/sql/wos-v1-formal-scheduling-upgrade-from-pr321-setup.sql"

BEFORE_FINGERPRINT="$(psql_db "$DB" -qAt -c "
  SELECT before_fingerprint
  FROM public.wos_formal_upgrade_evidence
  WHERE id=1
")"
[[ "$BEFORE_FINGERPRINT" =~ ^[a-f0-9]{32}$ ]] \
  || fail 'PRE_UPGRADE_FINGERPRINT_INVALID'

{
  printf "SET wos_v1.formal_scheduling_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205113000_wos_v1_formal_scheduling.sql"
} | psql_db "$DB" -q

{
  printf "SET wos_v1.formal_scheduling_corrective_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205130000_wos_v1_formal_scheduling_corrective.sql"
} | psql_db "$DB" -q

AFTER_FINGERPRINT="$(psql_db "$DB" -qAt -c "
  SELECT public.wos_formal_upgrade_fingerprint()
")"
[[ "$AFTER_FINGERPRINT" = "$BEFORE_FINGERPRINT" ]] \
  || fail 'UPGRADE_CHANGED_BUSINESS_FINGERPRINT'

psql_db "$DB" -q \
  < "$ROOT/tests/sql/wos-v1-formal-scheduling-upgrade-from-pr321-assertions.sql"

# Create a released single-window schedule before the multi-window upgrade.
psql_db "$DB" -q \
  < "$ROOT/tests/sql/wos-v1-multi-window-upgrade-legacy-setup.sql"

LEGACY_SCHEDULING_FINGERPRINT="$(psql_db "$DB" -qAt -c "
  SELECT md5(jsonb_build_object(
    'orders', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
               FROM public.wos_production_orders row),
    'acceptances', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
                    FROM public.wos_v1_scheduling_acceptances row),
    'revisions', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
                  FROM public.wos_production_schedule_revisions row),
    'resources', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
                  FROM public.wos_production_schedule_resources row)
  )::text)
")"
[[ "$LEGACY_SCHEDULING_FINGERPRINT" =~ ^[a-f0-9]{32}$ ]] \
  || fail 'LEGACY_SCHEDULING_FINGERPRINT_INVALID'

{
  printf "SET wos_v1.multi_window_crossday_authorized='YES';\n"
  cat "$ROOT/supabase/migrations/20261205140000_wos_v1_multi_window_crossday_scheduling.sql"
} | psql_db "$DB" -q
psql_db "$DB" -q \
  < "$ROOT/supabase/migrations/20261205150000_wos_v1_schedule_preview_binding.sql"

UPGRADED_SCHEDULING_FINGERPRINT="$(psql_db "$DB" -qAt -c "
  SELECT md5(jsonb_build_object(
    'orders', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
               FROM public.wos_production_orders row),
    'acceptances', (SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
                    FROM public.wos_v1_scheduling_acceptances row),
    'revisions', (
      SELECT jsonb_agg(
        to_jsonb(row) - ARRAY[
          'requested_start',
          'start_adjusted',
          'start_adjustment_reason',
          'effective_minutes',
          'working_day_count',
          'segment_count',
          'configuration_snapshot'
        ]
        ORDER BY row.id
      )
      FROM public.wos_production_schedule_revisions row
    ),
    'resources', (
      SELECT jsonb_agg(
        to_jsonb(row) - 'segment_id'
        ORDER BY row.id
      )
      FROM public.wos_production_schedule_resources row
    )
  )::text)
")"
[[ "$UPGRADED_SCHEDULING_FINGERPRINT" = "$LEGACY_SCHEDULING_FINGERPRINT" ]] \
  || fail 'MULTI_WINDOW_UPGRADE_CHANGED_LEGACY_SCHEDULING_SEMANTICS'

[[ "$(psql_db "$DB" -qAt -c "
  SELECT count(*)
  FROM public.wos_production_schedule_segments segment
  JOIN public.wos_production_schedule_revisions revision
    ON revision.id = segment.schedule_revision_id
  WHERE revision.status = 'CURRENT'
    AND revision.segment_count = 1
    AND segment.sequence_no = 1
")" -ge '1' ]] || fail 'LEGACY_SINGLE_WINDOW_BACKFILL_MISSING'

psql_db "$DB" -q \
  < "$ROOT/tests/sql/wos-v1-multi-window-crossday-pg17-assertions.sql"

echo 'WOS_V1_FORMAL_SCHEDULING_UPGRADE_FROM_PR321_WITH_DATA=PASS'
echo 'WOS_V1_MULTI_WINDOW_UPGRADE_FROM_RELEASED_BASELINE=PASS'
