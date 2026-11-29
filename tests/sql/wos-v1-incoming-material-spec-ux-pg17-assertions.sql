\set ON_ERROR_STOP on

SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000001',
  false
);
SELECT set_config('request.jwt.claim.role', 'authenticated', false);

CREATE TEMP TABLE incoming_material_test_ids (
  key text PRIMARY KEY,
  id uuid NOT NULL
) ON COMMIT PRESERVE ROWS;
GRANT SELECT ON incoming_material_test_ids TO authenticated;

INSERT INTO incoming_material_test_ids(key, id)
SELECT 'project', id
FROM public.wos_manufacturing_projects
WHERE customer_id = '30000000-0000-4000-8000-000000000001'
  AND project_name = '牙刷 TB315'
LIMIT 1;

INSERT INTO incoming_material_test_ids(key, id)
SELECT 'variant', id
FROM public.wos_manufacturing_product_variants
WHERE project_id = (SELECT id FROM incoming_material_test_ids WHERE key = 'project')
  AND product_name = '海绵宝宝'
LIMIT 1;

INSERT INTO incoming_material_test_ids(key, id)
SELECT 'spec_v2', current_spec_revision_id
FROM public.wos_manufacturing_product_variants
WHERE id = (SELECT id FROM incoming_material_test_ids WHERE key = 'variant');

DO $spec$
DECLARE
  v_variant uuid := (SELECT id FROM incoming_material_test_ids WHERE key = 'variant');
  v_spec public.wos_manufacturing_spec_revisions%ROWTYPE;
  v_no_change jsonb;
  v_no_change_replay jsonb;
  v_draft_no_change jsonb;
  v_changed jsonb;
  v_replay jsonb;
  v_count_before integer;
  v_count_after integer;
BEGIN
  SELECT * INTO v_spec
  FROM public.wos_manufacturing_spec_revisions
  WHERE id = (SELECT id FROM incoming_material_test_ids WHERE key = 'spec_v2');
  SELECT count(*) INTO v_count_before
  FROM public.wos_manufacturing_spec_revisions
  WHERE variant_id = v_variant;

  v_no_change := public.wos_v1_manufacturing_spec_save(
    v_variant,
    2,
    true,
    v_spec.product_material,
    v_spec.surface_treatment,
    v_spec.pattern_scope,
    v_spec.seam_tolerance,
    v_spec.position_reference,
    v_spec.customer_acceptance_standard,
    v_spec.packaging_method,
    v_spec.carton_quantity,
    v_spec.label_marking_rule,
    v_spec.material_notes,
    v_spec.film_spec_notes,
    v_spec.fixture_notes,
    'No-change synthetic long-term spec click',
    '58000000-0000-4000-8000-000000000001'
  );
  SELECT count(*) INTO v_count_after
  FROM public.wos_manufacturing_spec_revisions
  WHERE variant_id = v_variant;
  IF v_no_change->>'status' <> 'NO_CHANGE'
    OR v_count_after <> v_count_before
    OR v_no_change->'spec'->>'id' <> v_spec.id::text
  THEN
    RAISE EXCEPTION 'SPEC_NO_CHANGE_CREATED_REVISION';
  END IF;

  v_no_change_replay := public.wos_v1_manufacturing_spec_save(
    v_variant,
    2,
    true,
    v_spec.product_material,
    v_spec.surface_treatment,
    v_spec.pattern_scope,
    v_spec.seam_tolerance,
    v_spec.position_reference,
    v_spec.customer_acceptance_standard,
    v_spec.packaging_method,
    v_spec.carton_quantity,
    v_spec.label_marking_rule,
    v_spec.material_notes,
    v_spec.film_spec_notes,
    v_spec.fixture_notes,
    'No-change synthetic long-term spec click',
    '58000000-0000-4000-8000-000000000001'
  );
  IF v_no_change_replay->>'status' <> 'REPLAYED' THEN
    RAISE EXCEPTION 'SPEC_NO_CHANGE_IDEMPOTENCY_REPLAY_FAILED';
  END IF;
  BEGIN
    PERFORM public.wos_v1_manufacturing_spec_save(
      v_variant,
      2,
      true,
      v_spec.product_material,
      v_spec.surface_treatment,
      v_spec.pattern_scope,
      v_spec.seam_tolerance,
      v_spec.position_reference,
      v_spec.customer_acceptance_standard,
      v_spec.packaging_method || ' different request payload',
      v_spec.carton_quantity,
      v_spec.label_marking_rule,
      v_spec.material_notes,
      v_spec.film_spec_notes,
      v_spec.fixture_notes,
      'No-change synthetic long-term spec click',
      '58000000-0000-4000-8000-000000000001'
    );
    RAISE EXCEPTION 'SPEC_NO_CHANGE_IDEMPOTENCY_CONFLICT_ACCEPTED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;

  v_draft_no_change := public.wos_v1_manufacturing_spec_save(
    v_variant,
    2,
    false,
    v_spec.product_material,
    v_spec.surface_treatment,
    v_spec.pattern_scope,
    v_spec.seam_tolerance,
    v_spec.position_reference,
    v_spec.customer_acceptance_standard,
    v_spec.packaging_method,
    v_spec.carton_quantity,
    v_spec.label_marking_rule,
    v_spec.material_notes,
    v_spec.film_spec_notes,
    v_spec.fixture_notes,
    'Draft identical to current confirmed specification',
    '58000000-0000-4000-8000-000000000003'
  );
  SELECT count(*) INTO v_count_after
  FROM public.wos_manufacturing_spec_revisions
  WHERE variant_id = v_variant;
  IF v_draft_no_change->>'status' <> 'NO_CHANGE'
    OR v_count_after <> v_count_before
  THEN
    RAISE EXCEPTION 'DRAFT_NO_CHANGE_CREATED_REVISION';
  END IF;

  SELECT count(*) INTO v_count_after
  FROM public.wos_manufacturing_spec_revisions
  WHERE variant_id = v_variant;
  v_changed := public.wos_v1_manufacturing_spec_save(
    v_variant,
    2,
    true,
    v_spec.product_material,
    v_spec.surface_treatment,
    v_spec.pattern_scope,
    v_spec.seam_tolerance,
    v_spec.position_reference,
    v_spec.customer_acceptance_standard,
    v_spec.packaging_method || ' - long-term V3',
    v_spec.carton_quantity,
    v_spec.label_marking_rule,
    v_spec.material_notes,
    v_spec.film_spec_notes,
    v_spec.fixture_notes,
    'Explicit long-term packaging standard update',
    '58000000-0000-4000-8000-000000000002'
  );
  IF v_changed->>'status' <> 'SAVED'
    OR v_changed->'spec'->>'revisionNumber' <> '3'
    OR (v_changed->'variant'->'currentSpec')->>'revisionNumber' <> '3'
  THEN
    RAISE EXCEPTION 'SPEC_LONG_TERM_UPDATE_FAILED';
  END IF;
  INSERT INTO incoming_material_test_ids(key, id)
  VALUES ('spec_v3', (v_changed->'spec'->>'id')::uuid);

  v_replay := public.wos_v1_manufacturing_spec_save(
    v_variant,
    2,
    true,
    v_spec.product_material,
    v_spec.surface_treatment,
    v_spec.pattern_scope,
    v_spec.seam_tolerance,
    v_spec.position_reference,
    v_spec.customer_acceptance_standard,
    v_spec.packaging_method || ' - long-term V3',
    v_spec.carton_quantity,
    v_spec.label_marking_rule,
    v_spec.material_notes,
    v_spec.film_spec_notes,
    v_spec.fixture_notes,
    'Explicit long-term packaging standard update',
    '58000000-0000-4000-8000-000000000002'
  );
  IF v_replay->>'status' <> 'REPLAYED' THEN
    RAISE EXCEPTION 'SPEC_IDEMPOTENCY_REPLAY_FAILED';
  END IF;
END;
$spec$;

DO $create$
DECLARE
  v_request uuid := '58100000-0000-4000-8000-000000000001';
  v_payload jsonb;
  v_created jsonb;
  v_replay jsonb;
  v_digest_before text;
  v_digest_after text;
  v_incoming integer;
BEGIN
  v_payload := jsonb_build_object(
    'customerId', '30000000-0000-4000-8000-000000000001',
    'customerNameSnapshot', 'Synthetic Customer A',
    'manufacturingProjectId',
      (SELECT id FROM incoming_material_test_ids WHERE key = 'project'),
    'manufacturingVariantId',
      (SELECT id FROM incoming_material_test_ids WHERE key = 'variant'),
    'manufacturingSpecRevisionId',
      (SELECT id FROM incoming_material_test_ids WHERE key = 'spec_v3'),
    'projectNameSnapshot', '牙刷 TB315',
    'productName', '海绵宝宝',
    'priority', 'MEDIUM',
    'isUrgent', false,
    'requestedQuantity', 120,
    'incomingMaterialQuantity', 123,
    'incomingMaterialArrivalDate', '2026-12-03',
    'incomingMaterialArrivalStatus', 'EXPECTED',
    'filmQuantity', 8.5,
    'filmQuantityUnit', 'METER',
    'filmArrivalDate', '2026-12-04',
    'filmArrivalStatus', 'EXPECTED',
    'fixtureArrivalStatus', 'ARRIVED',
    'rollerRequired', false,
    'currentBatchQuantity', 70,
    'plannedShipDate', '2026-12-10',
    'splitDelivery', true,
    'followUpBatches', jsonb_build_array(
      jsonb_build_object('quantity', 20, 'plannedShipDate', '2026-12-20'),
      jsonb_build_object('quantity', 30, 'plannedShipDate', '2026-12-30')
    ),
    'productMaterial', 'Food-grade PP',
    'surfaceTreatment', 'Matte',
    'patternScope', 'Full wrap',
    'positionReference', '10 mm below rim',
    'customerAcceptanceStandard', 'Synthetic acceptance V3',
    'packagingMethod', 'OPP bag + reinforced carton - long-term V3',
    'cartonQuantity', 60,
    'labelMarkingRule', 'Synthetic label rule V2'
  );

  v_created := public.wos_create_production_order(v_request, v_payload);
  IF v_created->>'status' <> 'CREATED'
    OR (v_created->>'incomingMaterialQuantity')::integer <> 123
  THEN
    RAISE EXCEPTION 'ORDER_INCOMING_CREATE_FAILED';
  END IF;
  INSERT INTO incoming_material_test_ids(key, id)
  VALUES ('order', (v_created->>'orderId')::uuid);
  SELECT incoming_material_quantity INTO v_incoming
  FROM public.wos_production_orders
  WHERE id = (v_created->>'orderId')::uuid;
  IF v_incoming <> 123 THEN
    RAISE EXCEPTION 'INCOMING_MATERIAL_NOT_PERSISTED';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.wos_production_orders production_order
    WHERE production_order.id = (v_created->>'orderId')::uuid
      AND production_order.incoming_material_arrival_date = '2026-12-03'
      AND production_order.incoming_material_arrival_status = 'EXPECTED'
      AND production_order.film_quantity = 8.5
      AND production_order.film_quantity_unit = 'METER'
      AND production_order.film_arrival_date = '2026-12-04'
      AND production_order.fixture_arrival_status = 'ARRIVED'
      AND production_order.roller_required = false
      AND production_order.current_batch_quantity = 70
      AND production_order.split_delivery = true
  ) THEN
    RAISE EXCEPTION 'V1_1_MATERIAL_OR_BATCH_HEADER_MISSING';
  END IF;
  IF (
    SELECT count(*)
    FROM public.wos_production_order_batches batch
    WHERE batch.order_id = (v_created->>'orderId')::uuid
      AND batch.version_label = 'V1'
  ) <> 3 OR NOT EXISTS (
    SELECT 1
    FROM public.wos_production_order_batches batch
    WHERE batch.order_id = (v_created->>'orderId')::uuid
      AND batch.batch_number = 1
      AND batch.batch_quantity = 70
  ) THEN
    RAISE EXCEPTION 'V1_1_DELIVERY_BATCH_PLAN_INVALID';
  END IF;

  BEGIN
    PERFORM public.wos_create_production_order(
      '58100000-0000-4000-8000-000000000002',
      v_payload - 'incomingMaterialQuantity'
    );
    RAISE EXCEPTION 'MISSING_INCOMING_MATERIAL_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_create_production_order(
      '58100000-0000-4000-8000-000000000004',
      v_payload || '{"incomingMaterialQuantity":null}'::jsonb
    );
    RAISE EXCEPTION 'NULL_INCOMING_MATERIAL_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_create_production_order(
      '58100000-0000-4000-8000-000000000005',
      v_payload - 'incomingMaterialArrivalDate'
    );
    RAISE EXCEPTION 'MISSING_INCOMING_DATE_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_create_production_order(
      '58100000-0000-4000-8000-000000000006',
      v_payload - 'filmQuantity'
    );
    RAISE EXCEPTION 'MISSING_FILM_QUANTITY_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_create_production_order(
      '58100000-0000-4000-8000-000000000007',
      v_payload - 'fixtureArrivalStatus'
    );
    RAISE EXCEPTION 'MISSING_FIXTURE_STATUS_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_create_production_order(
      '58100000-0000-4000-8000-000000000003',
      v_payload || '{"incomingMaterialQuantity":124,"currentBatchQuantity":119}'::jsonb
    );
    RAISE EXCEPTION 'BATCH_MISMATCH_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_create_production_order(
      v_request,
      v_payload || '{"incomingMaterialQuantity":124}'::jsonb
    );
    RAISE EXCEPTION 'IDEMPOTENCY_INCOMING_MISMATCH_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '23505' THEN NULL;
  END;

  UPDATE public.wos_production_orders
  SET workflow_status = 'NEEDS_INFORMATION',
      version = 5,
      version_label = 'V1'
  WHERE id = (v_created->>'orderId')::uuid;
  INSERT INTO public.wos_blockers(
    organization_id, entity_type, entity_id, blocker_code,
    blocker_category, description, status, opened_by_profile_id
  ) VALUES (
    '10000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    (v_created->>'orderId')::uuid,
    'P2_DOCUMENTS_INCOMPLETE',
    'DOCUMENT',
    'Synthetic incoming-material correction',
    'OPEN',
    '20000000-0000-4000-8000-000000000002'
  );
  v_digest_before := public.wos_v1_m2_spec_digest(
    (v_created->>'orderId')::uuid
  );
  v_replay := public.wos_office_save_correction(
    (v_created->>'orderId')::uuid,
    5,
    '58200000-0000-4000-8000-000000000001',
    jsonb_build_object(
      'incomingMaterialQuantity', 100,
      'filmQuantity', 9.0,
      'splitDelivery', true,
      'currentBatchQuantity', 70,
      'followUpBatches', jsonb_build_array(
        jsonb_build_object('quantity', 25, 'plannedShipDate', '2026-12-18'),
        jsonb_build_object('quantity', 25, 'plannedShipDate', '2026-12-28')
      )
    ),
    'Customer confirms the incoming quantity is below the order quantity',
    false
  );
  IF v_replay->>'status' <> 'SAVED'
    OR v_replay->>'versionLabel' <> 'V2'
    OR (v_replay->>'incomingMaterialQuantity')::integer <> 100
  THEN
    RAISE EXCEPTION 'INCOMING_CORRECTION_VERSION_FAILED';
  END IF;
  IF (
    SELECT count(*)
    FROM public.wos_production_order_batches batch
    WHERE batch.order_id = (v_created->>'orderId')::uuid
      AND batch.version_label = 'V2'
  ) <> 3 OR NOT EXISTS (
    SELECT 1
    FROM public.wos_production_order_batches batch
    WHERE batch.order_id = (v_created->>'orderId')::uuid
      AND batch.version_label = 'V2'
      AND batch.batch_number = 1
      AND batch.batch_quantity = 70
  ) THEN
    RAISE EXCEPTION 'INCOMING_CORRECTION_BATCH_PLAN_FAILED';
  END IF;
  v_digest_after := public.wos_v1_m2_spec_digest(
    (v_created->>'orderId')::uuid
  );
  IF v_digest_before = v_digest_after THEN
    RAISE EXCEPTION 'M2_DIGEST_IGNORED_INCOMING_MATERIAL';
  END IF;

  v_replay := public.wos_office_save_correction(
    (v_created->>'orderId')::uuid,
    6,
    '58200000-0000-4000-8000-000000000002',
    jsonb_build_object('incomingMaterialQuantity', 100),
    'No-change incoming material correction must remain stable',
    false
  );
  IF v_replay->>'status' <> 'NO_CHANGE'
    OR (v_replay->>'version')::integer <> 6
  THEN
    RAISE EXCEPTION 'INCOMING_NO_CHANGE_VERSIONED';
  END IF;

  v_replay := public.wos_office_save_correction(
    (v_created->>'orderId')::uuid,
    6,
    '58200000-0000-4000-8000-000000000002',
    jsonb_build_object('incomingMaterialQuantity', 100),
    'No-change incoming material correction must remain stable',
    false
  );
  IF v_replay->>'status' <> 'REPLAYED' THEN
    RAISE EXCEPTION 'OFFICE_NO_CHANGE_IDEMPOTENCY_REPLAY_FAILED';
  END IF;
  BEGIN
    PERFORM public.wos_office_save_correction(
      (v_created->>'orderId')::uuid,
      6,
      '58200000-0000-4000-8000-000000000002',
      jsonb_build_object('packagingMethod', 'Different payload'),
      'No-change incoming material correction must remain stable',
      false
    );
    RAISE EXCEPTION 'OFFICE_NO_CHANGE_IDEMPOTENCY_CONFLICT_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '23505' THEN NULL;
  END;

  BEGIN
    PERFORM public.wos_office_save_correction(
      (v_created->>'orderId')::uuid,
      6,
      '58200000-0000-4000-8000-000000000003',
      '{"incomingMaterialQuantity":null}'::jsonb,
      'Null incoming material correction must be rejected',
      false
    );
    RAISE EXCEPTION 'NULL_INCOMING_CORRECTION_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  IF public.wos_v1_manufacturing_order_get(
    (v_created->>'orderId')::uuid
  )->'order'->>'incomingMaterialQuantity' <> '100'
  THEN
    RAISE EXCEPTION 'ORDER_DETAIL_INCOMING_MISSING';
  END IF;
  IF jsonb_array_length(public.wos_v1_manufacturing_order_get(
    (v_created->>'orderId')::uuid
  )->'order'->'deliveryBatches') <> 3
  THEN
    RAISE EXCEPTION 'ORDER_DETAIL_DELIVERY_BATCHES_MISSING';
  END IF;
  IF public.wos_v1_manufacturing_project_get(
    (SELECT id FROM incoming_material_test_ids WHERE key = 'project')
  )->'recentOrders'->0->>'incomingMaterialQuantity' <> '100'
  THEN
    RAISE EXCEPTION 'PROJECT_DETAIL_INCOMING_MISSING';
  END IF;

  UPDATE public.wos_production_orders
  SET incoming_material_quantity = NULL
  WHERE id = (v_created->>'orderId')::uuid;
  IF public.wos_v1_manufacturing_order_get(
    (v_created->>'orderId')::uuid
  ) IS NULL
    OR public.wos_v1_manufacturing_order_get(
      (v_created->>'orderId')::uuid
    )->'order'->'incomingMaterialQuantity' <> 'null'::jsonb
  THEN
    RAISE EXCEPTION 'LEGACY_NULL_INCOMING_DETAIL_FAILED';
  END IF;
  v_digest_after := public.wos_v1_m2_spec_digest(
    (v_created->>'orderId')::uuid
  );
  IF v_digest_after IS NULL THEN
    RAISE EXCEPTION 'LEGACY_NULL_INCOMING_DIGEST_FAILED';
  END IF;
  UPDATE public.wos_production_orders
  SET incoming_material_quantity = 123
  WHERE id = (v_created->>'orderId')::uuid;

  BEGIN
    UPDATE public.wos_production_orders
    SET incoming_material_quantity = -1
    WHERE id = (v_created->>'orderId')::uuid;
    RAISE EXCEPTION 'NEGATIVE_INCOMING_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;
END;
$create$;

BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000001',
  true
);
SET LOCAL ROLE authenticated;
DO $batch_owner_rls$
DECLARE
  v_count integer;
BEGIN
  SELECT count(*) INTO v_count
  FROM public.wos_production_order_batches
  WHERE order_id = (
    SELECT id FROM incoming_material_test_ids WHERE key = 'order'
  );
  IF v_count <> 6 THEN
    RAISE EXCEPTION 'SALES_OWN_ORDER_BATCHES_NOT_READABLE';
  END IF;
END;
$batch_owner_rls$;
ROLLBACK;

BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000006',
  true
);
SET LOCAL ROLE authenticated;
DO $batch_foreign_sales_rls$
DECLARE
  v_count integer;
BEGIN
  SELECT count(*) INTO v_count
  FROM public.wos_production_order_batches
  WHERE order_id = (
    SELECT id FROM incoming_material_test_ids WHERE key = 'order'
  );
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'SALES_CAN_READ_FOREIGN_ORDER_BATCHES';
  END IF;
END;
$batch_foreign_sales_rls$;
ROLLBACK;

BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000002',
  true
);
SET LOCAL ROLE authenticated;
DO $batch_operator_rls$
DECLARE
  v_count integer;
BEGIN
  SELECT count(*) INTO v_count
  FROM public.wos_production_order_batches
  WHERE order_id = (
    SELECT id FROM incoming_material_test_ids WHERE key = 'order'
  );
  IF v_count <> 6 THEN
    RAISE EXCEPTION 'OPERATOR_BATCHES_NOT_READABLE';
  END IF;
END;
$batch_operator_rls$;
ROLLBACK;

DO $additional_image$
DECLARE
  v_order_id uuid := (SELECT id FROM incoming_material_test_ids WHERE key = 'order');
  v_org_id uuid := '10000000-0000-4000-8000-000000000001';
  v_image_id uuid := '58900000-0000-4000-8000-000000000001';
  v_request_id uuid := '58900000-0000-4000-8000-000000000002';
  v_path text;
  v_registered jsonb;
  v_replayed jsonb;
  v_removed jsonb;
  v_extra_image uuid;
  v_extra_request uuid;
  v_extra_path text;
BEGIN
  SELECT format(
    'organizations/%s/wos/production-order/%s/images/other/versions/V2/%s/source.png',
    v_org_id, v_order_id, v_image_id
  ) INTO v_path;
  INSERT INTO storage.objects (
    id, bucket_id, name, version, updated_at, owner, metadata
  ) VALUES (
    '58900000-0000-4000-8000-000000000003',
    'wos-private', v_path, 'v1', clock_timestamp(),
    '21000000-0000-4000-8000-000000000001',
    jsonb_build_object('mimetype', 'image/png', 'size', 128)
  );
  v_registered := public.wos_v1_register_additional_image(
    v_order_id, v_image_id, v_request_id, v_path,
    'source.png', 'image/png', 128, 'Synthetic additional image'
  );
  IF v_registered->>'status' <> 'CREATED'
    OR v_registered->>'category' <> 'OTHER'
    OR NOT EXISTS (
      SELECT 1 FROM public.wos_reference_images image
      WHERE image.id = v_image_id
        AND image.entity_id = v_order_id
        AND image.category = 'OTHER'
        AND image.version_label = 'V2'
        AND image.image_status = 'READY'
        AND image.caption = 'Synthetic additional image'
    )
  THEN
    RAISE EXCEPTION 'ADDITIONAL_IMAGE_REGISTER_FAILED';
  END IF;
  v_replayed := public.wos_v1_register_additional_image(
    v_order_id, v_image_id, v_request_id, v_path,
    'source.png', 'image/png', 128, 'Synthetic additional image'
  );
  IF v_replayed->>'status' <> 'REPLAYED' THEN
    RAISE EXCEPTION 'ADDITIONAL_IMAGE_IDEMPOTENCY_REPLAY_FAILED';
  END IF;
  BEGIN
    PERFORM public.wos_v1_register_additional_image(
      v_order_id,
      '58900000-0000-4000-8000-000000000005',
      v_request_id,
      v_path,
      'source.png',
      'image/png',
      128,
      'Synthetic additional image'
    );
    RAISE EXCEPTION 'ADDITIONAL_IMAGE_IDEMPOTENCY_CONFLICT_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '23505' THEN NULL;
  END;
  v_removed := public.wos_v1_remove_draft_image(
    v_order_id, v_image_id,
    '58900000-0000-4000-8000-000000000004'
  );
  IF v_removed->>'status' <> 'REMOVED'
    OR v_removed->>'storagePath' <> v_path
    OR NOT EXISTS (
      SELECT 1 FROM public.wos_reference_images image
      WHERE image.id = v_image_id
        AND image.image_status = 'ARCHIVED'
        AND image.superseded_at IS NOT NULL
    )
  THEN
    RAISE EXCEPTION 'ADDITIONAL_IMAGE_REMOVE_FAILED';
  END IF;
  v_replayed := public.wos_v1_remove_draft_image(
    v_order_id, v_image_id,
    '58900000-0000-4000-8000-000000000004'
  );
  IF v_replayed->>'status' <> 'REPLAYED' THEN
    RAISE EXCEPTION 'ADDITIONAL_IMAGE_REMOVE_REPLAY_FAILED';
  END IF;
  BEGIN
    PERFORM public.wos_v1_remove_draft_image(
      v_order_id,
      '58900000-0000-4000-8000-000000000005',
      '58900000-0000-4000-8000-000000000004'
    );
    RAISE EXCEPTION 'ADDITIONAL_IMAGE_REMOVE_IDEMPOTENCY_CONFLICT_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '23505' THEN NULL;
  END;

  FOR i IN 1..12 LOOP
    v_extra_image := format(
      '58910000-0000-4000-8000-%s', lpad(i::text, 12, '0')
    )::uuid;
    v_extra_request := format(
      '58920000-0000-4000-8000-%s', lpad(i::text, 12, '0')
    )::uuid;
    v_extra_path := format(
      'organizations/%s/wos/production-order/%s/images/other/versions/V2/%s/source.png',
      v_org_id, v_order_id, v_extra_image
    );
    INSERT INTO storage.objects (
      id, bucket_id, name, version, updated_at, owner, metadata
    ) VALUES (
      format('58930000-0000-4000-8000-%s', lpad(i::text, 12, '0'))::uuid,
      'wos-private', v_extra_path, 'v1', clock_timestamp(),
      '21000000-0000-4000-8000-000000000001',
      jsonb_build_object('mimetype', 'image/png', 'size', 128)
    );
    PERFORM public.wos_v1_register_additional_image(
      v_order_id, v_extra_image, v_extra_request, v_extra_path,
      'source.png', 'image/png', 128, 'Synthetic additional image ' || i::text
    );
  END LOOP;
  BEGIN
    v_extra_image := '58910000-0000-4000-8000-000000000013';
    v_extra_request := '58920000-0000-4000-8000-000000000013';
    v_extra_path := format(
      'organizations/%s/wos/production-order/%s/images/other/versions/V2/%s/source.png',
      v_org_id, v_order_id, v_extra_image
    );
    INSERT INTO storage.objects (
      id, bucket_id, name, version, updated_at, owner, metadata
    ) VALUES (
      '58930000-0000-4000-8000-000000000013',
      'wos-private', v_extra_path, 'v1', clock_timestamp(),
      '21000000-0000-4000-8000-000000000001',
      jsonb_build_object('mimetype', 'image/png', 'size', 128)
    );
    PERFORM public.wos_v1_register_additional_image(
      v_order_id, v_extra_image, v_extra_request, v_extra_path,
      'source.png', 'image/png', 128, 'Synthetic additional image 13'
    );
    RAISE EXCEPTION 'ADDITIONAL_IMAGE_LIMIT_NOT_ENFORCED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;
END;
$additional_image$;

BEGIN;

DO $direct_insert_guard$
BEGIN
  BEGIN
    INSERT INTO public.wos_production_orders (
      organization_id, customer_id, customer_name_snapshot,
      project_name_snapshot, order_number, product_name,
      sales_owner_profile_id, project_owner_profile_id, priority,
      is_urgent, version_label, workflow_status, requested_quantity,
      incoming_material_quantity, current_batch_quantity, split_delivery,
      product_material, created_by_profile_id
    )
    SELECT organization_id, customer_id, customer_name_snapshot,
      project_name_snapshot, 'NULL-INCOMING-GUARD',
      product_name, sales_owner_profile_id, project_owner_profile_id,
      priority, false, 'V1', 'DRAFT', requested_quantity,
      NULL, requested_quantity, false, product_material,
      created_by_profile_id
    FROM public.wos_production_orders
    WHERE id = (SELECT id FROM incoming_material_test_ids WHERE key = 'order');
    RAISE EXCEPTION 'DIRECT_NULL_INCOMING_INSERT_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    IF SQLERRM <> 'INCOMING_MATERIAL_QUANTITY_REQUIRED' THEN
      RAISE;
    END IF;
  END;

  BEGIN
    INSERT INTO public.wos_production_orders (
      organization_id, customer_id, customer_name_snapshot,
      project_name_snapshot, order_number, product_name,
      sales_owner_profile_id, project_owner_profile_id, priority,
      is_urgent, version_label, workflow_status, requested_quantity,
      incoming_material_quantity, current_batch_quantity, split_delivery,
      product_material, created_by_profile_id
    )
    SELECT organization_id, customer_id, customer_name_snapshot,
      project_name_snapshot, 'MISMATCH-BATCH-GUARD',
      product_name, sales_owner_profile_id, project_owner_profile_id,
      priority, false, 'V1', 'DRAFT', requested_quantity,
      requested_quantity + 1, requested_quantity - 1, false,
      product_material, created_by_profile_id
    FROM public.wos_production_orders
    WHERE id = (SELECT id FROM incoming_material_test_ids WHERE key = 'order');
    RAISE EXCEPTION 'DIRECT_BATCH_MISMATCH_INSERT_ACCEPTED';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    IF SQLERRM <> 'SINGLE_BATCH_MUST_EQUAL_ORDER_QUANTITY' THEN
      RAISE;
    END IF;
  END;
END;
$direct_insert_guard$;
COMMIT;
