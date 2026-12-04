\set ON_ERROR_STOP on

INSERT INTO public.organizations (id, name)
VALUES
  ('10000000-0000-4000-8000-000000000001', 'Synthetic Org A'),
  ('10000000-0000-4000-8000-000000000002', 'Synthetic Org B');

INSERT INTO auth.users (id, email)
VALUES
  ('21000000-0000-4000-8000-000000000001', 'sales@example.test'),
  ('21000000-0000-4000-8000-000000000002', 'operator@example.test'),
  ('21000000-0000-4000-8000-000000000003', 'viewer@example.test'),
  ('21000000-0000-4000-8000-000000000004', 'manager@example.test'),
  ('21000000-0000-4000-8000-000000000005', 'other-operator@example.test');

INSERT INTO public.profiles (
  id,
  user_id,
  org_id,
  full_name,
  email,
  role,
  is_active
)
VALUES
  (
    '20000000-0000-4000-8000-000000000001',
    '21000000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000001',
    'Synthetic Sales',
    'sales@example.test',
    'sales',
    true
  ),
  (
    '20000000-0000-4000-8000-000000000002',
    '21000000-0000-4000-8000-000000000002',
    '10000000-0000-4000-8000-000000000001',
    'Synthetic Operator',
    'operator@example.test',
    'operator',
    true
  ),
  (
    '20000000-0000-4000-8000-000000000003',
    '21000000-0000-4000-8000-000000000003',
    '10000000-0000-4000-8000-000000000001',
    'Synthetic Viewer',
    'viewer@example.test',
    'viewer',
    true
  ),
  (
    '20000000-0000-4000-8000-000000000004',
    '21000000-0000-4000-8000-000000000004',
    '10000000-0000-4000-8000-000000000001',
    'Synthetic Manager',
    'manager@example.test',
    'manager',
    true
  ),
  (
    '20000000-0000-4000-8000-000000000005',
    '21000000-0000-4000-8000-000000000005',
    '10000000-0000-4000-8000-000000000002',
    'Foreign Operator',
    'other-operator@example.test',
    'operator',
    true
  );

CREATE FUNCTION pg_temp.seed_review_documents_order(
  p_key text,
  p_order_id uuid,
  p_image_count integer,
  p_open_blocker boolean
) RETURNS void
LANGUAGE plpgsql
AS $seed$
DECLARE
  v_receipt_id uuid := gen_random_uuid();
  v_inbox_id uuid := gen_random_uuid();
  v_categories constant text[] := ARRAY[
    'PRODUCT',
    'FILM_PATTERN',
    'CUSTOMER_APPROVED_SAMPLE',
    'SIGNED_SAMPLE'
  ];
  v_category text;
BEGIN
  INSERT INTO public.wos_production_orders (
    id,
    organization_id,
    customer_name_snapshot,
    order_number,
    product_name,
    sales_owner_profile_id,
    project_owner_profile_id,
    priority,
    is_urgent,
    version_label,
    workflow_status,
    requested_quantity,
    current_batch_quantity,
    planned_ship_date,
    split_delivery,
    product_material,
    surface_treatment,
    pattern_scope,
    seam_tolerance,
    position_reference,
    customer_acceptance_standard,
    packaging_method,
    carton_quantity,
    label_marking_rule,
    created_by_profile_id,
    submitted_at,
    version
  ) VALUES (
    p_order_id,
    '10000000-0000-4000-8000-000000000001',
    'Synthetic Review Customer',
    'WOS-SYNTHETIC-' || upper(p_key),
    'Synthetic Review Product',
    '20000000-0000-4000-8000-000000000001',
    '20000000-0000-4000-8000-000000000001',
    'MEDIUM',
    false,
    'V1',
    'SUBMITTED',
    100,
    100,
    '2026-12-31',
    false,
    'Synthetic material',
    'Synthetic surface',
    'FULL',
    '1 mm',
    'Synthetic position',
    'Synthetic acceptance',
    'Synthetic packaging',
    50,
    'Synthetic label',
    '20000000-0000-4000-8000-000000000001',
    clock_timestamp(),
    2
  );

  INSERT INTO public.wos_submission_receipts (
    id,
    organization_id,
    order_id,
    source_revision,
    source_version_label,
    idempotency_key,
    actor_profile_id,
    request_fingerprint
  ) VALUES (
    v_receipt_id,
    '10000000-0000-4000-8000-000000000001',
    p_order_id,
    1,
    'V1',
    gen_random_uuid(),
    '20000000-0000-4000-8000-000000000001',
    repeat('a', 64)
  );

  INSERT INTO public.wos_workshop_inbox (
    id,
    organization_id,
    order_id,
    submission_id,
    source_revision,
    source_version_label,
    workflow_status
  ) VALUES (
    v_inbox_id,
    '10000000-0000-4000-8000-000000000001',
    p_order_id,
    v_receipt_id,
    1,
    'V1',
    'SUBMITTED'
  );

  FOREACH v_category IN ARRAY v_categories[1:p_image_count]
  LOOP
    INSERT INTO public.wos_reference_images (
      id,
      organization_id,
      entity_type,
      entity_id,
      category,
      storage_bucket,
      storage_path,
      file_name,
      mime_type,
      file_size,
      version_label,
      image_status,
      uploaded_by_profile_id
    ) VALUES (
      gen_random_uuid(),
      '10000000-0000-4000-8000-000000000001',
      'PRODUCTION_ORDER',
      p_order_id,
      v_category,
      'wos-private',
      'organizations/10000000-0000-4000-8000-000000000001'
        || '/wos/production-order/' || p_order_id::text
        || '/images/' || replace(lower(v_category), '_', '-')
        || '/versions/V1/' || gen_random_uuid()::text || '/source.png',
      'source.png',
      'image/png',
      1024,
      'V1',
      'READY',
      '20000000-0000-4000-8000-000000000001'
    );
  END LOOP;

  IF p_open_blocker THEN
    INSERT INTO public.wos_blockers (
      organization_id,
      entity_type,
      entity_id,
      blocker_code,
      blocker_category,
      description,
      status,
      opened_by_profile_id
    ) VALUES (
      '10000000-0000-4000-8000-000000000001',
      'PRODUCTION_ORDER',
      p_order_id,
      'P2_DOCUMENTS_INCOMPLETE',
      'DOCUMENT',
      'Synthetic unresolved document return',
      'OPEN',
      '20000000-0000-4000-8000-000000000002'
    );
  END IF;
END;
$seed$;

SELECT pg_temp.seed_review_documents_order(
  'NORMAL',
  '81000000-0000-4000-8000-000000000001',
  4,
  false
);
SELECT pg_temp.seed_review_documents_order(
  'BLOCKER',
  '81000000-0000-4000-8000-000000000002',
  4,
  true
);
SELECT pg_temp.seed_review_documents_order(
  'THREE-IMAGES',
  '81000000-0000-4000-8000-000000000003',
  3,
  false
);
SELECT pg_temp.seed_review_documents_order(
  'RETURN',
  '81000000-0000-4000-8000-000000000004',
  4,
  false
);
SELECT pg_temp.seed_review_documents_order(
  'ROLE',
  '81000000-0000-4000-8000-000000000005',
  4,
  false
);

SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000002',
  false
);
SELECT set_config('request.jwt.claim.role', 'authenticated', false);

DO $normal$
DECLARE
  v_order_id uuid := '81000000-0000-4000-8000-000000000001';
  v_accept jsonb;
  v_review jsonb;
  v_replay jsonb;
BEGIN
  v_accept := public.wos_operator_order_action(
    v_order_id,
    2,
    '82000000-0000-4000-8000-000000000001',
    'ACCEPT',
    NULL
  );
  IF v_accept->>'status' <> 'APPLIED'
    OR (v_accept->>'version')::integer <> 3
    OR v_accept->>'workflowStatus' <> 'WORKSHOP_REVIEW'
    OR (v_accept->>'canStart')::boolean IS DISTINCT FROM false
  THEN
    RAISE EXCEPTION 'NORMAL_ACCEPT_FAILED';
  END IF;

  v_review := public.wos_operator_order_action(
    v_order_id,
    3,
    '82000000-0000-4000-8000-000000000002',
    'REVIEW_DOCUMENTS',
    NULL
  );
  IF v_review->>'status' <> 'APPLIED'
    OR (v_review->>'version')::integer <> 4
    OR v_review->>'versionLabel' <> 'V1'
    OR v_review->>'workflowStatus' <> 'WAITING_MATERIAL'
    OR (v_review->>'canStart')::boolean IS DISTINCT FROM false
  THEN
    RAISE EXCEPTION 'NORMAL_DOCUMENT_REVIEW_TO_MATERIAL_FAILED';
  END IF;

  v_replay := public.wos_operator_order_action(
    v_order_id,
    3,
    '82000000-0000-4000-8000-000000000002',
    'REVIEW_DOCUMENTS',
    NULL
  );
  IF v_replay->>'status' <> 'REPLAYED'
    OR (v_replay->>'version')::integer <> 4
    OR v_replay->>'workflowStatus' <> 'WAITING_MATERIAL'
  THEN
    RAISE EXCEPTION 'DOCUMENT_REVIEW_REPLAY_FAILED';
  END IF;

  BEGIN
    PERFORM public.wos_operator_order_action(
      v_order_id,
      3,
      '82000000-0000-4000-8000-000000000002',
      'REVIEW_DOCUMENTS',
      'Synthetic different content must not reuse the existing receipt.'
    );
    RAISE EXCEPTION 'DOCUMENT_REVIEW_IDEMPOTENCY_CONFLICT_ALLOWED';
  EXCEPTION WHEN SQLSTATE '23505' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_operator_order_action(
      v_order_id,
      3,
      '82000000-0000-4000-8000-000000000003',
      'REVIEW_DOCUMENTS',
      'Synthetic stale request must be rejected by the order version CAS.'
    );
    RAISE EXCEPTION 'DOCUMENT_REVIEW_STALE_VERSION_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;

  IF (
    SELECT workflow_status || ':' || version || ':' || version_label
    FROM public.wos_production_orders
    WHERE id = v_order_id
  ) <> 'WAITING_MATERIAL:4:V1' THEN
    RAISE EXCEPTION 'DOCUMENT_REVIEW_CHANGED_BUSINESS_VERSION';
  END IF;

  IF (
    SELECT count(*)
    FROM public.wos_operator_action_receipts
    WHERE order_id = v_order_id
      AND action = 'REVIEW_DOCUMENTS'
  ) <> 1 OR (
    SELECT count(*)
    FROM public.wos_status_history
    WHERE entity_id = v_order_id
      AND reason_code = 'P2_OPERATOR_REVIEW_DOCUMENTS'
      AND previous_status = 'WORKSHOP_REVIEW'
      AND next_status = 'WAITING_MATERIAL'
      AND note IS NULL
  ) <> 1 THEN
    RAISE EXCEPTION 'DOCUMENT_REVIEW_AUDIT_RECEIPT_INVALID';
  END IF;
  IF (
    SELECT count(*)
    FROM public.wos_status_history
    WHERE entity_id = v_order_id
      AND reason_code = 'P2_OPERATOR_ACCEPT'
      AND note IS NULL
  ) <> 1 THEN
    RAISE EXCEPTION 'OPTIONAL_ACCEPT_NOTE_NOT_NULL';
  END IF;
END;
$normal$;

DO $negative$
DECLARE
  v_blocker_order uuid := '81000000-0000-4000-8000-000000000002';
  v_missing_images_order uuid := '81000000-0000-4000-8000-000000000003';
  v_return jsonb;
BEGIN
  PERFORM public.wos_operator_order_action(
    v_blocker_order,
    2,
    '82000000-0000-4000-8000-000000000011',
    'ACCEPT',
    '收'
  );
  BEGIN
    PERFORM public.wos_operator_order_action(
      v_blocker_order,
      3,
      '82000000-0000-4000-8000-000000000012',
      'REVIEW_DOCUMENTS',
      'Synthetic unresolved document blocker must not be bypassed.'
    );
    RAISE EXCEPTION 'OPEN_DOCUMENT_BLOCKER_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;
  IF (
    SELECT workflow_status || ':' || version
    FROM public.wos_production_orders
    WHERE id = v_blocker_order
  ) <> 'WORKSHOP_REVIEW:3' THEN
    RAISE EXCEPTION 'BLOCKED_ORDER_CHANGED_STATE';
  END IF;

  PERFORM public.wos_operator_order_action(
    v_missing_images_order,
    2,
    '82000000-0000-4000-8000-000000000021',
    'ACCEPT',
    repeat('验', 500)
  );
  BEGIN
    PERFORM public.wos_operator_order_action(
      v_missing_images_order,
      3,
      '82000000-0000-4000-8000-000000000022',
      'REVIEW_DOCUMENTS',
      'Synthetic incomplete current image set must not enter material review.'
    );
    RAISE EXCEPTION 'INCOMPLETE_CURRENT_IMAGE_SET_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;
  IF (
    SELECT workflow_status || ':' || version
    FROM public.wos_production_orders
    WHERE id = v_missing_images_order
  ) <> 'WORKSHOP_REVIEW:3' THEN
    RAISE EXCEPTION 'INCOMPLETE_IMAGE_ORDER_CHANGED_STATE';
  END IF;

  IF (
    SELECT note
    FROM public.wos_status_history
    WHERE entity_id = v_blocker_order
      AND reason_code = 'P2_OPERATOR_ACCEPT'
  ) <> '收' OR (
    SELECT length(note)
    FROM public.wos_status_history
    WHERE entity_id = v_missing_images_order
      AND reason_code = 'P2_OPERATOR_ACCEPT'
  ) <> 500 THEN
    RAISE EXCEPTION 'OPTIONAL_NOTE_LENGTH_AUDIT_FAILED';
  END IF;

  v_return := public.wos_operator_order_action(
    v_blocker_order,
    3,
    '82000000-0000-4000-8000-000000000052',
    'RETURN_FOR_INFORMATION',
    repeat('需', 500)
  );
  IF v_return->>'workflowStatus' <> 'NEEDS_INFORMATION'
    OR (
      SELECT length(description)
      FROM public.wos_blockers
      WHERE entity_id = v_blocker_order
        AND blocker_code = 'P2_DOCUMENTS_INCOMPLETE'
      ORDER BY opened_at DESC
      LIMIT 1
    ) <> 500
  THEN
    RAISE EXCEPTION 'RETURN_MAXIMUM_REASON_FAILED';
  END IF;

  v_return := public.wos_operator_order_action(
    v_missing_images_order,
    3,
    '82000000-0000-4000-8000-000000000053',
    'RETURN_FOR_INFORMATION',
    repeat('补', 10)
  );
  IF v_return->>'workflowStatus' <> 'NEEDS_INFORMATION'
    OR (
      SELECT length(description)
      FROM public.wos_blockers
      WHERE entity_id = v_missing_images_order
        AND blocker_code = 'P2_DOCUMENTS_INCOMPLETE'
      ORDER BY opened_at DESC
      LIMIT 1
    ) <> 10
  THEN
    RAISE EXCEPTION 'RETURN_MINIMUM_REASON_FAILED';
  END IF;
END;
$negative$;

DO $return_flow$
DECLARE
  v_order_id uuid := '81000000-0000-4000-8000-000000000004';
  v_accept jsonb;
  v_return jsonb;
BEGIN
  v_accept := public.wos_operator_order_action(
    v_order_id,
    2,
    '82000000-0000-4000-8000-000000000031',
    'ACCEPT',
    NULL
  );
  IF v_accept->>'workflowStatus' <> 'WORKSHOP_REVIEW' THEN
    RAISE EXCEPTION 'RETURN_FLOW_ACCEPT_FAILED';
  END IF;

  BEGIN
    PERFORM public.wos_operator_order_action(
      v_order_id,
      3,
      '82000000-0000-4000-8000-000000000039',
      'RETURN_FOR_INFORMATION',
      NULL
    );
    RAISE EXCEPTION 'RETURN_WITHOUT_REASON_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_operator_order_action(
      v_order_id,
      3,
      '82000000-0000-4000-8000-000000000040',
      'RETURN_FOR_INFORMATION',
      E'\n\n\n\n\n\n\n\n\n\n'
    );
    RAISE EXCEPTION 'RETURN_WITH_WHITESPACE_REASON_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_operator_order_action(
      v_order_id,
      3,
      '82000000-0000-4000-8000-000000000049',
      'RETURN_FOR_INFORMATION',
      repeat(chr(160) || chr(8195) || chr(133), 4)
    );
    RAISE EXCEPTION 'RETURN_WITH_UNICODE_WHITESPACE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_operator_order_action(
      v_order_id,
      3,
      '82000000-0000-4000-8000-000000000050',
      'RETURN_FOR_INFORMATION',
      '资料不足'
    );
    RAISE EXCEPTION 'RETURN_WITH_SHORT_REASON_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_operator_order_action(
      v_order_id,
      3,
      '82000000-0000-4000-8000-000000000051',
      'RETURN_FOR_INFORMATION',
      repeat('需', 501)
    );
    RAISE EXCEPTION 'RETURN_WITH_LONG_REASON_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  v_return := public.wos_operator_order_action(
    v_order_id,
    3,
    '82000000-0000-4000-8000-000000000032',
    'RETURN_FOR_INFORMATION',
    'Synthetic print position requires an office correction before review.'
  );
  IF v_return->>'workflowStatus' <> 'NEEDS_INFORMATION'
    OR (v_return->>'version')::integer <> 4
    OR (v_return->>'canStart')::boolean IS DISTINCT FROM false
    OR NOT EXISTS (
      SELECT 1
      FROM public.wos_blockers
      WHERE entity_id = v_order_id
        AND blocker_code = 'P2_DOCUMENTS_INCOMPLETE'
        AND blocker_category = 'DOCUMENT'
        AND status = 'OPEN'
        AND description LIKE 'Synthetic print position%'
    )
  THEN
    RAISE EXCEPTION 'RETURN_FLOW_REGRESSION';
  END IF;
  IF (
    SELECT note
    FROM public.wos_status_history
    WHERE entity_id = v_order_id
      AND reason_code = 'P2_OPERATOR_ACCEPT'
  ) IS NOT NULL OR (
    SELECT count(*)
    FROM public.wos_status_history
    WHERE entity_id = v_order_id
      AND reason_code = 'P2_OPERATOR_RETURN_FOR_INFORMATION'
      AND note LIKE 'Synthetic print position%'
  ) <> 1 THEN
    RAISE EXCEPTION 'RETURN_FLOW_AUDIT_NOTE_INVALID';
  END IF;
END;
$return_flow$;

DO $roles$
DECLARE
  v_order_id uuid := '81000000-0000-4000-8000-000000000005';
BEGIN
  PERFORM public.wos_operator_order_action(
    v_order_id,
    2,
    '82000000-0000-4000-8000-000000000041',
    'ACCEPT',
    'Synthetic operator prepares the role isolation test order.'
  );

  PERFORM set_config(
    'request.jwt.claim.sub',
    '21000000-0000-4000-8000-000000000001',
    true
  );
  BEGIN
    PERFORM public.wos_operator_order_action(
      v_order_id,
      3,
      '82000000-0000-4000-8000-000000000042',
      'REVIEW_DOCUMENTS',
      'Synthetic Sales role must not perform workshop document review.'
    );
    RAISE EXCEPTION 'SALES_DOCUMENT_REVIEW_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '21000000-0000-4000-8000-000000000003',
    true
  );
  BEGIN
    PERFORM public.wos_operator_order_action(
      v_order_id,
      3,
      '82000000-0000-4000-8000-000000000043',
      'REVIEW_DOCUMENTS',
      'Synthetic Viewer role must not perform workshop document review.'
    );
    RAISE EXCEPTION 'VIEWER_DOCUMENT_REVIEW_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '21000000-0000-4000-8000-000000000005',
    true
  );
  BEGIN
    PERFORM public.wos_operator_order_action(
      v_order_id,
      3,
      '82000000-0000-4000-8000-000000000044',
      'REVIEW_DOCUMENTS',
      'Synthetic cross-organization operator must not review the order.'
    );
    RAISE EXCEPTION 'CROSS_ORG_DOCUMENT_REVIEW_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$roles$;

DO $final$
BEGIN
  IF to_regprocedure(
    'public.wos_v1_m2_action(uuid,integer,uuid,text,jsonb)'
  ) IS NULL OR to_regprocedure(
    'public.wos_v1_authorize_production_start(uuid,integer,uuid,uuid,text)'
  ) IS NULL THEN
    RAISE EXCEPTION 'M2_OR_MANAGER_RELEASE_CONTRACT_MISSING';
  END IF;

  IF (SELECT count(*) FROM public.wos_v1_start_releases) <> 0 THEN
    RAISE EXCEPTION 'DOCUMENT_REVIEW_CREATED_START_RELEASE';
  END IF;
END;
$final$;

SELECT 'WOS_WORKSHOP_REVIEW_DOCUMENTS_PG17=PASS' AS check_name;
SELECT 'WOS_WORKSHOP_REVIEW_DOCUMENTS_IDEMPOTENCY=PASS' AS check_name;
SELECT 'WOS_WORKSHOP_REVIEW_DOCUMENTS_RETURN_REVISION=PASS' AS check_name;
SELECT 'WOS_WORKSHOP_REVIEW_DOCUMENTS_ROLE_AND_TENANT_DENIAL=PASS' AS check_name;
SELECT 'WOS_WORKSHOP_REVIEW_DOCUMENTS_M2_BOUNDARY=PASS' AS check_name;
