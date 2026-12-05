-- Protected empty-data rollback V2 for WOS formal scheduling V1.
--
-- This supersedes the original empty-data rollback for installations that
-- include the corrective migration. It preserves all scheduling tables,
-- machines, receipts and audit rows, re-enables the shared write gate, revokes
-- the formal-scheduling mutation RPCs and removes the legacy start bypass.

BEGIN;

DO $guard$
DECLARE
  v_target text := current_setting(
    'wos_v1.formal_scheduling_rollback_target',
    true
  );
BEGIN
  IF current_setting(
    'wos_v1.formal_scheduling_rollback_authorized',
    true
  ) IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_ROLLBACK_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF v_target IS NULL
    OR v_target NOT IN (
      'xulmpqaknlwqqculbsek',
      'amqpvxrurenevniilhtl'
    )
  THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_ROLLBACK_TARGET_INVALID'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass('public.wos_v1_scheduling_write_gate') IS NULL THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_ROLLBACK_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.wos_production_schedule_revisions
  ) OR EXISTS (
    SELECT 1
    FROM public.wos_v1_scheduling_acceptances
  ) THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_ROLLBACK_WITH_DATA_REJECTED'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

DO $restore_gate$
BEGIN
  UPDATE public.wos_v1_scheduling_write_gate
  SET enabled = true,
      updated_at = clock_timestamp()
  WHERE gate_name = 'FORMAL_SCHEDULING_V1';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_ROLLBACK_GATE_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$restore_gate$;

REVOKE EXECUTE ON FUNCTION public.wos_v1_schedule_save_machine(
  uuid, text, text, boolean, integer, smallint[], time, time, uuid
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_accept_for_scheduling(
  uuid, integer, uuid, uuid, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_publish_schedule_revision(
  uuid, integer, uuid, uuid, timestamptz, timestamptz, uuid, uuid[],
  integer, text
) FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_reschedule_schedule_revision(
  uuid, integer, integer, uuid, uuid, timestamptz, timestamptz, uuid,
  uuid[], integer, text
) FROM authenticated;

DROP TRIGGER IF EXISTS wos_v1_block_unscheduled_start_release
  ON public.wos_production_orders;

COMMIT;

NOTIFY pgrst, 'reload schema';
