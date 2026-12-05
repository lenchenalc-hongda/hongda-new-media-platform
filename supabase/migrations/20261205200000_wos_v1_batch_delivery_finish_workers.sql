-- WOS V1 batch-delivery corrective R4.
--
-- Releases actual worker occupancy when an authorized finish RPC ends a run.
-- All parent, role, resource-lock and immutable-receipt checks remain in the
-- existing finish implementation.

BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN (
    'wos_v1_batch_delivery_production_ci',
    'wos_v1_batch_delivery_upgrade_ci',
    'wos_v1_batch_delivery_corrective_ci'
  )
    AND current_setting(
      'wos_v1.batch_delivery_actual_workers_finish_authorized',
      true
    ) IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_ACTUAL_WORKERS_FINISH_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regprocedure(
    'public.wos_v1_task_finish(uuid,uuid,uuid,text,text,timestamp with time zone)'
  ) IS NULL
    OR to_regclass('public.wos_task_runs') IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_ACTUAL_WORKERS_FINISH_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

ALTER FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) RENAME TO wos_v1_task_finish_v180;

REVOKE ALL ON FUNCTION public.wos_v1_task_finish_v180(
  uuid, uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_finish(
  p_request_id uuid,
  p_task_id uuid,
  p_run_id uuid,
  p_finish_mode text,
  p_reason text,
  p_finished_at timestamptz
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_finish_r4$
DECLARE
  v_result jsonb;
BEGIN
  v_result := public.wos_v1_task_finish_v180(
    p_request_id,
    p_task_id,
    p_run_id,
    p_finish_mode,
    p_reason,
    p_finished_at
  );

  UPDATE public.wos_task_runs
  SET actual_workers_held = false,
      updated_at = clock_timestamp()
  WHERE id = p_run_id
    AND task_id = p_task_id
    AND status = 'ENDED';

  RETURN v_result || jsonb_build_object('actualWorkersHeld', false);
END;
$task_finish_r4$;

REVOKE ALL ON FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) TO authenticated;

ALTER TABLE public.wos_task_runs
  DISABLE TRIGGER wos_batch_terminal_child_guard;

UPDATE public.wos_task_runs
SET actual_workers_held = false,
    updated_at = clock_timestamp()
WHERE ended_at IS NOT NULL
  AND actual_workers_held = true;

ALTER TABLE public.wos_task_runs
  ENABLE TRIGGER wos_batch_terminal_child_guard;

COMMIT;

NOTIFY pgrst, 'reload schema';
