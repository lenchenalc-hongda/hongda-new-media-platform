-- WOS V1 batch-delivery corrective R2.
--
-- Forward-only follow-up to the installed corrective migration. It tightens
-- replay scope, execution capability, recovery resource identity and late
-- completion reservation cleanup without changing the installed 170000 file.

BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN (
    'wos_v1_batch_delivery_production_ci',
    'wos_v1_batch_delivery_upgrade_ci',
    'wos_v1_batch_delivery_corrective_ci'
  )
    AND current_setting(
      'wos_v1.batch_delivery_corrective_r2_authorized',
      true
    ) IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_R2_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regprocedure(
    'public.wos_v1_task_execution_eligibility(uuid,uuid,uuid,uuid)'
  ) IS NULL
    OR to_regprocedure(
      'public.wos_v1_task_release(uuid,uuid,uuid,text)'
    ) IS NULL
    OR to_regprocedure(
      'public.wos_v1_task_start(uuid,uuid,uuid,timestamptz,text)'
    ) IS NULL
    OR to_regprocedure(
      'public.wos_v1_task_resume(uuid,uuid,uuid,timestamptz,text)'
    ) IS NULL
    OR to_regprocedure(
      'public.wos_v1_task_finish(uuid,uuid,uuid,text,text,timestamptz)'
    ) IS NULL
    OR to_regprocedure(
      'public.wos_v1_task_insertion_start(uuid,uuid,timestamptz)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_R2_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

ALTER FUNCTION public.wos_v1_task_execution_eligibility(
  uuid, uuid, uuid, uuid
) RENAME TO wos_v1_task_execution_eligibility_v170;
ALTER FUNCTION public.wos_v1_task_release(
  uuid, uuid, uuid, text
) RENAME TO wos_v1_task_release_v170;
ALTER FUNCTION public.wos_v1_task_start(
  uuid, uuid, uuid, timestamptz, text
) RENAME TO wos_v1_task_start_v170;
ALTER FUNCTION public.wos_v1_task_resume(
  uuid, uuid, uuid, timestamptz, text
) RENAME TO wos_v1_task_resume_v170;
ALTER FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) RENAME TO wos_v1_task_finish_v170;
ALTER FUNCTION public.wos_v1_task_insertion_start(
  uuid, uuid, timestamptz
) RENAME TO wos_v1_task_insertion_start_v170;

REVOKE ALL ON FUNCTION public.wos_v1_task_execution_eligibility_v170(
  uuid, uuid, uuid, uuid
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_release_v170(
  uuid, uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_start_v170(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_resume_v170(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_finish_v170(
  uuid, uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_insertion_start_v170(
  uuid, uuid, timestamptz
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_execution_eligibility(
  p_task_id uuid,
  p_release_id uuid DEFAULT NULL,
  p_run_id uuid DEFAULT NULL,
  p_insertion_id uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $execution_eligibility_r2$
DECLARE
  v_actor public.profiles%ROWTYPE;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(ARRAY['admin', 'manager', 'operator']);
  IF v_actor.id IS NULL THEN
    RETURN jsonb_build_object(
      'eligible', false,
      'reason', 'EXECUTION_FORBIDDEN'
    );
  END IF;
  RETURN public.wos_v1_task_execution_eligibility_v170(
    p_task_id,
    p_release_id,
    p_run_id,
    p_insertion_id
  );
END;
$execution_eligibility_r2$;

REVOKE ALL ON FUNCTION public.wos_v1_task_execution_eligibility(
  uuid, uuid, uuid, uuid
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_release(
  p_request_id uuid,
  p_task_id uuid,
  p_schedule_revision_id uuid,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_release_r2$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_result jsonb;
  v_release public.wos_task_releases%ROWTYPE;
  v_run public.wos_task_runs%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
  v_task_status text;
BEGIN
  IF public.wos_v1_batch_request_replay(p_request_id) THEN
    SELECT * INTO v_actor
    FROM public.wos_v1_batch_actor(ARRAY['manager', 'admin']);
    IF v_actor.id IS NULL THEN
      RAISE EXCEPTION 'WOS_TASK_RELEASE_FORBIDDEN' USING ERRCODE = '42501';
    END IF;
    v_payload := jsonb_build_object(
      'taskId', p_task_id,
      'scheduleRevisionId', p_schedule_revision_id,
      'note', CASE
        WHEN p_note IS NULL THEN NULL
        ELSE btrim(p_note)
      END
    );
    v_hash := public.wos_v1_batch_fingerprint(
      'RELEASE_TASK',
      p_task_id,
      v_payload
    );
    SELECT * INTO v_prior
    FROM public.wos_v1_batch_delivery_receipts receipt
    WHERE receipt.request_id = p_request_id;
    IF v_prior.request_id IS NULL
      OR v_prior.organization_id IS DISTINCT FROM v_actor.org_id
      OR v_prior.operation IS DISTINCT FROM 'RELEASE_TASK'
      OR v_prior.aggregate_id IS DISTINCT FROM p_task_id
      OR v_prior.actor_profile_id IS DISTINCT FROM v_actor.id
      OR v_prior.payload_fingerprint IS DISTINCT FROM v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json || jsonb_build_object(
      'status', 'REPLAYED',
      'canStart', false,
      'canResume', false,
      'productionStarted', false,
      'historicalReplay', true
    );
  END IF;

  v_result := public.wos_v1_task_release_v170(
    p_request_id,
    p_task_id,
    p_schedule_revision_id,
    p_note
  );
  SELECT task.status INTO v_task_status
  FROM public.wos_production_tasks task
  WHERE task.id = p_task_id;
  SELECT * INTO v_release
  FROM public.wos_task_releases release
  WHERE release.id = (v_result ->> 'releaseId')::uuid;
  IF v_release.release_kind = 'RECOVERY' AND v_task_status = 'PAUSED' THEN
    SELECT * INTO v_run
    FROM public.wos_task_runs run
    WHERE run.task_id = p_task_id
      AND run.status = 'PAUSED'
      AND run.ended_at IS NULL
    FOR UPDATE;
    SELECT * INTO v_schedule
    FROM public.wos_task_schedule_revisions schedule
    WHERE schedule.id = v_release.schedule_revision_id;
    IF v_run.id IS NULL
      OR v_schedule.id IS NULL
      OR v_schedule.machine_id IS DISTINCT FROM v_run.machine_id
      OR v_schedule.primary_worker_id IS DISTINCT FROM v_run.primary_worker_id
      OR ARRAY(
        SELECT unnest(v_schedule.assistant_worker_ids) ORDER BY 1
      ) IS DISTINCT FROM ARRAY(
        SELECT unnest(v_run.assistant_worker_ids) ORDER BY 1
      )
    THEN
      RAISE EXCEPTION
        'WOS_TASK_RECOVERY_RESOURCE_CHANGE_REQUIRES_NEW_RUN'
        USING ERRCODE = 'PT409';
    END IF;
  END IF;
  RETURN v_result;
END;
$task_release_r2$;

REVOKE ALL ON FUNCTION public.wos_v1_task_release(
  uuid, uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_release(
  uuid, uuid, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_start(
  p_request_id uuid,
  p_task_id uuid,
  p_release_id uuid,
  p_started_at timestamptz,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_start_r2$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
BEGIN
  IF public.wos_v1_batch_request_replay(p_request_id) THEN
    SELECT * INTO v_actor
    FROM public.wos_v1_batch_actor(ARRAY['operator', 'manager', 'admin']);
    IF v_actor.id IS NULL THEN
      RAISE EXCEPTION 'WOS_TASK_START_FORBIDDEN' USING ERRCODE = '42501';
    END IF;
    v_payload := jsonb_build_object(
      'taskId', p_task_id,
      'releaseId', p_release_id,
      'startedAt', p_started_at,
      'note', NULLIF(btrim(COALESCE(p_note, '')), '')
    );
    v_hash := public.wos_v1_batch_fingerprint(
      'START_TASK',
      p_task_id,
      v_payload
    );
    SELECT * INTO v_prior
    FROM public.wos_v1_batch_delivery_receipts receipt
    WHERE receipt.request_id = p_request_id;
    IF v_prior.request_id IS NULL
      OR v_prior.organization_id IS DISTINCT FROM v_actor.org_id
      OR v_prior.operation IS DISTINCT FROM 'START_TASK'
      OR v_prior.aggregate_id IS DISTINCT FROM p_task_id
      OR v_prior.actor_profile_id IS DISTINCT FROM v_actor.id
      OR v_prior.payload_fingerprint IS DISTINCT FROM v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json || jsonb_build_object(
      'status', 'REPLAYED',
      'canStart', false,
      'canResume', false,
      'productionStarted', false,
      'actualWorkersHeld', false,
      'historicalReplay', true
    );
  END IF;
  RETURN public.wos_v1_task_start_v170(
    p_request_id,
    p_task_id,
    p_release_id,
    p_started_at,
    p_note
  );
END;
$task_start_r2$;

REVOKE ALL ON FUNCTION public.wos_v1_task_start(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_start(
  uuid, uuid, uuid, timestamptz, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_resume(
  p_request_id uuid,
  p_task_id uuid,
  p_run_id uuid,
  p_resumed_at timestamptz,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_resume_r2$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_result jsonb;
  v_run public.wos_task_runs%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
BEGIN
  IF public.wos_v1_batch_request_replay(p_request_id) THEN
    SELECT * INTO v_actor
    FROM public.wos_v1_batch_actor(ARRAY['operator', 'manager', 'admin']);
    IF v_actor.id IS NULL THEN
      RAISE EXCEPTION 'WOS_TASK_RESUME_FORBIDDEN' USING ERRCODE = '42501';
    END IF;
    v_payload := jsonb_build_object(
      'taskId', p_task_id,
      'runId', p_run_id,
      'resumedAt', p_resumed_at,
      'note', NULLIF(btrim(COALESCE(p_note, '')), '')
    );
    v_hash := public.wos_v1_batch_fingerprint(
      'RESUME_TASK',
      p_task_id,
      v_payload
    );
    SELECT * INTO v_prior
    FROM public.wos_v1_batch_delivery_receipts receipt
    WHERE receipt.request_id = p_request_id;
    IF v_prior.request_id IS NULL
      OR v_prior.organization_id IS DISTINCT FROM v_actor.org_id
      OR v_prior.operation IS DISTINCT FROM 'RESUME_TASK'
      OR v_prior.aggregate_id IS DISTINCT FROM p_task_id
      OR v_prior.actor_profile_id IS DISTINCT FROM v_actor.id
      OR v_prior.payload_fingerprint IS DISTINCT FROM v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json || jsonb_build_object(
      'status', 'REPLAYED',
      'canResume', false,
      'productionStarted', false,
      'actualWorkersHeld', false,
      'machineHeld', false,
      'historicalReplay', true
    );
  END IF;

  v_result := public.wos_v1_task_resume_v170(
    p_request_id,
    p_task_id,
    p_run_id,
    p_resumed_at,
    p_note
  );
  SELECT * INTO v_run
  FROM public.wos_task_runs run
  WHERE run.id = p_run_id
    AND run.task_id = p_task_id;
  SELECT * INTO v_schedule
  FROM public.wos_task_schedule_revisions schedule
  WHERE schedule.id = v_run.resume_schedule_revision_id;
  IF v_run.id IS NULL
    OR v_schedule.id IS NULL
    OR v_schedule.machine_id IS DISTINCT FROM v_run.machine_id
    OR v_schedule.primary_worker_id IS DISTINCT FROM v_run.primary_worker_id
    OR ARRAY(
      SELECT unnest(v_schedule.assistant_worker_ids) ORDER BY 1
    ) IS DISTINCT FROM ARRAY(
      SELECT unnest(v_run.assistant_worker_ids) ORDER BY 1
    )
  THEN
    RAISE EXCEPTION
      'WOS_TASK_RECOVERY_RESOURCE_CHANGE_REQUIRES_NEW_RUN'
      USING ERRCODE = 'PT409';
  END IF;
  RETURN v_result;
END;
$task_resume_r2$;

REVOKE ALL ON FUNCTION public.wos_v1_task_resume(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_resume(
  uuid, uuid, uuid, timestamptz, text
) TO authenticated;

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
AS $task_finish_r2$
DECLARE
  v_result jsonb;
  v_workflow_status text;
BEGIN
  v_result := public.wos_v1_task_finish_v170(
    p_request_id,
    p_task_id,
    p_run_id,
    p_finish_mode,
    p_reason,
    p_finished_at
  );
  SELECT production_order.workflow_status
  INTO v_workflow_status
  FROM public.wos_production_tasks task
  JOIN public.wos_production_orders production_order
    ON production_order.id = task.order_id
  WHERE task.id = p_task_id;
  IF v_workflow_status NOT IN ('CLOSED', 'CANCELLED') THEN
    UPDATE public.wos_task_schedule_resources
    SET status = 'RELEASED',
        released_at = clock_timestamp()
    WHERE task_id = p_task_id
      AND status = 'ACTIVE';
  END IF;
  RETURN v_result;
END;
$task_finish_r2$;

REVOKE ALL ON FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_insertion_start(
  p_request_id uuid,
  p_insertion_id uuid,
  p_started_at timestamptz
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $insertion_start_r2$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
BEGIN
  IF public.wos_v1_batch_request_replay(p_request_id) THEN
    SELECT * INTO v_actor
    FROM public.wos_v1_batch_actor(ARRAY['operator', 'manager', 'admin']);
    IF v_actor.id IS NULL THEN
      RAISE EXCEPTION 'WOS_TASK_INSERTION_FORBIDDEN' USING ERRCODE = '42501';
    END IF;
    v_payload := jsonb_build_object(
      'insertionId', p_insertion_id,
      'startedAt', p_started_at
    );
    v_hash := public.wos_v1_batch_fingerprint(
      'START_INSERTION',
      p_insertion_id,
      v_payload
    );
    SELECT * INTO v_prior
    FROM public.wos_v1_batch_delivery_receipts receipt
    WHERE receipt.request_id = p_request_id;
    IF v_prior.request_id IS NULL
      OR v_prior.organization_id IS DISTINCT FROM v_actor.org_id
      OR v_prior.operation IS DISTINCT FROM 'START_INSERTION'
      OR v_prior.aggregate_id IS DISTINCT FROM p_insertion_id
      OR v_prior.actor_profile_id IS DISTINCT FROM v_actor.id
      OR v_prior.payload_fingerprint IS DISTINCT FROM v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json || jsonb_build_object(
      'status', 'REPLAYED',
      'insertedProductionStarted', false,
      'rootMachineHeld', false,
      'actualWorkersHeld', false,
      'historicalReplay', true
    );
  END IF;
  RETURN public.wos_v1_task_insertion_start_v170(
    p_request_id,
    p_insertion_id,
    p_started_at
  );
END;
$insertion_start_r2$;

REVOKE ALL ON FUNCTION public.wos_v1_task_insertion_start(
  uuid, uuid, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_insertion_start(
  uuid, uuid, timestamptz
) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
