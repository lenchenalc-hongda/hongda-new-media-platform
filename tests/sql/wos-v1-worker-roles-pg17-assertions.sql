-- Synthetic PG17 assertions for the expanded worker role catalog.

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
  v_result jsonb;
  v_view jsonb;
  v_message text;
BEGIN
  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成机长', NULL, 'MACHINE_OPERATOR', true, NULL,
    '83000000-0000-4000-8000-000000000001'
  );
  v_machine := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成普工', NULL, 'PRODUCTION_WORKER', true, NULL,
    '83000000-0000-4000-8000-000000000002'
  );
  v_production := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成技术员', NULL, 'TECHNICIAN', true, NULL,
    '83000000-0000-4000-8000-000000000003'
  );
  v_technician := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成临时工', NULL, 'TEMPORARY', true, NULL,
    '83000000-0000-4000-8000-000000000004'
  );
  v_temporary := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成车间主管', NULL, 'WORKSHOP_SUPERVISOR', true, NULL,
    '83000000-0000-4000-8000-000000000005'
  );
  v_supervisor := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成 QC 主管', NULL, 'QC_SUPERVISOR', true, NULL,
    '83000000-0000-4000-8000-000000000006'
  );
  v_qc_supervisor := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成品质员', NULL, 'QUALITY_INSPECTOR', true, NULL,
    '83000000-0000-4000-8000-000000000007'
  );
  v_quality := (v_result->'worker'->>'id')::uuid;

  IF (SELECT count(*) FROM (
    VALUES
      (v_machine), (v_production), (v_technician), (v_temporary),
      (v_supervisor), (v_qc_supervisor), (v_quality)
  ) AS workers(id)) <> 7 THEN
    RAISE EXCEPTION 'EXTENDED_ROLE_CREATE_FAILED';
  END IF;

  BEGIN
    PERFORM public.wos_v1_workshop_worker_save(
      NULL, '非法岗位', NULL, 'UNKNOWN_ROLE', true, NULL,
      '83000000-0000-4000-8000-000000000008'
    );
    RAISE EXCEPTION 'INVALID_ROLE_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_WORKER_INVALID' THEN
      RAISE EXCEPTION 'INVALID_ROLE_WRONG_ERROR:%', v_message;
    END IF;
  END;

  v_result := public.wos_v1_workshop_assignment_save(
    '33333333-3333-4333-8333-333333333333',
    7, 'V1', 0, v_machine,
    ARRAY[
      v_production, v_technician, v_temporary,
      v_supervisor, v_qc_supervisor, v_quality
    ],
    '机长主责并启用全部真实岗位协助',
    '83000000-0000-4000-8000-000000000009'
  );
  IF v_result->>'status' <> 'SAVED'
    OR (v_result->>'productionStarted')::boolean <> false
    OR (v_result->>'canStart')::boolean <> false
  THEN
    RAISE EXCEPTION 'MIXED_ROLE_ASSIGNMENT_FAILED';
  END IF;

  v_view := public.wos_v1_workshop_assignment_get(
    '33333333-3333-4333-8333-333333333333'
  );
  IF jsonb_array_length(v_view->'workers') <> 7
    OR jsonb_array_length(v_view->'assignment'->'assistantWorkers') <> 6
  THEN
    RAISE EXCEPTION 'EXTENDED_ROLE_VIEW_FAILED';
  END IF;

  BEGIN
    PERFORM public.wos_v1_workshop_assignment_save(
      '66666666-6666-4666-8666-666666666666',
      1, 'V1', 0, v_qc_supervisor, ARRAY[]::uuid[],
      'QC 主管不能担任普通机台主负责人',
      '83000000-0000-4000-8000-000000000010'
    );
    RAISE EXCEPTION 'INVALID_PRIMARY_ROLE_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_PRIMARY_WORKER_ROLE_INVALID' THEN
      RAISE EXCEPTION 'INVALID_PRIMARY_ROLE_WRONG_ERROR:%', v_message;
    END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_workshop_worker_save(
      v_machine, '合成机长', NULL, 'QC_SUPERVISOR', true,
      '不允许改变有效主负责人的机长资格',
      '83000000-0000-4000-8000-000000000011'
    );
    RAISE EXCEPTION 'ACTIVE_PRIMARY_ROLE_CHANGE_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_PRIMARY_WORKER_ROLE_STILL_ASSIGNED' THEN
      RAISE EXCEPTION 'ACTIVE_PRIMARY_ROLE_CHANGE_WRONG_ERROR:%', v_message;
    END IF;
  END;
END;
$test$;

RESET ROLE;

SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SET ROLE authenticated;

DO $reconcile$
DECLARE
  v_worker record;
BEGIN
  FOR v_worker IN
    SELECT
      worker.value->>'id' AS id,
      worker.value->>'employeeName' AS employee_name
    FROM jsonb_array_elements(
      public.wos_v1_workshop_roster_list(NULL, true)->'workers'
    ) AS worker(value)
    WHERE worker.value->>'workerRole' IN (
      'WORKSHOP_SUPERVISOR',
      'QC_SUPERVISOR',
      'QUALITY_INSPECTOR'
    )
    ORDER BY worker.value->>'id'
  LOOP
    PERFORM public.wos_v1_workshop_worker_save(
      v_worker.id::uuid,
      v_worker.employee_name,
      NULL,
      'PRODUCTION_WORKER',
      true,
      '回滚测试前按受控流程调整到兼容岗位',
      gen_random_uuid()
    );
  END LOOP;
END;
$reconcile$;

RESET ROLE;

UPDATE public.wos_production_assignments
SET status = 'SUPERSEDED', updated_at = clock_timestamp()
WHERE order_id = '33333333-3333-4333-8333-333333333333'
  AND status = 'ACTIVE';

DO $final$
BEGIN
  IF (SELECT count(*) FROM public.wos_workshop_workers) <> 7 THEN
    RAISE EXCEPTION 'WORKER_COUNT_CHANGED';
  END IF;
  IF (SELECT count(*) FROM public.wos_production_assignment_history) <> 1 THEN
    RAISE EXCEPTION 'ASSIGNMENT_HISTORY_COUNT_CHANGED';
  END IF;
  IF (SELECT count(*) FROM public.wos_workshop_worker_events) < 10 THEN
    RAISE EXCEPTION 'WORKER_EVENT_HISTORY_INCOMPLETE';
  END IF;
END;
$final$;
