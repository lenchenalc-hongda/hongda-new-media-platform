\set ON_ERROR_STOP 1

DO $schema$
BEGIN
  IF to_regclass('public.wos_production_tasks') IS NULL
    OR to_regclass('public.wos_task_runs') IS NULL
    OR to_regclass('public.wos_task_good_allocations') IS NULL
    OR to_regclass('public.wos_task_shipments') IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_SCHEMA_MISSING';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.wos_production_tasks
    WHERE order_id = '40000000-0000-4000-8000-000000000001'
  ) THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_DEFAULT_TASK_MISSING';
  END IF;
  IF (SELECT count(*) FROM public.wos_task_delivery_links) <> 3 THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_DEFAULT_LINKS_INVALID';
  END IF;
  IF (SELECT count(*) FROM public.wos_task_material_requirements) <> 4 THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_DEFAULT_MATERIAL_REQUIREMENTS_INVALID';
  END IF;
END;
$schema$;

CREATE OR REPLACE FUNCTION pg_temp.prepare_task_material(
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
      'QA synthetic material arrival'
    );
    PERFORM public.wos_v1_task_material_allocate(
      gen_random_uuid(),
      p_task_id,
      (v_arrival ->> 'arrivalId')::uuid,
      v_requirement.required_quantity,
      'QA synthetic task allocation'
    );
  END LOOP;
  PERFORM public.wos_v1_task_material_ready(
    gen_random_uuid(),
    p_task_id,
    true,
    'QA physical material and current baseline checked.'
  );
END;
$prepare_material$;

DO $flow$
DECLARE
  v_manager_user constant text := '30000000-0000-4000-8000-000000000001';
  v_operator_user constant text := '30000000-0000-4000-8000-000000000002';
  v_order_id constant uuid := '40000000-0000-4000-8000-000000000001';
  v_machine_id constant uuid := '60000000-0000-4000-8000-000000000019';
  v_worker_id constant uuid := '61000000-0000-4000-8000-000000000001';
  v_default_task uuid;
  v_split jsonb;
  v_task_1000 uuid;
  v_task_950_source uuid;
  v_task_1500 uuid;
  v_supplement uuid;
  v_preview jsonb;
  v_schedule jsonb;
  v_release jsonb;
  v_start jsonb;
  v_report jsonb;
  v_finish jsonb;
  v_allocation jsonb;
  v_shipment jsonb;
  v_insertion jsonb;
  v_run_id uuid;
  v_release_id uuid;
  v_schedule_id uuid;
  v_insertion_id uuid;
  v_allocation_id uuid;
  v_read jsonb;
  v_good integer;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_manager_user, false);
  SELECT id INTO v_default_task
  FROM public.wos_production_tasks
  WHERE order_id = v_order_id
    AND task_number = 'T1';

  v_split := public.wos_v1_task_split(
    gen_random_uuid(),
    v_default_task,
    '[1000,1000,1500]'::jsonb,
    'QA split into three delivery-aligned tasks.'
  );
  v_task_1000 := (v_split #>> '{children,0,taskId}')::uuid;
  v_task_950_source := (v_split #>> '{children,1,taskId}')::uuid;
  v_task_1500 := (v_split #>> '{children,2,taskId}')::uuid;

  PERFORM pg_temp.prepare_task_material(v_task_1000);
  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(),
    v_task_1000,
    v_machine_id,
    1,
    '2027-03-02 07:30:00+08',
    v_worker_id,
    ARRAY[]::uuid[],
    'QA 1000-piece task preview.'
  );
  v_schedule := public.wos_v1_task_schedule_publish(
    gen_random_uuid(),
    (v_preview ->> 'previewRequestId')::uuid,
    v_task_1000,
    v_machine_id,
    1,
    '2027-03-02 07:30:00+08',
    v_worker_id,
    ARRAY[]::uuid[],
    'QA 1000-piece task schedule.'
  );
  v_schedule_id := (v_schedule ->> 'scheduleRevisionId')::uuid;
  IF (v_schedule #>> '{plan,workingDayCount}')::integer <> 3
    OR (v_schedule #>> '{plan,segmentCount}')::integer <> 5
    OR (v_schedule #>> '{plan,effectiveMinutes}')::integer <> 1200
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_1000_PLAN_INVALID';
  END IF;
  v_release := public.wos_v1_task_release(
    gen_random_uuid(),
    v_task_1000,
    v_schedule_id,
    'QA manager release for 1000-piece task.'
  );
  v_release_id := (v_release ->> 'releaseId')::uuid;

  PERFORM set_config('request.jwt.claim.sub', v_operator_user, false);
  v_start := public.wos_v1_task_start(
    gen_random_uuid(),
    v_task_1000,
    v_release_id,
    clock_timestamp(),
    'QA actual production start.'
  );
  v_run_id := (v_start ->> 'runId')::uuid;
  v_report := public.wos_v1_task_report(
    gen_random_uuid(),
    v_task_1000,
    v_run_id,
    'REPORT',
    1000,
    0,
    v_worker_id,
    NULL,
    NULL,
    'QA first 1000 good pieces.',
    clock_timestamp()
  );
  IF (v_report ->> 'goodTotal')::integer <> 1000 THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_FIRST_REPORT_INVALID';
  END IF;
  v_finish := public.wos_v1_task_finish(
    gen_random_uuid(),
    v_task_1000,
    v_run_id,
    'NORMAL',
    NULL,
    clock_timestamp()
  );
  IF v_finish ->> 'status' <> 'COMPLETED' THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_NORMAL_FINISH_INVALID';
  END IF;

  v_allocation := public.wos_v1_task_goods_allocate(
    gen_random_uuid(),
    v_task_1000,
    '41000000-0000-4000-8000-000000000001',
    1000,
    'QA first batch allocation.',
    clock_timestamp()
  );
  v_allocation_id := (v_allocation ->> 'allocationId')::uuid;
  v_shipment := public.wos_v1_task_ship(
    gen_random_uuid(),
    v_order_id,
    jsonb_build_array(jsonb_build_object(
      'allocationId', v_allocation_id,
      'quantity', 800
    )),
    clock_timestamp(),
    NULL,
    'QA partial actual shipment.'
  );
  IF (v_shipment ->> 'shippedQuantity')::integer <> 800 THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_PARTIAL_SHIPMENT_INVALID';
  END IF;

  PERFORM set_config('request.jwt.claim.sub', v_manager_user, false);
  PERFORM pg_temp.prepare_task_material(v_task_950_source);
  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(),
    v_task_950_source,
    v_machine_id,
    1,
    '2027-03-12 07:30:00+08',
    v_worker_id,
    ARRAY[]::uuid[],
    'QA short task preview.'
  );
  v_schedule := public.wos_v1_task_schedule_publish(
    gen_random_uuid(),
    (v_preview ->> 'previewRequestId')::uuid,
    v_task_950_source,
    v_machine_id,
    1,
    '2027-03-12 07:30:00+08',
    v_worker_id,
    ARRAY[]::uuid[],
    'QA short task schedule.'
  );
  v_release := public.wos_v1_task_release(
    gen_random_uuid(),
    v_task_950_source,
    (v_schedule ->> 'scheduleRevisionId')::uuid,
    'QA manager release for short-close task.'
  );

  PERFORM set_config('request.jwt.claim.sub', v_operator_user, false);
  v_start := public.wos_v1_task_start(
    gen_random_uuid(),
    v_task_950_source,
    (v_release ->> 'releaseId')::uuid,
    clock_timestamp(),
    'QA short task start.'
  );
  v_run_id := (v_start ->> 'runId')::uuid;
  PERFORM public.wos_v1_task_report(
    gen_random_uuid(),
    v_task_950_source,
    v_run_id,
    'REPORT',
    950,
    10,
    v_worker_id,
    NULL,
    NULL,
    'QA short task produced 950 good pieces.',
    clock_timestamp()
  );
  BEGIN
    PERFORM public.wos_v1_task_finish(
      gen_random_uuid(),
      v_task_950_source,
      v_run_id,
      'SHORT',
      'Operator short close must be rejected.',
      clock_timestamp()
    );
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_OPERATOR_SHORT_CLOSE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    NULL;
  END;

  PERFORM set_config('request.jwt.claim.sub', v_manager_user, false);
  v_finish := public.wos_v1_task_finish(
    gen_random_uuid(),
    v_task_950_source,
    v_run_id,
    'SHORT',
    'Manager confirms the actual 50-piece shortage.',
    clock_timestamp()
  );
  IF v_finish ->> 'status' <> 'SHORT_CLOSED'
    OR (v_finish ->> 'shortageQuantity')::integer <> 50
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_SHORT_CLOSE_INVALID';
  END IF;

  v_supplement := gen_random_uuid();
  PERFORM public.wos_v1_task_create(
    v_supplement,
    gen_random_uuid(),
    v_order_id,
    50,
    ARRAY['41000000-0000-4000-8000-000000000002']::uuid[],
    NULL,
    'QA explicit 50-piece supplement task.'
  );

  PERFORM pg_temp.prepare_task_material(v_task_1500);
  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(),
    v_task_1500,
    v_machine_id,
    1,
    '2027-04-01 07:30:00+08',
    v_worker_id,
    ARRAY[]::uuid[],
    'QA root insertion task preview.'
  );
  v_schedule := public.wos_v1_task_schedule_publish(
    gen_random_uuid(),
    (v_preview ->> 'previewRequestId')::uuid,
    v_task_1500,
    v_machine_id,
    1,
    '2027-04-01 07:30:00+08',
    v_worker_id,
    ARRAY[]::uuid[],
    'QA root insertion task schedule.'
  );
  v_release := public.wos_v1_task_release(
    gen_random_uuid(),
    v_task_1500,
    (v_schedule ->> 'scheduleRevisionId')::uuid,
    'QA manager release for root insertion task.'
  );

  PERFORM set_config('request.jwt.claim.sub', v_operator_user, false);
  v_start := public.wos_v1_task_start(
    gen_random_uuid(),
    v_task_1500,
    (v_release ->> 'releaseId')::uuid,
    clock_timestamp(),
    'QA root task starts before pause.'
  );
  v_run_id := (v_start ->> 'runId')::uuid;
  PERFORM public.wos_v1_task_pause(
    gen_random_uuid(),
    v_task_1500,
    v_run_id,
    clock_timestamp(),
    'QA root task pauses and keeps the machine.'
  );

  PERFORM set_config('request.jwt.claim.sub', v_manager_user, false);
  PERFORM pg_temp.prepare_task_material(v_supplement);
  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(),
    v_supplement,
    v_machine_id,
    1,
    '2027-04-20 07:30:00+08',
    v_worker_id,
    ARRAY[]::uuid[],
    'QA inserted task preview.'
  );
  v_schedule := public.wos_v1_task_schedule_publish(
    gen_random_uuid(),
    (v_preview ->> 'previewRequestId')::uuid,
    v_supplement,
    v_machine_id,
    1,
    '2027-04-20 07:30:00+08',
    v_worker_id,
    ARRAY[]::uuid[],
    'QA inserted task schedule.'
  );
  v_release := public.wos_v1_task_release(
    gen_random_uuid(),
    v_supplement,
    (v_schedule ->> 'scheduleRevisionId')::uuid,
    'QA manager release for inserted 50-piece task.'
  );
  v_insertion := public.wos_v1_task_insertion_prepare(
    gen_random_uuid(),
    v_task_1500,
    v_run_id,
    v_supplement,
    'QA single-level insertion while root machine is held.'
  );
  v_insertion_id := (v_insertion ->> 'insertionId')::uuid;

  PERFORM set_config('request.jwt.claim.sub', v_operator_user, false);
  PERFORM public.wos_v1_task_insertion_start(
    gen_random_uuid(),
    v_insertion_id,
    clock_timestamp()
  );
  v_read := public.wos_v1_task_order_read(v_order_id);
  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(v_read -> 'tasks') task
    WHERE task ->> 'id' = v_task_1500::text
      AND (task #>> '{canResume}')::boolean = true
  ) THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_ROOT_RESUMED_DURING_INSERTION';
  END IF;

  v_run_id := (v_insertion ->> 'insertedRunId')::uuid;
  PERFORM public.wos_v1_task_report(
    gen_random_uuid(),
    v_supplement,
    v_run_id,
    'REPORT',
    50,
    0,
    v_worker_id,
    NULL,
    NULL,
    'QA inserted task completes 50 pieces.',
    clock_timestamp()
  );

  PERFORM set_config('request.jwt.claim.sub', v_manager_user, false);
  PERFORM public.wos_v1_task_finish(
    gen_random_uuid(),
    v_supplement,
    v_run_id,
    'NORMAL',
    NULL,
    clock_timestamp()
  );
  IF NOT EXISTS (
    SELECT 1
    FROM public.wos_task_insertions
    WHERE id = v_insertion_id
      AND status = 'COMPLETED'
  ) THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_INSERTION_NOT_COMPLETED';
  END IF;

  SELECT id INTO v_run_id
  FROM public.wos_task_runs
  WHERE task_id = v_task_1500
    AND status = 'PAUSED'
    AND ended_at IS NULL;
  PERFORM set_config('request.jwt.claim.sub', v_operator_user, false);
  PERFORM public.wos_v1_task_resume(
    gen_random_uuid(),
    v_task_1500,
    v_run_id,
    clock_timestamp(),
    'QA root task explicitly resumes after insertion completion.'
  );
  PERFORM public.wos_v1_task_report(
    gen_random_uuid(),
    v_task_1500,
    v_run_id,
    'REPORT',
    1500,
    0,
    v_worker_id,
    NULL,
    NULL,
    'QA root task completes remaining 1500 pieces.',
    clock_timestamp()
  );
  PERFORM public.wos_v1_task_finish(
    gen_random_uuid(),
    v_task_1500,
    v_run_id,
    'NORMAL',
    NULL,
    clock_timestamp()
  );

  PERFORM set_config('request.jwt.claim.sub', v_manager_user, false);
  v_allocation := public.wos_v1_task_goods_allocate(
    gen_random_uuid(),
    v_task_950_source,
    '41000000-0000-4000-8000-000000000002',
    950,
    'QA short task allocates 950 to batch 2.',
    clock_timestamp()
  );
  PERFORM public.wos_v1_task_ship(
    gen_random_uuid(),
    v_order_id,
    jsonb_build_array(jsonb_build_object(
      'allocationId', v_allocation ->> 'allocationId',
      'quantity', 950
    )),
    clock_timestamp(),
    NULL,
    'QA batch 2 receives short-task goods.'
  );
  v_allocation := public.wos_v1_task_goods_allocate(
    gen_random_uuid(),
    v_supplement,
    '41000000-0000-4000-8000-000000000002',
    50,
    'QA supplement allocates 50 to batch 2.',
    clock_timestamp()
  );
  PERFORM public.wos_v1_task_ship(
    gen_random_uuid(),
    v_order_id,
    jsonb_build_array(jsonb_build_object(
      'allocationId', v_allocation ->> 'allocationId',
      'quantity', 50
    )),
    clock_timestamp(),
    NULL,
    'QA batch 2 supplement ships 50.'
  );
  v_allocation := public.wos_v1_task_goods_allocate(
    gen_random_uuid(),
    v_task_1500,
    '41000000-0000-4000-8000-000000000003',
    1500,
    'QA root task allocates 1500 to batch 3.',
    clock_timestamp()
  );
  PERFORM public.wos_v1_task_ship(
    gen_random_uuid(),
    v_order_id,
    jsonb_build_array(jsonb_build_object(
      'allocationId', v_allocation ->> 'allocationId',
      'quantity', 1500
    )),
    clock_timestamp(),
    NULL,
    'QA batch 3 ships 1500.'
  );
  PERFORM public.wos_v1_task_ship(
    gen_random_uuid(),
    v_order_id,
    jsonb_build_array(jsonb_build_object(
      'allocationId', v_allocation_id,
      'quantity', 200
    )),
    clock_timestamp(),
    NULL,
    'QA batch 1 remainder ships 200.'
  );

  v_read := public.wos_v1_task_order_read(v_order_id);
  v_good := (v_read #>> '{totals,goodQuantity}')::integer;
  IF v_good <> 3500
    OR (v_read #>> '{totals,netShippedQuantity}')::integer <> 3500
    OR (v_read #>> '{totals,customerOutstandingQuantity}')::integer <> 0
    OR (v_read #>> '{capabilities,closeReady}')::boolean IS DISTINCT FROM true
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_FINAL_QUANTITY_MISMATCH:%', v_read;
  END IF;
  PERFORM public.wos_v1_task_close_order(
    gen_random_uuid(),
    v_order_id,
    'QA verifies all delivery obligations and closes the order.'
  );
  v_read := public.wos_v1_task_order_read(v_order_id);
  IF v_read ->> 'stage' <> 'CLOSED' THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_CLOSE_STATE_INVALID';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.wos_task_short_closures
    WHERE task_id = v_task_950_source
      AND shortage_quantity = 50
  ) THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_SHORTAGE_HISTORY_MISSING';
  END IF;
  IF (SELECT count(*) FROM public.wos_task_insertions) <> 1 THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_INSERTION_HISTORY_INVALID';
  END IF;
  IF (SELECT count(*) FROM public.wos_task_runs)
    <> (SELECT count(*) FROM public.wos_task_runs WHERE ended_at IS NOT NULL)
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_OPEN_RUN_REMAINS';
  END IF;
  IF (SELECT count(*) FROM public.wos_task_schedule_resources WHERE status = 'ACTIVE')
    <> 0
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_ACTIVE_RESOURCE_REMAINS';
  END IF;
END;
$flow$;

SELECT 'WOS_V1_BATCH_DELIVERY_SCHEMA=PASS';
SELECT 'WOS_V1_BATCH_DELIVERY_FULL_BUSINESS_FLOW=PASS';
