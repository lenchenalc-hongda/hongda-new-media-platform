DO $acl$
BEGIN
  IF (
    SELECT prosecdef
    FROM pg_proc
    WHERE oid =
      'public.wos_v1_production_order_workspace(text,text,date,date,text,timestamptz,uuid,integer)'::regprocedure
  ) THEN
    RAISE EXCEPTION 'QA_WORKSPACE_MUST_BE_SECURITY_INVOKER';
  END IF;
  IF NOT has_function_privilege(
    'authenticated',
    'public.wos_v1_production_order_workspace(text,text,date,date,text,timestamptz,uuid,integer)',
    'EXECUTE'
  ) OR has_function_privilege(
    'anon',
    'public.wos_v1_production_order_workspace(text,text,date,date,text,timestamptz,uuid,integer)',
    'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'QA_WORKSPACE_ACL_MISMATCH';
  END IF;
END;
$acl$;

SELECT set_config(
  'request.jwt.claim.sub',
  (
    SELECT user_id::text
    FROM public.profiles
    WHERE is_active = true
      AND role IN ('admin', 'manager')
    ORDER BY id
    LIMIT 1
  ),
  false
);
SET ROLE authenticated;

WITH workspace AS (
  SELECT public.wos_v1_production_order_workspace(
    'ALL', NULL, NULL, NULL, NULL, NULL, NULL, 50
  ) AS data
)
SELECT
  data->>'total' AS total,
  jsonb_array_length(data->'items') AS page_items,
  data->'counts' AS counts,
  (
    SELECT count(DISTINCT item->>'id')
    FROM jsonb_array_elements(data->'items') item
  ) AS distinct_page_ids
FROM workspace;

DO $admin_assertions$
DECLARE
  v_data jsonb;
  v_stage text;
  v_expected integer;
  v_stage_data jsonb;
  v_unexpected integer;
BEGIN
  v_data := public.wos_v1_production_order_workspace(
    'ALL', NULL, NULL, NULL, NULL, NULL, NULL, 50
  );
  IF v_data IS NULL OR NOT (v_data ? 'counts') THEN
    RAISE EXCEPTION 'QA_WORKSPACE_INVALID';
  END IF;
  IF (
    SELECT count(DISTINCT item->>'id')
    FROM jsonb_array_elements(v_data->'items') item
  ) <> jsonb_array_length(v_data->'items') THEN
    RAISE EXCEPTION 'QA_WORKSPACE_DUPLICATE_PAGE_ROWS';
  END IF;
  IF (v_data->'counts'->>'ALL')::integer <> GREATEST(
    (v_data->'counts'->>'PENDING_ACCEPTANCE')::integer
    + (v_data->'counts'->>'DOCUMENT_REVIEW')::integer
    + (v_data->'counts'->>'MATERIAL_PREPARATION')::integer
    + (v_data->'counts'->>'PENDING_SCHEDULING')::integer
    + (v_data->'counts'->>'PENDING_START')::integer
    + (v_data->'counts'->>'PRODUCTION')::integer
    + (v_data->'counts'->>'PENDING_SHIPMENT')::integer,
    (v_data->'counts'->>'PENDING_ACCEPTANCE')::integer
    + (v_data->'counts'->>'DOCUMENT_REVIEW')::integer
    + (v_data->'counts'->>'MATERIAL_PREPARATION')::integer
    + (v_data->'counts'->>'PENDING_SCHEDULING')::integer
    + (v_data->'counts'->>'PENDING_START')::integer
    + (v_data->'counts'->>'PRODUCTION')::integer
    + (v_data->'counts'->>'PENDING_SHIPMENT')::integer
    + (v_data->'counts'->>'UNKNOWN')::integer
  ) THEN
    RAISE EXCEPTION 'QA_ALL_STAGE_COUNTS_MISMATCH';
  END IF;

  FOREACH v_stage IN ARRAY ARRAY[
    'PENDING_ACCEPTANCE',
    'DOCUMENT_REVIEW',
    'MATERIAL_PREPARATION',
    'PENDING_SCHEDULING',
    'PENDING_START',
    'PRODUCTION',
    'PENDING_SHIPMENT'
  ]
  LOOP
    v_expected := (v_data->'counts'->>v_stage)::integer;
    v_stage_data := public.wos_v1_production_order_workspace(
      v_stage, NULL, NULL, NULL, NULL, NULL, NULL, 100
    );
    IF (v_stage_data->>'total')::integer <> v_expected THEN
      RAISE EXCEPTION 'QA_STAGE_TOTAL_MISMATCH:%:%:%',
        v_stage, v_stage_data->>'total', v_expected;
    END IF;
    SELECT count(*)
    INTO v_unexpected
    FROM jsonb_array_elements(v_stage_data->'items') item
    WHERE item->>'stage_key' IS DISTINCT FROM v_stage;
    IF v_unexpected <> 0 THEN
      RAISE EXCEPTION 'QA_STAGE_ITEM_MISMATCH:%:%', v_stage, v_unexpected;
    END IF;
  END LOOP;
END;
$admin_assertions$;

SELECT set_config(
  'request.jwt.claim.sub',
  (
    SELECT user_id::text
    FROM public.profiles
    WHERE is_active = true
      AND role = 'sales'
    ORDER BY id
    LIMIT 1
  ),
  false
);

DO $sales_assertions$
DECLARE
  v_sales_user uuid := auth.uid();
  v_sales_profile uuid;
  v_data jsonb;
  v_leaks integer;
BEGIN
  SELECT id INTO v_sales_profile
  FROM public.profiles
  WHERE user_id = v_sales_user
    AND is_active = true
    AND role = 'sales'
  LIMIT 1;
  v_data := public.wos_v1_production_order_workspace(
    'ALL', NULL, NULL, NULL, NULL, NULL, NULL, 100
  );
  SELECT count(*)
  INTO v_leaks
  FROM jsonb_array_elements(v_data->'items') item
  WHERE item->>'created_by_profile_id' <> v_sales_profile::text
    AND item->>'sales_owner_profile_id' <> v_sales_profile::text;
  IF v_leaks <> 0 THEN
    RAISE EXCEPTION 'QA_SALES_SCOPE_LEAK:%', v_leaks;
  END IF;
  BEGIN
    PERFORM public.wos_v1_production_order_workspace(
      'ALL', NULL, NULL, NULL, 'admin-name', NULL, NULL, 50
    );
    RAISE EXCEPTION 'QA_SALES_OWNER_FILTER_WAS_ALLOWED';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$sales_assertions$;

RESET ROLE;
SELECT set_config(
  'request.jwt.claim.sub',
  (
    SELECT candidate.user_id::text
    FROM public.profiles candidate
    WHERE candidate.is_active = true
      AND candidate.role = 'manager'
      AND candidate.org_id <> (
        SELECT admin_profile.org_id
        FROM public.profiles admin_profile
        WHERE admin_profile.is_active = true
          AND admin_profile.role IN ('admin', 'manager')
        ORDER BY admin_profile.id
        LIMIT 1
      )
    ORDER BY candidate.id
    LIMIT 1
  ),
  false
);
SET ROLE authenticated;

DO $cross_org_assertions$
DECLARE
  v_org uuid;
  v_data jsonb;
  v_leaks integer;
BEGIN
  SELECT org_id INTO v_org
  FROM public.profiles
  WHERE user_id = auth.uid()
    AND is_active = true
    AND role = 'manager'
  LIMIT 1;
  v_data := public.wos_v1_production_order_workspace(
    'ALL', NULL, NULL, NULL, NULL, NULL, NULL, 100
  );
  SELECT count(*)
  INTO v_leaks
  FROM jsonb_array_elements(v_data->'items') item
  WHERE item->>'organization_id' <> v_org::text;
  IF v_leaks <> 0 THEN
    RAISE EXCEPTION 'QA_CROSS_ORG_LEAK:%', v_leaks;
  END IF;
END;
$cross_org_assertions$;

RESET ROLE;
SELECT set_config(
  'request.jwt.claim.sub',
  (
    SELECT user_id::text
    FROM public.profiles
    WHERE is_active = true
      AND role NOT IN ('admin', 'manager', 'sales', 'operator')
    ORDER BY id
    LIMIT 1
  ),
  false
);
SET ROLE authenticated;

DO $viewer_assertions$
BEGIN
  BEGIN
    PERFORM public.wos_v1_production_order_workspace(
      'ALL', NULL, NULL, NULL, NULL, NULL, NULL, 50
    );
    RAISE EXCEPTION 'QA_VIEWER_WAS_ALLOWED';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$viewer_assertions$;

RESET ROLE;
SET ROLE anon;
DO $anon_assertions$
BEGIN
  BEGIN
    PERFORM public.wos_v1_production_order_workspace(
      'ALL', NULL, NULL, NULL, NULL, NULL, NULL, 50
    );
    RAISE EXCEPTION 'QA_ANON_WAS_ALLOWED';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$anon_assertions$;
RESET ROLE;

SELECT 'WOS_PRODUCTION_STAGE_QA=PASS' AS result;
