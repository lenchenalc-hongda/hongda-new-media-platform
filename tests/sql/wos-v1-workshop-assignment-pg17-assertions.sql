-- Synthetic PG17 assertions for WOS workshop roster and assignment.

SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SET ROLE authenticated;

DO $test$
DECLARE
  v_primary uuid;
  v_assistant uuid;
  v_inactive uuid;
  v_result jsonb;
  v_view jsonb;
  v_message text;
BEGIN
  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成机长', 'W-001', 'MACHINE_OPERATOR', true,
    '仅用于 PG17 合成测试', '81000000-0000-4000-8000-000000000001'
  );
  IF v_result->>'status' <> 'SAVED'
    OR v_result->'worker'->>'employeeName' <> '合成机长'
  THEN
    RAISE EXCEPTION 'WORKER_CREATE_FAILED';
  END IF;
  v_primary := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '合成工人', 'W-002', 'PRODUCTION_WORKER', true,
    '协助生产', '81000000-0000-4000-8000-000000000002'
  );
  v_assistant := (v_result->'worker'->>'id')::uuid;

  v_result := public.wos_v1_workshop_worker_save(
    NULL, '已停用临时工', 'W-003', 'TEMPORARY', false,
    '不可被新分派选择', '81000000-0000-4000-8000-000000000003'
  );
  v_inactive := (v_result->'worker'->>'id')::uuid;

  IF public.wos_v1_workshop_roster_list('W-002', true)->'workers'->0->>'employeeCode'
    <> 'W-002'
  THEN
    RAISE EXCEPTION 'ROSTER_SEARCH_FAILED';
  END IF;

  v_result := public.wos_v1_workshop_assignment_save(
    '33333333-3333-4333-8333-333333333333',
    7, 'V1', 0, v_primary, ARRAY[v_assistant],
    '首次分派合成机长和工人',
    '81000000-0000-4000-8000-000000000010'
  );
  IF v_result->>'status' <> 'SAVED'
    OR (v_result->>'assignmentRevision')::integer <> 1
    OR (v_result->>'canStart')::boolean <> false
    OR (v_result->>'productionStarted')::boolean <> false
  THEN
    RAISE EXCEPTION 'ASSIGNMENT_CREATE_FAILED';
  END IF;

  v_view := public.wos_v1_workshop_assignment_get(
    '33333333-3333-4333-8333-333333333333'
  );
  IF v_view->>'status' <> 'CURRENT'
    OR (v_view->>'canEdit')::boolean <> true
    OR jsonb_array_length(v_view->'history') <> 1
    OR (v_view->'assignment'->'primaryWorker'->>'id')::uuid <> v_primary
    OR jsonb_array_length(v_view->'assignment'->'assistantWorkers') <> 1
  THEN
    RAISE EXCEPTION 'ASSIGNMENT_VIEW_FAILED';
  END IF;

  v_result := public.wos_v1_workshop_assignment_save(
    '33333333-3333-4333-8333-333333333333',
    7, 'V1', 0, v_primary, ARRAY[v_assistant],
    '首次分派合成机长和工人',
    '81000000-0000-4000-8000-000000000010'
  );
  IF v_result->>'status' <> 'REPLAYED' THEN
    RAISE EXCEPTION 'ASSIGNMENT_REPLAY_FAILED';
  END IF;

  BEGIN
    PERFORM public.wos_v1_workshop_assignment_save(
      '33333333-3333-4333-8333-333333333333',
      7, 'V1', 1, v_primary, ARRAY[]::uuid[],
      '另一个不同载荷使用重复请求号',
      '81000000-0000-4000-8000-000000000010'
    );
    RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_IDEMPOTENCY_CONFLICT' THEN
      RAISE EXCEPTION 'IDEMPOTENCY_WRONG_ERROR:%', v_message;
    END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_workshop_assignment_save(
      '33333333-3333-4333-8333-333333333333',
      7, 'V1', 0, v_primary, ARRAY[]::uuid[],
      '故意使用过期独立分派版本号',
      '81000000-0000-4000-8000-000000000011'
    );
    RAISE EXCEPTION 'CAS_CONFLICT_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_REVISION_CONFLICT' THEN
      RAISE EXCEPTION 'CAS_WRONG_ERROR:%', v_message;
    END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_workshop_assignment_save(
      '33333333-3333-4333-8333-333333333333',
      7, 'V1', 1, v_primary, ARRAY[v_inactive],
      '停用员工不能被选择',
      '81000000-0000-4000-8000-000000000012'
    );
    RAISE EXCEPTION 'INACTIVE_WORKER_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_WORKER_NOT_ACTIVE_OR_CROSS_ORG' THEN
      RAISE EXCEPTION 'INACTIVE_WORKER_WRONG_ERROR:%', v_message;
    END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_workshop_worker_save(
      v_primary, '合成机长', 'W-001', 'MACHINE_OPERATOR', false,
      '当前仍被有效分派引用',
      '81000000-0000-4000-8000-000000000013'
    );
    RAISE EXCEPTION 'ASSIGNED_WORKER_DEACTIVATION_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_WORKER_STILL_ASSIGNED' THEN
      RAISE EXCEPTION 'DEACTIVATION_WRONG_ERROR:%', v_message;
    END IF;
  END;

  BEGIN
    PERFORM count(*) FROM public.wos_workshop_workers;
    RAISE EXCEPTION 'DIRECT_TABLE_READ_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    NULL;
  END;
END;
$test$;

RESET ROLE;
SET ROLE authenticated;
SELECT set_config(
  'request.jwt.claim.sub',
  '10101010-1010-4010-8010-101010101010',
  false
);

DO $sales_read$
DECLARE
  v_view jsonb;
BEGIN
  v_view := public.wos_v1_workshop_assignment_get(
    '33333333-3333-4333-8333-333333333333'
  );
  IF v_view->>'status' <> 'CURRENT'
    OR (v_view->>'canEdit')::boolean <> false
    OR jsonb_array_length(v_view->'workers') <> 0
    OR jsonb_array_length(v_view->'history') <> 0
  THEN
    RAISE EXCEPTION 'SALES_READ_ONLY_VIEW_FAILED';
  END IF;
END;
$sales_read$;

DO $sales_write_denied$
DECLARE
  v_message text;
BEGIN
  BEGIN
    PERFORM public.wos_v1_workshop_assignment_save(
      '33333333-3333-4333-8333-333333333333',
      7, 'V1', 1,
      'bf313082-4099-4892-b307-163959a1437d',
      ARRAY[]::uuid[], '销售不能写人员分派',
      '81000000-0000-4000-8000-000000000014'
    );
    RAISE EXCEPTION 'SALES_WRITE_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_WRITE_FORBIDDEN' THEN
      RAISE EXCEPTION 'SALES_WRITE_WRONG_ERROR:%', v_message;
    END IF;
  END;
END;
$sales_write_denied$;

RESET ROLE;

SELECT set_config(
  'request.jwt.claim.sub',
  '40404040-4040-4040-8040-404040404040',
  false
);
SET ROLE authenticated;

DO $viewer_denied$
DECLARE
  v_message text;
BEGIN
  BEGIN
    PERFORM public.wos_v1_workshop_assignment_get(
      '33333333-3333-4333-8333-333333333333'
    );
    RAISE EXCEPTION 'VIEWER_READ_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_READ_FORBIDDEN' THEN
      RAISE EXCEPTION 'VIEWER_WRONG_ERROR:%', v_message;
    END IF;
  END;
END;
$viewer_denied$;

RESET ROLE;

SELECT set_config(
  'request.jwt.claim.sub',
  '50505050-5050-4050-8050-505050505050',
  false
);
SET ROLE authenticated;

DO $cross_org_denied$
DECLARE
  v_message text;
BEGIN
  BEGIN
    PERFORM public.wos_v1_workshop_assignment_get(
      '33333333-3333-4333-8333-333333333333'
    );
    RAISE EXCEPTION 'CROSS_ORG_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_ORDER_NOT_FOUND' THEN
      RAISE EXCEPTION 'CROSS_ORG_WRONG_ERROR:%', v_message;
    END IF;
  END;
END;
$cross_org_denied$;

RESET ROLE;

SELECT set_config(
  'request.jwt.claim.sub',
  '80808080-8080-4080-8080-808080808080',
  false
);
SET ROLE authenticated;

DO $manager_read$
BEGIN
  IF public.wos_v1_workshop_roster_list(NULL, true)->>'status' <> 'OK'
    OR public.wos_v1_workshop_assignment_get(
      '33333333-3333-4333-8333-333333333333'
    )->>'status' <> 'CURRENT'
  THEN
    RAISE EXCEPTION 'MANAGER_READ_FAILED';
  END IF;
END;
$manager_read$;

RESET ROLE;

UPDATE public.wos_production_orders
SET version = 8, version_label = 'V2', workflow_status = 'WAITING_MATERIAL'
WHERE id = '33333333-3333-4333-8333-333333333333';

SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SET ROLE authenticated;

DO $reassignment$
DECLARE
  v_view jsonb;
  v_result jsonb;
BEGIN
  v_view := public.wos_v1_workshop_assignment_get(
    '33333333-3333-4333-8333-333333333333'
  );
  IF v_view->>'status' <> 'REASSIGNMENT_REQUIRED'
    OR v_view->'staleAssignment' IS NULL
    OR (v_view->>'canEdit')::boolean <> true
  THEN
    RAISE EXCEPTION 'REASSIGNMENT_STATE_FAILED';
  END IF;

  v_result := public.wos_v1_workshop_assignment_save(
    '33333333-3333-4333-8333-333333333333',
    8, 'V2', (v_view->'staleAssignment'->>'assignmentRevision')::integer,
    (v_view->'staleAssignment'->'primaryWorker'->>'id')::uuid,
    ARRAY[(v_view->'staleAssignment'->'assistantWorkers'->0->>'id')::uuid],
    '订单版本升级后重新确认人员安排',
    '81000000-0000-4000-8000-000000000015'
  );
  IF v_result->>'status' <> 'SAVED'
    OR v_result->>'versionLabel' <> 'V2'
    OR (v_result->>'assignmentRevision')::integer <> 1
  THEN
    RAISE EXCEPTION 'REASSIGNMENT_SAVE_FAILED';
  END IF;
END;
$reassignment$;

RESET ROLE;

DO $immutable_history$
DECLARE
  v_message text;
BEGIN
  BEGIN
    UPDATE public.wos_production_assignment_history
    SET change_reason = 'tamper'
    WHERE request_id = '81000000-0000-4000-8000-000000000015';
    RAISE EXCEPTION 'HISTORY_UPDATE_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_V1_ASSIGNMENT_HISTORY_IS_IMMUTABLE' THEN
      RAISE EXCEPTION 'HISTORY_WRONG_ERROR:%', v_message;
    END IF;
  END;
END;
$immutable_history$;

DO $final_checks$
BEGIN
  IF (SELECT version FROM public.wos_production_orders
      WHERE id='33333333-3333-4333-8333-333333333333') <> 8 THEN
    RAISE EXCEPTION 'ASSIGNMENT_CHANGED_ORDER_VERSION';
  END IF;
  IF (SELECT count(*) FROM public.wos_production_assignments
      WHERE order_id='33333333-3333-4333-8333-333333333333'
        AND status='ACTIVE') <> 1 THEN
    RAISE EXCEPTION 'ACTIVE_ASSIGNMENT_NOT_UNIQUE';
  END IF;
  IF (SELECT count(*) FROM public.wos_production_assignment_history
      WHERE order_id='33333333-3333-4333-8333-333333333333') <> 2 THEN
    RAISE EXCEPTION 'ASSIGNMENT_HISTORY_COUNT_INVALID';
  END IF;
END;
$final_checks$;

UPDATE public.profiles
SET is_active = false
WHERE id = '22222222-2222-4222-8222-222222222222';

SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SET ROLE authenticated;

DO $inactive_profile_denied$
DECLARE
  v_message text;
BEGIN
  BEGIN
    PERFORM public.wos_v1_workshop_assignment_get(
      '33333333-3333-4333-8333-333333333333'
    );
    RAISE EXCEPTION 'INACTIVE_PROFILE_NOT_REJECTED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    IF v_message <> 'WOS_ASSIGNMENT_READ_FORBIDDEN' THEN
      RAISE EXCEPTION 'INACTIVE_PROFILE_WRONG_ERROR:%', v_message;
    END IF;
  END;
END;
$inactive_profile_denied$;

