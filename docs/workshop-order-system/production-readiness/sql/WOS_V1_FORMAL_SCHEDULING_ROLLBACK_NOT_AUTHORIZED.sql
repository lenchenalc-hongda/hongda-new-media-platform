-- Protected stop-write rollback for WOS formal scheduling V1.
--
-- This rollback does not delete schedule history, machine configuration,
-- acceptance receipts or resource audit rows. It is only safe before real
-- schedule business data exists. A separate Owner decision is required for
-- any data-retaining or schema-removing recovery.

BEGIN;

DO $guard$
BEGIN
  IF current_setting(
    'wos_v1.formal_scheduling_rollback_authorized',
    true
  ) IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_ROLLBACK_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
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
