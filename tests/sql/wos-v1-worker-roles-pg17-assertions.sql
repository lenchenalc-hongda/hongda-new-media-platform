-- Synthetic PG17 assertions for the expanded worker role catalog and the
-- all-role primary producer rule.

INSERT INTO public.wos_workshop_workers (
  id, organization_id, employee_name, employee_code, worker_role, is_active,
  created_by_profile_id, updated_by_profile_id
) VALUES (
  '77777777-7777-4777-8777-777777777777',
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
  '跨组织合成临时工', 'CROSS-ORG-ROLE', 'TEMPORARY', true,
  '55555555-5555-4555-8555-555555555555',
  '55555555-5555-4555-8555-555555555555'
);

SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SET ROLE authenticated;

DO $test$
DECLARE
  v_machine uuid;
  v_production uuid;
  v_technician uuid;
  v_temporary uuid;
  v_supervisor uuid;
  v_qc_supervisor uuid;
  v_quality uuid;
  v_inactive uuid;
  v_cross_org constant uuid := '77777777-7777-4777-8777-777777777777';
  v_missing constant uuid := '99999999-9999-4999-8999-999999999999';
  v_result jsonb;
  v_view jsonb;
  v_message text;
  v_roles text[] := ARRAY[
    'MACHINE_OPERATOR',
    'PRODUCTION_WORKER',
    'TECHNICIAN',
    'TEMPORARY',
    'WORKSHOP_SUPERVISOR',
    'QC_SUPERVISOR',
    'QUALITY_INSPECTOR'
  ];
  v_ids uuid[];
  v_primary uuid;
  v_assistants uuid[];
  v_index integer;
BEGIN
  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成机长', 'ROLE-001', 'MACHINE_OPERATOR', true, NULL,
    '83000000-0000-4000-8000-000000000001'
  );
  v_machine := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成普工', 'ROLE-002', 'PRODUCTION_WORKER', true, NULL,
    '83000000-0000-4000-8000-000000000002'
  );
  v_production := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成技术员', 'ROLE-003', 'TECHNICIAN', true, NULL,
    '83000000-0000-4000-8000-000000000003'
  );
  v_technician := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成临时工', 'ROLE-004', 'TEMPORARY', true, NULL,
    '83000000-0000-4000-8000-000000000004'
  );
  v_temporary := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成车间主管', 'ROLE-005', 'WORKSHOP_SUPERVISOR', true, NULL,
    '83000000-0000-4000-8000-000000000005'
  );
  v_supervisor := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成 QC 主管', 'ROLE-006', 'QC_SUPERVISOR', true, NULL,
    '83000000-0000-4000-8000-000000000006'
  );
  v_qc_supervisor := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成品质员', 'ROLE-007', 'QUALITY_INSPECTOR', true, NULL,
    '83000000-0000-4000-8000-000000000007'
  );
  v_quality := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '已停用合成临时工', 'ROLE-008', 'TEMPORARY', false, NULL,
    '83000000-0000-4000-8000-000000000008'
  );
  v_inactive := (v_result->'worker'->>'id')::uuid;

  v_ids := ARRAY[
    v_machine, v_production, v_technician, v_temporary,
    v_supervisor, v_qc_supervisor, v_quality
  ];

  IF (
    SELECT count(*)
    FROM jsonb_array_elements(
      (public.wos_v1_workshop_roster_list(NULL, true))->'workers'
    ) AS worker(value)
    WHERE worker.value->>'isActive' = 'true'
      AND worker.value->>'workerRole' = ANY(v_roles)
  ) <> 7 THEN
    RAISE EXCEPTION 'ACTIVE_ROLE_ROSTER_INCOMPLETE';
  END IF;

  FOR v_index IN 1..array_length(v_roles, 1) LOOP
    v_primary := v_ids[v_index];
    v_assistants := array_remove(v_ids, v_primary);
    v_result := public.wos_v1_workshop_assignment_save(
      '33333333-3333-4333-8333-333333333333',
      7, 'V1', v_index - 1, v_primary, v_assistants,
      CASE
        WHEN v_index = 1 THEN NULL
        ELSE '全合法岗位主生产人验收'
      END,
      gen_random_uuid()
    );
    IF v_result->>'status' <> 'SAVED'
      OR (v_result->>'primaryWorkerId')::uuid <> v_primary
      OR (v_result->>'assignmentRevision')::integer <> v_index
      OR (v_result->>'productionStarted')::boolean <> false
      OR (v_result->>'canStart')::boolean <> false
    THEN
      RAISE EXCEPTION 'PRIMARY_PRODUCER_SAVE_FAILED:%', v_roles[v_index];
    END IF;
  END LOOP;

  IF v_temporary IS NULL OR v_quality IS NULL THEN
    RAISE EXCEPTION 'PRIMARY_PRODUCER_FIXTURE_INCOMPLETE';
  END IF;

  v_view := public.wos_v1_workshop_assignment_get(
    '33333333-3333-4333-8333-333333333333'
  );
  IF v_view->>'status' <> 'CURRENT'
    OR (v_view->'assignment'->'primaryWorker'->>'workerRole')
      <> 'QUALITY_INSPECTOR'
    OR jsonb_array_length(v_view->'assignment'->'assistantWorkers') <> 6
    OR jsonb_array_length(v_view->'history') <> 7
  THEN
    RAISE EXCEPTION 'ALL_ROLE_ASSIGNMENT_VIEW_FAILED';
  END IF;

  v_result := public.wos_v1_workshop_assignment_save(
    '33333333-3333-4333-8333-333333333333',
    7, 'V1', 7, v_machine, array_remove(v_ids, v_machine),
    '验收机长在 ACTIVE 主生产人状态下变更岗位',
    '83000000-0000-4000-8000-000000000019'
  );
  IF v_result->>'status' <> 'SAVED'
    OR (v_result->>'primaryWorkerId')::uuid <> v_machine
    OR (v_result->>'assignmentRevision')::integer <> 8
  THEN
    RAISE EXCEPTION 'MACHINE_PRIMARY_ASSIGNMENT_FAILED';
  END IF;

  v_result := public.wos_v1_workshop_worker_save(
    v_technician, '合成技术员', 'ROLE-003', 'QC_SUPERVISOR', true,
    'ACTIVE 协助人员仍可合法变更岗位',
    '83000000-0000-4000-8000-000000000009'
  );
  IF v_result->'worker'->>'workerRole' <> 'QC_SUPERVISOR' THEN
    RAISE EXCEPTION 'ASSISTANT_ROLE_CHANGE_FAILED';
  END IF;

  v_result := public.wos_v1_workshop_worker_save(
    v_machine, '合成机长', 'ROLE-001', 'PRODUCTION_WORKER', true,
    'ACTIVE 主生产人机长可改为普工',
    '83000000-0000-4000-8000-000000000010'
  );
  IF v_result->>'status' <> 'SAVED'
    OR v_result->'worker'->>'workerRole' <> 'PRODUCTION_WORKER'
  THEN
    RAISE EXCEPTION 'ACTIVE_PRIMARY_MACHINE_TO_WORKER_FAILED';
  END IF;

  v_result := public.wos_v1_workshop_worker_save(
    v_machine, '合成机长', 'ROLE-001', 'TEMPORARY', true,
    'ACTIVE 主生产人机长可改为临时工',
    '83000000-0000-4000-8000-000000000020'
  );
  IF v_result->>'status' <> 'SAVED'
    OR v_result->'worker'->>'workerRole' <> 'TEMPORARY'
  THEN
    RAISE EXCEPTION 'ACTIVE_PRIMARY_MACHINE_TO_TEMPORARY_FAILED';
  END IF;

  BEGIN
    PERFORM public.wos_v1_workshop_worker_save(
      v_machine, '合成机长', 'ROLE-001', 'TEMPORARY', false,
      'ACTIVE 主生产人不得直接停用',
      '83000000-0000-4000-8000-000000000011'
    );
    RAISE EXCEPTION 'ACTIVE_PRIMARY_DEACTIVATION_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_WORKER_STILL_ASSIGNED' THEN
      RAISE EXCEPTION 'ACTIVE_PRIMARY_DEACTIVATION_WRONG_ERROR:%', v_message;
    END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_workshop_worker_save(
      v_production, '合成普工', 'ROLE-002', 'PRODUCTION_WORKER', false,
      'ACTIVE 协助人员不得直接停用',
      '83000000-0000-4000-8000-000000000012'
    );
    RAISE EXCEPTION 'ACTIVE_ASSISTANT_DEACTIVATION_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_WORKER_STILL_ASSIGNED' THEN
      RAISE EXCEPTION 'ACTIVE_ASSISTANT_DEACTIVATION_WRONG_ERROR:%', v_message;
    END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_workshop_worker_save(
      NULL, '非法岗位', 'ROLE-INVALID', 'UNKNOWN_ROLE', true, NULL,
      '83000000-0000-4000-8000-000000000013'
    );
    RAISE EXCEPTION 'INVALID_ROLE_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_WORKER_INVALID' THEN
      RAISE EXCEPTION 'INVALID_ROLE_WRONG_ERROR:%', v_message;
    END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_workshop_assignment_save(
      '66666666-6666-4666-8666-666666666666',
      1, 'V1', 0, v_inactive, ARRAY[]::uuid[],
      '停用人员不能成为主生产人',
      '83000000-0000-4000-8000-000000000014'
    );
    RAISE EXCEPTION 'INACTIVE_PRIMARY_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_WORKER_NOT_ACTIVE_OR_CROSS_ORG' THEN
      RAISE EXCEPTION 'INACTIVE_PRIMARY_WRONG_ERROR:%', v_message;
    END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_workshop_assignment_save(
      '66666666-6666-4666-8666-666666666666',
      1, 'V1', 0, v_cross_org, ARRAY[]::uuid[],
      '跨组织人员不能成为主生产人',
      '83000000-0000-4000-8000-000000000015'
    );
    RAISE EXCEPTION 'CROSS_ORG_PRIMARY_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_WORKER_NOT_ACTIVE_OR_CROSS_ORG' THEN
      RAISE EXCEPTION 'CROSS_ORG_PRIMARY_WRONG_ERROR:%', v_message;
    END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_workshop_assignment_save(
      '66666666-6666-4666-8666-666666666666',
      1, 'V1', 0, v_missing, ARRAY[]::uuid[],
      '不存在人员不能成为主生产人',
      '83000000-0000-4000-8000-000000000016'
    );
    RAISE EXCEPTION 'MISSING_PRIMARY_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_WORKER_NOT_ACTIVE_OR_CROSS_ORG' THEN
      RAISE EXCEPTION 'MISSING_PRIMARY_WRONG_ERROR:%', v_message;
    END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_workshop_assignment_save(
      '66666666-6666-4666-8666-666666666666',
      1, 'V1', 0, v_machine, ARRAY[v_machine],
      '同一人不得同时担任主生产人和协助人员',
      '83000000-0000-4000-8000-000000000017'
    );
    RAISE EXCEPTION 'PRIMARY_ASSISTANT_DUPLICATE_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_WORKER_SELECTION_INVALID' THEN
      RAISE EXCEPTION 'PRIMARY_ASSISTANT_DUPLICATE_WRONG_ERROR:%', v_message;
    END IF;
  END;

  IF public.wos_v1_workshop_assignment_get(
    '66666666-6666-4666-8666-666666666666'
  )->>'status' <> 'UNASSIGNED' THEN
    RAISE EXCEPTION 'REJECTED_ASSIGNMENT_WAS_PERSISTED';
  END IF;

  BEGIN
    PERFORM count(*) FROM public.wos_workshop_workers;
    RAISE EXCEPTION 'DIRECT_TABLE_READ_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    NULL;
  END;
END;
$test$;

RESET ROLE;

DO $trigger_guard$
DECLARE
  v_inactive uuid;
  v_cross_org constant uuid := '77777777-7777-4777-8777-777777777777';
  v_missing constant uuid := '99999999-9999-4999-8999-999999999999';
  v_invalid_worker uuid;
  v_message text;
BEGIN
  SELECT worker.id INTO v_inactive
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
    AND worker.employee_code = 'ROLE-008';
  IF v_inactive IS NULL THEN
    RAISE EXCEPTION 'DIRECT_TRIGGER_INACTIVE_FIXTURE_MISSING';
  END IF;

  FOREACH v_invalid_worker IN ARRAY ARRAY[v_inactive, v_cross_org, v_missing]
  LOOP
    BEGIN
      INSERT INTO public.wos_production_assignments (
        organization_id, order_id, order_version, version_label,
        primary_worker_id, assistant_worker_ids, assignment_revision,
        status, assigned_by_profile_id, change_reason, request_id
      ) VALUES (
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        '66666666-6666-4666-8666-666666666666',
        1, 'V1', v_invalid_worker, ARRAY[]::uuid[], 1,
        'ACTIVE', '22222222-2222-4222-8222-222222222222',
        '直接写入必须由触发器拒绝', gen_random_uuid()
      );
      RAISE EXCEPTION 'DIRECT_INVALID_PRIMARY_NOT_REJECTED:%', v_invalid_worker;
    EXCEPTION WHEN SQLSTATE '23514' THEN
      GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
      IF v_message <> 'WOS_ASSIGNMENT_PRIMARY_WORKER_ROLE_INVALID' THEN
        RAISE EXCEPTION 'DIRECT_INVALID_PRIMARY_WRONG_ERROR:%', v_message;
      END IF;
    END;
  END LOOP;
END;
$trigger_guard$;

DO $final$
BEGIN
  IF (SELECT count(*) FROM public.wos_production_assignments
      WHERE order_id = '33333333-3333-4333-8333-333333333333'
        AND status = 'ACTIVE') <> 1 THEN
    RAISE EXCEPTION 'ACTIVE_PRIMARY_NOT_UNIQUE';
  END IF;
  IF (SELECT count(*) FROM public.wos_production_assignment_history
      WHERE order_id = '33333333-3333-4333-8333-333333333333') <> 8 THEN
    RAISE EXCEPTION 'ASSIGNMENT_HISTORY_NOT_PRESERVED';
  END IF;
  IF (SELECT count(*) FROM public.wos_production_assignments
      WHERE order_id = '66666666-6666-4666-8666-666666666666') <> 0 THEN
    RAISE EXCEPTION 'REJECTED_ORDER_HAS_ASSIGNMENT';
  END IF;
  IF (SELECT count(*) FROM public.wos_production_assignments assignment
      JOIN public.wos_workshop_workers worker
        ON worker.id = assignment.primary_worker_id
      WHERE assignment.status = 'ACTIVE'
        AND worker.is_active = false) <> 0 THEN
    RAISE EXCEPTION 'ACTIVE_ASSIGNMENT_REFERENCES_INACTIVE_WORKER';
  END IF;
  IF (SELECT count(*) FROM public.wos_workshop_workers
      WHERE organization_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') <> 8 THEN
    RAISE EXCEPTION 'WORKER_COUNT_CHANGED';
  END IF;
  IF (SELECT version FROM public.wos_production_orders
      WHERE id = '33333333-3333-4333-8333-333333333333') <> 7 THEN
    RAISE EXCEPTION 'ASSIGNMENT_CHANGED_ORDER_VERSION';
  END IF;
  IF (SELECT count(*) FROM public.wos_reference_images
      WHERE entity_id = '33333333-3333-4333-8333-333333333333') <> 4 THEN
    RAISE EXCEPTION 'REFERENCE_IMAGES_CHANGED';
  END IF;
  IF (SELECT count(*) FROM public.wos_verified_image_proofs
      WHERE order_id = '33333333-3333-4333-8333-333333333333') <> 4 THEN
    RAISE EXCEPTION 'VERIFIED_IMAGE_PROOFS_CHANGED';
  END IF;
END;
$final$;
