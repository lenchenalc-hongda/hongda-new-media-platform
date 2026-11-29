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
    'currentBatchQuantity', 120,
    'plannedShipDate', '2026-12-31',
    'productMaterial', 'Food-grade PP',
    'surfaceTreatment', 'Matte',
    'patternScope', 'Full wrap',
    'seamTolerance', '0.8 mm',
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
    jsonb_build_object('incomingMaterialQuantity', 100),
    'Customer confirms the incoming quantity is below the order quantity',
    false
  );
  IF v_replay->>'status' <> 'SAVED'
    OR v_replay->>'versionLabel' <> 'V2'
    OR (v_replay->>'incomingMaterialQuantity')::integer <> 100
  THEN
    RAISE EXCEPTION 'INCOMING_CORRECTION_VERSION_FAILED';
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
