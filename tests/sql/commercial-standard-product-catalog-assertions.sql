\set ON_ERROR_STOP on

DO $catalog$
DECLARE
  v_admin_user uuid := '72000000-0000-4000-8000-000000000001';
  v_sales_user uuid := '72000000-0000-4000-8000-000000000002';
  v_viewer_user uuid := '72000000-0000-4000-8000-000000000004';
  v_supplier uuid;
  v_other_supplier uuid;
  v_addon uuid;
  v_main uuid;
  v_other uuid;
  v_result jsonb;
  v_catalog record;
  v_count integer;
BEGIN
  SELECT id INTO v_supplier
  FROM public.commercial_suppliers
  WHERE company_name = 'QA Supplier One';
  SELECT id INTO v_other_supplier
  FROM public.commercial_suppliers
  WHERE company_name = 'QA Supplier Two';
  IF v_supplier IS NULL OR v_other_supplier IS NULL THEN
    RAISE EXCEPTION 'CATALOG_FIXTURE_SUPPLIERS_MISSING';
  END IF;

  PERFORM set_config('request.jwt.claim.sub',v_admin_user::text,false);
  PERFORM set_config('request.jwt.claim.role','authenticated',false);

  PERFORM public.commercial_supplier_save_supplier(
    v_supplier,2,'78100000-0000-4000-8000-000000000010',
    jsonb_build_object(
      'companyName','QA Supplier One','category','花膜供应商',
      'contactName','Alice','phone','13800000001',
      'address','Synthetic Supplier Address 1',
      'defaultPaymentTerms','月结30天','defaultDeliveryTerms','送货到厂',
      'notes','QA only','status','active'
    )
  );

  v_result := public.commercial_supplier_save_product(
    NULL,v_supplier,0,'78100000-0000-4000-8000-000000000001',
    jsonb_build_object(
      'name','QA Standard Install Fee','category','安装费用',
      'specModel','On-site','materialProcess','Commissioning',
      'unit','','priceType','NEGOTIATED','basePriceThousandths',NULL,
      'notes','Synthetic add-on','status','active','imagePath','',
      'salesPriceEnabled',true,
      'salesPrices',jsonb_build_object('CNY',10000000,'USD',1500000,'EUR',NULL),
      'addons','[]'::jsonb
    ),'Initial add-on sales prices'
  );
  v_addon := (v_result->>'id')::uuid;
  IF (SELECT unit FROM public.commercial_supplier_products WHERE id=v_addon) <> '' THEN
    RAISE EXCEPTION 'BLANK_UNIT_NOT_PRESERVED';
  END IF;
  IF (SELECT sales_price_version FROM public.commercial_supplier_products WHERE id=v_addon) <> 1 THEN
    RAISE EXCEPTION 'SALES_PRICE_VERSION_NOT_CREATED';
  END IF;

  v_result := public.commercial_supplier_save_product(
    NULL,v_supplier,0,'78100000-0000-4000-8000-000000000002',
    jsonb_build_object(
      'name','QA Standard Machine','category','机器设备',
      'specModel','Model-X','materialProcess','Stainless steel',
      'unit','台','priceType','FIXED','basePriceThousandths',20000000,
      'notes','Synthetic main product','status','active','imagePath','',
      'salesPriceEnabled',true,
      'salesPrices',jsonb_build_object('CNY',350000000,'USD',50000000,'EUR',NULL),
      'addons',jsonb_build_array(jsonb_build_object(
        'productId',v_addon,'quantityMode','LINKED'
      ))
    ),'Initial catalogue price'
  );
  v_main := (v_result->>'id')::uuid;
  IF v_result->>'salesPriceVersion' <> '1' THEN
    RAISE EXCEPTION 'MAIN_SALES_VERSION_INVALID';
  END IF;
  IF (SELECT count(*) FROM public.commercial_supplier_product_addons
      WHERE main_product_id=v_main AND addon_product_id=v_addon) <> 1 THEN
    RAISE EXCEPTION 'ADDON_RELATION_NOT_SAVED';
  END IF;
  IF (SELECT count(*) FROM public.commercial_supplier_product_sales_price_history
      WHERE product_id=v_main) <> 3 THEN
    RAISE EXCEPTION 'SALES_PRICE_HISTORY_CREATE_INVALID';
  END IF;

  v_result := public.commercial_supplier_save_product(
    NULL,v_other_supplier,0,'78100000-0000-4000-8000-000000000003',
    jsonb_build_object(
      'name','QA Standard Machine','category','机器设备',
      'specModel','Model-Y','materialProcess','Steel',
      'unit','台','priceType','NEGOTIATED','basePriceThousandths',NULL,
      'notes','Same name, different supplier','status','active','imagePath','',
      'salesPriceEnabled',true,
      'salesPrices',jsonb_build_object('CNY',380000000,'USD',55000000,'EUR',NULL),
      'addons','[]'::jsonb
    ),'Initial same-name product sales prices'
  );
  v_other := (v_result->>'id')::uuid;

  BEGIN
    PERFORM public.commercial_supplier_save_product(
      v_addon,v_supplier,1,'78100000-0000-4000-8000-000000000004',
      jsonb_build_object(
        'name','QA Standard Install Fee','category','安装费用',
        'specModel','On-site','materialProcess','Commissioning',
        'unit','','priceType','NEGOTIATED','basePriceThousandths',NULL,
        'notes','Synthetic add-on','status','active','imagePath','',
        'salesPriceEnabled',true,
        'salesPrices',jsonb_build_object('CNY',10000000,'USD',1500000),
        'addons',jsonb_build_array(jsonb_build_object(
          'productId',v_main,'quantityMode','LINKED'
        ))
      ),'Cycle attempt'
    );
    RAISE EXCEPTION 'ADDON_CYCLE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    NULL;
  END;

  PERFORM set_config('request.jwt.claim.sub',v_sales_user::text,false);
  SELECT * INTO v_catalog
  FROM public.commercial_supplier_catalog_search('QA Standard Machine','CNY')
  WHERE product_id = v_main;
  IF NOT FOUND
    OR v_catalog.supplier_id <> v_supplier
    OR v_catalog.product_name <> 'QA Standard Machine'
    OR v_catalog.unit <> '台'
    OR v_catalog.sales_price_ten_thousandths <> 350000000
    OR jsonb_array_length(v_catalog.addons) <> 1
  THEN
    RAISE EXCEPTION 'SAFE_CATALOG_SEARCH_INVALID: %', row_to_json(v_catalog);
  END IF;
  IF pg_get_function_result(
    'public.commercial_supplier_catalog_search(text,text)'::regprocedure
  ) ~* '(base_price|price_history|purchase)' THEN
    RAISE EXCEPTION 'CATALOG_RETURNS_PURCHASE_COST';
  END IF;

  IF (SELECT count(*) FROM public.commercial_supplier_catalog_search('QA Standard Machine','CNY')
      WHERE product_name='QA Standard Machine') < 2 THEN
    RAISE EXCEPTION 'MULTI_SUPPLIER_SEARCH_FAILED';
  END IF;
  PERFORM set_config('request.jwt.claim.sub',v_admin_user::text,false);
  v_result := public.commercial_supplier_save_product(
    v_main,v_supplier,1,'78100000-0000-4000-8000-000000000005',
    jsonb_build_object(
      'name','QA Standard Machine','category','机器设备',
      'specModel','Model-X','materialProcess','Stainless steel',
      'unit','台','priceType','FIXED','basePriceThousandths',20000000,
      'notes','Synthetic main product','status','active','imagePath','',
      'salesPriceEnabled',true,
      'salesPrices',jsonb_build_object('CNY',380000000,'USD',50000000,'EUR',NULL),
      'addons',jsonb_build_array(jsonb_build_object(
        'productId',v_addon,'quantityMode','LINKED'
      ))
    ),'Standard sales price changed'
  );
  IF v_result->>'salesPriceVersion' <> '2'
    OR (SELECT standard_sales_price_cny_ten_thousandths
        FROM public.commercial_supplier_products WHERE id=v_main) <> 380000000
  THEN
    RAISE EXCEPTION 'SALES_PRICE_UPDATE_FAILED';
  END IF;
  IF (SELECT count(*) FROM public.commercial_supplier_product_sales_price_history
      WHERE product_id=v_main AND sales_price_version=2) <> 1 THEN
    RAISE EXCEPTION 'SALES_PRICE_HISTORY_UPDATE_INVALID';
  END IF;

  PERFORM set_config('request.jwt.claim.sub',v_sales_user::text,false);
  SELECT * INTO v_catalog
  FROM public.commercial_supplier_catalog_search('QA Standard Machine','USD')
  WHERE product_id = v_main;
  IF v_catalog.sales_price_ten_thousandths <> 50000000 THEN
    RAISE EXCEPTION 'USD_PRICE_INDEPENDENCE_FAILED';
  END IF;

  PERFORM set_config('request.jwt.claim.sub',v_viewer_user::text,false);
  BEGIN
    PERFORM * FROM public.commercial_supplier_catalog_search('','CNY');
    RAISE EXCEPTION 'VIEWER_CATALOG_ACCESS_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    NULL;
  END;
END;
$catalog$;

SET ROLE authenticated;
SELECT set_config(
  'request.jwt.claim.sub',
  '72000000-0000-4000-8000-000000000002',
  false
);
DO $sales_rls$
DECLARE
  v_supplier uuid;
  v_count integer;
BEGIN
  IF (SELECT count(*) FROM public.commercial_supplier_product_sales_price_history) <> 0 THEN
    RAISE EXCEPTION 'SALES_CAN_READ_SALES_PRICE_HISTORY_OUTSIDE_API';
  END IF;
  IF (SELECT count(*) FROM public.commercial_supplier_product_price_history) <> 0 THEN
    RAISE EXCEPTION 'SALES_CAN_READ_PURCHASE_PRICE_HISTORY_OUTSIDE_API';
  END IF;
  IF (SELECT count(*) FROM public.commercial_supplier_products) <> 0 THEN
    RAISE EXCEPTION 'SALES_CAN_READ_PURCHASE_COSTS_DIRECTLY';
  END IF;
  SELECT id INTO v_supplier
  FROM public.commercial_suppliers
  WHERE company_name = 'QA Supplier One';
  SELECT count(*) INTO v_count
  FROM public.commercial_supplier_order_product_options(v_supplier);
  IF v_count = 0 THEN
    RAISE EXCEPTION 'AUTHORIZED_PROCUREMENT_RPC_UNAVAILABLE';
  END IF;
END;
$sales_rls$;
RESET ROLE;
