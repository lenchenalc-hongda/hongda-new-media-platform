-- Unified commercial-document lifecycle: machine contracts, statement cloud
-- storage, immutable reissue workflows, return-to-draft and soft deletion.
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.commercial_quotation_drafts') IS NULL
    OR to_regclass('public.commercial_confirmed_quotes') IS NULL
    OR to_regclass('public.commercial_confirmed_quote_versions') IS NULL
    OR to_regclass('public.commercial_supplier_order_drafts') IS NULL
    OR to_regclass('public.commercial_supplier_orders') IS NULL
    OR to_regclass('public.commercial_supplier_order_versions') IS NULL
    OR to_regprocedure(
      'public.confirm_commercial_quote(uuid,uuid,int,uuid,jsonb,bigint)'
    ) IS NULL
    OR to_regprocedure(
      'public.save_supplier_order_version(uuid,uuid,integer,jsonb,bigint)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'COMMERCIAL_DOCUMENT_UNIFIED_V2_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

-- Quotation and machine-contract lifecycle ---------------------------------

ALTER TABLE public.commercial_quotation_drafts
  ADD COLUMN IF NOT EXISTS source_confirmed_quote_id uuid,
  ADD COLUMN IF NOT EXISTS source_confirmed_version integer,
  ADD COLUMN IF NOT EXISTS last_request_id uuid;

CREATE UNIQUE INDEX IF NOT EXISTS commercial_quotation_drafts_request_idx
  ON public.commercial_quotation_drafts(org_id, last_request_id)
  WHERE last_request_id IS NOT NULL;

DO $quote_draft_constraints$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'commercial_quotation_drafts_source_quote_check'
  ) THEN
    ALTER TABLE public.commercial_quotation_drafts
      ADD CONSTRAINT commercial_quotation_drafts_source_quote_check
      CHECK (
        (source_confirmed_quote_id IS NULL AND source_confirmed_version IS NULL)
        OR (
          source_confirmed_quote_id IS NOT NULL
          AND source_confirmed_version IS NOT NULL
          AND source_confirmed_version >= 1
        )
      );
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'commercial_quotation_drafts_source_quote_fk'
  ) THEN
    ALTER TABLE public.commercial_quotation_drafts
      ADD CONSTRAINT commercial_quotation_drafts_source_quote_fk
      FOREIGN KEY (source_confirmed_quote_id, org_id)
      REFERENCES public.commercial_confirmed_quotes(id, org_id);
  END IF;
END;
$quote_draft_constraints$;

CREATE UNIQUE INDEX IF NOT EXISTS commercial_quotation_drafts_active_source_idx
  ON public.commercial_quotation_drafts(org_id, source_confirmed_quote_id)
  WHERE source_confirmed_quote_id IS NOT NULL AND status = 'active';

CREATE POLICY commercial_quotation_drafts_source_insert_guard
ON public.commercial_quotation_drafts AS RESTRICTIVE FOR INSERT TO authenticated
WITH CHECK (
  source_confirmed_quote_id IS NULL
  AND source_confirmed_version IS NULL
);

CREATE OR REPLACE FUNCTION public.commercial_quotation_draft_source_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = ''
AS $quote_source_guard$
BEGIN
  IF NEW.source_confirmed_quote_id IS DISTINCT FROM OLD.source_confirmed_quote_id
    OR NEW.source_confirmed_version IS DISTINCT FROM OLD.source_confirmed_version
  THEN
    RAISE EXCEPTION 'DRAFT_SOURCE_IMMUTABLE' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$quote_source_guard$;
REVOKE ALL ON FUNCTION public.commercial_quotation_draft_source_guard()
  FROM PUBLIC, anon, authenticated, service_role;
DROP TRIGGER IF EXISTS commercial_quotation_draft_source_guard
  ON public.commercial_quotation_drafts;
CREATE TRIGGER commercial_quotation_draft_source_guard
BEFORE UPDATE ON public.commercial_quotation_drafts
FOR EACH ROW EXECUTE FUNCTION public.commercial_quotation_draft_source_guard();

ALTER TABLE public.commercial_confirmed_quotes
  ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'ISSUED',
  ADD COLUMN IF NOT EXISTS returned_at timestamptz,
  ADD COLUMN IF NOT EXISTS returned_by_profile_id uuid REFERENCES public.profiles(id),
  ADD COLUMN IF NOT EXISTS deleted_at timestamptz,
  ADD COLUMN IF NOT EXISTS deleted_by_profile_id uuid REFERENCES public.profiles(id);

ALTER TABLE public.commercial_confirmed_quotes
  DROP CONSTRAINT IF EXISTS commercial_confirmed_quotes_status_check;
ALTER TABLE public.commercial_confirmed_quotes
  ADD CONSTRAINT commercial_confirmed_quotes_status_check
  CHECK (status IN ('ISSUED','RETURNED_TO_DRAFT','DELETED'));

CREATE TABLE IF NOT EXISTS public.commercial_quote_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  quote_id uuid NOT NULL,
  request_id uuid NOT NULL,
  action text NOT NULL CHECK (
    action IN ('ISSUED','REISSUED','RETURNED_TO_DRAFT','DELETED')
  ),
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  version integer,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, request_id),
  FOREIGN KEY (quote_id, org_id)
    REFERENCES public.commercial_confirmed_quotes(id, org_id)
);

ALTER TABLE public.commercial_quote_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.commercial_quote_events FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.commercial_quote_events TO authenticated;

CREATE POLICY commercial_quote_events_read
ON public.commercial_quote_events FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.commercial_confirmed_quotes q
    JOIN public.profiles p ON p.org_id = q.org_id
    WHERE q.id = commercial_quote_events.quote_id
      AND q.org_id = commercial_quote_events.org_id
      AND p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND (
        p.id = q.owner_profile_id
        OR p.role IN ('admin','manager')
      )
  )
);

CREATE OR REPLACE FUNCTION public.confirm_commercial_quote(
 p_request_id uuid, p_quote_id uuid, p_expected_version int, p_draft_id uuid,
 p_snapshot jsonb, p_amount_thousandths bigint
) RETURNS TABLE(quote_id uuid, version int, version_id uuid, confirmed_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $confirm_quote$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_quote public.commercial_confirmed_quotes%ROWTYPE;
  v_no text;
  v_kind text;
  v_existing public.commercial_confirmed_quote_versions%ROWTYPE;
  v_record public.commercial_confirmed_quote_versions%ROWTYPE;
BEGIN
  SELECT * INTO v_profile
  FROM public.profiles p
  WHERE p.user_id = (SELECT auth.uid())
    AND p.is_active
    AND p.role IN ('admin','manager','operator','sales')
  LIMIT 1;
  IF v_profile.id IS NULL THEN
    RAISE EXCEPTION 'UNAUTHORIZED' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_snapshot IS NULL
    OR jsonb_typeof(p_snapshot) <> 'object'
    OR p_amount_thousandths IS NULL
    OR p_amount_thousandths < 0
    OR p_amount_thousandths > 9007199254740991
  THEN
    RAISE EXCEPTION 'INVALID_CONFIRMATION';
  END IF;
  v_kind := p_snapshot->>'kind';
  IF v_kind NOT IN ('quotation','machine_contract')
    OR p_snapshot->>'language' NOT IN ('zh','en')
    OR p_snapshot->>'currency' NOT IN ('CNY','USD','EUR')
  THEN
    RAISE EXCEPTION 'INVALID_QUOTATION';
  END IF;
  v_no := btrim(COALESCE(p_snapshot->>'documentNo',''));
  IF length(v_no) NOT BETWEEN 1 AND 80
    OR length(btrim(COALESCE(p_snapshot->>'buyerName',''))) = 0
  THEN
    RAISE EXCEPTION 'MISSING_FIELDS';
  END IF;

  SELECT * INTO v_existing
  FROM public.commercial_confirmed_quote_versions v
  WHERE v.org_id = v_profile.org_id AND v.request_id = p_request_id;
  IF FOUND THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.commercial_confirmed_quotes prior
      WHERE prior.id = v_existing.quote_id
        AND prior.org_id = v_profile.org_id
        AND prior.owner_profile_id = v_profile.id
    ) THEN
      RAISE EXCEPTION 'REQUEST_FORBIDDEN' USING ERRCODE = '42501';
    END IF;
    IF p_quote_id IS DISTINCT FROM v_existing.quote_id AND p_quote_id IS NOT NULL THEN
      RAISE EXCEPTION 'REQUEST_CONFLICT';
    END IF;
    IF p_snapshot IS DISTINCT FROM v_existing.snapshot
      OR p_amount_thousandths IS DISTINCT FROM v_existing.amount_thousandths
    THEN
      RAISE EXCEPTION 'REQUEST_PAYLOAD_CONFLICT';
    END IF;
    RETURN QUERY
      SELECT v_existing.quote_id,v_existing.version,v_existing.id,v_existing.confirmed_at;
    RETURN;
  END IF;

  IF p_quote_id IS NOT NULL AND p_draft_id IS NULL THEN
    RAISE EXCEPTION 'DRAFT_REQUIRED' USING ERRCODE = '42501';
  END IF;
  IF p_draft_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.commercial_quotation_drafts d
    WHERE d.id = p_draft_id
      AND d.org_id = v_profile.org_id
      AND d.owner_profile_id = v_profile.id
      AND d.status = 'active'
      AND d.source_confirmed_quote_id IS NOT DISTINCT FROM p_quote_id
  ) THEN
    RAISE EXCEPTION 'DRAFT_UNAVAILABLE' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_profile.org_id::text || ':' || v_no, 0)
  );
  IF p_quote_id IS NULL THEN
    IF COALESCE(p_expected_version,0) <> 0 THEN
      RAISE EXCEPTION 'VERSION_CONFLICT';
    END IF;
    INSERT INTO public.commercial_confirmed_quotes(
      org_id,owner_profile_id,document_no,status
    ) VALUES (v_profile.org_id,v_profile.id,v_no,'ISSUED')
    ON CONFLICT(org_id,document_no) DO NOTHING;
    SELECT * INTO v_quote
    FROM public.commercial_confirmed_quotes q
    WHERE q.org_id = v_profile.org_id AND q.document_no = v_no
    FOR UPDATE;
    IF v_quote.latest_version <> 0 OR v_quote.status = 'DELETED' THEN
      RAISE EXCEPTION 'VERSION_CONFLICT';
    END IF;
  ELSE
    SELECT * INTO v_quote
    FROM public.commercial_confirmed_quotes q
    WHERE q.id = p_quote_id AND q.org_id = v_profile.org_id
    FOR UPDATE;
    IF NOT FOUND
      OR v_quote.owner_profile_id <> v_profile.id
      OR v_quote.status = 'DELETED'
    THEN
      RAISE EXCEPTION 'QUOTE_FORBIDDEN' USING ERRCODE = '42501';
    END IF;
    IF v_quote.status <> 'RETURNED_TO_DRAFT' THEN
      RAISE EXCEPTION 'QUOTE_NOT_RETURNED' USING ERRCODE = '42501';
    END IF;
    IF v_quote.document_no <> v_no THEN
      RAISE EXCEPTION 'NUMBER_MISMATCH';
    END IF;
    IF v_quote.latest_version <> p_expected_version THEN
      RAISE EXCEPTION 'VERSION_CONFLICT';
    END IF;
  END IF;

  INSERT INTO public.commercial_confirmed_quote_versions (
    quote_id,org_id,version,request_id,snapshot,amount_thousandths,currency,
    buyer_name,project_name,confirmed_by_profile_id
  ) VALUES (
    v_quote.id,v_profile.org_id,v_quote.latest_version+1,p_request_id,p_snapshot,
    p_amount_thousandths,p_snapshot->>'currency',p_snapshot->>'buyerName',
    COALESCE(p_snapshot->>'projectName',''),v_profile.id
  ) RETURNING * INTO v_record;

  UPDATE public.commercial_confirmed_quotes
  SET latest_version = v_record.version,
      status = 'ISSUED',
      returned_at = NULL,
      returned_by_profile_id = NULL
  WHERE id = v_quote.id;

  IF p_draft_id IS NOT NULL THEN
    UPDATE public.commercial_quotation_drafts
    SET status = 'archived',
        revision = revision + 1,
        updated_at = clock_timestamp(),
        updated_by_profile_id = v_profile.id
    WHERE id = p_draft_id
      AND org_id = v_profile.org_id
      AND owner_profile_id = v_profile.id
      AND status = 'active';
  END IF;

  INSERT INTO public.commercial_quote_events (
    org_id,quote_id,request_id,action,actor_profile_id,version,metadata
  ) VALUES (
    v_profile.org_id,v_quote.id,p_request_id,
    CASE WHEN v_quote.latest_version = 0 THEN 'ISSUED' ELSE 'REISSUED' END,
    v_profile.id,v_record.version,
    jsonb_build_object('kind',v_kind,'documentNo',v_no,'draftId',p_draft_id)
  ) ON CONFLICT (org_id,request_id) DO NOTHING;

  RETURN QUERY
    SELECT v_record.quote_id,v_record.version,v_record.id,v_record.confirmed_at;
END;
$confirm_quote$;

REVOKE ALL ON FUNCTION public.confirm_commercial_quote(
  uuid,uuid,int,uuid,jsonb,bigint
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.confirm_commercial_quote(
  uuid,uuid,int,uuid,jsonb,bigint
) TO authenticated;

CREATE OR REPLACE FUNCTION commercial_private.guard_confirmed_quote_version()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $quote_version_guard$
DECLARE
  v_section jsonb;
  v_line jsonb;
  v_total numeric := 0;
  v_price text;
  v_qty text;
  v_name text;
  v_mode text;
  v_lines integer := 0;
BEGIN
  IF TG_OP <> 'INSERT' THEN
    RAISE EXCEPTION 'CONFIRMED_VERSIONS_ARE_IMMUTABLE';
  END IF;
  IF NEW.snapshot->>'kind' NOT IN ('quotation','machine_contract')
    OR NEW.snapshot->>'language' NOT IN ('zh','en')
    OR NEW.snapshot->>'currency' <> NEW.currency
    OR NEW.snapshot->>'buyerName' <> NEW.buyer_name
    OR btrim(COALESCE(NEW.snapshot->>'buyerName','')) = ''
    OR NEW.snapshot->>'documentNo' IS NULL
    OR NEW.snapshot->>'date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    OR COALESCE(jsonb_typeof(NEW.snapshot->'sections'),'') <> 'array'
    OR jsonb_array_length(NEW.snapshot->'sections') = 0
  THEN
    RAISE EXCEPTION 'INVALID_CONFIRMED_QUOTE';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.commercial_confirmed_quotes q
    WHERE q.id = NEW.quote_id
      AND q.org_id = NEW.org_id
      AND q.document_no = NEW.snapshot->>'documentNo'
  ) THEN
    RAISE EXCEPTION 'CONFIRMED_QUOTE_NUMBER_MISMATCH';
  END IF;
  FOR v_section IN SELECT value FROM jsonb_array_elements(NEW.snapshot->'sections')
  LOOP
    IF btrim(COALESCE(v_section->>'title','')) = ''
      OR COALESCE(jsonb_typeof(v_section->'items'),'') <> 'array'
      OR jsonb_array_length(v_section->'items') = 0
    THEN
      RAISE EXCEPTION 'INVALID_SECTION';
    END IF;
    FOR v_line IN SELECT value FROM jsonb_array_elements(v_section->'items')
    LOOP
      v_lines := v_lines + 1;
      v_name := btrim(COALESCE(v_line->>'name',''));
      v_mode := v_line->>'mode';
      v_price := COALESCE(v_line->>'unitPrice','');
      v_qty := COALESCE(v_line->>'quantity','');
      IF v_name = ''
        OR v_mode NOT IN ('amount','catalog')
        OR v_price !~ '^[0-9]{1,11}([.][0-9]{1,4})?$'
      THEN
        RAISE EXCEPTION 'INVALID_LINE';
      END IF;
      IF v_mode = 'amount' THEN
        IF v_qty !~ '^[0-9]{1,9}([.][0-9]{1,3})?$'
          OR v_qty::numeric <= 0
        THEN
          RAISE EXCEPTION 'INVALID_QUANTITY';
        END IF;
        v_total := v_total + round(v_price::numeric * v_qty::numeric,3);
      END IF;
    END LOOP;
  END LOOP;
  IF v_lines > 1000
    OR v_total * 1000 <> NEW.amount_thousandths
    OR v_total > 9007199254740.991
  THEN
    RAISE EXCEPTION 'AMOUNT_MISMATCH';
  END IF;
  RETURN NEW;
END;
$quote_version_guard$;

REVOKE ALL ON FUNCTION commercial_private.guard_confirmed_quote_version()
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION commercial_private.guard_confirmed_quote_header()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $quote_header_guard$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'CONFIRMED_QUOTES_ARE_IMMUTABLE';
  END IF;
  IF NEW.id <> OLD.id
    OR NEW.org_id <> OLD.org_id
    OR NEW.owner_profile_id <> OLD.owner_profile_id
    OR NEW.document_no <> OLD.document_no
  THEN
    RAISE EXCEPTION 'INVALID_CONFIRMED_QUOTE_TRANSITION';
  END IF;
  IF NEW.latest_version = OLD.latest_version + 1 THEN
    IF NEW.status <> 'ISSUED' THEN
      RAISE EXCEPTION 'INVALID_CONFIRMED_QUOTE_TRANSITION';
    END IF;
  ELSIF NEW.latest_version = OLD.latest_version THEN
    IF OLD.status = 'ISSUED'
      AND NEW.status NOT IN ('RETURNED_TO_DRAFT','DELETED')
    THEN
      RAISE EXCEPTION 'INVALID_CONFIRMED_QUOTE_STATUS_TRANSITION';
    END IF;
    IF OLD.status = 'RETURNED_TO_DRAFT' AND NEW.status <> 'ISSUED' THEN
      RAISE EXCEPTION 'INVALID_CONFIRMED_QUOTE_STATUS_TRANSITION';
    END IF;
    IF OLD.status = 'DELETED' THEN
      RAISE EXCEPTION 'DELETED_QUOTE_IMMUTABLE';
    END IF;
  ELSE
    RAISE EXCEPTION 'INVALID_CONFIRMED_QUOTE_VERSION_TRANSITION';
  END IF;
  RETURN NEW;
END;
$quote_header_guard$;

REVOKE ALL ON FUNCTION commercial_private.guard_confirmed_quote_header()
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.commercial_quote_return_to_draft(
  p_quote_id uuid,
  p_expected_version integer,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $quote_return$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_quote public.commercial_confirmed_quotes%ROWTYPE;
  v_version public.commercial_confirmed_quote_versions%ROWTYPE;
  v_existing public.commercial_quote_events%ROWTYPE;
  v_draft public.commercial_quotation_drafts%ROWTYPE;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = (SELECT auth.uid())
    AND p.is_active
    AND p.role IN ('admin','manager','operator','sales');
  IF NOT FOUND OR p_quote_id IS NULL OR p_request_id IS NULL
    OR p_expected_version IS NULL OR p_expected_version < 1
  THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-quote-return:' || p_request_id::text,0)
  );
  SELECT * INTO v_existing
  FROM public.commercial_quote_events e
  WHERE e.org_id = v_actor.org_id AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_existing.quote_id <> p_quote_id
      OR v_existing.actor_profile_id <> v_actor.id
      OR v_existing.version IS DISTINCT FROM p_expected_version
      OR v_existing.action <> 'RETURNED_TO_DRAFT'
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'status','REPLAYED',
      'quoteId',v_existing.quote_id,
      'draftId',v_existing.metadata->>'draftId',
      'documentNo',v_existing.metadata->>'documentNo',
      'sourceVersion',p_expected_version
    );
  END IF;

  SELECT * INTO v_quote
  FROM public.commercial_confirmed_quotes q
  WHERE q.id = p_quote_id AND q.org_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (
      v_quote.owner_profile_id <> v_actor.id
      AND v_actor.role NOT IN ('admin','manager')
    )
  THEN
    RAISE EXCEPTION 'QUOTE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_quote.status <> 'ISSUED' THEN
    RAISE EXCEPTION 'QUOTE_NOT_RETURNABLE' USING ERRCODE = '42501';
  END IF;
  IF v_quote.latest_version <> p_expected_version THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.commercial_quotation_drafts d
    WHERE d.org_id = v_quote.org_id
      AND d.source_confirmed_quote_id = v_quote.id
      AND d.status = 'active'
  ) THEN
    RAISE EXCEPTION 'RETURNED_DRAFT_ALREADY_EXISTS' USING ERRCODE = '23505';
  END IF;

  SELECT * INTO v_version
  FROM public.commercial_confirmed_quote_versions v
  WHERE v.quote_id = v_quote.id
    AND v.org_id = v_quote.org_id
    AND v.version = v_quote.latest_version;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'QUOTE_VERSION_MISSING' USING ERRCODE = '55000';
  END IF;

  INSERT INTO public.commercial_quotation_drafts (
    org_id,owner_profile_id,updated_by_profile_id,draft_json,document_no,
    buyer_name,project_name,language,revision,status,
    source_confirmed_quote_id,source_confirmed_version
  ) VALUES (
    v_quote.org_id,v_quote.owner_profile_id,v_actor.id,
    v_version.snapshot || jsonb_build_object(
      'sourceConfirmedQuoteId',v_quote.id,
      'sourceConfirmedVersion',v_quote.latest_version
    ),v_quote.document_no,
    COALESCE(v_version.snapshot->>'buyerName',''),
    COALESCE(v_version.snapshot->>'projectName',''),
    COALESCE(v_version.snapshot->>'language','zh'),1,'active',
    v_quote.id,v_quote.latest_version
  ) RETURNING * INTO v_draft;

  UPDATE public.commercial_confirmed_quotes
  SET status = 'RETURNED_TO_DRAFT',
      returned_at = clock_timestamp(),
      returned_by_profile_id = v_actor.id
  WHERE id = v_quote.id;

  INSERT INTO public.commercial_quote_events (
    org_id,quote_id,request_id,action,actor_profile_id,version,metadata
  ) VALUES (
    v_actor.org_id,v_quote.id,p_request_id,'RETURNED_TO_DRAFT',
    v_actor.id,v_quote.latest_version,
    jsonb_build_object(
      'draftId',v_draft.id,
      'documentNo',v_quote.document_no,
      'kind',v_version.snapshot->>'kind'
    )
  );

  RETURN jsonb_build_object(
    'status','RETURNED',
    'quoteId',v_quote.id,
    'draftId',v_draft.id,
    'documentNo',v_quote.document_no,
    'sourceVersion',v_quote.latest_version,
    'draftRevision',1
  );
END;
$quote_return$;

CREATE OR REPLACE FUNCTION public.commercial_quote_soft_delete(
  p_quote_id uuid,
  p_expected_version integer,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $quote_delete$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_quote public.commercial_confirmed_quotes%ROWTYPE;
  v_existing public.commercial_quote_events%ROWTYPE;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = (SELECT auth.uid())
    AND p.is_active
    AND p.role IN ('admin','manager','operator','sales');
  IF NOT FOUND OR p_quote_id IS NULL OR p_request_id IS NULL
    OR p_expected_version IS NULL OR p_expected_version < 1
  THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-quote-delete:' || p_request_id::text,0)
  );
  SELECT * INTO v_existing
  FROM public.commercial_quote_events e
  WHERE e.org_id = v_actor.org_id AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_existing.quote_id <> p_quote_id
      OR v_existing.actor_profile_id <> v_actor.id
      OR v_existing.version IS DISTINCT FROM p_expected_version
      OR v_existing.action <> 'DELETED'
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object('status','REPLAYED','quoteId',p_quote_id);
  END IF;

  SELECT * INTO v_quote
  FROM public.commercial_confirmed_quotes q
  WHERE q.id = p_quote_id AND q.org_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (
      v_quote.owner_profile_id <> v_actor.id
      AND v_actor.role NOT IN ('admin','manager')
    )
  THEN
    RAISE EXCEPTION 'QUOTE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_quote.status <> 'ISSUED' THEN
    RAISE EXCEPTION 'QUOTE_NOT_DELETABLE' USING ERRCODE = '42501';
  END IF;
  IF v_quote.latest_version <> p_expected_version THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;

  UPDATE public.commercial_confirmed_quotes
  SET status = 'DELETED',
      deleted_at = clock_timestamp(),
      deleted_by_profile_id = v_actor.id
  WHERE id = v_quote.id;
  INSERT INTO public.commercial_quote_events (
    org_id,quote_id,request_id,action,actor_profile_id,version
  ) VALUES (
    v_actor.org_id,v_quote.id,p_request_id,'DELETED',
    v_actor.id,v_quote.latest_version
  );
  RETURN jsonb_build_object('status','DELETED','quoteId',v_quote.id);
END;
$quote_delete$;

REVOKE ALL ON FUNCTION public.commercial_quote_return_to_draft(
  uuid,integer,uuid
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.commercial_quote_soft_delete(
  uuid,integer,uuid
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.commercial_quote_return_to_draft(
  uuid,integer,uuid
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_quote_soft_delete(
  uuid,integer,uuid
) TO authenticated;

-- Supplier-order return-to-draft and soft deletion --------------------------

ALTER TABLE public.commercial_supplier_order_drafts
  ADD COLUMN IF NOT EXISTS source_order_id uuid,
  ADD COLUMN IF NOT EXISTS source_order_version integer;

DO $supplier_draft_constraints$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'commercial_supplier_order_drafts_source_check'
  ) THEN
    ALTER TABLE public.commercial_supplier_order_drafts
      ADD CONSTRAINT commercial_supplier_order_drafts_source_check
      CHECK (
        (source_order_id IS NULL AND source_order_version IS NULL)
        OR (
          source_order_id IS NOT NULL
          AND source_order_version IS NOT NULL
          AND source_order_version >= 1
        )
      );
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'commercial_supplier_order_drafts_source_fk'
  ) THEN
    ALTER TABLE public.commercial_supplier_order_drafts
      ADD CONSTRAINT commercial_supplier_order_drafts_source_fk
      FOREIGN KEY (source_order_id, org_id)
      REFERENCES public.commercial_supplier_orders(id, org_id);
  END IF;
END;
$supplier_draft_constraints$;

CREATE UNIQUE INDEX IF NOT EXISTS commercial_supplier_order_drafts_active_source_idx
  ON public.commercial_supplier_order_drafts(org_id, source_order_id)
  WHERE source_order_id IS NOT NULL AND status = 'active';

CREATE POLICY commercial_supplier_order_drafts_source_insert_guard
ON public.commercial_supplier_order_drafts AS RESTRICTIVE FOR INSERT TO authenticated
WITH CHECK (
  source_order_id IS NULL
  AND source_order_version IS NULL
);

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_draft_source_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = ''
AS $supplier_source_guard$
BEGIN
  IF NEW.source_order_id IS DISTINCT FROM OLD.source_order_id
    OR NEW.source_order_version IS DISTINCT FROM OLD.source_order_version
  THEN
    RAISE EXCEPTION 'DRAFT_SOURCE_IMMUTABLE' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$supplier_source_guard$;
REVOKE ALL ON FUNCTION public.commercial_supplier_order_draft_source_guard()
  FROM PUBLIC, anon, authenticated, service_role;
DROP TRIGGER IF EXISTS commercial_supplier_order_draft_source_guard
  ON public.commercial_supplier_order_drafts;
CREATE TRIGGER commercial_supplier_order_draft_source_guard
BEFORE UPDATE ON public.commercial_supplier_order_drafts
FOR EACH ROW EXECUTE FUNCTION public.commercial_supplier_order_draft_source_guard();

ALTER TABLE public.commercial_supplier_orders
  ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'ISSUED',
  ADD COLUMN IF NOT EXISTS returned_at timestamptz,
  ADD COLUMN IF NOT EXISTS returned_by_profile_id uuid REFERENCES public.profiles(id),
  ADD COLUMN IF NOT EXISTS deleted_at timestamptz,
  ADD COLUMN IF NOT EXISTS deleted_by_profile_id uuid REFERENCES public.profiles(id);

ALTER TABLE public.commercial_supplier_orders
  DROP CONSTRAINT IF EXISTS commercial_supplier_orders_status_check;
ALTER TABLE public.commercial_supplier_orders
  ADD CONSTRAINT commercial_supplier_orders_status_check
  CHECK (status IN ('ISSUED','RETURNED_TO_DRAFT','DELETED'));

CREATE TABLE IF NOT EXISTS public.commercial_supplier_order_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL,
  request_id uuid NOT NULL,
  action text NOT NULL CHECK (
    action IN ('ISSUED','REISSUED','RETURNED_TO_DRAFT','DELETED')
  ),
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  version integer,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, request_id),
  FOREIGN KEY (order_id, org_id)
    REFERENCES public.commercial_supplier_orders(id, org_id)
);

ALTER TABLE public.commercial_supplier_order_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.commercial_supplier_order_events
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.commercial_supplier_order_events TO authenticated;

CREATE POLICY commercial_supplier_order_events_read
ON public.commercial_supplier_order_events FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.commercial_supplier_orders o
    JOIN public.profiles p ON p.org_id = o.org_id
    WHERE o.id = commercial_supplier_order_events.order_id
      AND o.org_id = commercial_supplier_order_events.org_id
      AND p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND (
        p.id = o.owner_profile_id
        OR p.role IN ('admin','manager')
      )
  )
);

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_header_guard()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $supplier_header$
BEGIN
  IF NEW.id <> OLD.id
    OR NEW.org_id <> OLD.org_id
    OR NEW.owner_profile_id <> OLD.owner_profile_id
    OR NEW.order_no <> OLD.order_no
  THEN
    RAISE EXCEPTION 'INVALID_SUPPLIER_ORDER_TRANSITION'
      USING ERRCODE = '42501';
  END IF;
  IF NEW.latest_version = OLD.latest_version + 1 THEN
    NEW.status := 'ISSUED';
    NEW.returned_at := NULL;
    NEW.returned_by_profile_id := NULL;
  ELSIF NEW.latest_version <> OLD.latest_version
    AND NEW.status NOT IN ('RETURNED_TO_DRAFT','DELETED')
  THEN
    RAISE EXCEPTION 'INVALID_SUPPLIER_ORDER_VERSION_TRANSITION'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$supplier_header$;

REVOKE ALL ON FUNCTION public.commercial_supplier_order_header_guard()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS commercial_supplier_order_header_guard
  ON public.commercial_supplier_orders;
CREATE TRIGGER commercial_supplier_order_header_guard
BEFORE UPDATE ON public.commercial_supplier_orders
FOR EACH ROW EXECUTE FUNCTION public.commercial_supplier_order_header_guard();

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_return_to_draft(
  p_order_id uuid,
  p_expected_version integer,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $supplier_return$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.commercial_supplier_orders%ROWTYPE;
  v_version public.commercial_supplier_order_versions%ROWTYPE;
  v_existing public.commercial_supplier_order_events%ROWTYPE;
  v_draft_id uuid;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = (SELECT auth.uid())
    AND p.is_active
    AND p.role IN ('admin','manager','sales');
  IF NOT FOUND OR p_order_id IS NULL OR p_request_id IS NULL
    OR p_expected_version IS NULL OR p_expected_version < 1
  THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-supplier-return:' || p_request_id::text,0)
  );
  SELECT * INTO v_existing
  FROM public.commercial_supplier_order_events e
  WHERE e.org_id = v_actor.org_id AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_existing.order_id <> p_order_id
      OR v_existing.actor_profile_id <> v_actor.id
      OR v_existing.version IS DISTINCT FROM p_expected_version
      OR v_existing.action <> 'RETURNED_TO_DRAFT'
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'status','REPLAYED',
      'orderId',v_existing.order_id,
      'draftId',v_existing.metadata->>'draftId',
      'orderNo',v_existing.metadata->>'orderNo',
      'sourceVersion',p_expected_version
    );
  END IF;

  SELECT * INTO v_order
  FROM public.commercial_supplier_orders o
  WHERE o.id = p_order_id AND o.org_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (
      v_order.owner_profile_id <> v_actor.id
      AND v_actor.role NOT IN ('admin','manager')
    )
  THEN
    RAISE EXCEPTION 'ORDER_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_order.status <> 'ISSUED' THEN
    RAISE EXCEPTION 'ORDER_NOT_RETURNABLE' USING ERRCODE = '42501';
  END IF;
  IF v_order.latest_version <> p_expected_version THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.commercial_supplier_order_drafts d
    WHERE d.org_id = v_order.org_id
      AND d.source_order_id = v_order.id
      AND d.status = 'active'
  ) THEN
    RAISE EXCEPTION 'RETURNED_DRAFT_ALREADY_EXISTS' USING ERRCODE = '23505';
  END IF;
  SELECT * INTO v_version
  FROM public.commercial_supplier_order_versions v
  WHERE v.order_id = v_order.id
    AND v.org_id = v_order.org_id
    AND v.version = v_order.latest_version;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ORDER_VERSION_MISSING' USING ERRCODE = '55000';
  END IF;

  INSERT INTO public.commercial_supplier_order_drafts (
    org_id,owner_profile_id,updated_by_profile_id,draft_json,supplier_name,
    revision,status,source_order_id,source_order_version
  ) VALUES (
    v_order.org_id,v_order.owner_profile_id,v_actor.id,
    v_version.snapshot || jsonb_build_object(
      'sourceOrderId',v_order.id,
      'sourceOrderVersion',v_order.latest_version,
      'sourceOrderNo',v_order.order_no
    ),
    v_version.supplier_name,1,'active',v_order.id,v_order.latest_version
  ) RETURNING id INTO v_draft_id;

  UPDATE public.commercial_supplier_orders
  SET status = 'RETURNED_TO_DRAFT',
      returned_at = clock_timestamp(),
      returned_by_profile_id = v_actor.id
  WHERE id = v_order.id;

  INSERT INTO public.commercial_supplier_order_events (
    org_id,order_id,request_id,action,actor_profile_id,version,metadata
  ) VALUES (
    v_actor.org_id,v_order.id,p_request_id,'RETURNED_TO_DRAFT',
    v_actor.id,v_order.latest_version,
    jsonb_build_object('draftId',v_draft_id,'orderNo',v_order.order_no)
  );
  RETURN jsonb_build_object(
    'status','RETURNED',
    'orderId',v_order.id,
    'draftId',v_draft_id,
    'orderNo',v_order.order_no,
    'sourceVersion',v_order.latest_version,
    'draftRevision',1
  );
END;
$supplier_return$;

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_soft_delete(
  p_order_id uuid,
  p_expected_version integer,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $supplier_delete$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.commercial_supplier_orders%ROWTYPE;
  v_existing public.commercial_supplier_order_events%ROWTYPE;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = (SELECT auth.uid())
    AND p.is_active
    AND p.role IN ('admin','manager','sales');
  IF NOT FOUND OR p_order_id IS NULL OR p_request_id IS NULL
    OR p_expected_version IS NULL OR p_expected_version < 1
  THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-supplier-delete:' || p_request_id::text,0)
  );
  SELECT * INTO v_existing
  FROM public.commercial_supplier_order_events e
  WHERE e.org_id = v_actor.org_id AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_existing.order_id <> p_order_id
      OR v_existing.actor_profile_id <> v_actor.id
      OR v_existing.action <> 'DELETED'
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object('status','REPLAYED','orderId',p_order_id);
  END IF;

  SELECT * INTO v_order
  FROM public.commercial_supplier_orders o
  WHERE o.id = p_order_id AND o.org_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (
      v_order.owner_profile_id <> v_actor.id
      AND v_actor.role NOT IN ('admin','manager')
    )
  THEN
    RAISE EXCEPTION 'ORDER_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_order.status <> 'ISSUED' THEN
    RAISE EXCEPTION 'ORDER_NOT_DELETABLE' USING ERRCODE = '42501';
  END IF;
  IF v_order.latest_version <> p_expected_version THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;

  UPDATE public.commercial_supplier_orders
  SET status = 'DELETED',
      deleted_at = clock_timestamp(),
      deleted_by_profile_id = v_actor.id
  WHERE id = v_order.id;
  INSERT INTO public.commercial_supplier_order_events (
    org_id,order_id,request_id,action,actor_profile_id,version
  ) VALUES (
    v_actor.org_id,v_order.id,p_request_id,'DELETED',
    v_actor.id,v_order.latest_version
  );
  RETURN jsonb_build_object('status','DELETED','orderId',v_order.id);
END;
$supplier_delete$;

REVOKE ALL ON FUNCTION public.commercial_supplier_order_return_to_draft(
  uuid,integer,uuid
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.commercial_supplier_order_soft_delete(
  uuid,integer,uuid
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_order_return_to_draft(
  uuid,integer,uuid
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_order_soft_delete(
  uuid,integer,uuid
) TO authenticated;

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_issue(
  p_request_id uuid,
  p_order_id uuid,
  p_expected_version integer,
  p_draft_id uuid,
  p_snapshot jsonb,
  p_total_thousandths bigint
) RETURNS TABLE(
  order_id uuid,
  version integer,
  order_no text,
  saved_at timestamptz
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $supplier_issue$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.commercial_supplier_orders%ROWTYPE;
  v_draft public.commercial_supplier_order_drafts%ROWTYPE;
  v_result record;
  v_replayed boolean;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = (SELECT auth.uid())
    AND p.is_active
    AND p.role IN ('admin','manager','sales','operator');
  IF NOT FOUND OR p_request_id IS NULL
    OR p_expected_version IS NULL OR p_expected_version < 0
  THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.commercial_supplier_order_versions v
    WHERE v.id = p_request_id AND v.org_id = v_actor.org_id
  ) INTO v_replayed;

  IF p_draft_id IS NOT NULL THEN
    SELECT * INTO v_draft
    FROM public.commercial_supplier_order_drafts d
    WHERE d.id = p_draft_id
      AND d.org_id = v_actor.org_id
      AND d.owner_profile_id = v_actor.id
    FOR UPDATE;
    IF NOT FOUND
      OR (NOT v_replayed AND v_draft.status <> 'active')
      OR v_draft.source_order_id IS DISTINCT FROM p_order_id
    THEN
      RAISE EXCEPTION 'DRAFT_UNAVAILABLE' USING ERRCODE = '42501';
    END IF;
  ELSIF p_order_id IS NOT NULL AND NOT v_replayed THEN
    RAISE EXCEPTION 'DRAFT_REQUIRED' USING ERRCODE = '42501';
  END IF;

  IF p_order_id IS NOT NULL AND NOT v_replayed THEN
    SELECT * INTO v_order
    FROM public.commercial_supplier_orders o
    WHERE o.id = p_order_id AND o.org_id = v_actor.org_id
    FOR UPDATE;
    IF NOT FOUND
      OR (
        v_order.owner_profile_id <> v_actor.id
        AND v_actor.role NOT IN ('admin','manager')
      )
    THEN
      RAISE EXCEPTION 'ORDER_FORBIDDEN' USING ERRCODE = '42501';
    END IF;
    IF v_order.status <> 'RETURNED_TO_DRAFT' THEN
      RAISE EXCEPTION 'ORDER_NOT_RETURNED' USING ERRCODE = '42501';
    END IF;
    IF v_order.latest_version <> p_expected_version THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
  END IF;

  SELECT * INTO v_result
  FROM public.save_supplier_order_version(
    p_request_id,p_order_id,p_expected_version,p_snapshot,p_total_thousandths
  );

  IF p_draft_id IS NOT NULL THEN
    UPDATE public.commercial_supplier_order_drafts
    SET status = 'archived',
        revision = revision + CASE WHEN status = 'active' THEN 1 ELSE 0 END,
        updated_at = clock_timestamp(),
        updated_by_profile_id = v_actor.id
    WHERE id = p_draft_id
      AND org_id = v_actor.org_id
      AND owner_profile_id = v_actor.id;
  END IF;

  RETURN QUERY SELECT
    v_result.order_id,v_result.version,v_result.order_no,v_result.saved_at;
END;
$supplier_issue$;

REVOKE ALL ON FUNCTION public.save_supplier_order_version(
  uuid,uuid,integer,jsonb,bigint
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.commercial_supplier_order_issue(
  uuid,uuid,integer,uuid,jsonb,bigint
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_order_issue(
  uuid,uuid,integer,uuid,jsonb,bigint
) TO authenticated;

-- Monthly statements --------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.commercial_statement_drafts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  owner_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  updated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  statement_json jsonb NOT NULL CHECK (
    jsonb_typeof(statement_json) = 'object'
    AND pg_column_size(statement_json) < 200000
  ),
  document_no text NOT NULL DEFAULT '',
  customer_name text NOT NULL DEFAULT '',
  statement_month text NOT NULL DEFAULT '',
  revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
  status text NOT NULL DEFAULT 'active'
    CHECK (status IN ('active','archived','deleted')),
  last_request_id uuid,
  source_statement_id uuid,
  source_statement_version integer,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, last_request_id),
  CHECK (
    (source_statement_id IS NULL AND source_statement_version IS NULL)
    OR (
      source_statement_id IS NOT NULL
      AND source_statement_version IS NOT NULL
      AND source_statement_version >= 1
    )
  )
);

CREATE INDEX IF NOT EXISTS commercial_statement_drafts_recent
  ON public.commercial_statement_drafts(
    org_id,owner_profile_id,updated_at DESC
  );

CREATE TABLE IF NOT EXISTS public.commercial_statements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  owner_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  document_no text NOT NULL CHECK (length(btrim(document_no)) BETWEEN 1 AND 100),
  latest_version integer NOT NULL DEFAULT 0 CHECK (latest_version >= 0),
  status text NOT NULL DEFAULT 'ISSUED'
    CHECK (status IN ('ISSUED','RETURNED_TO_DRAFT','DELETED')),
  returned_at timestamptz,
  returned_by_profile_id uuid REFERENCES public.profiles(id),
  deleted_at timestamptz,
  deleted_by_profile_id uuid REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, document_no),
  UNIQUE (id, org_id)
);

CREATE INDEX IF NOT EXISTS commercial_statements_recent
  ON public.commercial_statements(org_id,created_at DESC);

CREATE TABLE IF NOT EXISTS public.commercial_statement_versions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  statement_id uuid NOT NULL,
  version integer NOT NULL CHECK (version > 0),
  request_id uuid NOT NULL,
  snapshot jsonb NOT NULL CHECK (jsonb_typeof(snapshot) = 'object'),
  customer_name text NOT NULL,
  statement_month text NOT NULL,
  total_cents bigint NOT NULL,
  issued_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  issued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (statement_id,version),
  UNIQUE (org_id,request_id),
  FOREIGN KEY (statement_id,org_id)
    REFERENCES public.commercial_statements(id,org_id)
);

CREATE INDEX IF NOT EXISTS commercial_statement_versions_recent
  ON public.commercial_statement_versions(org_id,statement_id,version DESC);

CREATE TABLE IF NOT EXISTS public.commercial_statement_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  statement_id uuid NOT NULL,
  request_id uuid NOT NULL,
  action text NOT NULL CHECK (
    action IN ('ISSUED','REISSUED','RETURNED_TO_DRAFT','DELETED')
  ),
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  version integer,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id,request_id),
  FOREIGN KEY (statement_id,org_id)
    REFERENCES public.commercial_statements(id,org_id)
);

CREATE POLICY commercial_statement_drafts_source_insert_guard
ON public.commercial_statement_drafts AS RESTRICTIVE FOR INSERT TO authenticated
WITH CHECK (
  source_statement_id IS NULL
  AND source_statement_version IS NULL
);

CREATE OR REPLACE FUNCTION public.commercial_statement_draft_source_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = ''
AS $statement_source_guard$
BEGIN
  IF NEW.source_statement_id IS DISTINCT FROM OLD.source_statement_id
    OR NEW.source_statement_version IS DISTINCT FROM OLD.source_statement_version
  THEN
    RAISE EXCEPTION 'DRAFT_SOURCE_IMMUTABLE' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$statement_source_guard$;
REVOKE ALL ON FUNCTION public.commercial_statement_draft_source_guard()
  FROM PUBLIC, anon, authenticated, service_role;
DROP TRIGGER IF EXISTS commercial_statement_draft_source_guard
  ON public.commercial_statement_drafts;
CREATE TRIGGER commercial_statement_draft_source_guard
BEFORE UPDATE ON public.commercial_statement_drafts
FOR EACH ROW EXECUTE FUNCTION public.commercial_statement_draft_source_guard();

ALTER TABLE public.commercial_statement_drafts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_statements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_statement_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_statement_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
  public.commercial_statement_drafts,
  public.commercial_statements,
  public.commercial_statement_versions,
  public.commercial_statement_events
FROM PUBLIC, anon, authenticated;
GRANT SELECT,INSERT,UPDATE ON public.commercial_statement_drafts TO authenticated;
GRANT SELECT ON public.commercial_statements,
  public.commercial_statement_versions,
  public.commercial_statement_events
TO authenticated;

CREATE POLICY commercial_statement_drafts_read
ON public.commercial_statement_drafts FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_statement_drafts.org_id
      AND (
        p.id = commercial_statement_drafts.owner_profile_id
        OR p.role IN ('admin','manager')
      )
  )
);

CREATE POLICY commercial_statement_drafts_insert
ON public.commercial_statement_drafts FOR INSERT TO authenticated
WITH CHECK (
  revision = 1 AND status = 'active'
  AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','operator','sales')
      AND p.org_id = commercial_statement_drafts.org_id
      AND p.id = commercial_statement_drafts.owner_profile_id
      AND p.id = commercial_statement_drafts.updated_by_profile_id
  )
);

CREATE POLICY commercial_statement_drafts_update
ON public.commercial_statement_drafts FOR UPDATE TO authenticated
USING (
  status = 'active'
  AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_statement_drafts.org_id
      AND p.id = commercial_statement_drafts.owner_profile_id
  )
)
WITH CHECK (
  status IN ('active','deleted')
  AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_statement_drafts.org_id
      AND p.id = commercial_statement_drafts.owner_profile_id
      AND p.id = commercial_statement_drafts.updated_by_profile_id
  )
);

CREATE POLICY commercial_statements_read
ON public.commercial_statements FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_statements.org_id
      AND (
        p.id = commercial_statements.owner_profile_id
        OR p.role IN ('admin','manager')
      )
  )
);

CREATE POLICY commercial_statement_versions_read
ON public.commercial_statement_versions FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.commercial_statements s
    JOIN public.profiles p ON p.org_id = s.org_id
    WHERE s.id = commercial_statement_versions.statement_id
      AND s.org_id = commercial_statement_versions.org_id
      AND p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND (
        p.id = s.owner_profile_id
        OR p.role IN ('admin','manager')
      )
  )
);

CREATE POLICY commercial_statement_events_read
ON public.commercial_statement_events FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.commercial_statements s
    JOIN public.profiles p ON p.org_id = s.org_id
    WHERE s.id = commercial_statement_events.statement_id
      AND s.org_id = commercial_statement_events.org_id
      AND p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND (
        p.id = s.owner_profile_id
        OR p.role IN ('admin','manager')
      )
  )
);

CREATE OR REPLACE FUNCTION public.commercial_statement_immutable()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $immutable$
BEGIN
  RAISE EXCEPTION 'COMMERCIAL_STATEMENT_HISTORY_IMMUTABLE'
    USING ERRCODE = '42501';
END;
$immutable$;
REVOKE ALL ON FUNCTION public.commercial_statement_immutable()
  FROM PUBLIC, anon, authenticated, service_role;
DROP TRIGGER IF EXISTS commercial_statement_version_immutable
  ON public.commercial_statement_versions;
CREATE TRIGGER commercial_statement_version_immutable
BEFORE UPDATE OR DELETE ON public.commercial_statement_versions
FOR EACH ROW EXECUTE FUNCTION public.commercial_statement_immutable();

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
    OR p_total_cents IS NULL OR p_total_cents < 0
  THEN
    RAISE EXCEPTION 'INVALID_STATEMENT' USING ERRCODE = '22023';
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

CREATE OR REPLACE FUNCTION public.commercial_statement_return_to_draft(
  p_statement_id uuid,
  p_expected_version integer,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $statement_return$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_statement public.commercial_statements%ROWTYPE;
  v_version public.commercial_statement_versions%ROWTYPE;
  v_existing public.commercial_statement_events%ROWTYPE;
  v_draft_id uuid;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = (SELECT auth.uid())
    AND p.is_active
    AND p.role IN ('admin','manager','operator','sales');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-statement-return:' || p_request_id::text,0)
  );
  SELECT * INTO v_existing
  FROM public.commercial_statement_events e
  WHERE e.org_id = v_actor.org_id AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_existing.statement_id <> p_statement_id
      OR v_existing.actor_profile_id <> v_actor.id
      OR v_existing.version IS DISTINCT FROM p_expected_version
      OR v_existing.action <> 'RETURNED_TO_DRAFT'
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'status','REPLAYED','statementId',v_existing.statement_id,
      'draftId',v_existing.metadata->>'draftId',
      'sourceVersion',v_existing.version
    );
  END IF;
  SELECT * INTO v_statement
  FROM public.commercial_statements s
  WHERE s.id = p_statement_id AND s.org_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (
      v_statement.owner_profile_id <> v_actor.id
      AND v_actor.role NOT IN ('admin','manager')
    )
  THEN
    RAISE EXCEPTION 'STATEMENT_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_statement.status <> 'ISSUED' THEN
    RAISE EXCEPTION 'STATEMENT_NOT_RETURNABLE' USING ERRCODE = '42501';
  END IF;
  IF v_statement.latest_version <> p_expected_version THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_version
  FROM public.commercial_statement_versions v
  WHERE v.statement_id = v_statement.id
    AND v.org_id = v_statement.org_id
    AND v.version = v_statement.latest_version;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'STATEMENT_VERSION_MISSING' USING ERRCODE = '55000';
  END IF;
  INSERT INTO public.commercial_statement_drafts (
    org_id,owner_profile_id,updated_by_profile_id,statement_json,document_no,
    customer_name,statement_month,revision,status,
    source_statement_id,source_statement_version
  ) VALUES (
    v_statement.org_id,v_statement.owner_profile_id,v_actor.id,
    v_version.snapshot,v_statement.document_no,v_version.customer_name,
    v_version.statement_month,1,'active',v_statement.id,v_statement.latest_version
  ) RETURNING id INTO v_draft_id;
  UPDATE public.commercial_statements
  SET status = 'RETURNED_TO_DRAFT',
      returned_at = clock_timestamp(),
      returned_by_profile_id = v_actor.id,
      updated_at = clock_timestamp()
  WHERE id = v_statement.id;
  INSERT INTO public.commercial_statement_events (
    org_id,statement_id,request_id,action,actor_profile_id,version,metadata
  ) VALUES (
    v_actor.org_id,v_statement.id,p_request_id,'RETURNED_TO_DRAFT',
    v_actor.id,v_statement.latest_version,
    jsonb_build_object('draftId',v_draft_id)
  );
  RETURN jsonb_build_object(
    'status','RETURNED','statementId',v_statement.id,
    'draftId',v_draft_id,'documentNo',v_statement.document_no,
    'sourceVersion',v_statement.latest_version
  );
END;
$statement_return$;

CREATE OR REPLACE FUNCTION public.commercial_statement_soft_delete(
  p_statement_id uuid,
  p_expected_version integer,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $statement_delete$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_statement public.commercial_statements%ROWTYPE;
  v_existing public.commercial_statement_events%ROWTYPE;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = (SELECT auth.uid())
    AND p.is_active
    AND p.role IN ('admin','manager','operator','sales');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-statement-delete:' || p_request_id::text,0)
  );
  SELECT * INTO v_existing
  FROM public.commercial_statement_events e
  WHERE e.org_id = v_actor.org_id AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_existing.statement_id <> p_statement_id
      OR v_existing.actor_profile_id <> v_actor.id
      OR v_existing.version IS DISTINCT FROM p_expected_version
      OR v_existing.action <> 'DELETED'
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object('status','REPLAYED','statementId',p_statement_id);
  END IF;
  SELECT * INTO v_statement
  FROM public.commercial_statements s
  WHERE s.id = p_statement_id AND s.org_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (
      v_statement.owner_profile_id <> v_actor.id
      AND v_actor.role NOT IN ('admin','manager')
    )
  THEN
    RAISE EXCEPTION 'STATEMENT_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_statement.status <> 'ISSUED'
    OR v_statement.latest_version <> p_expected_version
  THEN
    RAISE EXCEPTION 'STATEMENT_NOT_DELETABLE' USING ERRCODE = '42501';
  END IF;
  UPDATE public.commercial_statements
  SET status = 'DELETED',
      deleted_at = clock_timestamp(),
      deleted_by_profile_id = v_actor.id,
      updated_at = clock_timestamp()
  WHERE id = v_statement.id;
  INSERT INTO public.commercial_statement_events (
    org_id,statement_id,request_id,action,actor_profile_id,version
  ) VALUES (
    v_actor.org_id,v_statement.id,p_request_id,'DELETED',
    v_actor.id,v_statement.latest_version
  );
  RETURN jsonb_build_object('status','DELETED','statementId',v_statement.id);
END;
$statement_delete$;

REVOKE ALL ON FUNCTION public.commercial_statement_issue(
  uuid,uuid,integer,uuid,jsonb,bigint
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.commercial_statement_return_to_draft(
  uuid,integer,uuid
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.commercial_statement_soft_delete(
  uuid,integer,uuid
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.commercial_statement_issue(
  uuid,uuid,integer,uuid,jsonb,bigint
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_statement_return_to_draft(
  uuid,integer,uuid
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_statement_soft_delete(
  uuid,integer,uuid
) TO authenticated;

ALTER TABLE public.commercial_statement_drafts
  ADD CONSTRAINT commercial_statement_drafts_source_fk
  FOREIGN KEY (source_statement_id, org_id)
  REFERENCES public.commercial_statements(id, org_id);

CREATE UNIQUE INDEX IF NOT EXISTS commercial_statement_drafts_active_source_idx
  ON public.commercial_statement_drafts(org_id, source_statement_id)
  WHERE source_statement_id IS NOT NULL AND status = 'active';

COMMIT;

NOTIFY pgrst, 'reload schema';
