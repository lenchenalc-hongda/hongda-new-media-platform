-- Data-retaining stop-write for WOS formal scheduling V1.
--
-- This does not drop tables, functions, revisions, receipts, reservations or
-- audit history. It disables all new formal-scheduling mutations while keeping
-- reads and existing evidence available.

BEGIN;

DO $guard$
DECLARE
  v_target text := current_setting(
    'wos_v1.formal_scheduling_stop_write_target',
    true
  );
BEGIN
  IF current_setting(
    'wos_v1.formal_scheduling_stop_write_authorized',
    true
  ) IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_STOP_WRITE_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF v_target IS NULL
    OR v_target NOT IN (
      'xulmpqaknlwqqculbsek',
      'amqpvxrurenevniilhtl'
    )
  THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_STOP_WRITE_TARGET_INVALID'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass('public.wos_v1_scheduling_write_gate') IS NULL
    OR to_regprocedure(
      'public.wos_v1_require_formal_scheduling_writes()'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_STOP_WRITE_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

DO $stop_write$
BEGIN
  UPDATE public.wos_v1_scheduling_write_gate
  SET enabled = false,
      updated_by_profile_id = NULL,
      updated_at = clock_timestamp()
  WHERE gate_name = 'FORMAL_SCHEDULING_V1';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_STOP_WRITE_GATE_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$stop_write$;

COMMIT;

NOTIFY pgrst, 'reload schema';
