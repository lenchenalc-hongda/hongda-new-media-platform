-- Production baseline reconciliation for supplier production orders.
--
-- Production's latest applied migration is 20261202160000. The three
-- historical supplier migrations from 20261031 were never applied there.
-- This forward migration creates the missing foundation directly with the
-- final secure read policy, then the supplier management migration replaces
-- the base writer with the supplier-aware writer.
BEGIN;

CREATE TABLE IF NOT EXISTS public.commercial_supplier_order_drafts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  owner_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  updated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  draft_json jsonb NOT NULL CHECK (
    jsonb_typeof(draft_json) = 'object'
    AND pg_column_size(draft_json) < 100000
  ),
  supplier_name text NOT NULL DEFAULT '',
  revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
  status text NOT NULL DEFAULT 'active',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT commercial_supplier_order_drafts_status_check
    CHECK (status IN ('active','deleted'))
);

CREATE INDEX IF NOT EXISTS commercial_supplier_order_drafts_recent
  ON public.commercial_supplier_order_drafts(
    org_id, owner_profile_id, updated_at DESC
  );

CREATE TABLE IF NOT EXISTS public.commercial_supplier_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  owner_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  order_no text NOT NULL,
  latest_version integer NOT NULL DEFAULT 0 CHECK (latest_version >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (org_id, order_no),
  UNIQUE (id, org_id)
);

CREATE INDEX IF NOT EXISTS commercial_supplier_orders_owner_idx
  ON public.commercial_supplier_orders(
    org_id, owner_profile_id, created_at DESC
  );

CREATE TABLE IF NOT EXISTS public.commercial_supplier_order_versions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL,
  version integer NOT NULL CHECK (version > 0),
  snapshot jsonb NOT NULL CHECK (
    jsonb_typeof(snapshot) = 'object'
    AND pg_column_size(snapshot) < 100000
  ),
  supplier_name text NOT NULL,
  total_thousandths bigint NOT NULL CHECK (total_thousandths >= 0),
  saved_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  saved_at timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (order_id, org_id)
    REFERENCES public.commercial_supplier_orders(id, org_id),
  UNIQUE (order_id, version)
);

CREATE INDEX IF NOT EXISTS commercial_supplier_order_versions_recent
  ON public.commercial_supplier_order_versions(
    org_id, order_id, version DESC
  );

ALTER TABLE public.commercial_supplier_order_drafts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_supplier_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_supplier_order_versions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
  public.commercial_supplier_order_drafts,
  public.commercial_supplier_orders,
  public.commercial_supplier_order_versions
FROM PUBLIC, anon, authenticated;

GRANT SELECT, INSERT, UPDATE
  ON public.commercial_supplier_order_drafts
  TO authenticated;
GRANT SELECT
  ON public.commercial_supplier_orders,
     public.commercial_supplier_order_versions
  TO authenticated;

DROP POLICY IF EXISTS supplier_drafts_select
  ON public.commercial_supplier_order_drafts;
CREATE POLICY supplier_drafts_select
ON public.commercial_supplier_order_drafts
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_order_drafts.org_id
      AND (
        p.id = commercial_supplier_order_drafts.owner_profile_id
        OR p.role IN ('admin','manager')
      )
  )
);

DROP POLICY IF EXISTS supplier_drafts_insert
  ON public.commercial_supplier_order_drafts;
CREATE POLICY supplier_drafts_insert
ON public.commercial_supplier_order_drafts
FOR INSERT TO authenticated
WITH CHECK (
  revision = 1
  AND status = 'active'
  AND EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','operator','sales')
      AND p.org_id = commercial_supplier_order_drafts.org_id
      AND p.id = commercial_supplier_order_drafts.owner_profile_id
      AND p.id = commercial_supplier_order_drafts.updated_by_profile_id
  )
);

DROP POLICY IF EXISTS supplier_drafts_update
  ON public.commercial_supplier_order_drafts;
CREATE POLICY supplier_drafts_update
ON public.commercial_supplier_order_drafts
FOR UPDATE TO authenticated
USING (
  status = 'active'
  AND EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_order_drafts.org_id
      AND p.id = commercial_supplier_order_drafts.owner_profile_id
  )
)
WITH CHECK (
  status IN ('active','deleted')
  AND EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_order_drafts.org_id
      AND p.id = commercial_supplier_order_drafts.owner_profile_id
      AND p.id = commercial_supplier_order_drafts.updated_by_profile_id
  )
);

DROP POLICY IF EXISTS supplier_orders_read
  ON public.commercial_supplier_orders;
CREATE POLICY supplier_orders_read
ON public.commercial_supplier_orders
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_orders.org_id
      AND (
        p.id = commercial_supplier_orders.owner_profile_id
        OR p.role IN ('admin','manager')
      )
  )
);

DROP POLICY IF EXISTS supplier_order_versions_read
  ON public.commercial_supplier_order_versions;
CREATE POLICY supplier_order_versions_read
ON public.commercial_supplier_order_versions
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.commercial_supplier_orders o
    JOIN public.profiles p ON p.org_id = o.org_id
    WHERE o.id = commercial_supplier_order_versions.order_id
      AND o.org_id = commercial_supplier_order_versions.org_id
      AND p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND (
        p.id = o.owner_profile_id
        OR p.role IN ('admin','manager')
      )
  )
);

-- Preserve an already-installed supplier-aware writer when this foundation is
-- replayed against an existing QA database. Fresh Production has no RPC here.
DO $foundation_writer$
BEGIN
  IF to_regclass('public.commercial_suppliers') IS NULL
    AND to_regprocedure(
      'public.save_supplier_order_version(uuid,uuid,integer,jsonb,bigint)'
    ) IS NULL
  THEN
    EXECUTE $writer$
CREATE FUNCTION public.save_supplier_order_version(
  p_request_id uuid,
  p_order_id uuid,
  p_expected_version integer,
  p_snapshot jsonb,
  p_total_thousandths bigint
) RETURNS TABLE(
  order_id uuid,
  version integer,
  order_no text,
  saved_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $body$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_order public.commercial_supplier_orders%ROWTYPE;
  v_version public.commercial_supplier_order_versions%ROWTYPE;
  v_line jsonb;
  v_name text;
  v_no text;
  v_qty text;
  v_price text;
  v_total numeric := 0;
  v_amount bigint;
BEGIN
  SELECT * INTO v_profile
  FROM public.profiles p
  WHERE p.user_id = (SELECT auth.uid())
    AND p.is_active
    AND p.role IN ('admin','manager','operator','sales')
  LIMIT 1;
  IF NOT FOUND
    OR p_request_id IS NULL
    OR p_expected_version IS NULL
    OR p_expected_version < 0
    OR p_total_thousandths IS NULL
    OR p_total_thousandths < 0
    OR p_snapshot IS NULL
    OR jsonb_typeof(p_snapshot) <> 'object'
    OR pg_column_size(p_snapshot) > 100000
  THEN
    RAISE EXCEPTION 'INVALID_INPUT' USING ERRCODE = '22023';
  END IF;

  v_name := trim(COALESCE(p_snapshot #>> '{order,supplier}',''));
  IF v_name = ''
    OR char_length(v_name) > 300
    OR jsonb_typeof(p_snapshot->'lines') <> 'array'
    OR jsonb_array_length(p_snapshot->'lines') NOT BETWEEN 1 AND 100
    OR COALESCE(p_snapshot #>> '{order,deliveryDate}','')
      !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
  THEN
    RAISE EXCEPTION 'INVALID_ORDER' USING ERRCODE = '22023';
  END IF;

  FOR v_line IN
    SELECT value FROM jsonb_array_elements(p_snapshot->'lines')
  LOOP
    IF jsonb_typeof(v_line) <> 'object'
      OR jsonb_typeof(v_line->'name') <> 'string'
      OR trim(COALESCE(v_line->>'name','')) = ''
      OR jsonb_typeof(v_line->'unit') <> 'string'
      OR trim(COALESCE(v_line->>'unit','')) = ''
      OR jsonb_typeof(v_line->'quantity') <> 'string'
      OR jsonb_typeof(v_line->'price') <> 'string'
    THEN
      RAISE EXCEPTION 'INVALID_LINE' USING ERRCODE = '22023';
    END IF;
    v_qty := v_line->>'quantity';
    v_price := v_line->>'price';
    IF v_qty !~ '^[0-9]{1,12}(\.[0-9]{1,3})?$'
      OR v_price !~ '^[0-9]{1,12}(\.[0-9]{1,3})?$'
      OR v_qty::numeric <= 0
    THEN
      RAISE EXCEPTION 'INVALID_LINE' USING ERRCODE = '22023';
    END IF;
    v_total := v_total
      + round(v_qty::numeric * v_price::numeric,3) * 1000;
    IF v_total > 9007199254740991 THEN
      RAISE EXCEPTION 'AMOUNT_OVERFLOW' USING ERRCODE = '22003';
    END IF;
  END LOOP;
  v_amount := v_total::bigint;
  IF p_total_thousandths <> v_amount THEN
    RAISE EXCEPTION 'AMOUNT_MISMATCH' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(
    6195, hashtext(p_request_id::text)
  );
  SELECT * INTO v_version
  FROM public.commercial_supplier_order_versions
  WHERE id = p_request_id;
  IF FOUND THEN
    SELECT * INTO v_order
    FROM public.commercial_supplier_orders
    WHERE id = v_version.order_id;
    IF NOT FOUND
      OR v_order.org_id <> v_profile.org_id
      OR v_order.owner_profile_id <> v_profile.id
    THEN
      RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
    END IF;
    IF v_version.snapshot <> p_snapshot
      OR v_version.total_thousandths <> p_total_thousandths
      OR v_version.version <> p_expected_version + 1
      OR (p_order_id IS NULL AND v_version.version <> 1)
      OR (p_order_id IS NOT NULL AND p_order_id <> v_order.id)
    THEN
      RAISE EXCEPTION 'REQUEST_MISMATCH' USING ERRCODE = '23505';
    END IF;
    RETURN QUERY
      SELECT v_version.order_id, v_version.version,
             v_order.order_no, v_version.saved_at;
    RETURN;
  END IF;

  IF p_order_id IS NULL THEN
    IF p_expected_version <> 0 THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    v_no := 'HD-BP-'
      || to_char(now() AT TIME ZONE 'Asia/Shanghai','YYMM')
      || '-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,10));
    INSERT INTO public.commercial_supplier_orders(
      org_id, owner_profile_id, order_no
    ) VALUES (
      v_profile.org_id, v_profile.id, v_no
    ) RETURNING * INTO v_order;
  ELSE
    SELECT * INTO v_order
    FROM public.commercial_supplier_orders
    WHERE id = p_order_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'ORDER_NOT_FOUND' USING ERRCODE = '42501';
    END IF;
    IF v_order.org_id <> v_profile.org_id
      OR v_order.owner_profile_id <> v_profile.id
    THEN
      RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
    END IF;
    IF v_order.latest_version <> p_expected_version THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
  END IF;

  INSERT INTO public.commercial_supplier_order_versions (
    id, org_id, order_id, version, snapshot, supplier_name,
    total_thousandths, saved_by_profile_id
  ) VALUES (
    p_request_id, v_profile.org_id, v_order.id,
    p_expected_version + 1, p_snapshot, v_name,
    v_amount, v_profile.id
  ) RETURNING * INTO v_version;

  UPDATE public.commercial_supplier_orders
  SET latest_version = v_version.version
  WHERE id = v_order.id;

  RETURN QUERY
    SELECT v_order.id, v_version.version,
           v_order.order_no, v_version.saved_at;
END;
$body$;
$writer$;
  END IF;
END;
$foundation_writer$;

REVOKE ALL ON FUNCTION public.save_supplier_order_version(
  uuid,uuid,integer,jsonb,bigint
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.save_supplier_order_version(
  uuid,uuid,integer,jsonb,bigint
) TO authenticated;

CREATE OR REPLACE FUNCTION public.reject_supplier_order_version_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $immutable$
BEGIN
  RAISE EXCEPTION 'SUPPLIER_ORDER_VERSION_IMMUTABLE'
    USING ERRCODE = '42501';
END;
$immutable$;

REVOKE ALL ON FUNCTION public.reject_supplier_order_version_mutation()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS supplier_order_version_immutable
  ON public.commercial_supplier_order_versions;
CREATE TRIGGER supplier_order_version_immutable
BEFORE UPDATE OR DELETE
ON public.commercial_supplier_order_versions
FOR EACH ROW
EXECUTE FUNCTION public.reject_supplier_order_version_mutation();

COMMIT;

NOTIFY pgrst, 'reload schema';
