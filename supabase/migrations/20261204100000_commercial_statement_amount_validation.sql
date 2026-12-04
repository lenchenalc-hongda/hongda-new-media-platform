BEGIN;

CREATE OR REPLACE FUNCTION public.commercial_statement_safe_cents(
  p_value text,
  p_allow_negative boolean,
  p_field text
) RETURNS bigint
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $safe_cents$
DECLARE
  v_text text := btrim(COALESCE(p_value, ''));
  v_unsigned text;
  v_whole text;
  v_fraction text;
  v_cents numeric;
BEGIN
  IF v_text !~ '^-?[0-9]+(\.[0-9]{1,2})?$' THEN
    RAISE EXCEPTION 'STATEMENT_AMOUNT_INVALID:%', p_field
      USING ERRCODE = '22023';
  END IF;
  IF v_text LIKE '-%' AND NOT p_allow_negative THEN
    RAISE EXCEPTION 'STATEMENT_AMOUNT_INVALID:%', p_field
      USING ERRCODE = '22023';
  END IF;
  v_unsigned := CASE WHEN v_text LIKE '-%' THEN substr(v_text, 2) ELSE v_text END;
  v_whole := split_part(v_unsigned, '.', 1);
  v_fraction := split_part(v_unsigned, '.', 2);
  v_cents := v_whole::numeric * 100
    + COALESCE(NULLIF(v_fraction, '')::numeric, 0);
  IF v_cents > 9007199254740991 THEN
    RAISE EXCEPTION 'STATEMENT_AMOUNT_OUT_OF_RANGE:%', p_field
      USING ERRCODE = '22003';
  END IF;
  RETURN (CASE WHEN v_text LIKE '-%' THEN -v_cents ELSE v_cents END)::bigint;
EXCEPTION
  WHEN numeric_value_out_of_range OR invalid_text_representation THEN
    RAISE EXCEPTION 'STATEMENT_AMOUNT_OUT_OF_RANGE:%', p_field
      USING ERRCODE = '22003';
END;
$safe_cents$;

CREATE OR REPLACE FUNCTION public.commercial_statement_safe_quantity(p_value text)
RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $safe_quantity$
DECLARE
  v_text text := btrim(COALESCE(p_value, ''));
  v_quantity numeric;
BEGIN
  IF v_text !~ '^[0-9]+(\.[0-9]{1,4})?$' THEN
    RAISE EXCEPTION 'STATEMENT_AMOUNT_INVALID:quantity'
      USING ERRCODE = '22023';
  END IF;
  v_quantity := v_text::numeric;
  IF v_quantity <= 0 THEN
    RAISE EXCEPTION 'STATEMENT_AMOUNT_INVALID:quantity'
      USING ERRCODE = '22023';
  END IF;
  RETURN v_quantity;
EXCEPTION
  WHEN numeric_value_out_of_range OR invalid_text_representation THEN
    RAISE EXCEPTION 'STATEMENT_AMOUNT_OUT_OF_RANGE:quantity'
      USING ERRCODE = '22003';
END;
$safe_quantity$;

CREATE OR REPLACE FUNCTION public.commercial_statement_computed_total(p_snapshot jsonb)
RETURNS bigint
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $computed_total$
DECLARE
  v_key text;
  v_entry jsonb;
  v_entries jsonb;
  v_opening bigint;
  v_quantity numeric;
  v_price bigint;
  v_receipt bigint;
  v_amount numeric;
  v_total numeric;
BEGIN
  IF p_snapshot IS NULL OR jsonb_typeof(p_snapshot) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'STATEMENT_SNAPSHOT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  FOREACH v_key IN ARRAY ARRAY[
    'customer','contact','month','documentNo','issueDate','opening','notes'
  ] LOOP
    IF jsonb_typeof(p_snapshot -> v_key) IS DISTINCT FROM 'string' THEN
      RAISE EXCEPTION 'STATEMENT_SNAPSHOT_INVALID:%', v_key
        USING ERRCODE = '22023';
    END IF;
  END LOOP;
  IF p_snapshot ? 'customerReferenceId'
    AND jsonb_typeof(p_snapshot -> 'customerReferenceId') IS DISTINCT FROM 'string'
  THEN
    RAISE EXCEPTION 'STATEMENT_SNAPSHOT_INVALID:customerReferenceId'
      USING ERRCODE = '22023';
  END IF;
  v_entries := p_snapshot -> 'entries';
  IF jsonb_typeof(v_entries) IS DISTINCT FROM 'array'
    OR jsonb_array_length(v_entries) < 1
    OR jsonb_array_length(v_entries) > 300
  THEN
    RAISE EXCEPTION 'STATEMENT_SNAPSHOT_INVALID:entries'
      USING ERRCODE = '22023';
  END IF;
  IF btrim(COALESCE(p_snapshot ->> 'customer', '')) = ''
    OR btrim(COALESCE(p_snapshot ->> 'documentNo', '')) = ''
    OR btrim(COALESCE(p_snapshot ->> 'issueDate', '')) = ''
    OR COALESCE(p_snapshot ->> 'month', '') !~ '^[0-9]{4}-[0-9]{2}$'
  THEN
    RAISE EXCEPTION 'STATEMENT_SNAPSHOT_INVALID:required'
      USING ERRCODE = '22023';
  END IF;

  v_opening := public.commercial_statement_safe_cents(
    p_snapshot ->> 'opening', true, 'opening'
  );
  v_total := v_opening;
  FOR v_entry IN
    SELECT value FROM jsonb_array_elements(v_entries) AS item(value)
  LOOP
    IF jsonb_typeof(v_entry) IS DISTINCT FROM 'object' THEN
      RAISE EXCEPTION 'STATEMENT_SNAPSHOT_INVALID:entry'
        USING ERRCODE = '22023';
    END IF;
    FOREACH v_key IN ARRAY ARRAY[
      'id','date','reference','description','quantity','unit','price','receipt','remark'
    ] LOOP
      IF jsonb_typeof(v_entry -> v_key) IS DISTINCT FROM 'string'
        OR length(COALESCE(v_entry ->> v_key, '')) > 3000
      THEN
        RAISE EXCEPTION 'STATEMENT_SNAPSHOT_INVALID:%', v_key
          USING ERRCODE = '22023';
      END IF;
    END LOOP;
    IF left(COALESCE(v_entry ->> 'date', ''), 7) <> p_snapshot ->> 'month' THEN
      RAISE EXCEPTION 'STATEMENT_SNAPSHOT_INVALID:entry_date'
        USING ERRCODE = '22023';
    END IF;
    IF btrim(COALESCE(v_entry ->> 'description', '')) = '' THEN
      RAISE EXCEPTION 'STATEMENT_SNAPSHOT_INVALID:description'
        USING ERRCODE = '22023';
    END IF;
    v_quantity := public.commercial_statement_safe_quantity(v_entry ->> 'quantity');
    v_price := public.commercial_statement_safe_cents(
      v_entry ->> 'price', false, 'price'
    );
    v_amount := round(v_quantity * v_price);
    IF abs(v_amount) > 9007199254740991 THEN
      RAISE EXCEPTION 'STATEMENT_AMOUNT_OUT_OF_RANGE:amount'
        USING ERRCODE = '22003';
    END IF;
    IF btrim(COALESCE(v_entry ->> 'receipt', '')) = '' THEN
      v_receipt := 0;
    ELSE
      v_receipt := public.commercial_statement_safe_cents(
        v_entry ->> 'receipt', false, 'receipt'
      );
    END IF;
    v_total := v_total + v_amount - v_receipt;
    IF abs(v_total) > 9007199254740991 THEN
      RAISE EXCEPTION 'STATEMENT_AMOUNT_OUT_OF_RANGE:total'
        USING ERRCODE = '22003';
    END IF;
  END LOOP;
  RETURN v_total::bigint;
END;
$computed_total$;

CREATE OR REPLACE FUNCTION public.commercial_statement_version_amount_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $amount_guard$
DECLARE
  v_total bigint;
BEGIN
  v_total := public.commercial_statement_computed_total(NEW.snapshot);
  IF NEW.total_cents IS DISTINCT FROM v_total THEN
    RAISE EXCEPTION 'STATEMENT_TOTAL_MISMATCH'
      USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END;
$amount_guard$;

DROP TRIGGER IF EXISTS commercial_statement_version_amount_guard
  ON public.commercial_statement_versions;
CREATE TRIGGER commercial_statement_version_amount_guard
BEFORE INSERT ON public.commercial_statement_versions
FOR EACH ROW EXECUTE FUNCTION public.commercial_statement_version_amount_guard();

CREATE OR REPLACE FUNCTION public.commercial_statement_issue(
  p_request_id uuid,
  p_statement_id uuid,
  p_expected_version integer,
  p_draft_id uuid,
  p_snapshot jsonb,
  p_total_cents bigint
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $statement_issue$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_statement public.commercial_statements%ROWTYPE;
  v_existing public.commercial_statement_versions%ROWTYPE;
  v_version public.commercial_statement_versions%ROWTYPE;
  v_draft public.commercial_statement_drafts%ROWTYPE;
  v_no text;
  v_customer text;
  v_month text;
  v_computed_total bigint;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = (SELECT auth.uid())
    AND p.is_active
    AND p.role IN ('admin','manager','operator','sales');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'UNAUTHORIZED' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL OR p_snapshot IS NULL
    OR jsonb_typeof(p_snapshot) <> 'object'
    OR p_total_cents IS NULL
  THEN
    RAISE EXCEPTION 'INVALID_STATEMENT' USING ERRCODE = '22023';
  END IF;
  v_computed_total := public.commercial_statement_computed_total(p_snapshot);
  IF v_computed_total IS DISTINCT FROM p_total_cents THEN
    RAISE EXCEPTION 'STATEMENT_TOTAL_MISMATCH'
      USING ERRCODE = '22023';
  END IF;
  v_no := btrim(COALESCE(p_snapshot->>'documentNo',''));
  v_customer := btrim(COALESCE(p_snapshot->>'customer',''));
  v_month := COALESCE(p_snapshot->>'month','');
  IF v_no = '' OR v_customer = '' OR v_month !~ '^[0-9]{4}-[0-9]{2}$'
  THEN
    RAISE EXCEPTION 'MISSING_FIELDS' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_existing
  FROM public.commercial_statement_versions v
  WHERE v.org_id = v_actor.org_id AND v.request_id = p_request_id;
  IF FOUND THEN
    IF v_existing.snapshot IS DISTINCT FROM p_snapshot
      OR v_existing.total_cents IS DISTINCT FROM p_total_cents
      OR (p_statement_id IS NOT NULL AND p_statement_id <> v_existing.statement_id)
    THEN
      RAISE EXCEPTION 'REQUEST_MISMATCH' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'status','REPLAYED','statementId',v_existing.statement_id,
      'version',v_existing.version,'versionId',v_existing.id,
      'documentNo',(
        SELECT document_no FROM public.commercial_statements s
        WHERE s.id = v_existing.statement_id
      )
    );
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_actor.org_id::text || ':' || v_no,0)
  );
  IF p_statement_id IS NULL THEN
    IF COALESCE(p_expected_version,0) <> 0 THEN
      RAISE EXCEPTION 'VERSION_CONFLICT';
    END IF;
    INSERT INTO public.commercial_statements(
      org_id,owner_profile_id,document_no,status
    ) VALUES (v_actor.org_id,v_actor.id,v_no,'ISSUED')
    ON CONFLICT(org_id,document_no) DO NOTHING;
    SELECT * INTO v_statement
    FROM public.commercial_statements s
    WHERE s.org_id = v_actor.org_id AND s.document_no = v_no
    FOR UPDATE;
    IF v_statement.latest_version <> 0 OR v_statement.status = 'DELETED' THEN
      RAISE EXCEPTION 'VERSION_CONFLICT';
    END IF;
  ELSE
    SELECT * INTO v_statement
    FROM public.commercial_statements s
    WHERE s.id = p_statement_id AND s.org_id = v_actor.org_id
    FOR UPDATE;
    IF NOT FOUND
      OR (
        v_statement.owner_profile_id <> v_actor.id
        AND v_actor.role NOT IN ('admin','manager')
      )
      OR v_statement.status = 'DELETED'
    THEN
      RAISE EXCEPTION 'STATEMENT_FORBIDDEN' USING ERRCODE = '42501';
    END IF;
    IF v_statement.status <> 'RETURNED_TO_DRAFT' THEN
      RAISE EXCEPTION 'STATEMENT_NOT_RETURNED' USING ERRCODE = '42501';
    END IF;
    IF v_statement.document_no <> v_no THEN
      RAISE EXCEPTION 'NUMBER_MISMATCH' USING ERRCODE = '22023';
    END IF;
    IF v_statement.latest_version <> p_expected_version THEN
      RAISE EXCEPTION 'VERSION_CONFLICT';
    END IF;
  END IF;
  IF p_draft_id IS NOT NULL THEN
    SELECT * INTO v_draft
    FROM public.commercial_statement_drafts d
    WHERE d.id = p_draft_id
      AND d.org_id = v_actor.org_id
      AND d.owner_profile_id = v_actor.id
      AND d.status = 'active'
      AND d.source_statement_id IS NOT DISTINCT FROM p_statement_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'DRAFT_UNAVAILABLE' USING ERRCODE = '42501';
    END IF;
  END IF;
  IF p_statement_id IS NOT NULL AND p_draft_id IS NULL THEN
    RAISE EXCEPTION 'DRAFT_REQUIRED' USING ERRCODE = '42501';
  END IF;
  INSERT INTO public.commercial_statement_versions (
    org_id,statement_id,version,request_id,snapshot,customer_name,
    statement_month,total_cents,issued_by_profile_id
  ) VALUES (
    v_actor.org_id,v_statement.id,v_statement.latest_version+1,p_request_id,
    p_snapshot,v_customer,v_month,p_total_cents,v_actor.id
  ) RETURNING * INTO v_version;
  UPDATE public.commercial_statements
  SET latest_version = v_version.version,
      status = 'ISSUED',
      returned_at = NULL,
      returned_by_profile_id = NULL,
      updated_at = clock_timestamp()
  WHERE id = v_statement.id;
  IF p_draft_id IS NOT NULL THEN
    UPDATE public.commercial_statement_drafts
    SET status = 'archived',
        revision = revision + 1,
        updated_at = clock_timestamp(),
        updated_by_profile_id = v_actor.id
    WHERE id = p_draft_id AND status = 'active';
  END IF;
  INSERT INTO public.commercial_statement_events (
    org_id,statement_id,request_id,action,actor_profile_id,version,metadata
  ) VALUES (
    v_actor.org_id,v_statement.id,p_request_id,
    CASE WHEN v_statement.latest_version = 0 THEN 'ISSUED' ELSE 'REISSUED' END,
    v_actor.id,v_version.version,jsonb_build_object('documentNo',v_no)
  );
  RETURN jsonb_build_object(
    'status','ISSUED','statementId',v_statement.id,
    'version',v_version.version,'versionId',v_version.id,
    'documentNo',v_statement.document_no
  );
END;
$statement_issue$;

REVOKE ALL ON FUNCTION public.commercial_statement_safe_cents(text, boolean, text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.commercial_statement_safe_quantity(text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.commercial_statement_computed_total(jsonb)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.commercial_statement_version_amount_guard()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.commercial_statement_issue(
  uuid, uuid, integer, uuid, jsonb, bigint
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.commercial_statement_issue(
  uuid, uuid, integer, uuid, jsonb, bigint
) TO authenticated;

COMMIT;
