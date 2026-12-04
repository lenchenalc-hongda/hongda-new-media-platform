\set ON_ERROR_STOP on

INSERT INTO public.organizations(id,name) VALUES
  ('91000000-0000-4000-8000-000000000001','Unified Document Org A'),
  ('91000000-0000-4000-8000-000000000002','Unified Document Org B');

INSERT INTO auth.users(id,email) VALUES
  ('92000000-0000-4000-8000-000000000001','unified-admin@example.test'),
  ('92000000-0000-4000-8000-000000000002','unified-sales@example.test'),
  ('92000000-0000-4000-8000-000000000003','unified-viewer@example.test'),
  ('92000000-0000-4000-8000-000000000004','unified-cross@example.test');

INSERT INTO public.profiles(id,user_id,org_id,full_name,email,role,is_active) VALUES
  ('93000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','Unified Admin','unified-admin@example.test','admin',true),
  ('93000000-0000-4000-8000-000000000002','92000000-0000-4000-8000-000000000002','91000000-0000-4000-8000-000000000001','Unified Sales','unified-sales@example.test','sales',true),
  ('93000000-0000-4000-8000-000000000003','92000000-0000-4000-8000-000000000003','91000000-0000-4000-8000-000000000001','Unified Viewer','unified-viewer@example.test','viewer',true),
  ('93000000-0000-4000-8000-000000000004','92000000-0000-4000-8000-000000000004','91000000-0000-4000-8000-000000000002','Unified Cross','unified-cross@example.test','manager',true);

SELECT set_config(
  'request.jwt.claim.sub',
  '92000000-0000-4000-8000-000000000002',
  false
);

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT quote_id AS contract_id,(version = 1) AS contract_v1_ok
FROM public.confirm_commercial_quote(
  '94000000-0000-4000-8000-000000000001',
  NULL,0,NULL,
  jsonb_build_object(
    'kind','machine_contract','market','domestic','language','zh',
    'currency','CNY','documentNo','HD-C-2612-UNIFIED00001',
    'date','2026-12-03','sellerName','广东宏达印业股份有限公司',
    'buyerName','QA Contract Buyer','salespersonName','Unified Sales',
    'projectName','QA Contract Project','taxStatement','vat13',
    'validity','','deliveryTerms','','paymentTerms','','shippingTerms','',
    'warrantyTerms','12个月','acceptanceTerms','按合同验收',
    'additionalTerms','','sections',jsonb_build_array(jsonb_build_object(
      'id','section-1','title','机器设备','items',jsonb_build_array(jsonb_build_object(
        'id','item-1','name','QA Machine','specification','QA-M1',
        'quantity','1','unit','台','unitPrice','1000','mode','amount','note',''
      ))
    ))
  ),
  1000000
)
\gset
COMMIT;

SELECT (
  latest_version = 1 AND status = 'ISSUED'
) AS contract_issued
FROM public.commercial_confirmed_quotes
WHERE id = :'contract_id'
\gset
SELECT set_config('qa.contract_id', :'contract_id', false);

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
DO $direct_reissue$
BEGIN
  PERFORM *
  FROM public.confirm_commercial_quote(
    '94000000-0000-4000-8000-000000000099',
    current_setting('qa.contract_id')::uuid,1,NULL,
    (
      SELECT snapshot FROM public.commercial_confirmed_quote_versions
      WHERE quote_id = current_setting('qa.contract_id')::uuid AND version = 1
    ),
    1000000
  );
  RAISE EXCEPTION 'DIRECT_REISSUE_WAS_ALLOWED';
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM NOT LIKE '%DRAFT_REQUIRED%'
    AND SQLERRM NOT LIKE '%QUOTE_NOT_RETURNED%'
  THEN
    RAISE;
  END IF;
END;
$direct_reissue$;
COMMIT;

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT result->>'draftId' AS contract_draft_id
FROM public.commercial_quote_return_to_draft(
  :'contract_id',1,'94000000-0000-4000-8000-000000000002'
) AS result
\gset
COMMIT;

SELECT (
  status = 'RETURNED_TO_DRAFT'
) AS contract_returned
FROM public.commercial_confirmed_quotes
WHERE id = :'contract_id'
\gset

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (version = 2) AS contract_v2_ok
FROM public.confirm_commercial_quote(
  '94000000-0000-4000-8000-000000000003',
  :'contract_id',1,:'contract_draft_id',
  (
    SELECT draft_json FROM public.commercial_quotation_drafts
    WHERE id = :'contract_draft_id'
  ),
  1000000
)
\gset
COMMIT;

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT public.commercial_quote_soft_delete(
  :'contract_id',2,'94000000-0000-4000-8000-000000000004'
);
COMMIT;

SELECT (
  q.status = 'DELETED'
  AND q.latest_version = 2
  AND (SELECT count(*) FROM public.commercial_confirmed_quote_versions v
       WHERE v.quote_id = q.id) = 2
) AS contract_lifecycle_ok
FROM public.commercial_confirmed_quotes q
WHERE q.id = :'contract_id'
\gset

-- Supplier order lifecycle
BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT order_id AS supplier_order_id,(version = 1) AS supplier_v1_ok
FROM public.commercial_supplier_order_issue(
  '95000000-0000-4000-8000-000000000001',
  NULL,0,NULL,
  jsonb_build_object(
    'order',jsonb_build_object(
      'supplier','QA Temporary Supplier','supplierMode','TEMPORARY',
      'supplierId','','orderDate','2026-12-03','deliveryDate','2027-01-15',
      'systemLockEnabled','false','systemLockTime','','systemLockPassword',''
    ),
    'lines',jsonb_build_array(jsonb_build_object(
      'id',1,'category','其他费用','name','QA supplier line','spec','',
      'material','','unit','项','quantity','1','price','1','note','',
      'priceType','TEMPORARY','priceSource','MANUAL_TEMPORARY'
    ))
  ),
  1000
)
\gset
SELECT set_config('qa.supplier_order_id', :'supplier_order_id', false);
COMMIT;

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT result->>'draftId' AS supplier_draft_id
FROM public.commercial_supplier_order_return_to_draft(
  :'supplier_order_id',1,'95000000-0000-4000-8000-000000000002'
) AS result
\gset
SELECT set_config(
  'qa.supplier_snapshot',
  (
    SELECT draft_json::text
    FROM public.commercial_supplier_order_drafts
    WHERE id = :'supplier_draft_id'
  ),
  false
);
COMMIT;

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (version = 2) AS supplier_v2_ok
FROM public.commercial_supplier_order_issue(
  '95000000-0000-4000-8000-000000000003',
  :'supplier_order_id',1,:'supplier_draft_id',
  (
    SELECT draft_json FROM public.commercial_supplier_order_drafts
    WHERE id = :'supplier_draft_id'
  ),
  1000
)
\gset
COMMIT;

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT public.commercial_supplier_order_soft_delete(
  :'supplier_order_id',2,'95000000-0000-4000-8000-000000000004'
);
COMMIT;

SELECT (
  o.status = 'DELETED'
  AND o.latest_version = 2
  AND (SELECT count(*) FROM public.commercial_supplier_order_versions v
       WHERE v.order_id = o.id) = 2
) AS supplier_lifecycle_ok
FROM public.commercial_supplier_orders o
WHERE o.id = :'supplier_order_id'
\gset

-- Statement lifecycle
BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (result->>'statementId')::uuid AS statement_id
FROM public.commercial_statement_issue(
  '96000000-0000-4000-8000-000000000001',
  NULL,0,NULL,
  jsonb_build_object(
    'customer','QA Statement Customer','contact','QA Contact',
    'month','2026-12','documentNo','DZ-QA-UNIFIED-001',
    'issueDate','2026-12-03','opening','0','notes','QA',
    'entries',jsonb_build_array(jsonb_build_object(
      'id','line-1','date','2026-12-03','reference','DN-1',
      'description','QA item','quantity','1','unit','件','price','10',
      'receipt','0','remark',''
    ))
  ),
  1000
) AS result
\gset
SELECT set_config('qa.statement_id', :'statement_id', false);
COMMIT;

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT result->>'draftId' AS statement_draft_id
FROM public.commercial_statement_return_to_draft(
  :'statement_id',1,'96000000-0000-4000-8000-000000000002'
) AS result
\gset
COMMIT;

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (result->>'version')::integer = 2 AS statement_v2_ok
FROM public.commercial_statement_issue(
  '96000000-0000-4000-8000-000000000003',
  :'statement_id',1,:'statement_draft_id',
  (
    SELECT statement_json FROM public.commercial_statement_drafts
    WHERE id = :'statement_draft_id'
  ),
  1000
) AS result
\gset
COMMIT;

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT public.commercial_statement_soft_delete(
  :'statement_id',2,'96000000-0000-4000-8000-000000000004'
);
COMMIT;

SELECT (
  s.status = 'DELETED'
  AND s.latest_version = 2
  AND (SELECT count(*) FROM public.commercial_statement_versions v
       WHERE v.statement_id = s.id) = 2
) AS statement_lifecycle_ok
FROM public.commercial_statements s
WHERE s.id = :'statement_id'
\gset

SELECT set_config(
  'request.jwt.claim.sub',
  '92000000-0000-4000-8000-000000000002',
  false
);
BEGIN;
SET LOCAL ROLE authenticated;
DO $source_link_guard$
DECLARE
  v_id uuid;
BEGIN
  BEGIN
    INSERT INTO public.commercial_quotation_drafts (
      org_id,owner_profile_id,updated_by_profile_id,draft_json,
      document_no,buyer_name,project_name,language,revision,status,
      source_confirmed_quote_id,source_confirmed_version
    ) VALUES (
      '91000000-0000-4000-8000-000000000001',
      '93000000-0000-4000-8000-000000000002',
      '93000000-0000-4000-8000-000000000002',
      '{}'::jsonb,'QA-FORGED-QUOTE','','','zh',1,'active',
      current_setting('qa.contract_id')::uuid,1
    );
    RAISE EXCEPTION 'FORGED_QUOTE_SOURCE_INSERT_ALLOWED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%FORGED_QUOTE_SOURCE_INSERT_ALLOWED%' THEN RAISE; END IF;
  END;

  INSERT INTO public.commercial_quotation_drafts (
    org_id,owner_profile_id,updated_by_profile_id,draft_json,
    document_no,buyer_name,project_name,language,revision,status
  ) VALUES (
    '91000000-0000-4000-8000-000000000001',
    '93000000-0000-4000-8000-000000000002',
    '93000000-0000-4000-8000-000000000002',
    '{}'::jsonb,'QA-SOURCE-UPDATE','','','zh',1,'active'
  ) RETURNING id INTO v_id;
  BEGIN
    UPDATE public.commercial_quotation_drafts
    SET source_confirmed_quote_id = current_setting('qa.contract_id')::uuid,
        source_confirmed_version = 1
    WHERE id = v_id;
    RAISE EXCEPTION 'QUOTE_SOURCE_MUTATION_ALLOWED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%QUOTE_SOURCE_MUTATION_ALLOWED%' THEN RAISE; END IF;
  END;

  BEGIN
    INSERT INTO public.commercial_supplier_order_drafts (
      org_id,owner_profile_id,updated_by_profile_id,draft_json,
      supplier_name,revision,status,source_order_id,source_order_version
    ) VALUES (
      '91000000-0000-4000-8000-000000000001',
      '93000000-0000-4000-8000-000000000002',
      '93000000-0000-4000-8000-000000000002',
      '{}'::jsonb,'QA forged supplier',1,'active',
      current_setting('qa.supplier_order_id')::uuid,1
    );
    RAISE EXCEPTION 'FORGED_SUPPLIER_SOURCE_INSERT_ALLOWED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%FORGED_SUPPLIER_SOURCE_INSERT_ALLOWED%' THEN RAISE; END IF;
  END;

  INSERT INTO public.commercial_supplier_order_drafts (
    org_id,owner_profile_id,updated_by_profile_id,draft_json,
    supplier_name,revision,status
  ) VALUES (
    '91000000-0000-4000-8000-000000000001',
    '93000000-0000-4000-8000-000000000002',
    '93000000-0000-4000-8000-000000000002',
    current_setting('qa.supplier_snapshot')::jsonb,
    'QA source update supplier',1,'active'
  ) RETURNING id INTO v_id;
  BEGIN
    UPDATE public.commercial_supplier_order_drafts
    SET source_order_id = current_setting('qa.supplier_order_id')::uuid,
        source_order_version = 1
    WHERE id = v_id;
    RAISE EXCEPTION 'SUPPLIER_SOURCE_MUTATION_ALLOWED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%SUPPLIER_SOURCE_MUTATION_ALLOWED%' THEN RAISE; END IF;
  END;

  BEGIN
    INSERT INTO public.commercial_statement_drafts (
      org_id,owner_profile_id,updated_by_profile_id,statement_json,
      document_no,customer_name,statement_month,revision,status,
      source_statement_id,source_statement_version
    ) VALUES (
      '91000000-0000-4000-8000-000000000001',
      '93000000-0000-4000-8000-000000000002',
      '93000000-0000-4000-8000-000000000002',
      '{}'::jsonb,'QA-FORGED-STMT','','2026-12',1,'active',
      current_setting('qa.statement_id')::uuid,1
    );
    RAISE EXCEPTION 'FORGED_STATEMENT_SOURCE_INSERT_ALLOWED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%FORGED_STATEMENT_SOURCE_INSERT_ALLOWED%' THEN RAISE; END IF;
  END;

  INSERT INTO public.commercial_statement_drafts (
    org_id,owner_profile_id,updated_by_profile_id,statement_json,
    document_no,customer_name,statement_month,revision,status
  ) VALUES (
    '91000000-0000-4000-8000-000000000001',
    '93000000-0000-4000-8000-000000000002',
    '93000000-0000-4000-8000-000000000002',
    '{}'::jsonb,'QA-SOURCE-STMT','','2026-12',1,'active'
  ) RETURNING id INTO v_id;
  BEGIN
    UPDATE public.commercial_statement_drafts
    SET source_statement_id = current_setting('qa.statement_id')::uuid,
        source_statement_version = 1
    WHERE id = v_id;
    RAISE EXCEPTION 'STATEMENT_SOURCE_MUTATION_ALLOWED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%STATEMENT_SOURCE_MUTATION_ALLOWED%' THEN RAISE; END IF;
  END;
END;
$source_link_guard$;
COMMIT;

BEGIN;
SET LOCAL ROLE authenticated;
SELECT (
  (SELECT count(*) FROM public.commercial_confirmed_quote_versions) = 2
  AND (SELECT count(*) FROM public.commercial_supplier_order_versions) = 2
  AND (SELECT count(*) FROM public.commercial_statement_versions) = 2
) AS owner_read_scope_ok
\gset
COMMIT;

SELECT set_config(
  'request.jwt.claim.sub',
  '92000000-0000-4000-8000-000000000003',
  false
);
BEGIN;
SET LOCAL ROLE authenticated;
SELECT (
  (SELECT count(*) FROM public.commercial_confirmed_quote_versions) = 0
  AND (SELECT count(*) FROM public.commercial_supplier_order_versions) = 0
  AND (SELECT count(*) FROM public.commercial_statement_versions) = 0
  AND (SELECT count(*) FROM public.commercial_statement_drafts) = 0
) AS viewer_read_scope_denied
\gset
COMMIT;

SELECT set_config(
  'request.jwt.claim.sub',
  '92000000-0000-4000-8000-000000000004',
  false
);
BEGIN;
SET LOCAL ROLE authenticated;
SELECT (
  (SELECT count(*) FROM public.commercial_confirmed_quote_versions) = 0
  AND (SELECT count(*) FROM public.commercial_supplier_order_versions) = 0
  AND (SELECT count(*) FROM public.commercial_statement_versions) = 0
  AND (SELECT count(*) FROM public.commercial_statement_drafts) = 0
) AS cross_org_read_scope_denied
\gset
COMMIT;

SELECT set_config(
  'request.jwt.claim.sub',
  '92000000-0000-4000-8000-000000000001',
  false
);
BEGIN;
SET LOCAL ROLE authenticated;
SELECT (
  (SELECT count(*) FROM public.commercial_confirmed_quote_versions) = 2
  AND (SELECT count(*) FROM public.commercial_supplier_order_versions) = 2
  AND (SELECT count(*) FROM public.commercial_statement_versions) = 2
) AS admin_read_scope_ok
\gset
COMMIT;

SELECT (
  NOT has_function_privilege(
    'authenticated',
    'public.save_supplier_order_version(uuid,uuid,integer,jsonb,bigint)',
    'EXECUTE'
  )
  AND has_function_privilege(
    'authenticated',
    'public.commercial_supplier_order_issue(uuid,uuid,integer,uuid,jsonb,bigint)',
    'EXECUTE'
  )
) AS supplier_issue_privilege_ok
\gset

\if :contract_v1_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'MACHINE_CONTRACT_V1_FAILED'; END $$;
\endif
\if :contract_returned
\else
  DO $$ BEGIN RAISE EXCEPTION 'MACHINE_CONTRACT_RETURN_FAILED'; END $$;
\endif
\if :contract_v2_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'MACHINE_CONTRACT_V2_FAILED'; END $$;
\endif
\if :contract_lifecycle_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'MACHINE_CONTRACT_DELETE_FAILED'; END $$;
\endif
\if :supplier_v1_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'SUPPLIER_V1_FAILED'; END $$;
\endif
\if :supplier_v2_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'SUPPLIER_V2_FAILED'; END $$;
\endif
\if :supplier_lifecycle_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'SUPPLIER_DELETE_FAILED'; END $$;
\endif
\if :statement_v2_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'STATEMENT_V2_FAILED'; END $$;
\endif
\if :statement_lifecycle_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'STATEMENT_DELETE_FAILED'; END $$;
\endif
\if :owner_read_scope_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'OWNER_READ_SCOPE_FAILED'; END $$;
\endif
\if :viewer_read_scope_denied
\else
  DO $$ BEGIN RAISE EXCEPTION 'VIEWER_READ_SCOPE_FAILED'; END $$;
\endif
\if :cross_org_read_scope_denied
\else
  DO $$ BEGIN RAISE EXCEPTION 'CROSS_ORG_READ_SCOPE_FAILED'; END $$;
\endif
\if :admin_read_scope_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'ADMIN_READ_SCOPE_FAILED'; END $$;
\endif
\if :supplier_issue_privilege_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'SUPPLIER_ISSUE_PRIVILEGE_FAILED'; END $$;
\endif
