\set ON_ERROR_STOP on

INSERT INTO public.organizations(id,name) VALUES
  ('81000000-0000-4000-8000-000000000001','Lock Permission Org A'),
  ('81000000-0000-4000-8000-000000000002','Lock Permission Org B');

INSERT INTO auth.users(id,email) VALUES
  ('82000000-0000-4000-8000-000000000001','lock-admin@example.test'),
  ('82000000-0000-4000-8000-000000000002','lock-manager@example.test'),
  ('82000000-0000-4000-8000-000000000003','lock-operator@example.test'),
  ('82000000-0000-4000-8000-000000000004','lock-sales@example.test'),
  ('82000000-0000-4000-8000-000000000005','lock-sales-other@example.test'),
  ('82000000-0000-4000-8000-000000000006','lock-viewer@example.test'),
  ('82000000-0000-4000-8000-000000000007','lock-cross@example.test');

INSERT INTO public.profiles(
  id,user_id,org_id,full_name,email,role,is_active
) VALUES
  ('83000000-0000-4000-8000-000000000001','82000000-0000-4000-8000-000000000001','81000000-0000-4000-8000-000000000001','Lock Admin','lock-admin@example.test','admin',true),
  ('83000000-0000-4000-8000-000000000002','82000000-0000-4000-8000-000000000002','81000000-0000-4000-8000-000000000001','Lock Manager','lock-manager@example.test','manager',true),
  ('83000000-0000-4000-8000-000000000003','82000000-0000-4000-8000-000000000003','81000000-0000-4000-8000-000000000001','Lock Operator','lock-operator@example.test','operator',true),
  ('83000000-0000-4000-8000-000000000004','82000000-0000-4000-8000-000000000004','81000000-0000-4000-8000-000000000001','Lock Sales','lock-sales@example.test','sales',true),
  ('83000000-0000-4000-8000-000000000005','82000000-0000-4000-8000-000000000005','81000000-0000-4000-8000-000000000001','Other Sales','lock-sales-other@example.test','sales',true),
  ('83000000-0000-4000-8000-000000000006','82000000-0000-4000-8000-000000000006','81000000-0000-4000-8000-000000000001','Lock Viewer','lock-viewer@example.test','viewer',true),
  ('83000000-0000-4000-8000-000000000007','82000000-0000-4000-8000-000000000007','81000000-0000-4000-8000-000000000002','Cross Org Manager','lock-cross@example.test','manager',true);

SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000001',
  false
);
DO $equipment_supplier$
BEGIN
  PERFORM public.commercial_supplier_save_supplier(
    NULL,0,'88000000-0000-4000-8000-000000000090',
    jsonb_build_object(
      'companyName','Lock Equipment Supplier',
      'category','设备供应商',
      'contactName','QA Contact',
      'phone','13800000000',
      'address','Synthetic equipment address',
      'defaultPaymentTerms','',
      'defaultDeliveryTerms','',
      'notes','Operator lock permission QA',
      'status','active'
    )
  );
END;
$equipment_supplier$;
SELECT id AS equipment_supplier_id
FROM public.commercial_suppliers
WHERE company_name = 'Lock Equipment Supplier'
\gset

-- Simulate a legacy/operator-owned lock draft created by an authorized admin.
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000001',
  false
);
INSERT INTO public.commercial_supplier_order_drafts(
  org_id,owner_profile_id,updated_by_profile_id,draft_json,supplier_name
) VALUES (
  '81000000-0000-4000-8000-000000000001',
  '83000000-0000-4000-8000-000000000003',
  '83000000-0000-4000-8000-000000000003',
  jsonb_build_object(
    'order',jsonb_build_object(
      'supplier','Lock Equipment Supplier','supplierMode','REGISTERED',
      'supplierId',:'equipment_supplier_id','systemLockEnabled','true',
      'systemLockTime','2027-02-10T01:30:00.000Z',
      'systemLockPassword','77778888'
    ),
    'lines','[]'::jsonb
  ),
  'Lock Equipment Supplier'
)
RETURNING id AS operator_lock_draft_id
\gset

-- Operator creates two ordinary orders and performs a normal revision.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000003',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT order_id AS op_lock_order_one
FROM public.save_supplier_order_version(
  '88000000-0000-4000-8000-000000000001',
  NULL,0,
  jsonb_build_object(
    'order',jsonb_build_object(
      'supplier','Operator Normal Supplier','supplierMode','TEMPORARY',
      'supplierId','','orderDate','2026-12-03','deliveryDate','2027-01-20',
      'systemLockEnabled','false','systemLockTime','','systemLockPassword','',
      'remarks','Operator normal V1'
    ),
    'lines',jsonb_build_array(jsonb_build_object(
      'id',1,'category','其他费用','name','Operator item','spec','',
      'material','','unit','项','quantity','1','price','1',
      'note','','priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
    ))
  ),
  1000
)
\gset
SELECT version AS op_lock_order_one_v2
FROM public.save_supplier_order_version(
  '88000000-0000-4000-8000-000000000002',
  :'op_lock_order_one',1,
  jsonb_build_object(
    'order',jsonb_build_object(
      'supplier','Operator Normal Supplier','supplierMode','TEMPORARY',
      'supplierId','','orderDate','2026-12-03','deliveryDate','2027-01-20',
      'systemLockEnabled','false','systemLockTime','','systemLockPassword','',
      'remarks','Operator normal V2'
    ),
    'lines',jsonb_build_array(jsonb_build_object(
      'id',1,'category','其他费用','name','Operator item','spec','',
      'material','','unit','项','quantity','1','price','1',
      'note','','priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
    ))
  ),
  1000
)
\gset
SELECT order_id AS op_normal_order
FROM public.save_supplier_order_version(
  '88000000-0000-4000-8000-000000000003',
  NULL,0,
  jsonb_build_object(
    'order',jsonb_build_object(
      'supplier','Operator Ordinary Supplier','supplierMode','TEMPORARY',
      'supplierId','','orderDate','2026-12-03','deliveryDate','2027-01-22',
      'systemLockEnabled','false','systemLockTime','','systemLockPassword','',
      'remarks','Operator ordinary order'
    ),
    'lines',jsonb_build_array(jsonb_build_object(
      'id',1,'category','其他费用','name','Ordinary item','spec','',
      'material','','unit','项','quantity','2','price','1',
      'note','','priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
    ))
  ),
  2000
)
\gset
COMMIT;

SELECT :'op_lock_order_one_v2' = '2' AS op_v2_created \gset
\if :op_v2_created
\else
  DO $$ BEGIN RAISE EXCEPTION 'OPERATOR_NORMAL_REVISION_FAILED'; END $$;
\endif

-- Sales creates a locked order owned by Sales.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000004',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT order_id AS sales_lock_order
FROM public.save_supplier_order_version(
  '88000000-0000-4000-8000-000000000004',
  NULL,0,
  jsonb_build_object(
    'order',jsonb_build_object(
      'supplier','Lock Equipment Supplier','supplierMode','REGISTERED',
      'supplierId',:'equipment_supplier_id',
      'orderDate','2026-12-03','deliveryDate','2027-01-25',
      'systemLockEnabled','true',
      'systemLockTime','2027-02-10T01:30:00.000Z',
      'systemLockPassword','12345678','remarks','Sales locked V1'
    ),
    'lines',jsonb_build_array(jsonb_build_object(
      'id',1,'category','其他费用','name','Locked item','spec','',
      'material','','unit','项','quantity','1','price','1',
      'note','','priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
    ))
  ),
  1000
)
\gset
COMMIT;

-- Admin may attach a lock version to the Operator-owned order.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000001',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT version AS op_lock_order_v3
FROM public.save_supplier_order_version(
  '88000000-0000-4000-8000-000000000005',
  :'op_lock_order_one',2,
  jsonb_build_object(
    'order',jsonb_build_object(
      'supplier','Lock Equipment Supplier','supplierMode','REGISTERED',
      'supplierId',:'equipment_supplier_id',
      'orderDate','2026-12-03','deliveryDate','2027-01-20',
      'systemLockEnabled','true',
      'systemLockTime','2027-02-10T01:30:00.000Z',
      'systemLockPassword','87654321',
      'remarks','Admin added system lock'
    ),
    'lines',jsonb_build_array(jsonb_build_object(
      'id',1,'category','其他费用','name','Operator item','spec','',
      'material','','unit','项','quantity','1','price','1',
      'note','','priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
    ))
  ),
  1000
)
\gset
COMMIT;

-- Operator direct reads: locked order hidden, ordinary order visible.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000003',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (count(*) = 1) AS operator_order_scope_ok
FROM public.commercial_supplier_orders
\gset
SELECT (
  count(*) = 0
  AND NOT EXISTS (
    SELECT 1 FROM public.commercial_supplier_orders
    WHERE id = :'op_lock_order_one'
  )
) AS operator_locked_order_hidden
FROM public.commercial_supplier_order_versions
WHERE order_id = :'op_lock_order_one'
\gset
SELECT (
  count(*) = 1
  AND bool_and(id = :'op_normal_order')
) AS operator_normal_order_visible
FROM public.commercial_supplier_orders
\gset
COMMIT;

\if :operator_order_scope_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'OPERATOR_ORDER_SCOPE_INVALID'; END $$;
\endif
\if :operator_locked_order_hidden
\else
  DO $$ BEGIN RAISE EXCEPTION 'OPERATOR_READ_LOCKED_ORDER'; END $$;
\endif
\if :operator_normal_order_visible
\else
  DO $$ BEGIN RAISE EXCEPTION 'OPERATOR_NORMAL_ORDER_NOT_VISIBLE'; END $$;
\endif

-- Operator cannot write lock data, including a false flag plus password.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000003',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT set_config('test.op_lock_order_one', :'op_lock_order_one', true);
DO $operator_write_denial$
BEGIN
  BEGIN
    PERFORM public.save_supplier_order_version(
      '88000000-0000-4000-8000-000000000006',
      NULL,0,
      jsonb_build_object(
        'order',jsonb_build_object(
          'supplier','Operator Locked Supplier','supplierMode','TEMPORARY',
          'supplierId','','orderDate','2026-12-03','deliveryDate','2027-01-25',
          'systemLockEnabled','true',
          'systemLockTime','2027-02-10T01:30:00.000Z',
          'systemLockPassword','11112222'
        ),
        'lines',jsonb_build_array(jsonb_build_object(
          'id',1,'category','其他费用','name','Denied item','spec','',
          'material','','unit','项','quantity','1','price','1',
          'note','','priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
        ))
      ),
      1000
    );
    RAISE EXCEPTION 'OPERATOR_LOCK_VERSION_WRITE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  BEGIN
    PERFORM public.save_supplier_order_version(
      '88000000-0000-4000-8000-000000000007',
      NULL,0,
      jsonb_build_object(
        'order',jsonb_build_object(
          'supplier','Operator False Flag Supplier','supplierMode','TEMPORARY',
          'supplierId','','orderDate','2026-12-03','deliveryDate','2027-01-25',
          'systemLockEnabled','false','systemLockTime','',
          'systemLockPassword','33334444'
        ),
        'lines',jsonb_build_array(jsonb_build_object(
          'id',1,'category','其他费用','name','False flag item','spec','',
          'material','','unit','项','quantity','1','price','1',
          'note','','priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
        ))
      ),
      1000
    );
    RAISE EXCEPTION 'OPERATOR_FALSE_FLAG_PASSWORD_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  BEGIN
    PERFORM public.save_supplier_order_version(
      '88000000-0000-4000-8000-000000000008',
      current_setting('test.op_lock_order_one')::uuid,3,
      jsonb_build_object(
        'order',jsonb_build_object(
          'supplier','Operator Normal Supplier','supplierMode','TEMPORARY',
          'supplierId','','orderDate','2026-12-03','deliveryDate','2027-01-20',
          'systemLockEnabled','false','systemLockTime','','systemLockPassword','',
          'remarks','Operator stale safe update'
        ),
        'lines',jsonb_build_array(jsonb_build_object(
          'id',1,'category','其他费用','name','Operator item','spec','',
          'material','','unit','项','quantity','1','price','1',
          'note','','priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
        ))
      ),
      1000
    );
    RAISE EXCEPTION 'OPERATOR_LOCKED_ORDER_REVISION_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$operator_write_denial$;
COMMIT;

-- Operator ordinary drafts remain available; lock-bearing drafts are denied.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000003',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
INSERT INTO public.commercial_supplier_order_drafts(
  org_id,owner_profile_id,updated_by_profile_id,draft_json,supplier_name
) VALUES (
  '81000000-0000-4000-8000-000000000001',
  '83000000-0000-4000-8000-000000000003',
  '83000000-0000-4000-8000-000000000003',
  jsonb_build_object(
    'order',jsonb_build_object(
      'supplier','Operator Draft Supplier','systemLockEnabled','false',
      'systemLockTime','','systemLockPassword',''
    ),
    'lines','[]'::jsonb
  ),
  'Operator Draft Supplier'
);
SELECT (
  count(*) = 1
  AND NOT EXISTS (
    SELECT 1 FROM public.commercial_supplier_order_drafts
    WHERE id = :'operator_lock_draft_id'
  )
) AS operator_draft_visible
FROM public.commercial_supplier_order_drafts
\gset
DO $operator_draft_denial$
BEGIN
  BEGIN
    INSERT INTO public.commercial_supplier_order_drafts(
      org_id,owner_profile_id,updated_by_profile_id,draft_json,supplier_name
    ) VALUES (
      '81000000-0000-4000-8000-000000000001',
      '83000000-0000-4000-8000-000000000003',
      '83000000-0000-4000-8000-000000000003',
      jsonb_build_object(
        'order',jsonb_build_object(
          'supplier','Operator Locked Draft','systemLockEnabled','false',
          'systemLockTime','','systemLockPassword','55556666'
        ),
        'lines','[]'::jsonb
      ),
      'Operator Locked Draft'
    );
    RAISE EXCEPTION 'OPERATOR_LOCK_DRAFT_WRITE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$operator_draft_denial$;
COMMIT;

\if :operator_draft_visible
\else
  DO $$ BEGIN RAISE EXCEPTION 'OPERATOR_NORMAL_DRAFT_NOT_VISIBLE'; END $$;
\endif

-- Sales owner can read own lock; other Sales, Viewer and cross-org cannot.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000004',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (count(*) = 1) AS sales_owner_access
FROM public.commercial_supplier_order_versions
WHERE order_id = :'sales_lock_order'
\gset
COMMIT;

BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000005',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (count(*) = 0) AS other_sales_denied
FROM public.commercial_supplier_order_versions
WHERE order_id = :'sales_lock_order'
\gset
COMMIT;

BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000006',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (count(*) = 0) AS viewer_denied
FROM public.commercial_supplier_order_versions
WHERE order_id = :'sales_lock_order'
\gset
COMMIT;

BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000007',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (count(*) = 0) AS cross_org_denied
FROM public.commercial_supplier_order_versions
WHERE order_id = :'sales_lock_order'
\gset
COMMIT;

\if :sales_owner_access
\else
  DO $$ BEGIN RAISE EXCEPTION 'SALES_OWNER_LOCK_ACCESS_FAILED'; END $$;
\endif
\if :other_sales_denied
\else
  DO $$ BEGIN RAISE EXCEPTION 'OTHER_SALES_LOCK_ACCESS_ALLOWED'; END $$;
\endif
\if :viewer_denied
\else
  DO $$ BEGIN RAISE EXCEPTION 'VIEWER_LOCK_ACCESS_ALLOWED'; END $$;
\endif
\if :cross_org_denied
\else
  DO $$ BEGIN RAISE EXCEPTION 'CROSS_ORG_LOCK_ACCESS_ALLOWED'; END $$;
\endif

-- Admin and Manager retain organization-wide access.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000001',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (count(*) >= 3) AS admin_access
FROM public.commercial_supplier_order_versions
WHERE order_id IN (:'op_lock_order_one', :'sales_lock_order')
\gset
COMMIT;

BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000002',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (count(*) >= 3) AS manager_access
FROM public.commercial_supplier_order_versions
WHERE order_id IN (:'op_lock_order_one', :'sales_lock_order')
\gset
COMMIT;

\if :admin_access
\else
  DO $$ BEGIN RAISE EXCEPTION 'ADMIN_LOCK_ACCESS_FAILED'; END $$;
\endif
\if :manager_access
\else
  DO $$ BEGIN RAISE EXCEPTION 'MANAGER_LOCK_ACCESS_FAILED'; END $$;
\endif

DO $anon_acl$
BEGIN
  IF has_table_privilege(
    'anon',
    'public.commercial_supplier_order_versions',
    'SELECT'
  ) OR has_table_privilege(
    'anon',
    'public.commercial_supplier_order_drafts',
    'SELECT'
  ) THEN
    RAISE EXCEPTION 'ANON_LOCK_SNAPSHOT_ACL_TOO_BROAD';
  END IF;
END;
$anon_acl$;

DO $trigger_guard$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgname = 'commercial_supplier_order_operator_draft_guard'
      AND NOT tgisinternal
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgname = 'commercial_supplier_order_operator_version_guard'
      AND NOT tgisinternal
  ) THEN
    RAISE EXCEPTION 'OPERATOR_LOCK_TRIGGER_MISSING';
  END IF;
END;
$trigger_guard$;

-- Drafts may retain an unfinished extra lock; official versions remain strict.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000001',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
INSERT INTO public.commercial_supplier_order_drafts(
  org_id,owner_profile_id,updated_by_profile_id,draft_json,supplier_name
) VALUES (
  '81000000-0000-4000-8000-000000000001',
  '83000000-0000-4000-8000-000000000001',
  '83000000-0000-4000-8000-000000000001',
  jsonb_build_object(
    'order',jsonb_build_object(
      'supplier','Lock Equipment Supplier','supplierMode','REGISTERED',
      'supplierId',:'equipment_supplier_id',
      'systemLockEnabled','true',
      'systemLockTime','2027-02-10T01:30:00.000Z',
      'systemLockPassword','10000001'
    ),
    'systemLocks',jsonb_build_array(
      jsonb_build_object(
        'lockTime','2027-02-10T01:30:00.000Z','password','10000001'
      ),
      jsonb_build_object(
        'lockTime','2027-02-11T01:30:00.000Z','password',''
      )
    ),
    'lines','[]'::jsonb
  ),
  'Lock Equipment Supplier'
);
COMMIT;

-- Sales can archive three independent lock times and passwords.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000004',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT order_id AS multi_lock_order, version AS multi_lock_version
FROM public.save_supplier_order_version(
  '88000000-0000-4000-8000-000000000009',
  NULL,0,
  jsonb_build_object(
    'order',jsonb_build_object(
      'supplier','Lock Equipment Supplier','supplierMode','REGISTERED',
      'supplierId',:'equipment_supplier_id',
      'orderDate','2026-12-03','deliveryDate','2027-01-25',
      'systemLockEnabled','true',
      'systemLockTime','2027-02-10T01:30:00.000Z',
      'systemLockPassword','10000001',
      'remarks','Sales three-lock V1'
    ),
    'systemLocks',jsonb_build_array(
      jsonb_build_object(
        'lockTime','2027-02-10T01:30:00.000Z','password','10000001'
      ),
      jsonb_build_object(
        'lockTime','2027-02-11T01:30:00.000Z','password','10000002'
      ),
      jsonb_build_object(
        'lockTime','2027-02-12T01:30:00.000Z','password','10000003'
      )
    ),
    'lines',jsonb_build_array(jsonb_build_object(
      'id',1,'category','其他费用','name','Three-lock item','spec','',
      'material','','unit','项','quantity','1','price','1',
      'note','','priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
    ))
  ),
  1000
)
\gset
COMMIT;

SELECT (
  version = 1
  AND snapshot #>> '{order,systemLockPassword}' = '10000001'
  AND jsonb_array_length(snapshot->'systemLocks') = 3
  AND snapshot #>> '{systemLocks,0,password}' = '10000001'
  AND snapshot #>> '{systemLocks,1,password}' = '10000002'
  AND snapshot #>> '{systemLocks,2,password}' = '10000003'
) AS multi_lock_snapshot_ok
FROM public.commercial_supplier_order_versions
WHERE order_id = :'multi_lock_order' AND version = :'multi_lock_version'
\gset

\if :multi_lock_snapshot_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'MULTI_LOCK_SNAPSHOT_INVALID'; END $$;
\endif

-- Non-owner Sales and Operator cannot read the order carrying three locks.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000005',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT count(*) = 0 AS other_sales_multi_denied
FROM public.commercial_supplier_order_versions
WHERE order_id = :'multi_lock_order'
\gset
COMMIT;

BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000003',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT count(*) = 0 AS operator_multi_denied
FROM public.commercial_supplier_order_versions
WHERE order_id = :'multi_lock_order'
\gset
COMMIT;

\if :other_sales_multi_denied
\else
  DO $$ BEGIN RAISE EXCEPTION 'OTHER_SALES_MULTI_LOCK_READ_ALLOWED'; END $$;
\endif
\if :operator_multi_denied
\else
  DO $$ BEGIN RAISE EXCEPTION 'OPERATOR_MULTI_LOCK_READ_ALLOWED'; END $$;
\endif

-- Four locks, non-ascending times and mismatched V1 mirrors are rejected.
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000001',
  true
);
SELECT set_config('request.jwt.claim.role','authenticated',true);
SELECT set_config('test.equipment_supplier_id', :'equipment_supplier_id', true);
SET LOCAL ROLE authenticated;
DO $multi_lock_rejections$
DECLARE
  v_base jsonb := jsonb_build_object(
    'order',jsonb_build_object(
      'supplier','Lock Equipment Supplier','supplierMode','REGISTERED',
      'supplierId',current_setting('test.equipment_supplier_id'),
      'orderDate','2026-12-03','deliveryDate','2027-01-25',
      'systemLockEnabled','true',
      'systemLockTime','2027-02-10T01:30:00.000Z',
      'systemLockPassword','10000001'
    ),
    'lines',jsonb_build_array(jsonb_build_object(
      'id',1,'category','其他费用','name','Rejected lock item','spec','',
      'material','','unit','项','quantity','1','price','1',
      'note','','priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
    ))
  );
BEGIN
  BEGIN
    PERFORM public.save_supplier_order_version(
      '88000000-0000-4000-8000-000000000010',
      NULL,0,
      v_base || jsonb_build_object('systemLocks',jsonb_build_array(
        jsonb_build_object('lockTime','2027-02-10T01:30:00.000Z','password','10000001'),
        jsonb_build_object('lockTime','2027-02-11T01:30:00.000Z','password','10000002'),
        jsonb_build_object('lockTime','2027-02-12T01:30:00.000Z','password','10000003'),
        jsonb_build_object('lockTime','2027-02-13T01:30:00.000Z','password','10000004')
      )),
      1000
    );
    RAISE EXCEPTION 'FOUR_LOCKS_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.save_supplier_order_version(
      '88000000-0000-4000-8000-000000000011',
      NULL,0,
      v_base || jsonb_build_object('systemLocks',jsonb_build_array(
        jsonb_build_object('lockTime','2027-02-12T01:30:00.000Z','password','10000001'),
        jsonb_build_object('lockTime','2027-02-11T01:30:00.000Z','password','10000002')
      )),
      1000
    );
    RAISE EXCEPTION 'NON_ASCENDING_LOCKS_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.save_supplier_order_version(
      '88000000-0000-4000-8000-000000000012',
      NULL,0,
      jsonb_set(
        v_base,
        '{order,systemLockPassword}',
        to_jsonb('19999999'::text),
        false
      ) || jsonb_build_object('systemLocks',jsonb_build_array(
        jsonb_build_object('lockTime','2027-02-10T01:30:00.000Z','password','10000001')
      )),
      1000
    );
    RAISE EXCEPTION 'LOCK_MIRROR_MISMATCH_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;
END;
$multi_lock_rejections$;
COMMIT;
