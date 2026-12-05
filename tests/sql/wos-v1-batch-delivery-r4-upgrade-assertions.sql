DO $r4_upgrade$
DECLARE
  v_result jsonb;
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.wos_task_runs
    WHERE id = '4d000000-0000-4000-8000-000000000099'
      AND status = 'ENDED'
      AND actual_workers_held = false
  ) THEN
    RAISE EXCEPTION 'WOS_V1_R4_BACKFILL_DID_NOT_CLEAR_ENDED_RUN';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_trigger trigger
    WHERE trigger.tgrelid = 'public.wos_task_runs'::regclass
      AND trigger.tgname = 'wos_batch_terminal_child_guard'
      AND trigger.tgenabled = 'D'
  ) THEN
    RAISE EXCEPTION 'WOS_V1_R4_LEFT_TERMINAL_TRIGGER_DISABLED';
  END IF;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '30000000-0000-4000-8000-000000000002',
    true
  );
  v_result := public.wos_v1_task_finish(
    '4e000000-0000-4000-8000-000000000099',
    '4a000000-0000-4000-8000-000000000099',
    '4d000000-0000-4000-8000-000000000099',
    'NORMAL',
    NULL,
    '2026-01-01T01:00:00Z'
  );
  IF v_result ->> 'status' <> 'REPLAYED'
    OR (v_result ->> 'actualWorkersHeld')::boolean IS DISTINCT FROM false
  THEN
    RAISE EXCEPTION 'WOS_V1_R4_TERMINAL_FINISH_REPLAY_INVALID';
  END IF;
END;
$r4_upgrade$;

SELECT 'WOS_V1_R4_UPGRADE_BACKFILL=PASS' AS result
UNION ALL
SELECT 'WOS_V1_R4_FINISH_REPLAY_AFTER_TERMINAL=PASS';
