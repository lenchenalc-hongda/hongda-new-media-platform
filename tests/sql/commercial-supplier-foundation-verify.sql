\set ON_ERROR_STOP on

DO $catalog$
BEGIN
  IF to_regclass('public.commercial_supplier_order_drafts') IS NULL
    OR to_regclass('public.commercial_supplier_orders') IS NULL
    OR to_regclass('public.commercial_supplier_order_versions') IS NULL
    OR to_regprocedure(
      'public.save_supplier_order_version(uuid,uuid,integer,jsonb,bigint)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'SUPPLIER_FOUNDATION_OBJECTS_MISSING';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'save_supplier_order_version'
      AND p.prosecdef
      AND p.proconfig @> ARRAY['search_path=""']::text[]
  ) THEN
    RAISE EXCEPTION 'SUPPLIER_FOUNDATION_RPC_NOT_HARDENED';
  END IF;

  IF has_function_privilege(
      'anon',
      'public.save_supplier_order_version(uuid,uuid,integer,jsonb,bigint)',
      'EXECUTE'
    )
    OR has_function_privilege(
      'service_role',
      'public.save_supplier_order_version(uuid,uuid,integer,jsonb,bigint)',
      'EXECUTE'
    )
    OR NOT has_function_privilege(
      'authenticated',
      'public.save_supplier_order_version(uuid,uuid,integer,jsonb,bigint)',
      'EXECUTE'
    )
  THEN
    RAISE EXCEPTION 'SUPPLIER_FOUNDATION_RPC_ACL_INVALID';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'commercial_supplier_order_versions'
      AND policyname = 'supplier_order_versions_read'
      AND qual LIKE '%owner_profile_id%'
      AND qual LIKE '%admin%'
      AND qual LIKE '%manager%'
  ) THEN
    RAISE EXCEPTION 'SUPPLIER_FOUNDATION_VERSION_RLS_INVALID';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_trigger
    WHERE tgname = 'supplier_order_version_immutable'
      AND NOT tgisinternal
  ) THEN
    RAISE EXCEPTION 'SUPPLIER_FOUNDATION_IMMUTABLE_TRIGGER_MISSING';
  END IF;
END;
$catalog$;

SELECT set_config(
  'request.jwt.claim.sub',
  '75000000-0000-4000-8000-000000000002',
  false
);

DO $create_order$
DECLARE
  v_result record;
BEGIN
  SELECT * INTO v_result
  FROM public.save_supplier_order_version(
    '7a000000-0000-4000-8000-000000000001',
    NULL,
    0,
    jsonb_build_object(
      'order',jsonb_build_object(
        'supplier','Foundation Sentinel Supplier',
        'orderDate','2026-12-02',
        'deliveryDate','2026-12-20'
      ),
      'lines',jsonb_build_array(
        jsonb_build_object(
          'id',1,
          'category','加工费用',
          'name','Foundation Sentinel Line',
          'spec','',
          'material','',
          'unit','项',
          'quantity','1',
          'price','100',
          'note',''
        )
      ),
      'attachments','[]'::jsonb
    ),
    100000
  );
  PERFORM set_config(
    'qa.foundation_order_id',
    v_result.order_id::text,
    false
  );
END;
$create_order$;

SET SESSION AUTHORIZATION authenticated;
SELECT set_config(
  'request.jwt.claim.sub',
  '75000000-0000-4000-8000-000000000003',
  false
);
DO $other_sales$
DECLARE
  v_count integer;
BEGIN
  SELECT count(*) INTO v_count
  FROM public.commercial_supplier_order_versions
  WHERE order_id = current_setting('qa.foundation_order_id')::uuid;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'SUPPLIER_FOUNDATION_OTHER_SALES_READ_ALLOWED';
  END IF;
END;
$other_sales$;

SELECT set_config(
  'request.jwt.claim.sub',
  '75000000-0000-4000-8000-000000000002',
  false
);
DO $owner$
DECLARE
  v_count integer;
BEGIN
  SELECT count(*) INTO v_count
  FROM public.commercial_supplier_order_versions
  WHERE order_id = current_setting('qa.foundation_order_id')::uuid;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'SUPPLIER_FOUNDATION_OWNER_READ_DENIED';
  END IF;
END;
$owner$;
RESET SESSION AUTHORIZATION;

DO $immutable$
BEGIN
  BEGIN
    UPDATE public.commercial_supplier_order_versions
    SET total_thousandths = total_thousandths + 1
    WHERE order_id = current_setting('qa.foundation_order_id')::uuid;
    RAISE EXCEPTION 'SUPPLIER_FOUNDATION_VERSION_MUTABLE';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$immutable$;

SELECT 'COMMERCIAL_SUPPLIER_FOUNDATION_PG17=PASS'
  AS check_name;
