\set ON_ERROR_STOP on

ALTER TABLE public.wos_production_orders
  ADD COLUMN manufacturing_project_id uuid;
ALTER TABLE public.wos_production_orders
  ADD COLUMN manufacturing_variant_id uuid;
ALTER TABLE public.wos_production_orders
  ADD COLUMN manufacturing_spec_revision_id uuid;
ALTER TABLE public.wos_production_orders
  ADD COLUMN incoming_material_quantity integer;
ALTER TABLE public.wos_production_orders
  ADD COLUMN incoming_material_arrival_date date;
ALTER TABLE public.wos_production_orders
  ADD COLUMN incoming_material_arrival_status text;
ALTER TABLE public.wos_production_orders
  ADD COLUMN film_quantity numeric(12,3);
ALTER TABLE public.wos_production_orders
  ADD COLUMN film_quantity_unit text;
ALTER TABLE public.wos_production_orders
  ADD COLUMN film_arrival_date date;
ALTER TABLE public.wos_production_orders
  ADD COLUMN film_arrival_status text;
ALTER TABLE public.wos_production_orders
  ADD COLUMN fixture_arrival_status text;
ALTER TABLE public.wos_production_orders
  ADD COLUMN fixture_expected_date date;
ALTER TABLE public.wos_production_orders
  ADD COLUMN roller_required boolean NOT NULL DEFAULT false;
ALTER TABLE public.wos_production_orders
  ADD COLUMN roller_arrival_status text;
ALTER TABLE public.wos_production_orders
  ADD COLUMN roller_expected_date date;
ALTER TABLE public.wos_production_orders
  ADD COLUMN material_notes text;
ALTER TABLE public.wos_production_orders
  ADD COLUMN film_spec_notes text;
ALTER TABLE public.wos_production_orders
  ADD COLUMN fixture_notes text;
ALTER TABLE public.profiles
  ADD COLUMN full_name text;

CREATE TABLE public.wos_manufacturing_projects (
  id uuid PRIMARY KEY,
  organization_id uuid NOT NULL,
  project_name text NOT NULL
);

GRANT USAGE ON SCHEMA public, auth TO authenticated;
GRANT SELECT ON public.profiles TO authenticated;
GRANT SELECT ON public.wos_production_orders TO authenticated;
GRANT SELECT ON public.wos_status_history TO authenticated;
GRANT SELECT ON public.wos_manufacturing_projects TO authenticated;

CREATE POLICY test_production_orders_same_org
  ON public.wos_production_orders
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1
    FROM public.profiles profile
    WHERE profile.user_id = auth.uid()
      AND profile.is_active = true
      AND profile.org_id = wos_production_orders.organization_id
      AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  ));
CREATE POLICY test_status_history_same_org
  ON public.wos_status_history
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1
    FROM public.profiles profile
    WHERE profile.user_id = auth.uid()
      AND profile.is_active = true
      AND profile.org_id = wos_status_history.organization_id
      AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  ));
CREATE POLICY test_manufacturing_projects_same_org
  ON public.wos_manufacturing_projects
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1
    FROM public.profiles profile
    WHERE profile.user_id = auth.uid()
      AND profile.is_active = true
      AND profile.org_id = wos_manufacturing_projects.organization_id
      AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  ));

DO $acl_assertions$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_proc function
    WHERE function.pronamespace = 'public'::regnamespace
      AND function.proname IN (
        'wos_v1_production_order_workspace',
        'wos_v1_production_stage_origins',
        'wos_v1_production_stage_key'
      )
      AND (
        function.prosecdef
        OR function.proconfig IS DISTINCT FROM
          ARRAY['search_path=""']::text[]
        OR NOT has_function_privilege(
          'authenticated',
          function.oid,
          'EXECUTE'
        )
        OR has_function_privilege('anon', function.oid, 'EXECUTE')
      )
  ) THEN
    RAISE EXCEPTION 'WORKSPACE_FUNCTION_SECURITY_MISMATCH';
  END IF;
END;
$acl_assertions$;

INSERT INTO public.profiles (id, user_id, org_id, role, is_active)
VALUES
  (
    '10000000-0000-4000-8000-000000000001',
    '20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001',
    'admin',
    true
  ),
  (
    '10000000-0000-4000-8000-000000000002',
    '20000000-0000-4000-8000-000000000002',
    '30000000-0000-4000-8000-000000000001',
    'sales',
    true
  ),
  (
    '10000000-0000-4000-8000-000000000003',
    '20000000-0000-4000-8000-000000000003',
    '30000000-0000-4000-8000-000000000001',
    'sales',
    true
  ),
  (
    '10000000-0000-4000-8000-000000000004',
    '20000000-0000-4000-8000-000000000004',
    '30000000-0000-4000-8000-000000000001',
    'viewer',
    true
  ),
  (
    '10000000-0000-4000-8000-000000000005',
    '20000000-0000-4000-8000-000000000005',
    '30000000-0000-4000-8000-000000000002',
    'admin',
    true
);

UPDATE public.profiles
SET full_name = CASE id
  WHEN '10000000-0000-4000-8000-000000000001' THEN 'QA Admin'
  WHEN '10000000-0000-4000-8000-000000000002' THEN 'Sales One'
  WHEN '10000000-0000-4000-8000-000000000003' THEN 'Sales Two'
  WHEN '10000000-0000-4000-8000-000000000004' THEN 'QA Viewer'
  WHEN '10000000-0000-4000-8000-000000000005' THEN 'Foreign Admin'
END
WHERE id IN (
  '10000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000002',
  '10000000-0000-4000-8000-000000000003',
  '10000000-0000-4000-8000-000000000004',
  '10000000-0000-4000-8000-000000000005'
);

INSERT INTO public.wos_manufacturing_projects (
  id, organization_id, project_name
) VALUES (
  '40000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001',
  'Synthetic Project'
);

WITH statuses AS (
  SELECT status, row_number() OVER () AS position
  FROM unnest(ARRAY[
    'DRAFT',
    'SUBMITTED',
    'WORKSHOP_REVIEW',
    'NEEDS_INFORMATION',
    'WAITING_MATERIAL',
    'READINESS_CHECK',
    'READY_TO_SCHEDULE',
    'SCHEDULED',
    'READY_TO_START',
    'IN_PRODUCTION',
    'PAUSED',
    'BLOCKED',
    'PRODUCTION_COMPLETED',
    'READY_FOR_SHIPMENT',
    'CLOSED',
    'CANCELLED'
  ]::text[]) AS status
)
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
  product_material,
  created_by_profile_id,
  submitted_at,
  version,
  created_at,
  updated_at,
  manufacturing_project_id
)
SELECT
  (
    '50000000-0000-4000-8000-'
    || lpad(position::text, 12, '0')
  )::uuid,
  '30000000-0000-4000-8000-000000000001',
  'Synthetic Customer',
  'WOS-STAGE-' || lpad(position::text, 3, '0'),
  'Synthetic Product',
  '10000000-0000-4000-8000-000000000002',
  '10000000-0000-4000-8000-000000000002',
  'MEDIUM',
  false,
  'V1',
  status,
  100,
  100,
  '2026-12-20',
  'PP',
  '10000000-0000-4000-8000-000000000002',
  now(),
  1,
  now(),
  now() - (position || ' minutes')::interval,
  '40000000-0000-4000-8000-000000000001'
FROM statuses;

INSERT INTO public.wos_status_history (
  organization_id,
  entity_type,
  entity_id,
  previous_status,
  next_status,
  actor_profile_id,
  actor_role,
  reason_code,
  created_at
) VALUES
  (
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '50000000-0000-4000-8000-000000000004',
    'WORKSHOP_REVIEW',
    'NEEDS_INFORMATION',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'DOCUMENTS_INCOMPLETE',
    '2026-12-01T02:00:00Z'
  ),
  (
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '50000000-0000-4000-8000-000000000012',
    'WAITING_MATERIAL',
    'BLOCKED',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'MATERIAL_BLOCKED',
    '2026-12-01T02:06:00Z'
  ),
  (
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '50000000-0000-4000-8000-000000000004',
    'NEEDS_INFORMATION',
    'NEEDS_INFORMATION',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'P2_OFFICE_SAVE_CORRECTION',
    '2026-12-01T02:01:00Z'
  ),
  (
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '52000000-0000-4000-8000-000000000013',
    'PAUSED',
    'BLOCKED',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'PRODUCTION_PAUSED_BLOCKED',
    '2026-12-01T03:00:00Z'
  ),
  (
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '52000000-0000-4000-8000-000000000014',
    'PAUSED',
    'NEEDS_INFORMATION',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'PAUSED_INFORMATION_RETURN',
    '2026-12-01T03:01:00Z'
  ),
  (
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '52000000-0000-4000-8000-000000000015',
    'WORKSHOP_REVIEW',
    'NEEDS_INFORMATION',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'OLD_VALID_ORIGIN',
    '2026-12-01T03:02:00Z'
  ),
  (
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '52000000-0000-4000-8000-000000000015',
    NULL,
    'NEEDS_INFORMATION',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'LATEST_NULL_ORIGIN',
    '2026-12-01T03:03:00Z'
  ),
  (
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '52000000-0000-4000-8000-000000000016',
    'READY_TO_START',
    'BLOCKED',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'OLD_VALID_ORIGIN',
    '2026-12-01T03:04:00Z'
  ),
  (
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '52000000-0000-4000-8000-000000000016',
    'UNRECOGNIZED_SOURCE',
    'BLOCKED',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'LATEST_UNKNOWN_ORIGIN',
    '2026-12-01T03:05:00Z'
  );

INSERT INTO public.wos_status_history (
  id,
  organization_id,
  entity_type,
  entity_id,
  previous_status,
  next_status,
  actor_profile_id,
  actor_role,
  reason_code,
  created_at
) VALUES
  (
    '31000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '52000000-0000-4000-8000-000000000017',
    'WORKSHOP_REVIEW',
    'NEEDS_INFORMATION',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'OLD_VALID_ORIGIN',
    '2026-12-01T03:06:00Z'
  ),
  (
    '31000000-0000-4000-8000-000000000002',
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '52000000-0000-4000-8000-000000000017',
    '',
    'NEEDS_INFORMATION',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'LATEST_EMPTY_ORIGIN',
    '2026-12-01T03:07:00Z'
  ),
  (
    '31000000-0000-4000-8000-000000000003',
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '52000000-0000-4000-8000-000000000018',
    'UNRECOGNIZED_SOURCE',
    'NEEDS_INFORMATION',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'SAME_TIMESTAMP_LOWER_ID',
    '2026-12-01T03:08:00Z'
  ),
  (
    '31000000-0000-4000-8000-000000000004',
    '30000000-0000-4000-8000-000000000001',
    'PRODUCTION_ORDER',
    '52000000-0000-4000-8000-000000000018',
    'WORKSHOP_REVIEW',
    'NEEDS_INFORMATION',
    '10000000-0000-4000-8000-000000000002',
    'sales',
    'SAME_TIMESTAMP_HIGHER_ID',
    '2026-12-01T03:08:00Z'
  );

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
  product_material,
  created_by_profile_id,
  submitted_at,
  version,
  created_at,
  updated_at
)
SELECT
  gen_random_uuid(),
  '30000000-0000-4000-8000-000000000001',
  'Synthetic Customer',
  'WOS-PAGE-' || lpad(index::text, 3, '0'),
  'Synthetic Product',
  '10000000-0000-4000-8000-000000000002',
  '10000000-0000-4000-8000-000000000002',
  'MEDIUM',
  false,
  'V1',
  'SUBMITTED',
  100,
  100,
  '2026-12-20',
  'PP',
  '10000000-0000-4000-8000-000000000002',
  now(),
  1,
  now(),
  now() + (index || ' seconds')::interval
FROM generate_series(1, 55) AS index;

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
  product_material,
  created_by_profile_id,
  submitted_at,
  version,
  created_at,
  updated_at
)
SELECT
  extra.id,
  '30000000-0000-4000-8000-000000000001',
  'Synthetic Customer',
  extra.order_number,
  'Synthetic Product',
  '10000000-0000-4000-8000-000000000002',
  '10000000-0000-4000-8000-000000000002',
  'MEDIUM',
  false,
  'V1',
  extra.workflow_status,
  100,
  100,
  '2026-12-20',
  'PP',
  '10000000-0000-4000-8000-000000000002',
  now(),
  1,
  now(),
  now()
FROM (
  VALUES
    (
      '52000000-0000-4000-8000-000000000013'::uuid,
      'BLOCKED',
      'WOS-EXCEPTION-BLOCKED-PAUSED'
    ),
    (
      '52000000-0000-4000-8000-000000000014'::uuid,
      'NEEDS_INFORMATION',
      'WOS-EXCEPTION-NEEDS-PAUSED'
    ),
    (
      '52000000-0000-4000-8000-000000000015'::uuid,
      'NEEDS_INFORMATION',
      'WOS-EXCEPTION-LATEST-NULL'
    ),
    (
      '52000000-0000-4000-8000-000000000016'::uuid,
      'BLOCKED',
      'WOS-EXCEPTION-LATEST-UNKNOWN'
    ),
    (
      '52000000-0000-4000-8000-000000000017'::uuid,
      'NEEDS_INFORMATION',
      'WOS-EXCEPTION-LATEST-EMPTY'
    ),
    (
      '52000000-0000-4000-8000-000000000018'::uuid,
      'NEEDS_INFORMATION',
      'WOS-EXCEPTION-SAME-TIMESTAMP'
    )
) AS extra(id, workflow_status, order_number);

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
  product_material,
  created_by_profile_id,
  submitted_at,
  version,
  created_at,
  updated_at
) VALUES
  (
    '60000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001',
    'Synthetic Other Sales',
    'WOS-OTHER-SALES',
    'Synthetic Product',
    '10000000-0000-4000-8000-000000000003',
    '10000000-0000-4000-8000-000000000003',
    'MEDIUM',
    false,
    'V1',
    'SUBMITTED',
    100,
    100,
    '2026-12-20',
    'PP',
    '10000000-0000-4000-8000-000000000003',
    now(),
    1,
    now(),
    now()
  ),
  (
    '60000000-0000-4000-8000-000000000002',
    '30000000-0000-4000-8000-000000000002',
    'Synthetic Foreign Org',
    'WOS-FOREIGN-ORG',
    'Synthetic Product',
    '10000000-0000-4000-8000-000000000005',
    '10000000-0000-4000-8000-000000000005',
    'MEDIUM',
    false,
    'V1',
    'SUBMITTED',
    100,
    100,
    '2026-12-20',
    'PP',
    '10000000-0000-4000-8000-000000000005',
    now(),
    1,
    now(),
    now()
  );

SELECT public.wos_v1_production_stage_key('SUBMITTED', NULL);
SELECT public.wos_v1_production_stage_key('NEEDS_INFORMATION', 'WORKSHOP_REVIEW');
SELECT public.wos_v1_production_stage_key('BLOCKED', 'WAITING_MATERIAL');

SET request.jwt.claim.sub = '20000000-0000-4000-8000-000000000001';
SET ROLE authenticated;
SELECT auth.uid() AS authenticated_user,
  (SELECT org_id FROM public.profiles WHERE user_id = auth.uid()) AS actor_org;

DO $workspace_assertions$
DECLARE
  v_before integer;
  v_after integer;
  v_all jsonb;
  v_second jsonb;
  v_material jsonb;
  v_completed jsonb;
  v_origins jsonb;
  v_origins_replay jsonb;
  v_cursor_parts text[];
  v_date_filtered jsonb;
  v_owner_filtered jsonb;
  v_search_filtered jsonb;
BEGIN
  SELECT count(*) INTO v_before FROM public.wos_production_orders;

  v_all := public.wos_v1_production_order_workspace(
    'ALL', NULL, NULL, NULL, NULL, NULL, NULL, 50
  );
  IF (v_all->>'total')::integer <> 75 THEN
    RAISE EXCEPTION 'ALL_TOTAL_WRONG: %', v_all->>'total';
  END IF;
  IF jsonb_array_length(v_all->'items') <> 50 THEN
    RAISE EXCEPTION 'ALL_FIRST_PAGE_WRONG';
  END IF;
  IF (v_all->'counts'->>'ALL')::integer <> 75 THEN
    RAISE EXCEPTION 'ALL_COUNT_WRONG';
  END IF;
  IF (v_all->'counts'->>'COMPLETED')::integer <> 1
    OR (v_all->'counts'->>'CANCELLED')::integer <> 1 THEN
    RAISE EXCEPTION 'HISTORY_COUNTS_WRONG';
  END IF;
  IF (v_all->'counts'->>'PENDING_ACCEPTANCE')::integer <> 57
    OR (v_all->'counts'->>'DOCUMENT_REVIEW')::integer <> 3
    OR (v_all->'counts'->>'MATERIAL_PREPARATION')::integer <> 3
    OR (v_all->'counts'->>'PENDING_SCHEDULING')::integer <> 1
    OR (v_all->'counts'->>'PENDING_START')::integer <> 2
    OR (v_all->'counts'->>'PRODUCTION')::integer <> 4
    OR (v_all->'counts'->>'PENDING_SHIPMENT')::integer <> 2
    OR (v_all->'counts'->>'UNKNOWN')::integer <> 3 THEN
    RAISE EXCEPTION 'FULL_STAGE_COUNT_MATRIX_WRONG:%',
      v_all->'counts'::text;
  END IF;
  IF v_all->>'nextCursor' IS NULL THEN
    RAISE EXCEPTION 'NEXT_CURSOR_MISSING';
  END IF;

  v_cursor_parts := string_to_array(v_all->>'nextCursor', '|');
  v_second := public.wos_v1_production_order_workspace(
    'ALL',
    NULL,
    NULL,
    NULL,
    NULL,
    v_cursor_parts[1]::timestamptz,
    v_cursor_parts[2]::uuid,
    50
  );
  IF jsonb_array_length(v_second->'items') <> 25 THEN
    RAISE EXCEPTION 'SECOND_PAGE_WRONG: %',
      jsonb_array_length(v_second->'items');
  END IF;

  v_material := public.wos_v1_production_order_workspace(
    'MATERIAL_PREPARATION', NULL, NULL, NULL, NULL, NULL, NULL, 50
  );
  IF (v_material->>'total')::integer <> 3 THEN
    RAISE EXCEPTION 'MATERIAL_STAGE_WRONG';
  END IF;

  v_date_filtered := public.wos_v1_production_order_workspace(
    'ALL', NULL, '2030-01-01', '2030-01-31', NULL, NULL, NULL, 50
  );
  IF (v_date_filtered->>'total')::integer <> 0 THEN
    RAISE EXCEPTION 'DATE_FILTER_WRONG';
  END IF;

  v_owner_filtered := public.wos_v1_production_order_workspace(
    'ALL', NULL, NULL, NULL, 'Sales Two', NULL, NULL, 50
  );
  IF (v_owner_filtered->>'total')::integer <> 1
    OR v_owner_filtered->'items'->0->>'sales_owner_profile_id'
      <> '10000000-0000-4000-8000-000000000003' THEN
    RAISE EXCEPTION 'OWNER_FILTER_WRONG:%', v_owner_filtered->>'total';
  END IF;

  v_search_filtered := public.wos_v1_production_order_workspace(
    'ALL', 'WOS-OTHER-SALES', NULL, NULL, NULL, NULL, NULL, 50
  );
  IF (v_search_filtered->>'total')::integer <> 1
    OR v_search_filtered->'items'->0->>'order_number'
      <> 'WOS-OTHER-SALES' THEN
    RAISE EXCEPTION 'SEARCH_FILTER_WRONG';
  END IF;

  v_completed := public.wos_v1_production_order_workspace(
    'COMPLETED', NULL, NULL, NULL, NULL, NULL, NULL, 50
  );
  IF (v_completed->>'total')::integer <> 1
    OR v_completed->'items'->0->>'workflow_status' <> 'CLOSED' THEN
    RAISE EXCEPTION 'COMPLETED_STAGE_WRONG';
  END IF;

  v_origins := public.wos_v1_production_stage_origins(ARRAY[
    '50000000-0000-4000-8000-000000000004'::uuid,
    '50000000-0000-4000-8000-000000000012'::uuid,
    '52000000-0000-4000-8000-000000000013'::uuid,
    '52000000-0000-4000-8000-000000000014'::uuid,
    '52000000-0000-4000-8000-000000000015'::uuid,
    '52000000-0000-4000-8000-000000000016'::uuid,
    '52000000-0000-4000-8000-000000000017'::uuid,
    '52000000-0000-4000-8000-000000000018'::uuid
  ]);
  v_origins_replay := public.wos_v1_production_stage_origins(ARRAY[
    '50000000-0000-4000-8000-000000000004'::uuid,
    '50000000-0000-4000-8000-000000000012'::uuid,
    '52000000-0000-4000-8000-000000000013'::uuid,
    '52000000-0000-4000-8000-000000000014'::uuid,
    '52000000-0000-4000-8000-000000000015'::uuid,
    '52000000-0000-4000-8000-000000000016'::uuid,
    '52000000-0000-4000-8000-000000000017'::uuid,
    '52000000-0000-4000-8000-000000000018'::uuid
  ]);
  IF v_origins->>'50000000-0000-4000-8000-000000000004'
      <> 'WORKSHOP_REVIEW'
    OR v_origins->>'50000000-0000-4000-8000-000000000012'
      <> 'WAITING_MATERIAL'
    OR v_origins->>'52000000-0000-4000-8000-000000000013'
      <> 'PAUSED'
    OR v_origins->>'52000000-0000-4000-8000-000000000014'
      <> 'PAUSED'
    OR NOT (v_origins ? '52000000-0000-4000-8000-000000000015')
    OR v_origins->'52000000-0000-4000-8000-000000000015'
      IS DISTINCT FROM 'null'::jsonb
    OR v_origins->>'52000000-0000-4000-8000-000000000016'
      <> 'UNRECOGNIZED_SOURCE'
    OR v_origins->>'52000000-0000-4000-8000-000000000017'
      <> ''
    OR v_origins->>'52000000-0000-4000-8000-000000000018'
      <> 'WORKSHOP_REVIEW'
    OR v_origins_replay IS DISTINCT FROM v_origins THEN
    RAISE EXCEPTION 'ORIGIN_ANCHOR_WRONG';
  END IF;

  SELECT count(*) INTO v_after FROM public.wos_production_orders;
  IF v_before <> v_after THEN
    RAISE EXCEPTION 'READ_ONLY_FUNCTION_CHANGED_DATA';
  END IF;
END;
$workspace_assertions$;

RESET ROLE;
SET request.jwt.claim.sub = '20000000-0000-4000-8000-000000000002';
SET ROLE authenticated;

DO $sales_assertions$
DECLARE
  v_sales jsonb;
BEGIN
  v_sales := public.wos_v1_production_order_workspace(
    'ALL', NULL, NULL, NULL, NULL, NULL, NULL, 100
  );
  IF (v_sales->>'total')::integer <> 74 THEN
    RAISE EXCEPTION 'SALES_SCOPE_WRONG: %', v_sales->>'total';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(v_sales->'items') item
    WHERE item->>'order_number' = 'WOS-OTHER-SALES'
  ) THEN
    RAISE EXCEPTION 'SALES_OTHER_OWNER_LEAK';
  END IF;
  BEGIN
    PERFORM public.wos_v1_production_order_workspace(
      'ALL', NULL, NULL, NULL, 'owner-filter', NULL, NULL, 50
    );
    RAISE EXCEPTION 'SALES_OWNER_FILTER_WAS_ALLOWED';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$sales_assertions$;

RESET ROLE;
SET request.jwt.claim.sub = '20000000-0000-4000-8000-000000000004';
SET ROLE authenticated;

DO $viewer_assertions$
BEGIN
  BEGIN
    PERFORM public.wos_v1_production_order_workspace(
      'ALL', NULL, NULL, NULL, NULL, NULL, NULL, 50
    );
    RAISE EXCEPTION 'VIEWER_WAS_ALLOWED';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$viewer_assertions$;

RESET ROLE;

SELECT 'WOS_PRODUCTION_STAGE_PG17=PASS' AS result;
