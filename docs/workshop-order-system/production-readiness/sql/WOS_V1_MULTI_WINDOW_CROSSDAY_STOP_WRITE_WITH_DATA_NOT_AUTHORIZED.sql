-- WOS V1 multi-window/cross-workday scheduling recovery stop-write.
--
-- This file is not authorized for automatic execution. It preserves every
-- schedule revision, segment, resource, assignment and audit record while
-- stopping new formal-scheduling writes.

BEGIN;

DO $guard$
DECLARE
  v_target text := current_setting(
    'wos_v1.multi_window_crossday_stop_target',
    true
  );
BEGIN
  IF current_setting(
    'wos_v1.multi_window_crossday_stop_authorized',
    true
  ) IS DISTINCT FROM 'YES'
    OR v_target IS NULL
    OR v_target !~ '^[a-z0-9]{20}$'
  THEN
    RAISE EXCEPTION 'WOS_V1_MULTI_WINDOW_STOP_WRITE_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass('public.wos_v1_scheduling_write_gate') IS NULL
    OR to_regclass('public.wos_production_schedule_segments') IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_MULTI_WINDOW_STOP_WRITE_SCHEMA_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

UPDATE public.wos_v1_scheduling_write_gate
SET enabled = false,
    updated_at = clock_timestamp()
WHERE gate_name = 'FORMAL_SCHEDULING_V1';

DO $verify$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.wos_v1_scheduling_write_gate
    WHERE gate_name = 'FORMAL_SCHEDULING_V1'
      AND enabled = false
  ) THEN
    RAISE EXCEPTION 'WOS_V1_MULTI_WINDOW_STOP_WRITE_NOT_APPLIED'
      USING ERRCODE = '55000';
  END IF;
END;
$verify$;

COMMIT;

NOTIFY pgrst, 'reload schema';
