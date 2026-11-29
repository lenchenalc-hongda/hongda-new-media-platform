\set ON_ERROR_STOP on

-- Synthetic identities and records only. This file runs only in disposable PG17.
INSERT INTO public.organizations (id, name)
VALUES
  ('10000000-0000-4000-8000-000000000001', 'Synthetic Org A'),
  ('10000000-0000-4000-8000-000000000002', 'Synthetic Org B');

INSERT INTO auth.users (id, email)
VALUES
  ('21000000-0000-4000-8000-000000000001', 'sales@example.test'),
  ('21000000-0000-4000-8000-000000000002', 'operator@example.test'),
  ('21000000-0000-4000-8000-000000000003', 'viewer@example.test'),
  ('21000000-0000-4000-8000-000000000004', 'admin@example.test'),
  ('21000000-0000-4000-8000-000000000005', 'other-admin@example.test'),
  ('21000000-0000-4000-8000-000000000006', 'sales-two@example.test');

INSERT INTO public.profiles (id, user_id, org_id, full_name, email, role, is_active)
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
    'Synthetic Admin',
    'admin@example.test',
    'admin',
    true
  ),
  (
    '20000000-0000-4000-8000-000000000005',
    '21000000-0000-4000-8000-000000000005',
    '10000000-0000-4000-8000-000000000002',
    'Other Org Admin',
    'other-admin@example.test',
    'admin',
    true
  ),
  (
    '20000000-0000-4000-8000-000000000006',
    '21000000-0000-4000-8000-000000000006',
    '10000000-0000-4000-8000-000000000001',
    'Synthetic Sales Two',
    'sales-two@example.test',
    'sales',
    true
  );

INSERT INTO public.cpc_customer_references (
  id, org_id, reference_kind, provisional_source_reference,
  display_name_snapshot, status, created_by_profile_id
)
VALUES
  (
    '30000000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000001',
    'provisional',
    'SYNTHETIC-CUSTOMER-A',
    'Synthetic Customer A',
    'pending_review',
    '20000000-0000-4000-8000-000000000001'
  ),
  (
    '30000000-0000-4000-8000-000000000002',
    '10000000-0000-4000-8000-000000000001',
    'provisional',
    'SYNTHETIC-CUSTOMER-B',
    'Synthetic Customer B',
    'pending_review',
    '20000000-0000-4000-8000-000000000001'
  );

INSERT INTO public.cpc_projects (
  id, org_id, customer_reference_id, title, objective_summary,
  project_type, owner_profile_id, status, stage, waiting_on, next_check_at,
  priority, created_by_profile_id
)
VALUES (
  '31000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001',
  'Synthetic Legacy CPC Project',
  'Legacy compatibility only',
  'other',
  '20000000-0000-4000-8000-000000000001',
  'active',
  'in_progress',
  'customer',
  clock_timestamp() + interval '1 day',
  'medium',
  '20000000-0000-4000-8000-000000000001'
),
(
  '31000000-0000-4000-8000-000000000002',
  '10000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001',
  'Synthetic CPC Access Project for Sales Two',
  'Customer access only; never used as a WOS project',
  'other',
  '20000000-0000-4000-8000-000000000006',
  'active',
  'in_progress',
  'customer',
  clock_timestamp() + interval '1 day',
  'medium',
  '20000000-0000-4000-8000-000000000006'
);

SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000004',
  false
);
SELECT set_config('request.jwt.claim.role', 'authenticated', false);

CREATE TEMP TABLE wos_manufacturing_test_ids (
  key text PRIMARY KEY,
  id uuid NOT NULL
) ON COMMIT PRESERVE ROWS;

INSERT INTO wos_manufacturing_test_ids (key, id)
SELECT
  'project_a',
  (
    public.wos_v1_manufacturing_project_save(
      NULL,
      '30000000-0000-4000-8000-000000000001',
      '牙刷 TB315',
      'TB315',
      '热转印',
      '20000000-0000-4000-8000-000000000001',
      'CONFIRMED',
      'Synthetic project A',
      'MANUAL',
      NULL,
      'VERIFIED',
      0,
      'Create confirmed synthetic project A',
      '40000000-0000-4000-8000-000000000001'
    )->'project'->>'id'
  )::uuid;

INSERT INTO wos_manufacturing_test_ids (key, id)
SELECT
  'project_b',
  (
    public.wos_v1_manufacturing_project_save(
      NULL,
      '30000000-0000-4000-8000-000000000002',
      '牙刷 TB315',
      'TB315-B',
      '热转印',
      '20000000-0000-4000-8000-000000000001',
      'CONFIRMED',
      'Same name under another customer',
      'LEGACY_PRODUCTION_RECORD',
      'SYNTHETIC-LEGACY-ROW-2',
      'VERIFIED',
      0,
      'Create same-name project for another customer',
      '40000000-0000-4000-8000-000000000002'
    )->'project'->>'id'
  )::uuid;

INSERT INTO wos_manufacturing_test_ids (key, id)
SELECT
  'variant_spongebob',
  (
    public.wos_v1_manufacturing_variant_save(
      NULL,
      (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_a'),
      '海绵宝宝',
      'SB-001',
      'CONFIRMED',
      0,
      'Create confirmed synthetic variant',
      '40000000-0000-4000-8000-000000000003'
    )->'variant'->>'id'
  )::uuid;

INSERT INTO wos_manufacturing_test_ids (key, id)
SELECT
  'variant_patrick',
  (
    public.wos_v1_manufacturing_variant_save(
      NULL,
      (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_a'),
      '派大星',
      'PDX-001',
      'CONFIRMED',
      0,
      'Create second independent variant',
      '40000000-0000-4000-8000-000000000004'
    )->'variant'->>'id'
  )::uuid;

INSERT INTO wos_manufacturing_test_ids (key, id)
SELECT
  'spec_spongebob_v1',
  (
    public.wos_v1_manufacturing_spec_save(
      (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'variant_spongebob'),
      0,
      true,
      'Food-grade PP',
      'Matte',
      'Full wrap',
      '1 mm',
      '12 mm below rim',
      'Synthetic acceptance V1',
      'OPP bag + carton',
      48,
      'Synthetic label rule',
      'Film width 420 mm',
      'Film width 420 mm',
      'Fixture A',
      'Confirm synthetic SpongeBob V1',
      '40000000-0000-4000-8000-000000000005'
    )->'spec'->>'id'
  )::uuid;

INSERT INTO wos_manufacturing_test_ids (key, id)
SELECT
  'spec_patrick_v1',
  (
    public.wos_v1_manufacturing_spec_save(
      (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'variant_patrick'),
      0,
      true,
      'Food-grade PP',
      'Gloss',
      'Front panel',
      '1.2 mm',
      '18 mm below rim',
      'Synthetic acceptance Patrick V1',
      'Individual sleeve',
      24,
      'Synthetic Patrick label',
      'Material batch note',
      'Film width 360 mm',
      'Fixture B',
      'Confirm synthetic Patrick V1',
      '40000000-0000-4000-8000-000000000006'
    )->'spec'->>'id'
  )::uuid;

INSERT INTO wos_manufacturing_test_ids (key, id)
SELECT
  'spec_spongebob_v2',
  (
    public.wos_v1_manufacturing_spec_save(
      (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'variant_spongebob'),
      1,
      true,
      'Food-grade PP',
      'Matte',
      'Full wrap',
      '0.8 mm',
      '10 mm below rim',
      'Synthetic acceptance V2',
      'OPP bag + reinforced carton',
      60,
      'Synthetic label rule V2',
      'Material batch traceability required',
      'Film width 430 mm',
      'Fixture A2',
      'Confirm synthetic SpongeBob V2',
      '40000000-0000-4000-8000-000000000007'
    )->'spec'->>'id'
  )::uuid;

DO $assert_archive$
DECLARE
  v_project_a uuid := (
    SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_a'
  );
  v_project_b uuid := (
    SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_b'
  );
  v_spec_v1 uuid := (
    SELECT id FROM wos_manufacturing_test_ids WHERE key = 'spec_spongebob_v1'
  );
  v_spec_v2 uuid := (
    SELECT id FROM wos_manufacturing_test_ids WHERE key = 'spec_spongebob_v2'
  );
  v_variant_spongebob uuid := (
    SELECT id FROM wos_manufacturing_test_ids WHERE key = 'variant_spongebob'
  );
  v_variant_patrick uuid := (
    SELECT id FROM wos_manufacturing_test_ids WHERE key = 'variant_patrick'
  );
  v_patrick_spec uuid := (
    SELECT id FROM wos_manufacturing_test_ids WHERE key = 'spec_patrick_v1'
  );
  v_project_a_name text;
  v_project_b_name text;
  v_current_spec uuid;
  v_patrick_material text;
  v_v1_status text;
BEGIN
  IF v_project_a = v_project_b THEN
    RAISE EXCEPTION 'SYNTHETIC_SAME_NAME_PROJECT_REUSED_ID';
  END IF;
  SELECT project_name INTO v_project_a_name
  FROM public.wos_manufacturing_projects WHERE id = v_project_a;
  SELECT project_name INTO v_project_b_name
  FROM public.wos_manufacturing_projects WHERE id = v_project_b;
  IF v_project_a_name IS DISTINCT FROM v_project_b_name THEN
    RAISE EXCEPTION 'SYNTHETIC_SAME_NAME_PROJECT_TEST_INVALID';
  END IF;
  SELECT current_spec_revision_id INTO v_current_spec
  FROM public.wos_manufacturing_product_variants
  WHERE id = v_variant_spongebob;
  IF v_current_spec IS DISTINCT FROM v_spec_v2 THEN
    RAISE EXCEPTION 'CONFIRMED_SPEC_CURRENT_POINTER_INVALID';
  END IF;
  SELECT status INTO v_v1_status
  FROM public.wos_manufacturing_spec_revisions
  WHERE id = v_spec_v1;
  IF v_v1_status <> 'SUPERSEDED' THEN
    RAISE EXCEPTION 'SUPERSEDED_SPEC_HISTORY_NOT_PRESERVED';
  END IF;
  SELECT current_spec_revision_id INTO v_current_spec
  FROM public.wos_manufacturing_product_variants
  WHERE id = v_variant_patrick;
  IF v_current_spec IS DISTINCT FROM v_patrick_spec THEN
    RAISE EXCEPTION 'VARIANT_SPEC_ISOLATION_FAILED';
  END IF;
  SELECT product_material INTO v_patrick_material
  FROM public.wos_manufacturing_spec_revisions
  WHERE id = v_patrick_spec;
  IF v_patrick_material <> 'Food-grade PP' THEN
    RAISE EXCEPTION 'VARIANT_SPEC_CONTENT_CHANGED';
  END IF;
END;
$assert_archive$;

INSERT INTO wos_manufacturing_test_ids (key, id)
SELECT
  'order_manufacturing',
  (
    public.wos_create_production_order(
      '50000000-0000-4000-8000-000000000001',
      jsonb_build_object(
        'orderNumber', 'WOS-MFG-PG17-001',
        'customerId', '30000000-0000-4000-8000-000000000001',
        'customerNameSnapshot', 'Ignored server-side snapshot',
        'projectNameSnapshot', 'Ignored server-side project snapshot',
        'manufacturingProjectId',
          (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_a'),
        'manufacturingVariantId',
          (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'variant_spongebob'),
        'manufacturingSpecRevisionId',
          (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'spec_spongebob_v2'),
        'productName', '海绵宝宝',
        'priority', 'HIGH',
        'requestedQuantity', 1200,
        'currentBatchQuantity', 600,
        'plannedShipDate', '2026-12-20',
        'productMaterial', 'Food-grade PP',
        'packagingMethod', 'Current order packaging snapshot',
        'cartonQuantity', 60,
        'materialNotes', 'Current order material snapshot',
        'filmSpecNotes', 'Current order film snapshot',
        'fixtureNotes', 'Current order fixture snapshot'
      )
    )->>'orderId'
  )::uuid;

DO $assert_order$
DECLARE
  v_order public.wos_production_orders%ROWTYPE;
  v_replay jsonb;
  v_error text;
BEGIN
  SELECT * INTO v_order
  FROM public.wos_production_orders
  WHERE id = (
    SELECT id FROM wos_manufacturing_test_ids WHERE key = 'order_manufacturing'
  );
  IF v_order.project_id IS NOT NULL
    OR v_order.manufacturing_project_id IS NULL
    OR v_order.manufacturing_variant_id IS NULL
    OR v_order.manufacturing_spec_revision_id IS NULL
    OR v_order.project_name_snapshot <> '牙刷 TB315'
    OR v_order.product_name <> '海绵宝宝'
    OR v_order.packaging_method <> 'Current order packaging snapshot'
    OR v_order.version <> 1
    OR v_order.workflow_status <> 'DRAFT'
  THEN
    RAISE EXCEPTION 'MANUFACTURING_ORDER_SNAPSHOT_INVALID';
  END IF;

  v_replay := public.wos_create_production_order(
    '50000000-0000-4000-8000-000000000001',
    jsonb_build_object(
      'orderNumber', 'WOS-MFG-PG17-001',
      'customerId', '30000000-0000-4000-8000-000000000001',
      'customerNameSnapshot', 'Ignored server-side snapshot',
      'projectNameSnapshot', 'Ignored server-side project snapshot',
      'manufacturingProjectId',
        (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_a'),
      'manufacturingVariantId',
        (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'variant_spongebob'),
      'manufacturingSpecRevisionId',
        (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'spec_spongebob_v2'),
      'productName', '海绵宝宝',
      'priority', 'HIGH',
      'requestedQuantity', 1200,
      'currentBatchQuantity', 600,
      'plannedShipDate', '2026-12-20',
      'productMaterial', 'Food-grade PP',
      'packagingMethod', 'Current order packaging snapshot',
      'cartonQuantity', 60,
      'materialNotes', 'Current order material snapshot',
      'filmSpecNotes', 'Current order film snapshot',
      'fixtureNotes', 'Current order fixture snapshot'
    )
  );
  IF v_replay->>'status' IS DISTINCT FROM 'REPLAYED'
    OR (v_replay->>'orderId')::uuid <> v_order.id
  THEN
    RAISE EXCEPTION 'MANUFACTURING_ORDER_IDEMPOTENT_REPLAY_FAILED';
  END IF;

  BEGIN
    PERFORM public.wos_create_production_order(
      '50000000-0000-4000-8000-000000000001',
      jsonb_build_object(
        'orderNumber', 'WOS-MFG-PG17-CONFLICT',
        'customerId', '30000000-0000-4000-8000-000000000001',
        'manufacturingProjectId',
          (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_a'),
        'manufacturingVariantId',
          (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'variant_spongebob'),
        'manufacturingSpecRevisionId',
          (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'spec_spongebob_v2'),
        'productName', '海绵宝宝',
        'priority', 'HIGH',
        'requestedQuantity', 1200,
        'currentBatchQuantity', 600,
        'productMaterial', 'Food-grade PP'
      )
    );
    RAISE EXCEPTION 'MANUFACTURING_IDEMPOTENCY_CONFLICT_NOT_DETECTED';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    IF v_error NOT IN ('IDEMPOTENCY_CONFLICT', 'MANUFACTURING_IDEMPOTENCY_CONFLICT_NOT_DETECTED') THEN
      RAISE;
    END IF;
    IF v_error = 'MANUFACTURING_IDEMPOTENCY_CONFLICT_NOT_DETECTED' THEN
      RAISE EXCEPTION 'MANUFACTURING_IDEMPOTENCY_CONFLICT_NOT_DETECTED';
    END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_manufacturing_spec_save(
      (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'variant_spongebob'),
      1,
      true,
      'Food-grade PP',
      'Matte',
      'Full wrap',
      '0.8 mm',
      '10 mm below rim',
      'Stale CAS write',
      'Packaging',
      60,
      'Label',
      NULL,
      NULL,
      NULL,
      'Synthetic stale revision attempt',
      '50000000-0000-4000-8000-000000000002'
    );
    RAISE EXCEPTION 'STALE_MANUFACTURING_SPEC_CAS_NOT_DETECTED';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    IF v_error NOT IN (
      'MANUFACTURING_SPEC_REVISION_CONFLICT',
      'STALE_MANUFACTURING_SPEC_CAS_NOT_DETECTED'
    ) THEN
      RAISE;
    END IF;
    IF v_error = 'STALE_MANUFACTURING_SPEC_CAS_NOT_DETECTED' THEN
      RAISE EXCEPTION 'STALE_MANUFACTURING_SPEC_CAS_NOT_DETECTED';
    END IF;
  END;

  BEGIN
    PERFORM public.wos_create_production_order(
      '50000000-0000-4000-8000-000000000003',
      jsonb_build_object(
        'orderNumber', 'WOS-MFG-PG17-CROSS-CUSTOMER',
        'customerId', '30000000-0000-4000-8000-000000000002',
        'manufacturingProjectId',
          (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_a'),
        'manufacturingVariantId',
          (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'variant_spongebob'),
        'manufacturingSpecRevisionId',
          (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'spec_spongebob_v2'),
        'productName', '海绵宝宝',
        'priority', 'HIGH',
        'requestedQuantity', 10,
        'currentBatchQuantity', 10,
        'productMaterial', 'Food-grade PP'
      )
    );
    RAISE EXCEPTION 'CROSS_CUSTOMER_MANUFACTURING_LINK_NOT_DETECTED';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    IF v_error NOT IN (
      'MANUFACTURING_PROJECT_LINK_DENIED',
      'CROSS_CUSTOMER_MANUFACTURING_LINK_NOT_DETECTED'
    ) THEN
      RAISE;
    END IF;
    IF v_error = 'CROSS_CUSTOMER_MANUFACTURING_LINK_NOT_DETECTED' THEN
      RAISE EXCEPTION 'CROSS_CUSTOMER_MANUFACTURING_LINK_NOT_DETECTED';
    END IF;
  END;
END;
$assert_order$;

INSERT INTO wos_manufacturing_test_ids (key, id)
SELECT
  'order_legacy',
  (
    public.wos_create_production_order(
      '50000000-0000-4000-8000-000000000004',
      jsonb_build_object(
        'orderNumber', 'WOS-LEGACY-PG17-001',
        'customerId', '30000000-0000-4000-8000-000000000001',
        'projectId', '31000000-0000-4000-8000-000000000001',
        'projectNameSnapshot', 'Ignored',
        'productName', 'Legacy product',
        'priority', 'MEDIUM',
        'requestedQuantity', 20,
        'currentBatchQuantity', 20,
        'productMaterial', 'Legacy material'
      )
    )->>'orderId'
  )::uuid;

DO $assert_legacy$
DECLARE
  v_legacy public.wos_production_orders%ROWTYPE;
BEGIN
  SELECT * INTO v_legacy
  FROM public.wos_production_orders
  WHERE id = (
    SELECT id FROM wos_manufacturing_test_ids WHERE key = 'order_legacy'
  );
  IF v_legacy.project_id IS DISTINCT FROM
      '31000000-0000-4000-8000-000000000001'::uuid
    OR v_legacy.manufacturing_project_id IS NOT NULL
    OR v_legacy.manufacturing_variant_id IS NOT NULL
    OR v_legacy.project_name_snapshot <> 'Synthetic Legacy CPC Project'
  THEN
    RAISE EXCEPTION 'LEGACY_CPC_ORDER_COMPATIBILITY_FAILED';
  END IF;
END;
$assert_legacy$;

SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000001',
  false
);
INSERT INTO wos_manufacturing_test_ids (key, id)
SELECT
  'sales_project',
  (
    public.wos_v1_manufacturing_project_save(
      NULL,
      '30000000-0000-4000-8000-000000000001',
      '业务员维护项目',
      'SALES-001',
      NULL,
      NULL,
      'CONFIRMED',
      'Created by the sales owner',
      'MANUAL',
      NULL,
      'VERIFIED',
      0,
      'Sales owner creates an authorized customer archive',
      '40000000-0000-4000-8000-000000000008'
    )->'project'->>'id'
  )::uuid;

DO $assert_permissions$
DECLARE
  v_error text;
  v_payload jsonb;
  v_count integer;
BEGIN
  v_payload := public.wos_v1_manufacturing_project_get(
    (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_a')
  );
  IF v_payload->>'status' <> 'OK'
    OR jsonb_array_length(v_payload->'variants') <> 2
    OR jsonb_array_length(v_payload->'specRevisions') < 3
    OR jsonb_array_length(v_payload->'recentOrders') <> 1
    OR v_payload->'project'->>'firstOrderAt' IS NULL
    OR v_payload->'project'->>'lastOrderStatus' <> 'DRAFT'
  THEN
    RAISE EXCEPTION 'SALES_MANUFACTURING_READ_INVALID';
  END IF;
  v_payload := public.wos_v1_manufacturing_order_list(
    '30000000-0000-4000-8000-000000000001',
    NULL,
    '牙刷',
    NULL,
    NULL,
    NULL,
    NULL,
    50,
    0
  );
  IF v_payload->>'status' <> 'OK'
    OR (v_payload->>'total')::integer <> 1
    OR jsonb_array_length(v_payload->'orders') <> 1
    OR v_payload->'orders'->0->>'projectName' <> '牙刷 TB315'
    OR v_payload->'orders'->0->>'customerName' <> 'Synthetic Customer A'
    OR v_payload->'orders'->0->>'createdAt' IS NULL
    OR v_payload->'orders'->0 ? 'completedAt'
  THEN
    RAISE EXCEPTION 'MANUFACTURING_ORDER_OVERVIEW_INVALID';
  END IF;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '21000000-0000-4000-8000-000000000006',
    false
  );
  v_payload := public.wos_v1_manufacturing_project_get(
    (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_a')
  );
  IF v_payload->>'status' <> 'OK' THEN
    RAISE EXCEPTION 'SALES_TWO_SHARED_PROJECT_READ_FAILED';
  END IF;
  v_payload := public.wos_create_production_order(
    '50000000-0000-4000-8000-000000000020',
    jsonb_build_object(
      'orderNumber', 'WOS-MFG-PG17-SALES-TWO-001',
      'customerId', '30000000-0000-4000-8000-000000000001',
      'projectNameSnapshot', 'Ignored',
      'manufacturingProjectId',
        (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_a'),
      'manufacturingVariantId',
        (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'variant_spongebob'),
      'manufacturingSpecRevisionId',
        (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'spec_spongebob_v2'),
      'productName', '海绵宝宝',
      'priority', 'MEDIUM',
      'requestedQuantity', 300,
      'currentBatchQuantity', 300,
      'productMaterial', 'Food-grade PP',
      'packagingMethod', 'Sales Two reuses shared template'
    )
  );
  IF v_payload->>'status' <> 'CREATED'
    OR (v_payload->>'orderId') IS NULL
  THEN
    RAISE EXCEPTION 'SALES_TWO_SHARED_PROJECT_ORDER_FAILED';
  END IF;
  v_payload := public.wos_v1_manufacturing_order_get(
    (v_payload->>'orderId')::uuid
  );
  IF v_payload->>'status' <> 'OK'
    OR v_payload->'order'->>'projectName' <> '牙刷 TB315'
    OR v_payload->'order'->>'customerName' <> 'Synthetic Customer A'
    OR v_payload->'order'->>'packagingMethod'
      <> 'Sales Two reuses shared template'
  THEN
    RAISE EXCEPTION 'SALES_TWO_SHARED_ORDER_GET_FAILED';
  END IF;
  v_payload := public.wos_v1_manufacturing_order_list(
    NULL, NULL, 'SALES-TWO', NULL, NULL, NULL, 'Synthetic Sales Two', 50, 0
  );
  IF v_payload->>'status' <> 'OK'
    OR (v_payload->>'total')::integer <> 1
  THEN
    RAISE EXCEPTION 'SALES_TWO_ORDER_OVERVIEW_FILTER_FAILED';
  END IF;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '21000000-0000-4000-8000-000000000002',
    false
  );
  v_payload := public.wos_v1_manufacturing_project_list(
    NULL, '牙刷', 'CONFIRMED', 50, 0
  );
  IF v_payload->>'status' <> 'OK'
    OR (v_payload->>'total')::integer < 2
  THEN
    RAISE EXCEPTION 'OPERATOR_MANUFACTURING_READ_INVALID';
  END IF;
  BEGIN
    PERFORM public.wos_v1_manufacturing_project_save(
      NULL,
      '30000000-0000-4000-8000-000000000001',
      'Operator must not write',
      NULL,
      NULL,
      NULL,
      'DRAFT',
      NULL,
      'MANUAL',
      NULL,
      'VERIFIED',
      0,
      'Operator write must be denied',
      '40000000-0000-4000-8000-000000000009'
    );
    RAISE EXCEPTION 'OPERATOR_MANUFACTURING_WRITE_NOT_DENIED';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    IF v_error NOT IN (
      'MANUFACTURING_PROJECT_WRITE_FORBIDDEN',
      'OPERATOR_MANUFACTURING_WRITE_NOT_DENIED'
    ) THEN
      RAISE;
    END IF;
    IF v_error = 'OPERATOR_MANUFACTURING_WRITE_NOT_DENIED' THEN
      RAISE EXCEPTION 'OPERATOR_MANUFACTURING_WRITE_NOT_DENIED';
    END IF;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '21000000-0000-4000-8000-000000000003',
    false
  );
  BEGIN
    PERFORM public.wos_v1_manufacturing_project_list(
      NULL, NULL, NULL, 50, 0
    );
    RAISE EXCEPTION 'VIEWER_MANUFACTURING_READ_NOT_DENIED';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    IF v_error NOT IN (
      'FORBIDDEN',
      'VIEWER_MANUFACTURING_READ_NOT_DENIED'
    ) THEN
      RAISE;
    END IF;
    IF v_error = 'VIEWER_MANUFACTURING_READ_NOT_DENIED' THEN
      RAISE EXCEPTION 'VIEWER_MANUFACTURING_READ_NOT_DENIED';
    END IF;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '21000000-0000-4000-8000-000000000005',
    false
  );
  BEGIN
    PERFORM public.wos_v1_manufacturing_project_get(
      (SELECT id FROM wos_manufacturing_test_ids WHERE key = 'project_a')
    );
    RAISE EXCEPTION 'CROSS_ORG_MANUFACTURING_READ_NOT_DENIED';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    IF v_error NOT IN (
      'PROJECT_NOT_FOUND',
      'CROSS_ORG_MANUFACTURING_READ_NOT_DENIED'
    ) THEN
      RAISE;
    END IF;
    IF v_error = 'CROSS_ORG_MANUFACTURING_READ_NOT_DENIED' THEN
      RAISE EXCEPTION 'CROSS_ORG_MANUFACTURING_READ_NOT_DENIED';
    END IF;
  END;

  IF has_table_privilege(
    'authenticated',
    'public.wos_manufacturing_projects',
    'SELECT,INSERT,UPDATE,DELETE'
  ) OR has_table_privilege(
    'authenticated',
    'public.wos_manufacturing_product_variants',
    'SELECT,INSERT,UPDATE,DELETE'
  ) OR has_table_privilege(
    'authenticated',
    'public.wos_manufacturing_spec_revisions',
    'SELECT,INSERT,UPDATE,DELETE'
  ) OR has_table_privilege(
    'authenticated',
    'public.wos_manufacturing_project_events',
    'SELECT,INSERT,UPDATE,DELETE'
  ) THEN
    RAISE EXCEPTION 'MANUFACTURING_DIRECT_TABLE_PRIVILEGE_LEAK';
  END IF;
  IF has_function_privilege(
    'anon',
    'public.wos_v1_manufacturing_project_list(uuid,text,text,integer,integer)',
    'EXECUTE'
  ) OR NOT has_function_privilege(
    'authenticated',
    'public.wos_v1_manufacturing_project_list(uuid,text,text,integer,integer)',
    'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'MANUFACTURING_RPC_ACL_INVALID';
  END IF;
  IF has_function_privilege(
    'anon',
    'public.wos_v1_manufacturing_order_list(uuid,uuid,text,text,date,date,text,integer,integer)',
    'EXECUTE'
  ) OR NOT has_function_privilege(
    'authenticated',
    'public.wos_v1_manufacturing_order_list(uuid,uuid,text,text,date,date,text,integer,integer)',
    'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'MANUFACTURING_ORDER_LIST_ACL_INVALID';
  END IF;
  IF has_function_privilege(
    'anon',
    'public.wos_v1_manufacturing_order_get(uuid)',
    'EXECUTE'
  ) OR NOT has_function_privilege(
    'authenticated',
    'public.wos_v1_manufacturing_order_get(uuid)',
    'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'MANUFACTURING_ORDER_GET_ACL_INVALID';
  END IF;

  BEGIN
    UPDATE public.wos_manufacturing_project_events
    SET change_reason = 'tampered'
    WHERE true;
    RAISE EXCEPTION 'MANUFACTURING_EVENT_MUTABLE';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    IF v_error NOT IN (
      'WOS_MANUFACTURING_EVENT_IS_IMMUTABLE',
      'MANUFACTURING_EVENT_MUTABLE'
    ) THEN
      RAISE;
    END IF;
    IF v_error = 'MANUFACTURING_EVENT_MUTABLE' THEN
      RAISE EXCEPTION 'MANUFACTURING_EVENT_MUTABLE';
    END IF;
  END;
END;
$assert_permissions$;

SELECT 'WOS_V1_MANUFACTURING_PROJECTS_CREATE_CONFIRM=PASS' AS evidence;
SELECT 'WOS_V1_MANUFACTURING_VARIANTS_INDEPENDENT_SPECS=PASS' AS evidence;
SELECT 'WOS_V1_MANUFACTURING_SPEC_REVISION_HISTORY=PASS' AS evidence;
SELECT 'WOS_V1_MANUFACTURING_ORDER_WITHOUT_CPC_PROJECT=PASS' AS evidence;
SELECT 'WOS_V1_MANUFACTURING_LEGACY_CPC_ORDER_COMPAT=PASS' AS evidence;
SELECT 'WOS_V1_MANUFACTURING_IDEMPOTENCY_AND_CAS=PASS' AS evidence;
SELECT 'WOS_V1_MANUFACTURING_ROLE_AND_ORG_ISOLATION=PASS' AS evidence;
SELECT 'WOS_V1_MANUFACTURING_EVENT_IMMUTABILITY=PASS' AS evidence;
SELECT 'WOS_V1_MANUFACTURING_DIRECT_TABLE_DENIED=PASS' AS evidence;
SELECT 'WOS_V1_MANUFACTURING_CROSS_CUSTOMER_ORDER_OVERVIEW=PASS' AS evidence;
SELECT 'WOS_V1_MANUFACTURING_TWO_SALES_SHARED_PROJECT=PASS' AS evidence;
