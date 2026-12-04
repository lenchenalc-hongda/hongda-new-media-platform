\set ON_ERROR_STOP on

DO $decimal_parity$
DECLARE
  v_case record;
  v_actual bigint;
BEGIN
  FOR v_case IN
    SELECT * FROM (VALUES
      ('10', 1000::bigint),
      ('10.5', 1050::bigint),
      ('10.50', 1050::bigint),
      ('10.05', 1005::bigint),
      ('0.5', 50::bigint),
      ('0.05', 5::bigint),
      ('0.1', 10::bigint),
      ('1.9', 190::bigint),
      ('2.99', 299::bigint),
      ('-1.5', -150::bigint),
      ('-0.5', -50::bigint),
      ('0', 0::bigint)
    ) AS cases(input, expected)
  LOOP
    v_actual := public.commercial_statement_safe_cents(
      v_case.input, true, 'decimal_parity'
    );
    IF v_actual IS DISTINCT FROM v_case.expected THEN
      RAISE EXCEPTION 'DECIMAL_CENTS_MISMATCH:%:%:%',
        v_case.input, v_case.expected, v_actual;
    END IF;
  END LOOP;
END;
$decimal_parity$;

DO $decimal_rejections$
BEGIN
  BEGIN
    PERFORM public.commercial_statement_safe_cents('-1.5', false, 'negative_price');
    RAISE EXCEPTION 'NEGATIVE_PRICE_WAS_ACCEPTED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%STATEMENT_AMOUNT_INVALID%' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.commercial_statement_safe_cents('1.234', true, 'precision');
    RAISE EXCEPTION 'THREE_DECIMAL_PRICE_WAS_ACCEPTED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%STATEMENT_AMOUNT_INVALID%' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.commercial_statement_safe_cents('90071992547409.92', true, 'overflow');
    RAISE EXCEPTION 'OVERFLOW_PRICE_WAS_ACCEPTED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%STATEMENT_AMOUNT_OUT_OF_RANGE%' THEN RAISE; END IF;
  END;
END;
$decimal_rejections$;

CREATE TEMP TABLE qa_decimal_statement_snapshot AS
SELECT jsonb_build_object(
  'customer','QA Decimal Customer','contact','QA',
  'month','2026-12','documentNo','DZ-QA-DECIMAL-VALID',
  'issueDate','2026-12-04','opening','-1.5','notes','Decimal cents QA',
  'entries',jsonb_build_array(jsonb_build_object(
    'id','line-1','date','2026-12-04','reference','DN-DECIMAL',
    'description','Decimal item','quantity','1','unit','件','price','10.5',
    'receipt','0.5','remark',''
  ))
) AS snapshot;

SELECT (
  public.commercial_statement_computed_total(snapshot) = 850
) AS database_computed_total_ok
FROM qa_decimal_statement_snapshot
\gset

INSERT INTO public.commercial_statement_drafts (
  id,org_id,owner_profile_id,updated_by_profile_id,statement_json,
  document_no,customer_name,statement_month,revision,status
) SELECT
  '98300000-0000-4000-8000-000000000001',
  '91000000-0000-4000-8000-000000000001',
  '93000000-0000-4000-8000-000000000002',
  '93000000-0000-4000-8000-000000000002',
  jsonb_set(snapshot,'{documentNo}','"DZ-QA-DECIMAL-WRONG"'),
  'DZ-QA-DECIMAL-WRONG','QA Decimal Customer','2026-12',1,'active'
FROM qa_decimal_statement_snapshot;

SELECT set_config(
  'request.jwt.claim.sub',
  '92000000-0000-4000-8000-000000000002',
  false
);

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
DO $wrong_total$
BEGIN
  BEGIN
    PERFORM public.commercial_statement_issue(
      '98300000-0000-4000-8000-000000000101',
      NULL,0,'98300000-0000-4000-8000-000000000001',
      (
        SELECT statement_json FROM public.commercial_statement_drafts
        WHERE id='98300000-0000-4000-8000-000000000001'
      ),
      851
    );
    RAISE EXCEPTION 'WRONG_DECIMAL_TOTAL_WAS_ACCEPTED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%STATEMENT_TOTAL_MISMATCH%' THEN RAISE; END IF;
  END;
END;
$wrong_total$;
COMMIT;

SELECT (
  NOT EXISTS (
    SELECT 1 FROM public.commercial_statements
    WHERE document_no='DZ-QA-DECIMAL-WRONG'
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.commercial_statement_versions
    WHERE request_id='98300000-0000-4000-8000-000000000101'
  )
  AND (
    SELECT status='active' AND revision=1
    FROM public.commercial_statement_drafts
    WHERE id='98300000-0000-4000-8000-000000000001'
  )
) AS wrong_total_transaction_ok
\gset

INSERT INTO public.commercial_statement_drafts (
  id,org_id,owner_profile_id,updated_by_profile_id,statement_json,
  document_no,customer_name,statement_month,revision,status
) SELECT
  '98300000-0000-4000-8000-000000000002',
  '91000000-0000-4000-8000-000000000001',
  '93000000-0000-4000-8000-000000000002',
  '93000000-0000-4000-8000-000000000002',
  snapshot,
  'DZ-QA-DECIMAL-VALID','QA Decimal Customer','2026-12',1,'active'
FROM qa_decimal_statement_snapshot;

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT result->>'statementId' AS decimal_statement_id,
       result->>'version' AS decimal_statement_version
FROM public.commercial_statement_issue(
  '98300000-0000-4000-8000-000000000102',
  NULL,0,'98300000-0000-4000-8000-000000000002',
  (
    SELECT statement_json FROM public.commercial_statement_drafts
    WHERE id='98300000-0000-4000-8000-000000000002'
  ),
  850
) AS result
\gset
COMMIT;

SELECT set_config('qa.decimal_statement_id', :'decimal_statement_id', false);

SELECT (
  version.total_cents = 850
  AND statement.latest_version = 1
  AND statement.status = 'ISSUED'
  AND draft.status = 'archived'
) AS correct_total_lifecycle_ok
FROM public.commercial_statement_versions version
JOIN public.commercial_statements statement
  ON statement.id = version.statement_id
JOIN public.commercial_statement_drafts draft
  ON draft.id = '98300000-0000-4000-8000-000000000002'
WHERE version.statement_id = :'decimal_statement_id'
  AND version.version = 1
\gset

BEGIN;
SELECT set_config('request.jwt.claim.role','authenticated',true);
SET LOCAL ROLE authenticated;
SELECT (
  result->>'status' = 'REPLAYED'
  AND result->>'statementId' = current_setting('qa.decimal_statement_id')
  AND (result->>'version')::integer = 1
) AS decimal_idempotency_ok
FROM public.commercial_statement_issue(
  '98300000-0000-4000-8000-000000000102',
  current_setting('qa.decimal_statement_id')::uuid,
  1,'98300000-0000-4000-8000-000000000002',
  (
    SELECT statement_json FROM public.commercial_statement_drafts
    WHERE id='98300000-0000-4000-8000-000000000002'
  ),
  850
) AS result
\gset
COMMIT;

SELECT (
  count(*) = 1
) AS decimal_replay_single_version
FROM public.commercial_statement_versions
WHERE statement_id = :'decimal_statement_id'
\gset

DO $decimal_trigger_guard$
BEGIN
  BEGIN
    INSERT INTO public.commercial_statement_versions (
      org_id,statement_id,version,request_id,snapshot,customer_name,
      statement_month,total_cents,issued_by_profile_id
    ) VALUES (
      '91000000-0000-4000-8000-000000000001',
      current_setting('qa.decimal_statement_id')::uuid,99,
      '98300000-0000-4000-8000-000000000199',
      (SELECT snapshot FROM qa_decimal_statement_snapshot),
      'QA Decimal Customer','2026-12',849,
      '93000000-0000-4000-8000-000000000002'
    );
    RAISE EXCEPTION 'DECIMAL_TRIGGER_MISMATCH_WAS_ACCEPTED';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%STATEMENT_TOTAL_MISMATCH%' THEN RAISE; END IF;
  END;
END;
$decimal_trigger_guard$;

SELECT (
  NOT EXISTS (
    SELECT 1 FROM public.commercial_statement_versions
    WHERE request_id='98300000-0000-4000-8000-000000000199'
  )
) AS decimal_trigger_ok
\gset

\if :database_computed_total_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'DECIMAL_DATABASE_TOTAL_FAILED'; END $$;
\endif
\if :wrong_total_transaction_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'DECIMAL_WRONG_TOTAL_TRANSACTION_FAILED'; END $$;
\endif
\if :correct_total_lifecycle_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'DECIMAL_CORRECT_TOTAL_LIFECYCLE_FAILED'; END $$;
\endif
\if :decimal_idempotency_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'DECIMAL_IDEMPOTENCY_FAILED'; END $$;
\endif
\if :decimal_replay_single_version
\else
  DO $$ BEGIN RAISE EXCEPTION 'DECIMAL_REPLAY_VERSION_FAILED'; END $$;
\endif
\if :decimal_trigger_ok
\else
  DO $$ BEGIN RAISE EXCEPTION 'DECIMAL_TRIGGER_FAILED'; END $$;
\endif

SELECT 'COMMERCIAL_STATEMENT_DECIMAL_CENTS_FIX=PASS' AS result;
