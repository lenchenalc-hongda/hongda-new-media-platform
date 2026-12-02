\set ON_ERROR_STOP on

INSERT INTO public.organizations(id,name) VALUES
  ('71000000-0000-4000-8000-000000000001','Supplier Org A'),
  ('71000000-0000-4000-8000-000000000002','Supplier Org B');

INSERT INTO auth.users(id,email) VALUES
  ('72000000-0000-4000-8000-000000000001','supplier-admin@example.test'),
  ('72000000-0000-4000-8000-000000000002','supplier-sales@example.test'),
  ('72000000-0000-4000-8000-000000000003','supplier-manager@example.test'),
  ('72000000-0000-4000-8000-000000000004','supplier-viewer@example.test'),
  ('72000000-0000-4000-8000-000000000005','supplier-cross@example.test'),
  ('72000000-0000-4000-8000-000000000006','supplier-other-sales@example.test');

INSERT INTO public.profiles(
  id,user_id,org_id,full_name,email,role,is_active
) VALUES
  ('73000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','Supplier Admin','supplier-admin@example.test','admin',true),
  ('73000000-0000-4000-8000-000000000002','72000000-0000-4000-8000-000000000002','71000000-0000-4000-8000-000000000001','Supplier Sales','supplier-sales@example.test','sales',true),
  ('73000000-0000-4000-8000-000000000003','72000000-0000-4000-8000-000000000003','71000000-0000-4000-8000-000000000001','Supplier Manager','supplier-manager@example.test','manager',true),
  ('73000000-0000-4000-8000-000000000004','72000000-0000-4000-8000-000000000004','71000000-0000-4000-8000-000000000001','Supplier Viewer','supplier-viewer@example.test','viewer',true),
  ('73000000-0000-4000-8000-000000000005','72000000-0000-4000-8000-000000000005','71000000-0000-4000-8000-000000000002','Supplier Cross','supplier-cross@example.test','sales',true),
  ('73000000-0000-4000-8000-000000000006','72000000-0000-4000-8000-000000000006','71000000-0000-4000-8000-000000000001','Supplier Other Sales','supplier-other-sales@example.test','sales',true);

CREATE TEMP TABLE supplier_ids(key text PRIMARY KEY,value text NOT NULL);

SELECT set_config(
  'request.jwt.claim.sub',
  '72000000-0000-4000-8000-000000000001',
  false
);
SELECT set_config('request.jwt.claim.role','authenticated',false);

DO $suppliers$
DECLARE
  v_result jsonb;
  v_s1 uuid;
  v_s2 uuid;
BEGIN
  v_result := public.commercial_supplier_save_supplier(
    NULL,0,'78000000-0000-4000-8000-000000000001',
    jsonb_build_object(
      'companyName','QA Supplier One',
      'category','花膜供应商',
      'contactName','Alice',
      'phone','13800000001',
      'address','Synthetic Supplier Address 1',
      'defaultPaymentTerms','月结30天',
      'defaultDeliveryTerms','送货到厂',
      'notes','QA only',
      'status','active'
    )
  );
  v_s1 := (v_result->>'id')::uuid;
  IF v_result->>'version' <> '1' THEN RAISE EXCEPTION 'SUPPLIER_CREATE_FAILED'; END IF;

  v_result := public.commercial_supplier_save_supplier(
    NULL,0,'78000000-0000-4000-8000-000000000001',
    jsonb_build_object(
      'companyName','QA Supplier One',
      'category','花膜供应商',
      'contactName','Alice',
      'phone','13800000001',
      'address','Synthetic Supplier Address 1',
      'defaultPaymentTerms','月结30天',
      'defaultDeliveryTerms','送货到厂',
      'notes','QA only',
      'status','active'
    )
  );
  IF (v_result->>'id')::uuid <> v_s1 THEN RAISE EXCEPTION 'SUPPLIER_REPLAY_FAILED'; END IF;

  BEGIN
    PERFORM public.commercial_supplier_save_supplier(
      NULL,0,'78000000-0000-4000-8000-000000000001',
      jsonb_build_object('companyName','Changed Supplier','status','active')
    );
    RAISE EXCEPTION 'SUPPLIER_REPLAY_MISMATCH_ALLOWED';
  EXCEPTION WHEN SQLSTATE '23505' THEN NULL;
  END;

  v_result := public.commercial_supplier_save_supplier(
    NULL,0,'78000000-0000-4000-8000-000000000002',
    jsonb_build_object(
      'companyName','QA Supplier Two',
      'category','加工供应商',
      'contactName','Bob',
      'phone','13800000002',
      'address','Synthetic Supplier Address 2',
      'defaultPaymentTerms','现结',
      'defaultDeliveryTerms','自提',
      'notes','QA only',
      'status','active'
    )
  );
  v_s2 := (v_result->>'id')::uuid;
  INSERT INTO supplier_ids VALUES ('supplier1',v_s1::text),('supplier2',v_s2::text);
END;
$suppliers$;

DO $products$
DECLARE
  v_s1 uuid := (SELECT value::uuid FROM supplier_ids WHERE key='supplier1');
  v_s2 uuid := (SELECT value::uuid FROM supplier_ids WHERE key='supplier2');
  v_result jsonb;
  v_fixed uuid;
  v_negotiated uuid;
  v_other uuid;
BEGIN
  v_result := public.commercial_supplier_save_product(
    NULL,v_s1,0,'78000000-0000-4000-8000-000000000003',
    jsonb_build_object(
      'name','Shared Product Name','category','热转印花膜',
      'specModel','SPEC-A','materialProcess','PET / gold',
      'unit','卷','priceType','FIXED','basePriceThousandths',100000,
      'notes','Fixed product','status','active','imagePath',''
    ),'初始价格'
  );
  v_fixed := (v_result->>'id')::uuid;

  v_result := public.commercial_supplier_save_product(
    NULL,v_s1,0,'78000000-0000-4000-8000-000000000004',
    jsonb_build_object(
      'name','Negotiated Film','category','数码花膜',
      'specModel','SPEC-N','materialProcess','PET',
      'unit','卷','priceType','NEGOTIATED','basePriceThousandths',NULL,
      'notes','Negotiated product','status','active','imagePath',''
    ),''
  );
  v_negotiated := (v_result->>'id')::uuid;

  v_result := public.commercial_supplier_save_product(
    NULL,v_s2,0,'78000000-0000-4000-8000-000000000005',
    jsonb_build_object(
      'name','Shared Product Name','category','热转印花膜',
      'specModel','SPEC-B','materialProcess','PET / silver',
      'unit','卷','priceType','FIXED','basePriceThousandths',150000,
      'notes','Same name different supplier','status','active','imagePath',''
    ),'初始价格'
  );
  v_other := (v_result->>'id')::uuid;
  IF v_fixed=v_other OR v_fixed IS NULL OR v_negotiated IS NULL THEN
    RAISE EXCEPTION 'PRODUCT_ISOLATION_FAILED';
  END IF;

  v_result := public.commercial_supplier_save_product(
    v_fixed,v_s1,1,'78000000-0000-4000-8000-000000000006',
    jsonb_build_object(
      'name','Shared Product Name','category','热转印花膜',
      'specModel','SPEC-A','materialProcess','PET / gold',
      'unit','卷','priceType','FIXED','basePriceThousandths',125000,
      'notes','Fixed product','status','active','imagePath',''
    ),'原料涨价'
  );
  IF v_result->>'version' <> '2' THEN RAISE EXCEPTION 'PRODUCT_VERSION_FAILED'; END IF;
  IF (SELECT count(*) FROM public.commercial_supplier_product_price_history WHERE product_id=v_fixed) <> 2 THEN
    RAISE EXCEPTION 'PRICE_HISTORY_COUNT_INVALID';
  END IF;
  IF (SELECT old_price_thousandths FROM public.commercial_supplier_product_price_history
      WHERE product_id=v_fixed ORDER BY created_at DESC LIMIT 1) <> 100000
    OR (SELECT new_price_thousandths FROM public.commercial_supplier_product_price_history
      WHERE product_id=v_fixed ORDER BY created_at DESC LIMIT 1) <> 125000
  THEN
    RAISE EXCEPTION 'PRICE_HISTORY_VALUES_INVALID';
  END IF;

  INSERT INTO supplier_ids VALUES
    ('fixed_product',v_fixed::text),
    ('negotiated_product',v_negotiated::text),
    ('other_product',v_other::text);
END;
$products$;

DO $orders$
DECLARE
  v_s1 uuid := (SELECT value::uuid FROM supplier_ids WHERE key='supplier1');
  v_fixed uuid := (SELECT value::uuid FROM supplier_ids WHERE key='fixed_product');
  v_negotiated uuid := (SELECT value::uuid FROM supplier_ids WHERE key='negotiated_product');
  v_result record;
  v_snapshot jsonb;
  v_order_id uuid;
BEGIN
  PERFORM set_config(
    'request.jwt.claim.sub',
    '72000000-0000-4000-8000-000000000002',
    false
  );
  v_snapshot := jsonb_build_object(
    'order',jsonb_build_object(
      'supplierId',v_s1,'supplierMode','REGISTERED','supplier','QA Supplier One',
      'supplierNo','HD-SUP-TEST','contact','Alice','phone','13800000001',
      'address','Synthetic Supplier Address 1','orderDate','2026-12-02',
      'deliveryDate','2026-12-20','buyerName','Supplier Sales',
      'customerReferenceId','','customerName','','cpcProjectId','','project','',
      'material','PET','dimensionsColors','Gold','printingProcess','Hot stamping',
      'sampleRequirement','Approved sample','qualityStandard','No scratch',
      'packagingRequirement','Carton','inspectionRequirement','AQL',
      'specialRequirements','Keep dry','receiver','QA Warehouse',
      'receiverPhone','13800000009','deliveryAddress','QA Dock',
      'shipping','送货到厂','freightPayer','供方承担','tax','含税',
      'payment','月结30天','remarks','QA only'
    ),
    'lines',jsonb_build_array(
      jsonb_build_object(
        'id',1,'category','热转印花膜','supplierProductId',v_fixed,
        'productNo','HD-SP-TEST','name','Shared Product Name',
        'spec','SPEC-A','material','PET / gold','unit','卷',
        'quantity','2','price','125','note','Fixed',
        'priceType','FIXED','priceSource','SUPPLIER_FIXED'
      ),
      jsonb_build_object(
        'id',2,'category','数码花膜','supplierProductId',v_negotiated,
        'productNo','HD-SP-NEG','name','Negotiated Film',
        'spec','SPEC-N','material','PET','unit','卷',
        'quantity','1','price','88.5','note','Negotiated this order',
        'priceType','NEGOTIATED','priceSource','SUPPLIER_NEGOTIATED'
      ),
      jsonb_build_object(
        'id',3,'category','其他费用','name','Temporary Tooling',
        'spec','','material','','unit','项','quantity','1','price','10',
        'note','Temporary line','priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
      )
    ),
    'attachments','[]'::jsonb
  );

  SELECT * INTO v_result FROM public.save_supplier_order_version(
    '79000000-0000-4000-8000-000000000001',NULL,0,v_snapshot,348500
  );
  v_order_id := v_result.order_id;
  INSERT INTO supplier_ids VALUES ('order',v_order_id::text);

  IF (SELECT supplier_id FROM public.commercial_supplier_orders WHERE id=v_order_id) <> v_s1
    OR (SELECT supplier_mode FROM public.commercial_supplier_orders WHERE id=v_order_id) <> 'REGISTERED'
    OR (SELECT count(*) FROM public.commercial_supplier_order_line_snapshots
        WHERE order_version_id=(
          SELECT id FROM public.commercial_supplier_order_versions
          WHERE order_id=v_result.order_id AND version=1
        ) AND price_type IN ('FIXED','NEGOTIATED','TEMPORARY')) < 3
  THEN
    RAISE EXCEPTION 'ORDER_LINE_SNAPSHOTS_INVALID';
  END IF;

  IF (SELECT count(*) FROM public.commercial_supplier_order_line_snapshots
      WHERE order_version_id=(
        SELECT id FROM public.commercial_supplier_order_versions
        WHERE order_id=v_result.order_id AND version=1
      )) <> 3
  THEN RAISE EXCEPTION 'ORDER_LINE_SNAPSHOT_COUNT_INVALID'; END IF;
END;
$orders$;

DO $history_and_version$
DECLARE
  v_s1 uuid := (SELECT value::uuid FROM supplier_ids WHERE key='supplier1');
  v_fixed uuid := (SELECT value::uuid FROM supplier_ids WHERE key='fixed_product');
  v_order uuid := (SELECT value::uuid FROM supplier_ids WHERE key='order');
  v_result jsonb;
  v_record record;
  v_snapshot jsonb;
BEGIN
  PERFORM set_config(
    'request.jwt.claim.subject',
    '72000000-0000-4000-8000-000000000001',
    true
  );
  PERFORM set_config(
    'request.jwt.claim.sub',
    '72000000-0000-4000-8000-000000000001',
    true
  );
  v_result := public.commercial_supplier_save_product(
    v_fixed,v_s1,2,'78000000-0000-4000-8000-000000000007',
    jsonb_build_object(
      'name','Shared Product Name','category','热转印花膜',
      'specModel','SPEC-A','materialProcess','PET / gold',
      'unit','卷','priceType','FIXED','basePriceThousandths',130000,
      'notes','Fixed product','status','active','imagePath',''
    ),'再次调价'
  );
  IF v_result->>'version' <> '3' THEN RAISE EXCEPTION 'PRODUCT_SECOND_PRICE_VERSION_FAILED'; END IF;

  IF (SELECT unit_price_thousandths FROM public.commercial_supplier_order_line_snapshots
      WHERE order_version_id=(SELECT id FROM public.commercial_supplier_order_versions WHERE order_id=v_order AND version=1)
        AND supplier_product_id=v_fixed) <> 125000
  THEN RAISE EXCEPTION 'PRICE_CHANGE_MUTATED_HISTORY'; END IF;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '72000000-0000-4000-8000-000000000002',
    false
  );
  SELECT snapshot INTO v_snapshot
  FROM public.commercial_supplier_order_versions
  WHERE order_id=v_order AND version=1;
  v_snapshot := jsonb_set(v_snapshot,'{lines,0,price}','"130"'::jsonb,true);
  SELECT * INTO v_record FROM public.save_supplier_order_version(
    '79000000-0000-4000-8000-000000000002',v_order,1,v_snapshot,358500
  );
  IF v_record.version <> 2 THEN RAISE EXCEPTION 'ORDER_V2_FAILED'; END IF;
  IF (SELECT snapshot->'lines'->0->>'price'
      FROM public.commercial_supplier_order_versions
      WHERE order_id=v_order AND version=1) <> '125' THEN
    RAISE EXCEPTION 'ORDER_V1_MUTATED';
  END IF;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '72000000-0000-4000-8000-000000000003',
    false
  );
  SELECT * INTO v_record FROM public.save_supplier_order_version(
    '79000000-0000-4000-8000-000000000004',v_order,2,v_snapshot,358500
  );
  IF v_record.version <> 3 THEN RAISE EXCEPTION 'MANAGER_ORDER_MANAGE_FAILED'; END IF;
END;
$history_and_version$;

DO $after_sale_and_inactive$
DECLARE
  v_s1 uuid := (SELECT value::uuid FROM supplier_ids WHERE key='supplier1');
  v_s2 uuid := (SELECT value::uuid FROM supplier_ids WHERE key='supplier2');
  v_other uuid := (SELECT value::uuid FROM supplier_ids WHERE key='other_product');
  v_order uuid := (SELECT value::uuid FROM supplier_ids WHERE key='order');
  v_snapshot jsonb;
BEGIN
  PERFORM set_config(
    'request.jwt.claim.sub',
    '72000000-0000-4000-8000-000000000001',
    true
  );
  PERFORM public.commercial_supplier_save_supplier(
    v_s1,1,'78000000-0000-4000-8000-000000000008',
    jsonb_build_object(
      'companyName','QA Supplier One','category','花膜供应商',
      'contactName','Alice','phone','13800000001',
      'address','Synthetic Supplier Address 1',
      'defaultPaymentTerms','月结30天','defaultDeliveryTerms','送货到厂',
      'notes','QA only','status','inactive'
    )
  );
  SELECT snapshot INTO v_snapshot
  FROM public.commercial_supplier_order_versions
  WHERE order_id=v_order AND version=1;
  PERFORM set_config(
    'request.jwt.claim.sub',
    '72000000-0000-4000-8000-000000000002',
    true
  );
  BEGIN
    PERFORM public.save_supplier_order_version(
      '79000000-0000-4000-8000-000000000003',v_order,3,v_snapshot,348500
    );
    RAISE EXCEPTION 'INACTIVE_SUPPLIER_ORDER_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '72000000-0000-4000-8000-000000000005',
    true
  );
  BEGIN
    PERFORM public.commercial_supplier_save_product(
      v_other,v_s2,1,'78000000-0000-4000-8000-000000000009',
      jsonb_build_object(
        'name','Cross Org Change','category','热转印花膜',
        'specModel','','materialProcess','','unit','卷',
        'priceType','FIXED','basePriceThousandths',999999,
        'notes','','status','active','imagePath',''
      ),'cross org'
    );
    RAISE EXCEPTION 'CROSS_ORG_PRODUCT_WRITE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '72000000-0000-4000-8000-000000000002',
    true
  );
  BEGIN
    PERFORM public.commercial_supplier_save_supplier(
      NULL,0,'78000000-0000-4000-8000-000000000010',
      jsonb_build_object('companyName','Sales Cannot Create','status','active')
    );
    RAISE EXCEPTION 'SALES_SUPPLIER_ADMIN_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$after_sale_and_inactive$;

DO $immutable$
BEGIN
  BEGIN
    UPDATE public.commercial_supplier_product_price_history
    SET new_price_thousandths=1;
    RAISE EXCEPTION 'PRICE_HISTORY_MUTABLE';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
  BEGIN
    DELETE FROM public.commercial_supplier_order_line_snapshots;
    RAISE EXCEPTION 'LINE_SNAPSHOT_DELETABLE';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$immutable$;

DO $bucket$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM storage.buckets
    WHERE id='commercial-supplier-order-files' AND public=false
  ) THEN RAISE EXCEPTION 'SUPPLIER_PRIVATE_BUCKET_MISSING'; END IF;
  IF has_table_privilege('authenticated','public.commercial_suppliers','INSERT')
    OR has_table_privilege('authenticated','public.commercial_supplier_products','UPDATE')
    OR has_table_privilege('authenticated','public.commercial_supplier_order_line_snapshots','DELETE')
  THEN RAISE EXCEPTION 'SUPPLIER_DIRECT_WRITE_GRANTED'; END IF;
END;
$bucket$;

SELECT set_config(
  'qa.supplier_order_id',
  (SELECT value FROM supplier_ids WHERE key='order'),
  false
);
SET SESSION AUTHORIZATION authenticated;
SELECT set_config(
  'request.jwt.claim.sub',
  '72000000-0000-4000-8000-000000000006',
  false
);
DO $version_read_scope$
DECLARE
  v_order uuid := current_setting('qa.supplier_order_id')::uuid;
  v_visible integer;
BEGIN
  SELECT count(*) INTO v_visible
  FROM public.commercial_supplier_order_versions
  WHERE order_id=v_order;
  IF v_visible <> 0 THEN
    RAISE EXCEPTION 'OTHER_SALES_VERSION_READ_ALLOWED';
  END IF;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '72000000-0000-4000-8000-000000000002',
    true
  );
  SELECT count(*) INTO v_visible
  FROM public.commercial_supplier_order_versions
  WHERE order_id=v_order;
  IF v_visible < 3 THEN
    RAISE EXCEPTION 'OWNER_VERSION_READ_DENIED';
  END IF;
END;
$version_read_scope$;
RESET SESSION AUTHORIZATION;

SELECT 'COMMERCIAL_SUPPLIER_MANAGEMENT_PG17=PASS' AS check_name;
SELECT 'COMMERCIAL_SUPPLIER_PRICE_HISTORY=PASS' AS check_name;
SELECT 'COMMERCIAL_SUPPLIER_ORDER_LINE_SNAPSHOTS=PASS' AS check_name;
SELECT 'COMMERCIAL_SUPPLIER_RLS_RBAC=PASS' AS check_name;
