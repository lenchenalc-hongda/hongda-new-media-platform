-- WOS V1 batch-delivery corrective R3.
--
-- Aligns the paused-run read capability with the R2 recovery resource guard.
-- This is a forward-only read-model correction and performs no business write.

BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN (
    'wos_v1_batch_delivery_production_ci',
    'wos_v1_batch_delivery_upgrade_ci',
    'wos_v1_batch_delivery_corrective_ci'
  )
    AND current_setting(
      'wos_v1.batch_delivery_corrective_r3_authorized',
      true
    ) IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_R3_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regprocedure('public.wos_v1_task_order_read(uuid)') IS NULL
    OR to_regprocedure(
      'public.wos_v1_task_execution_eligibility(uuid,uuid,uuid,uuid)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_R3_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

ALTER FUNCTION public.wos_v1_task_order_read(uuid)
  RENAME TO wos_v1_task_order_read_v180;

REVOKE ALL ON FUNCTION public.wos_v1_task_order_read_v180(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_order_read(
  p_order_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $task_order_read_r3$
DECLARE
  v_result jsonb;
  v_task jsonb;
  v_tasks jsonb := '[]'::jsonb;
  v_run public.wos_task_runs%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
BEGIN
  v_result := public.wos_v1_task_order_read_v180(p_order_id);
  FOR v_task IN
    SELECT value
    FROM jsonb_array_elements(COALESCE(v_result -> 'tasks', '[]'::jsonb))
  LOOP
    IF v_task ->> 'status' = 'PAUSED'
      AND NULLIF(v_task #>> '{openRun,id}', '') IS NOT NULL
    THEN
      SELECT * INTO v_run
      FROM public.wos_task_runs run
      WHERE run.id = (v_task #>> '{openRun,id}')::uuid
        AND run.task_id = (v_task ->> 'id')::uuid
        AND run.status = 'PAUSED'
        AND run.ended_at IS NULL;
      SELECT * INTO v_schedule
      FROM public.wos_task_schedule_revisions schedule
      WHERE schedule.task_id = v_run.task_id
        AND schedule.status = 'CURRENT';
      IF v_run.id IS NOT NULL
        AND v_schedule.id IS NOT NULL
        AND (
          v_schedule.machine_id IS DISTINCT FROM v_run.machine_id
          OR v_schedule.primary_worker_id
            IS DISTINCT FROM v_run.primary_worker_id
          OR ARRAY(
            SELECT unnest(v_schedule.assistant_worker_ids) ORDER BY 1
          ) IS DISTINCT FROM ARRAY(
            SELECT unnest(v_run.assistant_worker_ids) ORDER BY 1
          )
        )
      THEN
        v_task := v_task || jsonb_build_object(
          'canRelease', false,
          'eligibilityReason',
            'RECOVERY_RESOURCE_CHANGE_REQUIRES_NEW_RUN'
        );
      END IF;
    END IF;
    v_tasks := v_tasks || jsonb_build_array(v_task);
  END LOOP;
  RETURN v_result || jsonb_build_object('tasks', v_tasks);
END;
$task_order_read_r3$;

REVOKE ALL ON FUNCTION public.wos_v1_task_order_read(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_order_read(uuid)
  TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
