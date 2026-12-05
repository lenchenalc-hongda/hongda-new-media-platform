\set ON_ERROR_STOP 1

CREATE OR REPLACE FUNCTION pg_temp.prepare_corrective_material(
  p_task_id uuid
) RETURNS void
LANGUAGE plpgsql
AS $prepare_material$
DECLARE
  v_requirement public.wos_task_material_requirements%ROWTYPE;
  v_arrival jsonb;
BEGIN
  FOR v_requirement IN
    SELECT *
    FROM public.wos_task_material_requirements
    WHERE task_id = p_task_id
    ORDER BY resource_type
  LOOP
    v_arrival := public.wos_v1_task_material_receive(
      gen_random_uuid(),
      p_task_id,
      v_requirement.resource_type,
      v_requirement.unit,
      v_requirement.required_quantity,
      '2026-12-05 10:00:00+08',
      'Corrective QA material arrival'
    );
    PERFORM public.wos_v1_task_material_allocate(
      gen_random_uuid(),
      p_task_id,
      (v_arrival ->> 'arrivalId')::uuid,
      v_requirement.required_quantity,
      'Corrective QA task allocation'
    );
  END LOOP;
END;
$prepare_material$;

DO $setup_order$
DECLARE
  v_source_order constant uuid := '40000000-0000-4000-8000-000000000001';
BEGIN
  INSERT INTO public.wos_production_orders
  SELECT (
    jsonb_populate_record(
      NULL::public.wos_production_orders,
      to_jsonb(source_order) || jsonb_build_object(
        'id', '42000000-0000-4000-8000-000000000001',
        'order_number', 'WOS-QA-CORRECTIVE-V1-20261205',
        'workflow_status', 'READY_TO_START',
        'version', 1,
        'product_name', 'QA CORRECTIVE PRODUCT',
        'customer_name_snapshot', 'QA CORRECTIVE CUSTOMER',
        'requested_quantity', 400,
        'current_batch_quantity', 400,
        'planned_ship_date', '2028-03-01',
        'closed_at', NULL,
        'submitted_at', NULL,
        'created_at', clock_timestamp(),
        'updated_at', clock_timestamp()
      )
    )
  ).*
  FROM public.wos_production_orders source_order
  WHERE source_order.id = v_source_order;

  INSERT INTO public.wos_production_order_batches (
    id,
    organization_id,
    order_id,
    request_id,
    batch_number,
    batch_quantity,
    planned_ship_date,
    version_label,
    created_by_profile_id
  ) VALUES (
    '42100000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000001',
    '42000000-0000-4000-8000-000000000001',
    '42200000-0000-4000-8000-000000000001',
    1,
    400,
    '2028-03-01',
    'V1',
    '20000000-0000-4000-8000-000000000001'
  );

  INSERT INTO public.wos_visual_baselines (
    id,
    organization_id,
    entity_type,
    entity_id,
    version_label,
    status,
    confirmed_by_office_profile_id,
    confirmed_by_workshop_profile_id,
    office_confirmed_at,
    workshop_confirmed_at,
    office_proof_set_digest,
    workshop_proof_set_digest
  )
  SELECT
    '42300000-0000-4000-8000-000000000001',
    organization_id,
    entity_type,
    '42000000-0000-4000-8000-000000000001',
    version_label,
    'CURRENT',
    confirmed_by_office_profile_id,
    confirmed_by_workshop_profile_id,
    office_confirmed_at,
    workshop_confirmed_at,
    office_proof_set_digest,
    workshop_proof_set_digest
  FROM public.wos_visual_baselines
  WHERE entity_id = v_source_order
    AND status = 'CURRENT'
  LIMIT 1;
END;
$setup_order$;

DO $main_flow$
DECLARE
  v_manager_user constant text := '30000000-0000-4000-8000-000000000001';
  v_operator_user constant text := '30000000-0000-4000-8000-000000000002';
  v_sales_user constant text := '30000000-0000-4000-8000-000000000003';
  v_order_id constant uuid := '42000000-0000-4000-8000-000000000001';
  v_batch_id constant uuid := '42100000-0000-4000-8000-000000000001';
  v_machine_id constant uuid := '60000000-0000-4000-8000-000000000019';
  v_worker_id constant uuid := '61000000-0000-4000-8000-000000000001';
  v_task_a uuid := gen_random_uuid();
  v_task_b uuid := gen_random_uuid();
  v_task_c uuid := gen_random_uuid();
  v_task_d uuid := gen_random_uuid();
  v_preview jsonb;
  v_schedule jsonb;
  v_release jsonb;
  v_release_replay jsonb;
  v_release_request_id uuid := gen_random_uuid();
  v_release_id uuid;
  v_schedule_id uuid;
  v_start jsonb;
  v_start_replay jsonb;
  v_start_request_id uuid := gen_random_uuid();
  v_started_at timestamptz := clock_timestamp();
  v_run_id uuid;
  v_prepare jsonb;
  v_insertion_id uuid;
  v_insertion_replay jsonb;
  v_insertion_start_request_id uuid := gen_random_uuid();
  v_insertion_started_at timestamptz := clock_timestamp();
  v_resume_replay jsonb;
  v_resume_request_id uuid := gen_random_uuid();
  v_resumed_at timestamptz := clock_timestamp();
  v_task public.wos_production_tasks%ROWTYPE;
  v_task_read jsonb;
  v_allocation_id uuid;
  v_required numeric;
  v_resource_type text;
  v_unit text;
  v_receipt_count bigint;
  v_material_revision integer;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);
  PERFORM public.wos_v1_task_create(
    v_task_a, gen_random_uuid(), v_order_id, 100,
    ARRAY[v_batch_id], NULL, 'Corrective root task A'
  );
  PERFORM public.wos_v1_task_create(
    v_task_b, gen_random_uuid(), v_order_id, 100,
    ARRAY[v_batch_id], NULL, 'Corrective inserted task B'
  );
  PERFORM public.wos_v1_task_create(
    v_task_c, gen_random_uuid(), v_order_id, 100,
    ARRAY[v_batch_id], NULL, 'Corrective cancel/reprepare task C'
  );
  PERFORM public.wos_v1_task_create(
    v_task_d, gen_random_uuid(), v_order_id, 100,
    ARRAY[v_batch_id], NULL, 'Corrective occupancy task D'
  );
  FOR v_task IN
    SELECT * FROM public.wos_production_tasks
    WHERE id = ANY(ARRAY[v_task_a, v_task_b, v_task_c, v_task_d])
  LOOP
    PERFORM pg_temp.prepare_corrective_material(v_task.id);
  END LOOP;

  -- Operator may allocate material but may not confirm readiness.
  PERFORM set_config('request.jwt.claim.sub', v_operator_user, true);
  SELECT count(*) INTO v_receipt_count
  FROM public.wos_v1_batch_delivery_receipts;
  BEGIN
    PERFORM public.wos_v1_task_material_ready(
      gen_random_uuid(),
      v_task_a,
      true,
      'Operator must not be able to confirm task material.'
    );
    RAISE EXCEPTION 'CORRECTIVE_OPERATOR_MATERIAL_READY_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    NULL;
  END;
  IF (SELECT count(*) FROM public.wos_v1_batch_delivery_receipts)
    <> v_receipt_count
  THEN
    RAISE EXCEPTION 'CORRECTIVE_OPERATOR_MATERIAL_READY_SIDE_EFFECT';
  END IF;

  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);
  PERFORM public.wos_v1_task_material_ready(
    gen_random_uuid(), v_task_a, true, 'Manager confirms task A material.'
  );
  PERFORM public.wos_v1_task_material_ready(
    gen_random_uuid(), v_task_b, true, 'Manager confirms task B material.'
  );
  PERFORM public.wos_v1_task_material_ready(
    gen_random_uuid(), v_task_c, true, 'Manager confirms task C material.'
  );
  PERFORM public.wos_v1_task_material_ready(
    gen_random_uuid(), v_task_d, true, 'Manager confirms task D material.'
  );

  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(), v_task_a, v_machine_id, 1,
    '2028-01-10 07:30:00+08', v_worker_id, ARRAY[]::uuid[],
    'Corrective task A preview.'
  );
  v_schedule := public.wos_v1_task_schedule_publish(
    gen_random_uuid(), (v_preview ->> 'previewRequestId')::uuid,
    v_task_a, v_machine_id, 1, '2028-01-10 07:30:00+08',
    v_worker_id, ARRAY[]::uuid[], 'Corrective task A schedule.'
  );
  v_schedule_id := (v_schedule ->> 'scheduleRevisionId')::uuid;
  v_release := public.wos_v1_task_release(
    v_release_request_id, v_task_a, v_schedule_id,
    'Corrective task A manager release.'
  );
  v_release_id := (v_release ->> 'releaseId')::uuid;

  BEGIN
    PERFORM public.wos_v1_task_release(
      v_release_request_id, v_task_a, v_schedule_id,
      'Corrective task A changed release payload.'
    );
    RAISE EXCEPTION 'CORRECTIVE_RELEASE_REPLAY_PAYLOAD_NOT_BOUND';
  EXCEPTION WHEN SQLSTATE '23505' THEN
    NULL;
  END;
  v_release_replay := public.wos_v1_task_release(
    v_release_request_id, v_task_a, v_schedule_id,
    'Corrective task A manager release.'
  );
  IF v_release_replay ->> 'status' <> 'REPLAYED'
    OR (v_release_replay ->> 'canStart')::boolean IS DISTINCT FROM false
    OR (v_release_replay ->> 'productionStarted')::boolean
      IS DISTINCT FROM false
    OR (v_release_replay ->> 'historicalReplay')::boolean
      IS DISTINCT FROM true
  THEN
    RAISE EXCEPTION 'CORRECTIVE_RELEASE_REPLAY_NOT_HISTORICAL';
  END IF;

  PERFORM set_config('request.jwt.claim.sub', v_sales_user, true);
  v_task_read := public.wos_v1_task_order_read(v_order_id);
  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(v_task_read -> 'tasks') task
    WHERE task ->> 'id' = v_task_a::text
      AND (task ->> 'canStart')::boolean
  ) THEN
    RAISE EXCEPTION 'CORRECTIVE_SALES_EXECUTION_CAPABILITY_EXPOSED';
  END IF;
  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);

  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(), v_task_b, v_machine_id, 1,
    '2028-01-20 07:30:00+08', v_worker_id, ARRAY[]::uuid[],
    'Corrective task B preview.'
  );
  v_schedule := public.wos_v1_task_schedule_publish(
    gen_random_uuid(), (v_preview ->> 'previewRequestId')::uuid,
    v_task_b, v_machine_id, 1, '2028-01-20 07:30:00+08',
    v_worker_id, ARRAY[]::uuid[], 'Corrective task B schedule.'
  );
  v_release := public.wos_v1_task_release(
    gen_random_uuid(), v_task_b,
    (v_schedule ->> 'scheduleRevisionId')::uuid,
    'Corrective task B manager release.'
  );

  PERFORM set_config('request.jwt.claim.sub', v_operator_user, true);
  v_start := public.wos_v1_task_start(
    v_start_request_id, v_task_a, v_release_id, v_started_at,
    'Corrective task A actual start.'
  );
  v_run_id := (v_start ->> 'runId')::uuid;
  v_start_replay := public.wos_v1_task_start(
    v_start_request_id, v_task_a, v_release_id, v_started_at,
    'Corrective task A actual start.'
  );
  IF v_start_replay ->> 'status' <> 'REPLAYED'
    OR (v_start_replay ->> 'canStart')::boolean IS DISTINCT FROM false
    OR (v_start_replay ->> 'productionStarted')::boolean
      IS DISTINCT FROM false
    OR (v_start_replay ->> 'historicalReplay')::boolean
      IS DISTINCT FROM true
  THEN
    RAISE EXCEPTION 'CORRECTIVE_START_REPLAY_RESTORED_ELIGIBILITY';
  END IF;
  SELECT allocation.id, allocation.allocated_quantity
  INTO v_allocation_id, v_required
  FROM public.wos_task_material_allocations allocation
  WHERE allocation.task_id = v_task_a
  ORDER BY allocation.resource_type
  LIMIT 1;
  PERFORM public.wos_v1_task_material_event(
    gen_random_uuid(), v_allocation_id, 'CONSUME',
    LEAST(v_required, 1), 'Corrective normal material consumption.'
  );
  SELECT material_revision INTO v_material_revision
  FROM public.wos_production_tasks WHERE id = v_task_a;
  IF NOT EXISTS (
    SELECT 1 FROM public.wos_task_releases
    WHERE id = v_release_id AND status = 'ACTIVE'
  ) OR v_material_revision <> 5 THEN
    RAISE EXCEPTION 'CORRECTIVE_CONSUME_INVALIDATED_RELEASE';
  END IF;
  PERFORM public.wos_v1_task_pause(
    gen_random_uuid(), v_task_a, v_run_id, clock_timestamp(),
    'Corrective task A pauses and keeps the machine.'
  );
  IF NOT EXISTS (
    SELECT 1 FROM public.wos_task_runs
    WHERE id = v_run_id AND machine_held = true
      AND actual_workers_held = false
  ) THEN
    RAISE EXCEPTION 'CORRECTIVE_PAUSE_RESOURCE_STATE_INVALID';
  END IF;

  PERFORM set_config('request.jwt.claim.sub', v_sales_user, true);
  v_task_read := public.wos_v1_task_order_read(v_order_id);
  IF NOT EXISTS (
    SELECT 1
    FROM jsonb_array_elements(v_task_read -> 'tasks') task
    WHERE task ->> 'id' = v_task_a::text
      AND (task ->> 'canStart')::boolean IS FALSE
      AND (task ->> 'canResume')::boolean IS FALSE
      AND task ->> 'eligibilityReason' = 'EXECUTION_FORBIDDEN'
  ) THEN
    RAISE EXCEPTION 'CORRECTIVE_SALES_PAUSED_EXECUTION_CAPABILITY_EXPOSED';
  END IF;

  PERFORM set_config('request.jwt.claim.sub', v_operator_user, true);
  BEGIN
    PERFORM public.wos_v1_task_insertion_prepare(
      gen_random_uuid(), v_task_a, v_run_id, v_task_b,
      'Operator must not prepare insertion.'
    );
    RAISE EXCEPTION 'CORRECTIVE_OPERATOR_INSERTION_PREPARE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    NULL;
  END;
  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);
  v_prepare := public.wos_v1_task_insertion_prepare(
    gen_random_uuid(), v_task_a, v_run_id, v_task_b,
    'Manager prepares controlled insertion B.'
  );
  v_insertion_id := (v_prepare ->> 'insertionId')::uuid;

  BEGIN
    UPDATE public.wos_task_releases
    SET status = 'REVOKED', revoked_at = clock_timestamp()
    WHERE task_id = v_task_b AND status = 'ACTIVE';
    PERFORM public.wos_v1_task_insertion_start(
      gen_random_uuid(), v_insertion_id, clock_timestamp()
    );
    RAISE EXCEPTION 'CORRECTIVE_STALE_INSERTION_RELEASE_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    NULL;
  END;

  BEGIN
    UPDATE public.wos_task_schedule_revisions
    SET status = 'SUPERSEDED', superseded_at = clock_timestamp()
    WHERE task_id = v_task_b AND status = 'CURRENT';
    PERFORM public.wos_v1_task_insertion_start(
      gen_random_uuid(), v_insertion_id, clock_timestamp()
    );
    RAISE EXCEPTION 'CORRECTIVE_STALE_INSERTION_SCHEDULE_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    NULL;
  END;

  BEGIN
    UPDATE public.wos_production_tasks
    SET material_revision = material_revision + 1,
        updated_at = clock_timestamp()
    WHERE id = v_task_b;
    PERFORM public.wos_v1_task_insertion_start(
      gen_random_uuid(), v_insertion_id, clock_timestamp()
    );
    RAISE EXCEPTION 'CORRECTIVE_STALE_INSERTION_MATERIAL_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    NULL;
  END;

  BEGIN
    UPDATE public.wos_production_machines
    SET is_active = false
    WHERE id = v_machine_id;
    RAISE EXCEPTION 'CORRECTIVE_MACHINE_DEACTIVATION_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    NULL;
  END;
  BEGIN
    UPDATE public.wos_workshop_workers
    SET is_active = false
    WHERE id = v_worker_id;
    RAISE EXCEPTION 'CORRECTIVE_WORKER_DEACTIVATION_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    NULL;
  END;

  PERFORM set_config('request.jwt.claim.sub', v_operator_user, true);
  PERFORM public.wos_v1_task_insertion_start(
    v_insertion_start_request_id, v_insertion_id, v_insertion_started_at
  );
  v_insertion_replay := public.wos_v1_task_insertion_start(
    v_insertion_start_request_id, v_insertion_id, v_insertion_started_at
  );
  IF v_insertion_replay ->> 'status' <> 'REPLAYED'
    OR (v_insertion_replay ->> 'insertedProductionStarted')::boolean
      IS DISTINCT FROM false
    OR (v_insertion_replay ->> 'rootMachineHeld')::boolean
      IS DISTINCT FROM false
    OR (v_insertion_replay ->> 'historicalReplay')::boolean
      IS DISTINCT FROM true
  THEN
    RAISE EXCEPTION 'CORRECTIVE_INSERTION_REPLAY_RESTORED_ELIGIBILITY';
  END IF;
  SELECT id INTO v_run_id
  FROM public.wos_task_runs
  WHERE task_id = v_task_b AND status = 'RUNNING' AND ended_at IS NULL;
  PERFORM public.wos_v1_task_report(
    gen_random_uuid(), v_task_b, v_run_id, 'REPORT', 100, 0,
    v_worker_id, NULL, NULL, 'Corrective insertion B produced 100.',
    clock_timestamp()
  );
  PERFORM public.wos_v1_task_finish(
    gen_random_uuid(), v_task_b, v_run_id, 'NORMAL', NULL,
    clock_timestamp()
  );

  -- A remains paused after B completes and must be explicitly resumed later.
  IF (SELECT status FROM public.wos_task_runs WHERE id = (
    SELECT id FROM public.wos_task_runs
    WHERE task_id = v_task_a AND ended_at IS NULL
  )) <> 'PAUSED' THEN
    RAISE EXCEPTION 'CORRECTIVE_INSERTION_AUTO_RESUMED_ROOT';
  END IF;

  -- Schedule and release C, then verify normal start cannot seize A's machine.
  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);
  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(), v_task_c, v_machine_id, 1,
    '2028-02-01 07:30:00+08', v_worker_id, ARRAY[]::uuid[],
    'Corrective cancel/reprepare task C preview.'
  );
  v_schedule := public.wos_v1_task_schedule_publish(
    gen_random_uuid(), (v_preview ->> 'previewRequestId')::uuid,
    v_task_c, v_machine_id, 1, '2028-02-01 07:30:00+08',
    v_worker_id, ARRAY[]::uuid[], 'Corrective task C schedule.'
  );
  v_release := public.wos_v1_task_release(
    gen_random_uuid(), v_task_c,
    (v_schedule ->> 'scheduleRevisionId')::uuid,
    'Corrective task C manager release.'
  );
  PERFORM set_config('request.jwt.claim.sub', v_operator_user, true);
  BEGIN
    PERFORM public.wos_v1_task_start(
      gen_random_uuid(), v_task_c, (v_release ->> 'releaseId')::uuid,
      clock_timestamp(), 'Normal start must be blocked by A machine hold.'
    );
    RAISE EXCEPTION 'CORRECTIVE_NORMAL_START_SEIZED_HELD_MACHINE';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    NULL;
  END;

  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);
  v_prepare := public.wos_v1_task_insertion_prepare(
    gen_random_uuid(), v_task_a,
    (SELECT id FROM public.wos_task_runs
     WHERE task_id = v_task_a AND ended_at IS NULL),
    v_task_c, 'Manager prepares task C insertion for cancellation.'
  );
  v_insertion_id := (v_prepare ->> 'insertionId')::uuid;
  PERFORM public.wos_v1_task_insertion_cancel(
    gen_random_uuid(), v_insertion_id,
    'Manager cancels the prepared unstarted insertion.'
  );
  IF NOT EXISTS (
    SELECT 1 FROM public.wos_task_runs prepared_run
    JOIN public.wos_task_insertions insertion
      ON insertion.inserted_run_id = prepared_run.id
    WHERE insertion.id = v_insertion_id
      AND prepared_run.status = 'ENDED'
      AND prepared_run.run_number = 1
  ) OR (SELECT status FROM public.wos_production_tasks WHERE id = v_task_c)
      <> 'MATERIAL_READY'
  THEN
    RAISE EXCEPTION 'CORRECTIVE_INSERTION_CANCEL_STATE_INVALID';
  END IF;

  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(), v_task_c, v_machine_id, 1,
    '2028-02-10 07:30:00+08', v_worker_id, ARRAY[]::uuid[],
    'Corrective task C replacement preview.'
  );
  v_schedule := public.wos_v1_task_schedule_publish(
    gen_random_uuid(), (v_preview ->> 'previewRequestId')::uuid,
    v_task_c, v_machine_id, 1, '2028-02-10 07:30:00+08',
    v_worker_id, ARRAY[]::uuid[], 'Corrective task C replacement schedule.'
  );
  v_release := public.wos_v1_task_release(
    gen_random_uuid(), v_task_c,
    (v_schedule ->> 'scheduleRevisionId')::uuid,
    'Corrective task C replacement release.'
  );
  v_prepare := public.wos_v1_task_insertion_prepare(
    gen_random_uuid(), v_task_a,
    (SELECT id FROM public.wos_task_runs
     WHERE task_id = v_task_a AND ended_at IS NULL),
    v_task_c, 'Manager re-prepares task C insertion.'
  );
  v_insertion_id := (v_prepare ->> 'insertionId')::uuid;
  IF (SELECT run_number FROM public.wos_task_runs run
      JOIN public.wos_task_insertions insertion
        ON insertion.inserted_run_id = run.id
      WHERE insertion.id = v_insertion_id) <> 2 THEN
    RAISE EXCEPTION 'CORRECTIVE_RUN_NUMBER_NOT_ADVANCED';
  END IF;
  PERFORM set_config('request.jwt.claim.sub', v_operator_user, true);
  PERFORM public.wos_v1_task_insertion_start(
    gen_random_uuid(), v_insertion_id, clock_timestamp()
  );
  SELECT id INTO v_run_id FROM public.wos_task_runs
  WHERE task_id = v_task_c AND status = 'RUNNING' AND ended_at IS NULL;
  PERFORM public.wos_v1_task_report(
    gen_random_uuid(), v_task_c, v_run_id, 'REPORT', 100, 0,
    v_worker_id, NULL, NULL, 'Corrective reprepared C produced 100.',
    clock_timestamp()
  );
  PERFORM public.wos_v1_task_finish(
    gen_random_uuid(), v_task_c, v_run_id, 'NORMAL', NULL,
    clock_timestamp()
  );

  -- Paused material recovery along the original A run.
  SELECT allocation.id, allocation.allocated_quantity
  INTO v_allocation_id, v_required
  FROM public.wos_task_material_allocations allocation
  WHERE allocation.task_id = v_task_a
    AND allocation.resource_type = 'SIGNED_SAMPLE'
  LIMIT 1;
  PERFORM public.wos_v1_task_material_event(
    gen_random_uuid(), v_allocation_id, 'RETURN', v_required,
    'Corrective QA returns signed sample and creates a material gap.'
  );
  IF EXISTS (
    SELECT 1 FROM public.wos_task_releases
    WHERE task_id = v_task_a AND status = 'ACTIVE'
  ) OR (SELECT material_ready FROM public.wos_production_tasks
        WHERE id = v_task_a) IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'CORRECTIVE_RETURN_DID_NOT_BLOCK';
  END IF;
  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);
  SELECT requirement.resource_type, requirement.unit,
    requirement.required_quantity
  INTO v_resource_type, v_unit, v_required
  FROM public.wos_task_material_requirements requirement
  WHERE requirement.task_id = v_task_a
    AND requirement.resource_type = 'SIGNED_SAMPLE';
  v_preview := public.wos_v1_task_material_receive(
    gen_random_uuid(), v_task_a, v_resource_type, v_unit, v_required,
    clock_timestamp(), 'Manager receives replacement signed sample.'
  );
  PERFORM public.wos_v1_task_material_allocate(
    gen_random_uuid(), v_task_a, (v_preview ->> 'arrivalId')::uuid,
    v_required, 'Manager reallocates replacement signed sample.'
  );
  PERFORM public.wos_v1_task_material_ready(
    gen_random_uuid(), v_task_a, true,
    'Manager rechecks material after corrective reallocation.'
  );
  SELECT id INTO v_schedule_id
  FROM public.wos_task_schedule_revisions
  WHERE task_id = v_task_a AND status = 'CURRENT';
  SELECT id INTO v_run_id
  FROM public.wos_task_runs
  WHERE task_id = v_task_a AND ended_at IS NULL;
  BEGIN
    UPDATE public.wos_task_runs
    SET primary_worker_id = '61000000-0000-4000-8000-000000000002',
        updated_at = clock_timestamp()
    WHERE id = v_run_id;
    v_task_read := public.wos_v1_task_order_read(v_order_id);
    IF NOT EXISTS (
      SELECT 1
      FROM jsonb_array_elements(v_task_read -> 'tasks') task
      WHERE task ->> 'id' = v_task_a::text
        AND (task ->> 'canRelease')::boolean IS FALSE
        AND task ->> 'eligibilityReason'
          = 'RECOVERY_RESOURCE_CHANGE_REQUIRES_NEW_RUN'
    ) THEN
      RAISE EXCEPTION 'CORRECTIVE_RECOVERY_RESOURCE_CAPABILITY_STALE';
    END IF;
    PERFORM public.wos_v1_task_release(
      gen_random_uuid(), v_task_a, v_schedule_id,
      'Recovery resource mismatch must require a new run.'
    );
    RAISE EXCEPTION 'CORRECTIVE_RECOVERY_RESOURCE_MISMATCH_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    IF SQLERRM <> 'WOS_TASK_RECOVERY_RESOURCE_CHANGE_REQUIRES_NEW_RUN' THEN
      RAISE;
    END IF;
  END;
  v_release := public.wos_v1_task_release(
    gen_random_uuid(), v_task_a, v_schedule_id,
    'Manager reauthorizes the paused run after material recovery.'
  );
  IF v_release ->> 'status' <> 'RECOVERY_AUTHORIZED'
    OR v_release ->> 'releaseKind' <> 'RECOVERY'
  THEN
    RAISE EXCEPTION 'CORRECTIVE_RECOVERY_RELEASE_INVALID';
  END IF;
  SELECT id INTO v_run_id FROM public.wos_task_runs
  WHERE task_id = v_task_a AND ended_at IS NULL;
  PERFORM set_config('request.jwt.claim.sub', v_operator_user, true);
  PERFORM public.wos_v1_task_resume(
    v_resume_request_id, v_task_a, v_run_id, v_resumed_at,
    'Operator resumes the original run after recovery authorization.'
  );
  v_resume_replay := public.wos_v1_task_resume(
    v_resume_request_id, v_task_a, v_run_id, v_resumed_at,
    'Operator resumes the original run after recovery authorization.'
  );
  IF v_resume_replay ->> 'status' <> 'REPLAYED'
    OR (v_resume_replay ->> 'canResume')::boolean IS DISTINCT FROM false
    OR (v_resume_replay ->> 'productionStarted')::boolean
      IS DISTINCT FROM false
    OR (v_resume_replay ->> 'actualWorkersHeld')::boolean
      IS DISTINCT FROM false
    OR (v_resume_replay ->> 'historicalReplay')::boolean
      IS DISTINCT FROM true
  THEN
    RAISE EXCEPTION 'CORRECTIVE_RESUME_REPLAY_RESTORED_ELIGIBILITY';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.wos_task_runs
    WHERE id = v_run_id AND status = 'RUNNING'
      AND started_at IS NOT NULL
      AND actual_workers_held = true
      AND resume_release_id IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'CORRECTIVE_RESUME_DID_NOT_REUSE_ORIGINAL_RUN';
  END IF;
  PERFORM public.wos_v1_task_report(
    gen_random_uuid(), v_task_a, v_run_id, 'REPORT', 100, 0,
    v_worker_id, NULL, NULL, 'Corrective recovered task A produced 100.',
    clock_timestamp()
  );
  UPDATE public.wos_task_schedule_resources
  SET active_from = clock_timestamp() - interval '2 hours',
      active_to = clock_timestamp() - interval '1 hour'
  WHERE task_id = v_task_a
    AND status = 'ACTIVE';
  PERFORM public.wos_v1_task_finish(
    gen_random_uuid(), v_task_a, v_run_id, 'NORMAL', NULL,
    clock_timestamp()
  );
  IF EXISTS (
    SELECT 1
    FROM public.wos_task_schedule_resources
    WHERE task_id = v_task_a
      AND status = 'ACTIVE'
  ) THEN
    RAISE EXCEPTION 'CORRECTIVE_LATE_FINISH_LEFT_ACTIVE_RESERVATIONS';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.wos_task_runs
    WHERE id = v_run_id
      AND actual_workers_held IS DISTINCT FROM false
  ) THEN
    RAISE EXCEPTION 'CORRECTIVE_FINISH_LEFT_ACTUAL_WORKERS_HELD';
  END IF;
END;
$main_flow$;

CREATE OR REPLACE FUNCTION pg_temp.create_completed_shipment_order(
  p_order_id uuid,
  p_batch_id uuid,
  p_task_id uuid,
  p_allocation_id uuid,
  p_shipment_id uuid,
  p_shipment_item_id uuid,
  p_order_number text
) RETURNS void
LANGUAGE plpgsql
AS $create_completed_order$
DECLARE
  v_manager_user constant text := '30000000-0000-4000-8000-000000000001';
  v_profile_id constant uuid := '20000000-0000-4000-8000-000000000001';
  v_organization_id constant uuid := '10000000-0000-4000-8000-000000000001';
BEGIN
  INSERT INTO public.wos_production_orders
  SELECT (
    jsonb_populate_record(
      NULL::public.wos_production_orders,
      to_jsonb(source_order) || jsonb_build_object(
        'id', p_order_id,
        'order_number', p_order_number,
        'workflow_status', 'READY_FOR_SHIPMENT',
        'version', 1,
        'product_name', 'QA CORRECTIVE SHIPMENT PRODUCT',
        'customer_name_snapshot', 'QA CORRECTIVE SHIPMENT CUSTOMER',
        'requested_quantity', 100,
        'current_batch_quantity', 100,
        'planned_ship_date', '2028-04-01',
        'closed_at', NULL,
        'submitted_at', NULL,
        'created_at', clock_timestamp(),
        'updated_at', clock_timestamp()
      )
    )
  ).*
  FROM public.wos_production_orders source_order
  WHERE source_order.id = '40000000-0000-4000-8000-000000000001';

  INSERT INTO public.wos_production_order_batches (
    id, organization_id, order_id, request_id, batch_number,
    batch_quantity, planned_ship_date, version_label, created_by_profile_id
  ) VALUES (
    p_batch_id, v_organization_id, p_order_id, gen_random_uuid(), 1,
    100, '2028-04-01', 'V1', v_profile_id
  );

  INSERT INTO public.wos_visual_baselines (
    id, organization_id, entity_type, entity_id, version_label, status,
    confirmed_by_office_profile_id, confirmed_by_workshop_profile_id,
    office_confirmed_at, workshop_confirmed_at,
    office_proof_set_digest, workshop_proof_set_digest
  )
  SELECT
    gen_random_uuid(), organization_id, entity_type, p_order_id,
    version_label, 'CURRENT', confirmed_by_office_profile_id,
    confirmed_by_workshop_profile_id, office_confirmed_at,
    workshop_confirmed_at, office_proof_set_digest,
    workshop_proof_set_digest
  FROM public.wos_visual_baselines
  WHERE entity_id = '40000000-0000-4000-8000-000000000001'
    AND status = 'CURRENT'
  LIMIT 1;

  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);
  PERFORM public.wos_v1_task_create(
    p_task_id, gen_random_uuid(), p_order_id, 100,
    ARRAY[p_batch_id], NULL, 'Completed shipment fixture task.'
  );
  UPDATE public.wos_production_tasks
  SET status = 'COMPLETED', updated_at = clock_timestamp()
  WHERE id = p_task_id;
  INSERT INTO public.wos_task_good_allocations (
    id, organization_id, order_id, task_id, delivery_batch_id,
    quantity, allocated_by_profile_id
  ) VALUES (
    p_allocation_id, v_organization_id, p_order_id, p_task_id,
    p_batch_id, 100, v_profile_id
  );
  INSERT INTO public.wos_task_shipments (
    id, organization_id, order_id, shipped_at, handled_by_profile_id
  ) VALUES (
    p_shipment_id, v_organization_id, p_order_id, clock_timestamp(),
    v_profile_id
  );
  INSERT INTO public.wos_task_shipment_items (
    id, organization_id, shipment_id, allocation_id,
    delivery_batch_id, quantity
  ) VALUES (
    p_shipment_item_id, v_organization_id, p_shipment_id,
    p_allocation_id, p_batch_id, 100
  );
END;
$create_completed_order$;

DO $close_correction_order$
DECLARE
  v_manager_user constant text := '30000000-0000-4000-8000-000000000001';
  v_order_id constant uuid := '44000000-0000-4000-8000-000000000001';
  v_item_id constant uuid := '44000000-0000-4000-8000-000000000006';
  v_closure_id uuid;
BEGIN
  PERFORM pg_temp.create_completed_shipment_order(
    v_order_id,
    '44000000-0000-4000-8000-000000000002',
    '44000000-0000-4000-8000-000000000003',
    '44000000-0000-4000-8000-000000000004',
    '44000000-0000-4000-8000-000000000005',
    v_item_id,
    'WOS-QA-CORRECTIVE-CLOSE-FIRST'
  );
  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);
  PERFORM public.wos_v1_task_close_order(
    gen_random_uuid(), v_order_id, 'Manager closes fully shipped order first.'
  );
  SELECT closure.id INTO v_closure_id
  FROM public.wos_task_order_closures closure
  WHERE closure.order_id = v_order_id;
  BEGIN
    PERFORM public.wos_v1_task_shipment_correct(
      gen_random_uuid(), v_item_id, 10,
      'Correction after close must be rejected.'
    );
    RAISE EXCEPTION 'CORRECTIVE_CLOSE_THEN_CORRECTION_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    NULL;
  END;
  IF (SELECT workflow_status FROM public.wos_production_orders
      WHERE id = v_order_id) <> 'CLOSED'
    OR (SELECT net FROM (
      SELECT sum(item.quantity - COALESCE((
        SELECT sum(correction.quantity)
        FROM public.wos_task_shipment_corrections correction
        WHERE correction.shipment_item_id = item.id
      ), 0)) AS net
      FROM public.wos_task_shipment_items item
      WHERE item.shipment_id = '44000000-0000-4000-8000-000000000005'
    ) shipped) <> 100
    OR (SELECT id FROM public.wos_task_order_closures
        WHERE order_id = v_order_id) IS DISTINCT FROM v_closure_id
  THEN
    RAISE EXCEPTION 'CORRECTIVE_CLOSE_FIRST_STATE_CHANGED';
  END IF;
END;
$close_correction_order$;

DO $correction_close_order$
DECLARE
  v_manager_user constant text := '30000000-0000-4000-8000-000000000001';
  v_order_id constant uuid := '45000000-0000-4000-8000-000000000001';
  v_item_id constant uuid := '45000000-0000-4000-8000-000000000006';
BEGIN
  PERFORM pg_temp.create_completed_shipment_order(
    v_order_id,
    '45000000-0000-4000-8000-000000000002',
    '45000000-0000-4000-8000-000000000003',
    '45000000-0000-4000-8000-000000000004',
    '45000000-0000-4000-8000-000000000005',
    v_item_id,
    'WOS-QA-CORRECTIVE-CORRECTION-FIRST'
  );
  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);
  PERFORM public.wos_v1_task_shipment_correct(
    gen_random_uuid(), v_item_id, 10,
    'Manager records a real post-shipment correction.'
  );
  BEGIN
    PERFORM public.wos_v1_task_close_order(
      gen_random_uuid(), v_order_id,
      'Close must reject after correction creates an outstanding balance.'
    );
    RAISE EXCEPTION 'CORRECTIVE_CORRECTION_THEN_CLOSE_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    NULL;
  END;
  IF (SELECT workflow_status FROM public.wos_production_orders
      WHERE id = v_order_id) = 'CLOSED'
    OR EXISTS (
      SELECT 1 FROM public.wos_task_order_closures
      WHERE order_id = v_order_id
    )
  THEN
    RAISE EXCEPTION 'CORRECTIVE_CORRECTION_FIRST_LEFT_CLOSURE';
  END IF;
END;
$correction_close_order$;

DO $closed_order_guards$
DECLARE
  v_manager_user constant text := '30000000-0000-4000-8000-000000000001';
  v_task_id uuid;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);
  SELECT task.id INTO v_task_id
  FROM public.wos_production_tasks task
  JOIN public.wos_production_orders production_order
    ON production_order.id = task.order_id
  WHERE production_order.workflow_status = 'CLOSED'
  ORDER BY task.created_at
  LIMIT 1;
  BEGIN
    PERFORM public.wos_v1_task_material_receive(
      gen_random_uuid(), v_task_id, 'FILM', 'ROLL', 1,
      clock_timestamp(), 'Closed order must reject a new write.'
    );
    RAISE EXCEPTION 'CORRECTIVE_CLOSED_ORDER_WRITE_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    NULL;
  END;
END;
$closed_order_guards$;

DO $resource_parity$
DECLARE
  v_org constant uuid := '10000000-0000-4000-8000-000000000001';
  v_task_id uuid;
  v_machine_id constant uuid := '60000000-0000-4000-8000-000000000019';
  v_worker_id constant uuid := '61000000-0000-4000-8000-000000000001';
  v_old_order constant uuid := '42000000-0000-4000-8000-000000000001';
  v_main_order constant uuid := '42000000-0000-4000-8000-000000000001';
  v_manager_user constant text := '30000000-0000-4000-8000-000000000001';
  v_plan jsonb;
  v_conflicts jsonb;
  v_preview jsonb;
  v_schedule jsonb;
BEGIN
  SELECT id INTO v_task_id
  FROM public.wos_production_tasks
  WHERE order_id = '42000000-0000-4000-8000-000000000001'
  ORDER BY task_number DESC
  LIMIT 1;
  v_plan := jsonb_build_object(
    'segments', jsonb_build_array(jsonb_build_object(
      'sequence', 1,
      'scheduledStart', '2028-03-10T00:00:00Z',
      'scheduledEnd', '2028-03-10T02:00:00Z'
    ))
  );
  PERFORM set_config('request.jwt.claim.sub', v_manager_user, true);
  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(), v_task_id, v_machine_id, 1,
    '2028-03-10 08:00:00+08', v_worker_id, ARRAY[]::uuid[],
    'Resource parity task preview.'
  );
  v_schedule := public.wos_v1_task_schedule_publish(
    gen_random_uuid(), (v_preview ->> 'previewRequestId')::uuid,
    v_task_id, v_machine_id, 1, '2028-03-10 08:00:00+08',
    v_worker_id, ARRAY[]::uuid[], 'Resource parity task schedule.'
  );
  v_plan := v_schedule -> 'plan';
  INSERT INTO public.wos_production_schedule_revisions (
    id, organization_id, order_id, status
  ) VALUES (
    '43000000-0000-4000-8000-000000000001',
    v_org,
    v_old_order,
    'CURRENT'
  );
  INSERT INTO public.wos_production_schedule_resources (
    organization_id,
    order_id,
    schedule_revision_id,
    resource_type,
    resource_id,
    active_from,
    active_to,
    status
  ) VALUES (
    v_org,
    v_old_order,
    '43000000-0000-4000-8000-000000000001',
    'MACHINE',
    v_machine_id,
    '2028-03-10T00:00:00Z',
    '2028-03-10T02:00:00Z',
    'ACTIVE'
  );
  v_conflicts := public.wos_v1_task_schedule_conflicts(
    v_org, v_task_id, v_machine_id, ARRAY[v_worker_id], v_plan, NULL
  );
  IF jsonb_array_length(v_conflicts) = 0 THEN
    RAISE EXCEPTION 'CORRECTIVE_OLD_RESOURCE_NOT_VISIBLE_TO_TASK';
  END IF;
  SELECT schedule.plan_snapshot INTO v_plan
  FROM public.wos_task_schedule_revisions schedule
  WHERE schedule.order_id = v_main_order
    AND schedule.status = 'CURRENT'
  ORDER BY schedule.created_at DESC
  LIMIT 1;
  v_conflicts := public.wos_v1_schedule_plan_conflicts(
    v_org, '40000000-0000-4000-8000-000000000001'::uuid,
    v_machine_id, ARRAY[v_worker_id], v_plan
  );
  IF jsonb_array_length(v_conflicts) < 2 THEN
    RAISE EXCEPTION 'CORRECTIVE_OLD_SCHEDULER_DID_NOT_SEE_BOTH_RESOURCES';
  END IF;
END;
$resource_parity$;

DO $final_assertions$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.wos_production_orders production_order
    JOIN public.wos_production_tasks task ON task.order_id = production_order.id
    WHERE production_order.workflow_status IN ('CLOSED', 'CANCELLED')
      AND task.execution_sealed IS DISTINCT FROM true
  ) THEN
    RAISE EXCEPTION 'CORRECTIVE_TERMINAL_TASK_NOT_SEALED';
  END IF;
END;
$final_assertions$;

SELECT 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_PARENT_GUARD=PASS' AS result
UNION ALL
SELECT 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_ROLE_PARITY=PASS'
UNION ALL
SELECT 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_START_REVALIDATION=PASS'
UNION ALL
SELECT 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_INSERTION_CANCEL_RESTART=PASS'
UNION ALL
SELECT 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_MATERIAL_RECOVERY=PASS'
UNION ALL
SELECT 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_RESOURCE_PARITY=PASS';
