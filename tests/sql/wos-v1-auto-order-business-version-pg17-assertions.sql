\set ON_ERROR_STOP on

SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000001',
  false
);
SELECT set_config('request.jwt.claim.role', 'authenticated', false);

CREATE TEMP TABLE auto_version_test_ids (
  key text PRIMARY KEY,
  id uuid NOT NULL
) ON COMMIT PRESERVE ROWS;

INSERT INTO auto_version_test_ids(key, id)
SELECT 'project_a', id
FROM public.wos_manufacturing_projects
WHERE customer_id = '30000000-0000-4000-8000-000000000001'
  AND project_name = '牙刷 TB315'
LIMIT 1;

INSERT INTO auto_version_test_ids(key, id)
SELECT 'variant_a', id
FROM public.wos_manufacturing_product_variants
WHERE project_id = (
  SELECT id FROM auto_version_test_ids WHERE key = 'project_a'
)
  AND product_name = '海绵宝宝'
LIMIT 1;

INSERT INTO auto_version_test_ids(key, id)
SELECT 'spec_a', current_spec_revision_id
FROM public.wos_manufacturing_product_variants
WHERE id = (
  SELECT id FROM auto_version_test_ids WHERE key = 'variant_a'
);

DO $create$
DECLARE
  v_request_one uuid := '51000000-0000-4000-8000-000000000001';
  v_request_two uuid := '51000000-0000-4000-8000-000000000002';
  v_payload jsonb;
  v_first jsonb;
  v_replay jsonb;
  v_second jsonb;
BEGIN
  v_payload := jsonb_build_object(
    'orderNumber', 'MANUAL-CLIENT-VALUE-MUST-BE-IGNORED',
    'customerId', '30000000-0000-4000-8000-000000000001',
    'customerNameSnapshot', 'Synthetic Customer A',
    'manufacturingProjectId',
      (SELECT id FROM auto_version_test_ids WHERE key = 'project_a'),
    'manufacturingVariantId',
      (SELECT id FROM auto_version_test_ids WHERE key = 'variant_a'),
    'manufacturingSpecRevisionId',
      (SELECT id FROM auto_version_test_ids WHERE key = 'spec_a'),
    'projectNameSnapshot', '牙刷 TB315',
    'productName', '海绵宝宝',
    'priority', 'MEDIUM',
    'isUrgent', false,
    'requestedQuantity', 120,
    'currentBatchQuantity', 120,
    'plannedShipDate', '2026-12-31',
    'productMaterial', 'Food-grade PP',
    'surfaceTreatment', 'Matte',
    'patternScope', 'FULL',
    'seamTolerance', '1 mm',
    'positionReference', '12 mm below rim',
    'customerAcceptanceStandard', 'Synthetic acceptance',
    'packagingMethod', 'OPP bag + carton',
    'cartonQuantity', 48,
    'labelMarkingRule', 'Synthetic label'
  );

  v_first := public.wos_create_production_order(v_request_one, v_payload);
  IF v_first->>'status' <> 'CREATED'
    OR v_first->>'orderNumber' !~ '^WOS-[0-9]{8}-[0-9A-F]{12}$'
    OR left(v_first->>'orderNumber', 12) IS DISTINCT FROM (
      'WOS-' || to_char(
        clock_timestamp() AT TIME ZONE 'Asia/Shanghai',
        'YYYYMMDD'
      )
    )
    OR v_first->>'orderNumber' = 'MANUAL-CLIENT-VALUE-MUST-BE-IGNORED'
    OR v_first->>'versionLabel' <> 'V1'
    OR (v_first->>'version')::integer <> 1
  THEN
    RAISE EXCEPTION 'AUTO_ORDER_NUMBER_CREATE_FAILED';
  END IF;
  INSERT INTO auto_version_test_ids(key, id)
  VALUES ('order_one', (v_first->>'orderId')::uuid);

  v_replay := public.wos_create_production_order(
    v_request_one,
    v_payload || '{"orderNumber":"DIFFERENT-OLD-CLIENT-VALUE"}'::jsonb
  );
  IF v_replay->>'status' <> 'REPLAYED'
    OR v_replay->>'orderNumber' IS DISTINCT FROM v_first->>'orderNumber'
    OR v_replay->>'orderId' IS DISTINCT FROM v_first->>'orderId'
  THEN
    RAISE EXCEPTION 'CREATE_IDEMPOTENCY_CHANGED_ORDER_NUMBER';
  END IF;

  v_second := public.wos_create_production_order(
    v_request_two,
    v_payload || '{"orderNumber":"ANOTHER-MANUAL-VALUE"}'::jsonb
  );
  IF v_second->>'status' <> 'CREATED'
    OR v_second->>'orderNumber' = v_first->>'orderNumber'
    OR v_second->>'versionLabel' <> 'V1'
  THEN
    RAISE EXCEPTION 'SECOND_AUTO_ORDER_NUMBER_FAILED';
  END IF;
  INSERT INTO auto_version_test_ids(key, id)
  VALUES ('order_two', (v_second->>'orderId')::uuid);
END;
$create$;

DO $immutability$
DECLARE
  v_order_id uuid := (
    SELECT id FROM auto_version_test_ids WHERE key = 'order_one'
  );
BEGIN
  BEGIN
    UPDATE public.wos_production_orders
    SET order_number = 'WOS-20000101-FFFFFFFFFFFF'
    WHERE id = v_order_id;
    RAISE EXCEPTION 'ORDER_NUMBER_MUTATION_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$immutability$;

UPDATE public.wos_production_orders
SET workflow_status = 'NEEDS_INFORMATION',
    version = 5,
    version_label = 'V1'
WHERE id = (SELECT id FROM auto_version_test_ids WHERE key = 'order_one');

INSERT INTO public.wos_blockers(
  organization_id, entity_type, entity_id, blocker_code, blocker_category,
  description, status, opened_by_profile_id
) VALUES (
  '10000000-0000-4000-8000-000000000001',
  'PRODUCTION_ORDER',
  (SELECT id FROM auto_version_test_ids WHERE key = 'order_one'),
  'P2_DOCUMENTS_INCOMPLETE', 'DOCUMENT',
  'Synthetic office correction required', 'OPEN',
  '20000000-0000-4000-8000-000000000002'
);

INSERT INTO public.wos_submission_receipts(
  id,organization_id,order_id,source_revision,source_version_label,
  idempotency_key,actor_profile_id,request_fingerprint
) VALUES (
  '57000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  (SELECT id FROM auto_version_test_ids WHERE key = 'order_one'),
  1,
  'V1',
  '57000000-0000-4000-8000-000000000002',
  '20000000-0000-4000-8000-000000000001',
  repeat('a',64)
);

INSERT INTO public.wos_workshop_inbox(
  id,organization_id,order_id,submission_id,source_revision,
  source_version_label,workflow_status
) VALUES (
  '57000000-0000-4000-8000-000000000003',
  '10000000-0000-4000-8000-000000000001',
  (SELECT id FROM auto_version_test_ids WHERE key = 'order_one'),
  '57000000-0000-4000-8000-000000000001',
  1,
  'V1',
  'SUBMITTED'
);

DO $versions$
DECLARE
  v_order_id uuid := (
    SELECT id FROM auto_version_test_ids WHERE key = 'order_one'
  );
  v_no_change jsonb;
  v_changed jsonb;
  v_replay jsonb;
  v_again jsonb;
BEGIN
  v_no_change := public.wos_office_save_correction(
    v_order_id,
    5,
    '52000000-0000-4000-8000-000000000001',
    jsonb_build_object(
      'productName', '  海绵宝宝  ',
      'surfaceTreatment', 'Matte',
      'requestedQuantity', 120
    ),
    'Synthetic whitespace and same-value check must not create a version',
    false
  );
  IF v_no_change->>'status' <> 'NO_CHANGE'
    OR v_no_change->>'versionLabel' <> 'V1'
    OR (v_no_change->>'version')::integer <> 5
  THEN
    RAISE EXCEPTION 'NO_CHANGE_VERSIONED';
  END IF;

  v_changed := public.wos_office_save_correction(
    v_order_id,
    5,
    '52000000-0000-4000-8000-000000000002',
    jsonb_build_object(
      'requestedQuantity', 150,
      'currentBatchQuantity', 150,
      'packagingMethod', 'OPP bag + reinforced carton',
      'labelMarkingRule', 'Pilot label v2',
      'positionReference', '10 mm below rim'
    ),
    'Synthetic business requirements changed for one controlled revision',
    false
  );
  IF v_changed->>'status' <> 'SAVED'
    OR v_changed->>'versionLabel' <> 'V2'
    OR (v_changed->>'version')::integer <> 6
  THEN
    RAISE EXCEPTION 'MULTI_FIELD_VERSION_BUMP_FAILED';
  END IF;

  v_replay := public.wos_office_save_correction(
    v_order_id,
    5,
    '52000000-0000-4000-8000-000000000002',
    jsonb_build_object(
      'requestedQuantity', 150,
      'currentBatchQuantity', 150,
      'packagingMethod', 'OPP bag + reinforced carton',
      'labelMarkingRule', 'Pilot label v2',
      'positionReference', '10 mm below rim'
    ),
    'Synthetic business requirements changed for one controlled revision',
    false
  );
  IF v_replay->>'status' <> 'REPLAYED'
    OR v_replay->>'versionLabel' <> 'V2'
  THEN
    RAISE EXCEPTION 'CORRECTION_REPLAY_CREATED_VERSION';
  END IF;

  v_again := public.wos_office_save_correction(
    v_order_id,
    6,
    '52000000-0000-4000-8000-000000000003',
    jsonb_build_object(
      'requestedQuantity', 150,
      'currentBatchQuantity', 150,
      'packagingMethod', 'OPP bag + reinforced carton',
      'labelMarkingRule', 'Pilot label v2',
      'positionReference', '10 mm below rim'
    ),
    'Synthetic repeat check must keep the current production version',
    false
  );
  IF v_again->>'status' <> 'NO_CHANGE'
    OR v_again->>'versionLabel' <> 'V2'
    OR (v_again->>'version')::integer <> 6
  THEN
    RAISE EXCEPTION 'REPEAT_CORRECTION_VERSIONED';
  END IF;

  BEGIN
    PERFORM public.wos_office_save_correction(
      v_order_id,
      5,
      '52000000-0000-4000-8000-000000000004',
      '{"productName":"stale writer"}'::jsonb,
      'Synthetic stale correction must be rejected by database CAS',
      false
    );
    RAISE EXCEPTION 'STALE_CORRECTION_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;
END;
$versions$;

DO $image_only$
DECLARE
  v_order_id uuid := (
    SELECT id FROM auto_version_test_ids WHERE key = 'order_one'
  );
  v_saved jsonb;
BEGIN
  v_saved := public.wos_office_save_correction(
    v_order_id,
    6,
    '52000000-0000-4000-8000-000000000005',
    '{}'::jsonb,
    'Synthetic verified artwork replacement requires one new production version',
    true
  );
  IF v_saved->>'status' <> 'SAVED'
    OR v_saved->>'versionLabel' <> 'V3'
    OR (v_saved->>'version')::integer <> 7
    OR (v_saved->>'imageChanged')::boolean IS DISTINCT FROM true
  THEN
    RAISE EXCEPTION 'IMAGE_ONLY_VERSION_FAILED';
  END IF;
END;
$image_only$;

DO $evidence$
DECLARE
  v_order_id uuid := (
    SELECT id FROM auto_version_test_ids WHERE key = 'order_one'
  );
  v_image_ids uuid[] := ARRAY[
    '53000000-0000-4000-8000-000000000001',
    '53000000-0000-4000-8000-000000000002',
    '53000000-0000-4000-8000-000000000003',
    '53000000-0000-4000-8000-000000000004'
  ]::uuid[];
  v_categories text[] := ARRAY[
    'PRODUCT', 'FILM_PATTERN', 'CUSTOMER_APPROVED_SAMPLE', 'SIGNED_SAMPLE'
  ]::text[];
  v_index integer;
  v_image_id uuid;
  v_category text;
  v_object_id uuid;
  v_path text;
  v_object_updated_at timestamptz;
  v_resubmit jsonb;
  v_review jsonb;
  v_digest_before text;
  v_digest_after text;
  v_before_label text;
BEGIN
  FOR v_index IN 1..4 LOOP
    v_image_id := v_image_ids[v_index];
    v_category := v_categories[v_index];
    v_object_id := (
      '54000000-0000-4000-8000-00000000000' || v_index::text
    )::uuid;
    v_object_updated_at := clock_timestamp();
    v_path := 'organizations/10000000-0000-4000-8000-000000000001'
      || '/wos/production-order/' || v_order_id::text
      || '/images/' || replace(lower(v_category), '_', '-')
      || '/versions/V3/' || v_image_id::text || '/source.png';
    INSERT INTO storage.objects(
      id, bucket_id, name, version, updated_at, owner_id, metadata
    ) VALUES (
      v_object_id, 'wos-private', v_path, 'v1', v_object_updated_at,
      '21000000-0000-4000-8000-000000000001',
      '{"mimetype":"image/png","size":"1024"}'::jsonb
    );
    INSERT INTO public.wos_reference_images(
      id, organization_id, entity_type, entity_id, category,
      storage_bucket, storage_path, file_name, mime_type, file_size,
      version_label, image_status, uploaded_by_profile_id
    ) VALUES (
      v_image_id, '10000000-0000-4000-8000-000000000001',
      'PRODUCTION_ORDER', v_order_id, v_category, 'wos-private', v_path,
      'source.png', 'image/png', 1024, 'V3', 'READY',
      '20000000-0000-4000-8000-000000000001'
    );
    INSERT INTO public.wos_verified_image_proofs(
      image_id, organization_id, order_id, storage_bucket, storage_path,
      storage_object_id, storage_object_version, storage_object_updated_at,
      actor_user_id, verified_sha256, verified_at, expires_at
    ) VALUES (
      v_image_id, '10000000-0000-4000-8000-000000000001', v_order_id,
      'wos-private', v_path, v_object_id, 'v1', v_object_updated_at,
      '21000000-0000-4000-8000-000000000001',
      encode(sha256(convert_to('synthetic-' || v_category, 'UTF8')), 'hex'),
      clock_timestamp(), clock_timestamp() + interval '10 minutes'
    );
  END LOOP;

  INSERT INTO public.wos_visual_baselines(
    organization_id, entity_type, entity_id, version_label, status
  ) VALUES (
    '10000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER', v_order_id, 'V3', 'CURRENT'
  );
  INSERT INTO public.wos_visual_baseline_items(
    baseline_id, reference_image_id, display_order, is_required
  )
  SELECT
    baseline.id,
    image.id,
    row_number() OVER (ORDER BY image.category)::integer,
    true
  FROM public.wos_visual_baselines baseline
  JOIN public.wos_reference_images image
    ON image.entity_id = baseline.entity_id
    AND image.version_label = baseline.version_label
  WHERE baseline.entity_id = v_order_id
    AND baseline.status = 'CURRENT';

  v_digest_before := public.wos_v1_m2_spec_digest(v_order_id);
  v_before_label := (
    SELECT version_label FROM public.wos_production_orders WHERE id = v_order_id
  );
  v_resubmit := public.wos_office_resubmit_order(
    v_order_id,
    7,
    '55000000-0000-4000-8000-000000000001',
    'Synthetic corrected order is ready for workshop review without version change'
  );
  IF v_resubmit->>'status' <> 'RESUBMITTED'
    OR (v_resubmit->>'version')::integer <> 8
    OR v_resubmit->>'versionLabel' IS DISTINCT FROM v_before_label
  THEN
    RAISE EXCEPTION 'WORKFLOW_VERSION_CHANGED_BUSINESS_LABEL';
  END IF;
  PERFORM set_config(
    'request.jwt.claim.sub',
    '21000000-0000-4000-8000-000000000002',
    true
  );
  BEGIN
    PERFORM public.wos_operator_review_correction(
      v_order_id,
      8,
      '55000000-0000-4000-8000-000000000099',
      repeat('验', 501)
    );
    RAISE EXCEPTION 'CORRECTION_REVIEW_LONG_NOTE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;
  v_review := public.wos_operator_review_correction(
    v_order_id,
    8,
    '55000000-0000-4000-8000-000000000002',
    NULL
  );
  IF v_review->>'status' <> 'REVIEWED'
    OR (v_review->>'version')::integer <> 9
    OR v_review->>'versionLabel' IS DISTINCT FROM v_before_label
    OR v_review->>'workflowStatus' <> 'WAITING_MATERIAL'
  THEN
    RAISE EXCEPTION 'OPERATOR_REVIEW_VERSION_COMPAT_FAILED';
  END IF;
  IF (
    SELECT count(*)
    FROM public.wos_status_history
    WHERE entity_id = v_order_id
      AND reason_code = 'P2_OPERATOR_REVIEW_CORRECTION'
      AND note IS NULL
  ) <> 1 THEN
    RAISE EXCEPTION 'OPTIONAL_CORRECTION_REVIEW_NOTE_NOT_NULL';
  END IF;
  v_review := public.wos_operator_review_correction(
    v_order_id,
    8,
    '55000000-0000-4000-8000-000000000002',
    NULL
  );
  IF v_review->>'status' <> 'REPLAYED' THEN
    RAISE EXCEPTION 'OPTIONAL_CORRECTION_REVIEW_REPLAY_FAILED';
  END IF;
  v_digest_after := public.wos_v1_m2_spec_digest(v_order_id);
  IF v_digest_after IS DISTINCT FROM v_digest_before THEN
    RAISE EXCEPTION 'INTERNAL_VERSION_CHANGED_M2_SPEC_DIGEST';
  END IF;
END;
$evidence$;

DO $final$
DECLARE
  v_order_count integer;
  v_business_version_count integer;
BEGIN
  SELECT count(*)::integer INTO v_order_count
  FROM public.wos_production_orders
  WHERE id IN (
    SELECT id FROM auto_version_test_ids WHERE key IN ('order_one', 'order_two')
  );
  IF v_order_count <> 2 THEN
    RAISE EXCEPTION 'AUTO_ORDER_RECOVERY_LOST_ORDER';
  END IF;

  SELECT count(*)::integer INTO v_business_version_count
  FROM public.wos_office_revisions
  WHERE order_id = (
    SELECT id FROM auto_version_test_ids WHERE key = 'order_one'
  )
    AND action = 'SAVE_CORRECTION';
  IF v_business_version_count <> 2 THEN
    RAISE EXCEPTION 'DUPLICATE_OR_MISSING_VERSION_RECEIPT';
  END IF;
END;
$final$;
