\set ON_ERROR_STOP on

SELECT set_config(
  'request.jwt.claim.sub',
  '92000000-0000-4000-8000-000000000002',
  false
);

INSERT INTO public.commercial_statement_drafts (
  org_id,owner_profile_id,updated_by_profile_id,statement_json,
  document_no,customer_name,statement_month,revision,status
) VALUES (
  '91000000-0000-4000-8000-000000000001',
  '93000000-0000-4000-8000-000000000002',
  '93000000-0000-4000-8000-000000000002',
  jsonb_build_object(
    'customer','Amount Validation Customer','contact','QA',
    'month','2026-12','documentNo','DZ-QA-AMOUNT-MISMATCH',
    'issueDate','2026-12-04','opening','0','notes','QA amount validation',
    'entries',jsonb_build_array(jsonb_build_object(
      'id','line-1','date','2026-12-04','reference','DN-AMOUNT',
      'description','QA item','quantity','2','unit','件','price','10.50',
      'receipt','5.00','remark',''
    ))
  ),
  'DZ-QA-AMOUNT-MISMATCH','Amount Validation Customer','2026-12',1,'active'
) RETURNING id AS mismatch_draft_id
\gset
SELECT set_config('qa.mismatch_draft_id', :'mismatch_draft_id', false);

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
DO $forged_total$
BEGIN
  BEGIN
    PERFORM public.commercial_statement_issue(
      '97000000-0000-4000-8000-000000000001',
      NULL,0,current_setting('qa.mismatch_draft_id')::uuid,
      jsonb_build_object(
        'customer','Amount Validation Customer','contact','QA',
        'month','2026-12','documentNo','DZ-QA-AMOUNT-MISMATCH',
        'issueDate','2026-12-04','opening','0','notes','QA amount validation',
        'entries',jsonb_build_array(jsonb_build_object(
          'id','line-1','date','2026-12-04','reference','DN-AMOUNT',
          'description','QA item','quantity','2','unit','件','price','10.50',
          'receipt','5.00','remark',''
        ))
      ),
      1601
    );
    RAISE EXCEPTION 'FORGED_TOTAL_WAS_ACCEPTED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%STATEMENT_TOTAL_MISMATCH%' THEN
      RAISE;
    END IF;
  END;
END;
$forged_total$;
COMMIT;

SELECT (
  NOT EXISTS (
    SELECT 1 FROM public.commercial_statements
    WHERE document_no = 'DZ-QA-AMOUNT-MISMATCH'
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.commercial_statement_versions
    WHERE request_id = '97000000-0000-4000-8000-000000000001'
  )
  AND (
    SELECT status = 'active' AND revision = 1
    FROM public.commercial_statement_drafts
    WHERE id = :'mismatch_draft_id'
  )
) AS forged_total_rolled_back
\gset

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
DO $invalid_quantity$
BEGIN
  BEGIN
    PERFORM public.commercial_statement_issue(
      '97000000-0000-4000-8000-000000000002',
      NULL,0,NULL,
      jsonb_build_object(
        'customer','Invalid Quantity Customer','contact','QA',
        'month','2026-12','documentNo','DZ-QA-AMOUNT-INVALID',
        'issueDate','2026-12-04','opening','0','notes','',
        'entries',jsonb_build_array(jsonb_build_object(
          'id','line-1','date','2026-12-04','reference','DN-INVALID',
          'description','Invalid item','quantity','NaN','unit','件','price','1',
          'receipt','','remark',''
        ))
      ),
      0
    );
    RAISE EXCEPTION 'INVALID_QUANTITY_WAS_ACCEPTED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%STATEMENT_AMOUNT_INVALID%' THEN
      RAISE;
    END IF;
  END;
END;
$invalid_quantity$;
COMMIT;

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
DO $out_of_range$
BEGIN
  BEGIN
    PERFORM public.commercial_statement_issue(
      '97000000-0000-4000-8000-000000000003',
      NULL,0,NULL,
      jsonb_build_object(
        'customer','Overflow Customer','contact','QA',
        'month','2026-12','documentNo','DZ-QA-AMOUNT-OVERFLOW',
        'issueDate','2026-12-04','opening','0','notes','',
        'entries',jsonb_build_array(jsonb_build_object(
          'id','line-1','date','2026-12-04','reference','DN-OVERFLOW',
          'description','Overflow item','quantity','1','unit','件',
          'price','90071992547410.00','receipt','','remark',''
        ))
      ),
      0
    );
    RAISE EXCEPTION 'OUT_OF_RANGE_AMOUNT_WAS_ACCEPTED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%STATEMENT_AMOUNT_OUT_OF_RANGE%' THEN
      RAISE;
    END IF;
  END;
END;
$out_of_range$;
COMMIT;

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT result->>'statementId' AS negative_statement_id,
       (result->>'version')::integer AS negative_statement_version
FROM public.commercial_statement_issue(
  '97000000-0000-4000-8000-000000000004',
  NULL,0,NULL,
  jsonb_build_object(
    'customer','Negative Balance Customer','contact','QA',
    'month','2026-12','documentNo','DZ-QA-AMOUNT-NEGATIVE',
    'issueDate','2026-12-04','opening','-100.00','notes','Valid negative balance',
    'entries',jsonb_build_array(jsonb_build_object(
      'id','line-1','date','2026-12-04','reference','DN-NEGATIVE',
      'description','Valid negative balance item','quantity','1','unit','件',
      'price','10.00','receipt','','remark',''
    ))
  ),
  -9000
) AS result
\gset
SELECT set_config('qa.negative_statement_id', :'negative_statement_id', false);
COMMIT;

SELECT (
  total_cents = -9000
  AND version = 1
) AS negative_balance_result_ok
FROM public.commercial_statement_versions
WHERE statement_id = :'negative_statement_id'
  AND version = :negative_statement_version
\gset

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT result->>'statementId' AS rounding_statement_id
FROM public.commercial_statement_issue(
  '97000000-0000-4000-8000-000000000005',
  NULL,0,NULL,
  jsonb_build_object(
    'customer','Rounding Customer','contact','QA',
    'month','2026-12','documentNo','DZ-QA-AMOUNT-ROUNDING',
    'issueDate','2026-12-04','opening','0','notes','Half-cent rounding',
    'entries',jsonb_build_array(jsonb_build_object(
      'id','line-1','date','2026-12-04','reference','DN-ROUNDING',
      'description','Half cent item','quantity','0.0500','unit','件',
      'price','0.10','receipt','','remark',''
    ))
  ),
  1
) AS result
\gset
COMMIT;

SELECT (total_cents = 1) AS half_cent_rounding_ok
FROM public.commercial_statement_versions
WHERE statement_id = :'rounding_statement_id'
  AND version = 1
\gset

DO $trigger_guard$
BEGIN
  BEGIN
    INSERT INTO public.commercial_statement_versions (
      org_id,statement_id,version,request_id,snapshot,customer_name,
      statement_month,total_cents,issued_by_profile_id
    ) VALUES (
      '91000000-0000-4000-8000-000000000001',
      current_setting('qa.negative_statement_id')::uuid,99,
      '97000000-0000-4000-8000-000000000099',
      jsonb_build_object(
        'customer','Negative Balance Customer','contact','QA',
        'month','2026-12','documentNo','DZ-QA-AMOUNT-NEGATIVE',
        'issueDate','2026-12-04','opening','-100.00','notes','Tampered',
        'entries',jsonb_build_array(jsonb_build_object(
          'id','line-1','date','2026-12-04','reference','DN-NEGATIVE',
          'description','Tampered total','quantity','1','unit','件',
          'price','10.00','receipt','','remark',''
        ))
      ),
      'Negative Balance Customer','2026-12',999999,
      '93000000-0000-4000-8000-000000000002'
    );
    RAISE EXCEPTION 'TAMPERED_VERSION_WAS_ACCEPTED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%STATEMENT_TOTAL_MISMATCH%' THEN
      RAISE;
    END IF;
  END;
END;
$trigger_guard$;

SELECT (
  NOT EXISTS (
    SELECT 1 FROM public.commercial_statement_versions
    WHERE request_id = '97000000-0000-4000-8000-000000000099'
  )
) AS version_trigger_guard_ok
\gset

\if :forged_total_rolled_back
\else
  DO $$ BEGIN RAISE EXCEPTION 'FORGED_STATEMENT_TOTAL_NOT_ROLLED_BACK'; END $$;
\endif
\if :negative_balance_result_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'VALID_NEGATIVE_BALANCE_REJECTED'; END $$;
\endif
\if :half_cent_rounding_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'HALF_CENT_ROUNDING_FAILED'; END $$;
\endif
\if :version_trigger_guard_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'VERSION_TOTAL_TRIGGER_FAILED'; END $$;
\endif

SELECT 'COMMERCIAL_STATEMENT_AMOUNT_VALIDATION=PASS' AS result;
