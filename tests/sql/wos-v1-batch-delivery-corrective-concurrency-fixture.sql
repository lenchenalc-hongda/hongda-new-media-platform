\set ON_ERROR_STOP 1

DROP TABLE IF EXISTS public.wos_qa_batch_concurrency_state;
CREATE TABLE public.wos_qa_batch_concurrency_state (
  name text PRIMARY KEY,
  value text NOT NULL
);

CREATE OR REPLACE FUNCTION pg_temp.prepare_concurrency_material(
  p_task_id uuid
) RETURNS void
LANGUAGE plpgsql
AS $prepare_material$
DECLARE
  v_requirement public.wos_task_material_requirements%ROWTYPE;
  v_arrival jsonb;
BEGIN
  FOR v_requirement IN
    SELECT * FROM public.wos_task_material_requirements
    WHERE task_id = p_task_id
    ORDER BY resource_type
  LOOP
    v_arrival := public.wos_v1_task_material_receive(
      gen_random_uuid(), p_task_id, v_requirement.resource_type,
      v_requirement.unit, v_requirement.required_quantity,
      clock_timestamp(), 'Concurrency QA material arrival.'
    );
    PERFORM public.wos_v1_task_material_allocate(
      gen_random_uuid(), p_task_id, (v_arrival ->> 'arrivalId')::uuid,
      v_requirement.required_quantity, 'Concurrency QA allocation.'
    );
  END LOOP;
  PERFORM public.wos_v1_task_material_ready(
    gen_random_uuid(), p_task_id, true, 'Concurrency QA material check.'
  );
END;
$prepare_material$;

CREATE OR REPLACE FUNCTION pg_temp.seed_completed_shipment_order(
  p_order_id uuid,
  p_batch_id uuid,
  p_task_id uuid,
  p_allocation_id uuid,
  p_shipment_id uuid,
  p_shipment_item_id uuid,
  p_order_number text
) RETURNS void
LANGUAGE plpgsql
AS $completed_order$
DECLARE
  v_manager text := '30000000-0000-4000-8000-000000000001';
  v_profile uuid := '20000000-0000-4000-8000-000000000001';
  v_org uuid := '10000000-0000-4000-8000-000000000001';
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
        'product_name', 'QA CONCURRENCY SHIPMENT PRODUCT',
        'customer_name_snapshot', 'QA CONCURRENCY SHIPMENT CUSTOMER',
        'requested_quantity', 100,
        'current_batch_quantity', 100,
        'planned_ship_date', '2028-09-01',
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
    p_batch_id, v_org, p_order_id, gen_random_uuid(), 1,
    100, '2028-09-01', 'V1', v_profile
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

  PERFORM set_config('request.jwt.claim.sub', v_manager, true);
  PERFORM public.wos_v1_task_create(
    p_task_id, gen_random_uuid(), p_order_id, 100,
    ARRAY[p_batch_id], NULL, 'Concurrency completed task.'
  );
  UPDATE public.wos_production_tasks
  SET status = 'COMPLETED', updated_at = clock_timestamp()
  WHERE id = p_task_id;
  INSERT INTO public.wos_task_good_allocations (
    id, organization_id, order_id, task_id, delivery_batch_id,
    quantity, allocated_by_profile_id
  ) VALUES (
    p_allocation_id, v_org, p_order_id, p_task_id, p_batch_id, 100, v_profile
  );
  INSERT INTO public.wos_task_shipments (
    id, organization_id, order_id, shipped_at, handled_by_profile_id
  ) VALUES (
    p_shipment_id, v_org, p_order_id, clock_timestamp(), v_profile
  );
  INSERT INTO public.wos_task_shipment_items (
    id, organization_id, shipment_id, allocation_id, delivery_batch_id, quantity
  ) VALUES (
    p_shipment_item_id, v_org, p_shipment_id, p_allocation_id, p_batch_id, 100
  );
END;
$completed_order$;

CREATE OR REPLACE FUNCTION pg_temp.seed_worker_concurrency_order(
  p_order_id uuid,
  p_batch_id uuid,
  p_order_number text
) RETURNS void
LANGUAGE plpgsql
AS $worker_order$
DECLARE
  v_profile uuid := '20000000-0000-4000-8000-000000000001';
  v_org uuid := '10000000-0000-4000-8000-000000000001';
BEGIN
  INSERT INTO public.wos_production_orders
  SELECT (
    jsonb_populate_record(
      NULL::public.wos_production_orders,
      to_jsonb(source_order) || jsonb_build_object(
        'id', p_order_id,
        'order_number', p_order_number,
        'workflow_status', 'READY_TO_START',
        'version', 1,
        'product_name', 'QA CONCURRENT WORKER PRODUCT',
        'customer_name_snapshot', 'QA CONCURRENT WORKER CUSTOMER',
        'requested_quantity', 100,
        'current_batch_quantity', 100,
        'planned_ship_date', '2028-09-15',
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
    p_batch_id, v_org, p_order_id, gen_random_uuid(), 1,
    100, '2028-09-15', 'V1', v_profile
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
END;
$worker_order$;

DO $setup$
DECLARE
  v_manager text := '30000000-0000-4000-8000-000000000001';
  v_org uuid := '10000000-0000-4000-8000-000000000001';
  v_machine_1 uuid := '60000000-0000-4000-8000-000000000019';
  v_machine_2 uuid := '60000000-0000-4000-8000-000000000020';
  v_worker_primary uuid := '61000000-0000-4000-8000-000000000001';
  v_worker_assistant uuid := '61000000-0000-4000-8000-000000000002';
  v_worker_third uuid := '61000000-0000-4000-8000-000000000003';
  v_preview jsonb;
  v_schedule jsonb;
  v_release jsonb;
  v_task_worker_a uuid := gen_random_uuid();
  v_task_worker_b uuid := gen_random_uuid();
  v_task_worker_bc uuid := gen_random_uuid();
  v_task_worker_c uuid := gen_random_uuid();
  v_task_start_a uuid := gen_random_uuid();
  v_task_start_b uuid := gen_random_uuid();
BEGIN
  PERFORM pg_temp.seed_completed_shipment_order(
    '46000000-0000-4000-8000-000000000001',
    '46000000-0000-4000-8000-000000000002',
    '46000000-0000-4000-8000-000000000003',
    '46000000-0000-4000-8000-000000000004',
    '46000000-0000-4000-8000-000000000005',
    '46000000-0000-4000-8000-000000000006',
    'WOS-QA-CONCURRENT-CLOSE-FIRST'
  );
  PERFORM pg_temp.seed_completed_shipment_order(
    '47000000-0000-4000-8000-000000000001',
    '47000000-0000-4000-8000-000000000002',
    '47000000-0000-4000-8000-000000000003',
    '47000000-0000-4000-8000-000000000004',
    '47000000-0000-4000-8000-000000000005',
    '47000000-0000-4000-8000-000000000006',
    'WOS-QA-CONCURRENT-CORRECTION-FIRST'
  );

  INSERT INTO public.wos_production_machines (
    id, organization_id, machine_code, machine_name, is_active,
    capacity_per_hour, configuration_revision
  ) VALUES (
    v_machine_2, v_org, 'QA-PRESS-B', 'QA 20号机', true, 50, 1
  );
  INSERT INTO public.wos_production_machine_windows (
    id, organization_id, machine_id, weekday,
    local_start_time, local_end_time
  )
  SELECT
    gen_random_uuid(), organization_id, v_machine_2, weekday,
    local_start_time, local_end_time
  FROM public.wos_production_machine_windows
  WHERE machine_id = v_machine_1;

  INSERT INTO public.wos_workshop_workers (
    id, organization_id, employee_name, employee_code, worker_role, is_active
  ) VALUES (
    v_worker_third, v_org, 'QA 技术员 C', 'QA-W-03', 'TECHNICIAN', true
  );

  PERFORM pg_temp.seed_worker_concurrency_order(
    '48000000-0000-4000-8000-000000000001',
    '48000000-0000-4000-8000-000000000002',
    'WOS-QA-CONCURRENT-WORKER-A'
  );
  PERFORM pg_temp.seed_worker_concurrency_order(
    '48100000-0000-4000-8000-000000000001',
    '48100000-0000-4000-8000-000000000002',
    'WOS-QA-CONCURRENT-WORKER-AB'
  );
  PERFORM pg_temp.seed_worker_concurrency_order(
    '48200000-0000-4000-8000-000000000001',
    '48200000-0000-4000-8000-000000000002',
    'WOS-QA-CONCURRENT-WORKER-AB-2'
  );
  PERFORM pg_temp.seed_worker_concurrency_order(
    '48300000-0000-4000-8000-000000000001',
    '48300000-0000-4000-8000-000000000002',
    'WOS-QA-CONCURRENT-WORKER-BC'
  );
  PERFORM pg_temp.seed_worker_concurrency_order(
    '48400000-0000-4000-8000-000000000001',
    '48400000-0000-4000-8000-000000000002',
    'WOS-QA-CONCURRENT-START-A'
  );
  PERFORM pg_temp.seed_worker_concurrency_order(
    '48500000-0000-4000-8000-000000000001',
    '48500000-0000-4000-8000-000000000002',
    'WOS-QA-CONCURRENT-START-AB'
  );

  PERFORM set_config('request.jwt.claim.sub', v_manager, true);
  PERFORM public.wos_v1_task_create(
    v_task_worker_a, gen_random_uuid(),
    '48000000-0000-4000-8000-000000000001', 100,
    ARRAY['48000000-0000-4000-8000-000000000002'::uuid],
    NULL, 'Worker set A concurrency task.'
  );
  PERFORM public.wos_v1_task_create(
    v_task_worker_b, gen_random_uuid(),
    '48100000-0000-4000-8000-000000000001', 100,
    ARRAY['48100000-0000-4000-8000-000000000002'::uuid],
    NULL, 'Worker set A plus B concurrency task.'
  );
  PERFORM public.wos_v1_task_create(
    v_task_start_a, gen_random_uuid(),
    '48400000-0000-4000-8000-000000000001', 100,
    ARRAY['48400000-0000-4000-8000-000000000002'::uuid],
    NULL, 'Actual start concurrency task A.'
  );
  PERFORM public.wos_v1_task_create(
    v_task_start_b, gen_random_uuid(),
    '48500000-0000-4000-8000-000000000001', 100,
    ARRAY['48500000-0000-4000-8000-000000000002'::uuid],
    NULL, 'Actual start concurrency task B.'
  );
  PERFORM public.wos_v1_task_create(
    v_task_worker_bc, gen_random_uuid(),
    '48200000-0000-4000-8000-000000000001', 100,
    ARRAY['48200000-0000-4000-8000-000000000002'::uuid],
    NULL, 'Worker set B concurrency task.'
  );
  PERFORM public.wos_v1_task_create(
    v_task_worker_c, gen_random_uuid(),
    '48300000-0000-4000-8000-000000000001', 100,
    ARRAY['48300000-0000-4000-8000-000000000002'::uuid],
    NULL, 'Worker set B plus C concurrency task.'
  );

  PERFORM pg_temp.prepare_concurrency_material(v_task_worker_a);
  PERFORM pg_temp.prepare_concurrency_material(v_task_worker_b);
  PERFORM pg_temp.prepare_concurrency_material(v_task_worker_bc);
  PERFORM pg_temp.prepare_concurrency_material(v_task_worker_c);
  PERFORM pg_temp.prepare_concurrency_material(v_task_start_a);
  PERFORM pg_temp.prepare_concurrency_material(v_task_start_b);

  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(), v_task_worker_a, v_machine_1, 1,
    '2028-06-01 07:30:00+08', v_worker_primary, ARRAY[]::uuid[],
    'Worker set A concurrency preview.'
  );
  INSERT INTO public.wos_qa_batch_concurrency_state VALUES
    ('worker_a_task', v_task_worker_a::text),
    ('worker_a_machine', v_machine_1::text),
    ('worker_a_preview', v_preview ->> 'previewRequestId'),
    ('worker_a_primary', v_worker_primary::text);

  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(), v_task_worker_b, v_machine_2, 1,
    '2028-06-01 07:30:00+08', v_worker_primary,
    ARRAY[v_worker_assistant], 'Worker set A plus B concurrency preview.'
  );
  INSERT INTO public.wos_qa_batch_concurrency_state VALUES
    ('worker_b_task', v_task_worker_b::text),
    ('worker_b_machine', v_machine_2::text),
    ('worker_b_preview', v_preview ->> 'previewRequestId'),
    ('worker_b_primary', v_worker_primary::text),
    ('worker_b_assistant', v_worker_assistant::text);

  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(), v_task_worker_bc, v_machine_1, 1,
    '2028-06-20 07:30:00+08', v_worker_primary,
    ARRAY[v_worker_assistant], 'Worker set A plus B concurrency preview.'
  );
  INSERT INTO public.wos_qa_batch_concurrency_state VALUES
    ('worker_bc_task', v_task_worker_bc::text),
    ('worker_bc_machine', v_machine_1::text),
    ('worker_bc_preview', v_preview ->> 'previewRequestId'),
    ('worker_bc_primary', v_worker_primary::text),
    ('worker_bc_assistant', v_worker_assistant::text);

  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(), v_task_worker_c, v_machine_2, 1,
    '2028-06-20 07:30:00+08', v_worker_assistant,
    ARRAY[v_worker_third], 'Worker set B plus C concurrency preview.'
  );
  INSERT INTO public.wos_qa_batch_concurrency_state VALUES
    ('worker_c_task', v_task_worker_c::text),
    ('worker_c_machine', v_machine_2::text),
    ('worker_c_preview', v_preview ->> 'previewRequestId'),
    ('worker_c_primary', v_worker_assistant::text),
    ('worker_c_assistant', v_worker_third::text);

  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(), v_task_start_a, v_machine_1, 1,
    '2028-06-10 07:30:00+08', v_worker_primary, ARRAY[]::uuid[],
    'Actual start concurrency task A preview.'
  );
  v_schedule := public.wos_v1_task_schedule_publish(
    gen_random_uuid(), (v_preview ->> 'previewRequestId')::uuid,
    v_task_start_a, v_machine_1, 1, '2028-06-10 07:30:00+08',
    v_worker_primary, ARRAY[]::uuid[], 'Actual start task A schedule.'
  );
  v_release := public.wos_v1_task_release(
    gen_random_uuid(), v_task_start_a,
    (v_schedule ->> 'scheduleRevisionId')::uuid,
    'Actual start task A release.'
  );
  INSERT INTO public.wos_qa_batch_concurrency_state VALUES
    ('start_a_task', v_task_start_a::text),
    ('start_a_release', v_release ->> 'releaseId');

  v_preview := public.wos_v1_task_schedule_preview(
    gen_random_uuid(), v_task_start_b, v_machine_2, 1,
    '2028-06-11 07:30:00+08', v_worker_primary,
    ARRAY[v_worker_assistant], 'Actual start concurrency task B preview.'
  );
  v_schedule := public.wos_v1_task_schedule_publish(
    gen_random_uuid(), (v_preview ->> 'previewRequestId')::uuid,
    v_task_start_b, v_machine_2, 1, '2028-06-11 07:30:00+08',
    v_worker_primary, ARRAY[v_worker_assistant],
    'Actual start task B schedule.'
  );
  v_release := public.wos_v1_task_release(
    gen_random_uuid(), v_task_start_b,
    (v_schedule ->> 'scheduleRevisionId')::uuid,
    'Actual start task B release.'
  );
  INSERT INTO public.wos_qa_batch_concurrency_state VALUES
    ('start_b_task', v_task_start_b::text),
    ('start_b_release', v_release ->> 'releaseId'),
    ('start_primary', v_worker_primary::text),
    ('start_assistant', v_worker_assistant::text);
END;
$setup$;
