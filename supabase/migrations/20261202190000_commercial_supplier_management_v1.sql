-- HongdaOS supplier master, supplier product library, price history and
-- external production order integration. Existing order snapshots remain valid.
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.profiles') IS NULL
    OR to_regclass('public.organizations') IS NULL
    OR to_regclass('public.commercial_supplier_order_drafts') IS NULL
    OR to_regclass('public.commercial_supplier_orders') IS NULL
    OR to_regclass('public.commercial_supplier_order_versions') IS NULL
    OR to_regprocedure(
      'public.save_supplier_order_version(uuid,uuid,integer,jsonb,bigint)'
    ) IS NULL
    OR to_regclass('storage.buckets') IS NULL
  THEN
    RAISE EXCEPTION 'COMMERCIAL_SUPPLIER_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

CREATE TABLE IF NOT EXISTS public.commercial_suppliers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  supplier_no text NOT NULL,
  company_name text NOT NULL,
  category text NOT NULL DEFAULT '其他',
  contact_name text NOT NULL DEFAULT '',
  phone text NOT NULL DEFAULT '',
  address text NOT NULL DEFAULT '',
  default_payment_terms text NOT NULL DEFAULT '',
  default_delivery_terms text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  status text NOT NULL DEFAULT 'active'
    CHECK (status IN ('active','inactive')),
  version integer NOT NULL DEFAULT 1 CHECK (version >= 1),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  updated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, supplier_no),
  UNIQUE (id, org_id)
);

CREATE UNIQUE INDEX IF NOT EXISTS commercial_suppliers_org_name_uq
  ON public.commercial_suppliers(org_id, lower(btrim(company_name)));
CREATE INDEX IF NOT EXISTS commercial_suppliers_recent_idx
  ON public.commercial_suppliers(org_id, status, updated_at DESC);

CREATE TABLE IF NOT EXISTS public.commercial_supplier_products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  supplier_id uuid NOT NULL,
  product_no text NOT NULL,
  name text NOT NULL,
  category text NOT NULL DEFAULT '其他',
  spec_model text NOT NULL DEFAULT '',
  material_process text NOT NULL DEFAULT '',
  unit text NOT NULL DEFAULT '项',
  image_path text,
  price_type text NOT NULL DEFAULT 'NEGOTIATED'
    CHECK (price_type IN ('FIXED','NEGOTIATED')),
  base_price_thousandths bigint,
  notes text NOT NULL DEFAULT '',
  status text NOT NULL DEFAULT 'active'
    CHECK (status IN ('active','inactive')),
  version integer NOT NULL DEFAULT 1 CHECK (version >= 1),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  updated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, supplier_id, product_no),
  UNIQUE (id, org_id),
  FOREIGN KEY (supplier_id, org_id)
    REFERENCES public.commercial_suppliers(id, org_id),
  CHECK (
    (price_type = 'FIXED' AND base_price_thousandths IS NOT NULL
      AND base_price_thousandths >= 0)
    OR (price_type = 'NEGOTIATED' AND base_price_thousandths IS NULL)
  )
);

CREATE INDEX IF NOT EXISTS commercial_supplier_products_supplier_idx
  ON public.commercial_supplier_products(org_id, supplier_id, status, updated_at DESC);

CREATE TABLE IF NOT EXISTS public.commercial_supplier_product_price_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  supplier_id uuid NOT NULL,
  product_id uuid NOT NULL,
  old_price_thousandths bigint,
  new_price_thousandths bigint NOT NULL CHECK (new_price_thousandths >= 0),
  effective_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  changed_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  change_note text NOT NULL,
  request_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, request_id),
  FOREIGN KEY (supplier_id, org_id)
    REFERENCES public.commercial_suppliers(id, org_id),
  FOREIGN KEY (product_id, org_id)
    REFERENCES public.commercial_supplier_products(id, org_id)
);

CREATE INDEX IF NOT EXISTS commercial_supplier_price_history_idx
  ON public.commercial_supplier_product_price_history(
    org_id, product_id, effective_at DESC
  );

CREATE TABLE IF NOT EXISTS public.commercial_supplier_audit_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  supplier_id uuid,
  product_id uuid,
  request_id uuid NOT NULL,
  action text NOT NULL CHECK (
    action IN ('SUPPLIER_CREATED','SUPPLIER_UPDATED','PRODUCT_CREATED',
      'PRODUCT_UPDATED','PRICE_CHANGED')
  ),
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, request_id)
);

ALTER TABLE public.commercial_supplier_order_drafts
  ADD COLUMN IF NOT EXISTS last_request_id uuid;
ALTER TABLE public.commercial_supplier_order_drafts
  DROP CONSTRAINT IF EXISTS commercial_supplier_order_drafts_status_check;
ALTER TABLE public.commercial_supplier_order_drafts
  ADD CONSTRAINT commercial_supplier_order_drafts_status_check
  CHECK (status IN ('active','archived','deleted'));
CREATE UNIQUE INDEX IF NOT EXISTS commercial_supplier_order_drafts_request_idx
  ON public.commercial_supplier_order_drafts(org_id, last_request_id)
  WHERE last_request_id IS NOT NULL;

ALTER TABLE public.commercial_supplier_orders
  ADD COLUMN IF NOT EXISTS supplier_id uuid,
  ADD COLUMN IF NOT EXISTS supplier_mode text NOT NULL DEFAULT 'TEMPORARY';

DO $order_constraints$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'commercial_supplier_orders_supplier_fk'
  ) THEN
    ALTER TABLE public.commercial_supplier_orders
      ADD CONSTRAINT commercial_supplier_orders_supplier_fk
      FOREIGN KEY (supplier_id, org_id)
      REFERENCES public.commercial_suppliers(id, org_id);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'commercial_supplier_orders_supplier_mode_check'
  ) THEN
    ALTER TABLE public.commercial_supplier_orders
      ADD CONSTRAINT commercial_supplier_orders_supplier_mode_check
      CHECK (supplier_mode IN ('REGISTERED','TEMPORARY'));
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'commercial_supplier_order_versions_id_org_key'
  ) THEN
    ALTER TABLE public.commercial_supplier_order_versions
      ADD CONSTRAINT commercial_supplier_order_versions_id_org_key
      UNIQUE (id, org_id);
  END IF;
END;
$order_constraints$;

CREATE TABLE IF NOT EXISTS public.commercial_supplier_order_line_snapshots (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  order_version_id uuid NOT NULL,
  line_key text NOT NULL,
  supplier_id uuid,
  supplier_product_id uuid,
  product_name text NOT NULL,
  specification text NOT NULL DEFAULT '',
  material_process text NOT NULL DEFAULT '',
  unit text NOT NULL,
  quantity text NOT NULL,
  price_type text NOT NULL
    CHECK (price_type IN ('FIXED','NEGOTIATED','TEMPORARY')),
  price_source text NOT NULL,
  unit_price_thousandths bigint NOT NULL CHECK (unit_price_thousandths >= 0),
  amount_thousandths bigint NOT NULL CHECK (amount_thousandths >= 0),
  photo_path text,
  note text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (order_version_id, line_key),
  FOREIGN KEY (order_version_id, org_id)
    REFERENCES public.commercial_supplier_order_versions(id, org_id),
  FOREIGN KEY (supplier_id, org_id)
    REFERENCES public.commercial_suppliers(id, org_id),
  FOREIGN KEY (supplier_product_id, org_id)
    REFERENCES public.commercial_supplier_products(id, org_id)
);

CREATE INDEX IF NOT EXISTS commercial_supplier_line_history_idx
  ON public.commercial_supplier_order_line_snapshots(
    org_id, supplier_product_id, created_at DESC
  );

ALTER TABLE public.commercial_suppliers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_supplier_products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_supplier_product_price_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_supplier_audit_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_supplier_order_line_snapshots ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
  public.commercial_suppliers,
  public.commercial_supplier_products,
  public.commercial_supplier_product_price_history,
  public.commercial_supplier_audit_events,
  public.commercial_supplier_order_line_snapshots
FROM PUBLIC, anon, authenticated;

GRANT SELECT ON
  public.commercial_suppliers,
  public.commercial_supplier_products,
  public.commercial_supplier_product_price_history,
  public.commercial_supplier_audit_events,
  public.commercial_supplier_order_line_snapshots
TO authenticated;

CREATE POLICY commercial_suppliers_read
ON public.commercial_suppliers FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_suppliers.org_id
      AND p.role IN ('admin','manager','sales','operator')
  )
);

CREATE POLICY commercial_supplier_products_read
ON public.commercial_supplier_products FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_products.org_id
      AND p.role IN ('admin','manager','sales','operator')
  )
);

CREATE POLICY commercial_supplier_price_history_read
ON public.commercial_supplier_product_price_history FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_product_price_history.org_id
      AND p.role IN ('admin','manager','sales','operator')
  )
);

CREATE POLICY commercial_supplier_audit_read
ON public.commercial_supplier_audit_events FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_audit_events.org_id
      AND p.role IN ('admin','manager')
  )
);

CREATE POLICY commercial_supplier_line_snapshot_read
ON public.commercial_supplier_order_line_snapshots FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.commercial_supplier_order_versions v
    JOIN public.commercial_supplier_orders o
      ON o.id = v.order_id AND o.org_id = v.org_id
    JOIN public.profiles p ON p.org_id = o.org_id
    WHERE v.id = commercial_supplier_order_line_snapshots.order_version_id
      AND v.org_id = commercial_supplier_order_line_snapshots.org_id
      AND p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND (
        p.id = o.owner_profile_id
        OR p.role IN ('admin','manager')
      )
  )
);

CREATE OR REPLACE FUNCTION public.commercial_supplier_assert_private_paths(
  p_snapshot jsonb,
  p_org_id uuid
) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $paths$
DECLARE
  v_path text;
  v_folders text[];
  v_item jsonb;
  v_attachment jsonb;
BEGIN
  FOR v_item IN
    SELECT value FROM jsonb_array_elements(COALESCE(p_snapshot->'lines','[]'::jsonb))
  LOOP
    v_path := NULLIF(btrim(COALESCE(v_item->>'photoPath','')),'');
    CONTINUE WHEN v_path IS NULL;
    v_folders := storage.foldername(v_path);
    IF COALESCE(array_length(v_folders,1),0) < 4
      OR v_folders[1] <> 'organizations'
      OR v_folders[2] <> p_org_id::text
      OR NOT EXISTS (
        SELECT 1 FROM storage.objects object
        WHERE object.bucket_id = 'commercial-supplier-order-files'
          AND object.name = v_path
      )
    THEN
      RAISE EXCEPTION 'SUPPLIER_FILE_REFERENCE_INVALID' USING ERRCODE = '42501';
    END IF;
  END LOOP;

  FOR v_attachment IN
    SELECT value FROM jsonb_array_elements(COALESCE(p_snapshot->'attachments','[]'::jsonb))
  LOOP
    v_path := NULLIF(btrim(COALESCE(v_attachment->>'path','')),'');
    CONTINUE WHEN v_path IS NULL;
    v_folders := storage.foldername(v_path);
    IF COALESCE(array_length(v_folders,1),0) < 4
      OR v_folders[1] <> 'organizations'
      OR v_folders[2] <> p_org_id::text
      OR NOT EXISTS (
        SELECT 1 FROM storage.objects object
        WHERE object.bucket_id = 'commercial-supplier-order-files'
          AND object.name = v_path
      )
    THEN
      RAISE EXCEPTION 'SUPPLIER_FILE_REFERENCE_INVALID' USING ERRCODE = '42501';
    END IF;
  END LOOP;
END;
$paths$;

REVOKE ALL ON FUNCTION public.commercial_supplier_assert_private_paths(jsonb,uuid)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.commercial_supplier_save_supplier(
  p_supplier_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_supplier jsonb
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $save_supplier$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_supplier public.commercial_suppliers%ROWTYPE;
  v_event public.commercial_supplier_audit_events%ROWTYPE;
  v_response jsonb;
  v_name text;
  v_supplier_no text;
  v_status text;
  v_action text;
BEGIN
  SELECT * INTO v_actor FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager');
  IF NOT FOUND OR p_request_id IS NULL OR p_supplier IS NULL
    OR jsonb_typeof(p_supplier) <> 'object'
    OR p_expected_version IS NULL OR p_expected_version < 0
  THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-supplier-request:' || p_request_id::text, 0)
  );
  SELECT * INTO v_event
  FROM public.commercial_supplier_audit_events e
  WHERE e.org_id = v_actor.org_id AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_event.actor_profile_id <> v_actor.id
      OR v_event.action NOT IN ('SUPPLIER_CREATED','SUPPLIER_UPDATED')
      OR (v_event.metadata->'requestPayload') IS DISTINCT FROM p_supplier
    THEN
      RAISE EXCEPTION 'REQUEST_MISMATCH' USING ERRCODE = '23505';
    END IF;
    RETURN v_event.metadata->'response';
  END IF;

  v_name := btrim(COALESCE(p_supplier->>'companyName',''));
  v_status := COALESCE(NULLIF(p_supplier->>'status',''),'active');
  IF length(v_name) NOT BETWEEN 1 AND 300
    OR length(COALESCE(p_supplier->>'category','')) > 100
    OR length(COALESCE(p_supplier->>'contactName','')) > 200
    OR length(COALESCE(p_supplier->>'phone','')) > 100
    OR length(COALESCE(p_supplier->>'address','')) > 2000
    OR length(COALESCE(p_supplier->>'defaultPaymentTerms','')) > 1000
    OR length(COALESCE(p_supplier->>'defaultDeliveryTerms','')) > 1000
    OR length(COALESCE(p_supplier->>'notes','')) > 3000
    OR v_status NOT IN ('active','inactive')
  THEN
    RAISE EXCEPTION 'INVALID_SUPPLIER' USING ERRCODE = '22023';
  END IF;

  IF p_supplier_id IS NULL THEN
    IF p_expected_version <> 0 THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    v_supplier_no := 'HD-SUP-'
      || to_char(clock_timestamp() AT TIME ZONE 'Asia/Shanghai','YYMM')
      || '-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
    INSERT INTO public.commercial_suppliers (
      org_id, supplier_no, company_name, category, contact_name, phone,
      address, default_payment_terms, default_delivery_terms, notes,
      status, version, created_by_profile_id, updated_by_profile_id
    ) VALUES (
      v_actor.org_id, v_supplier_no, v_name,
      COALESCE(NULLIF(btrim(COALESCE(p_supplier->>'category','')),''),'其他'),
      COALESCE(p_supplier->>'contactName',''),
      COALESCE(p_supplier->>'phone',''),
      COALESCE(p_supplier->>'address',''),
      COALESCE(p_supplier->>'defaultPaymentTerms',''),
      COALESCE(p_supplier->>'defaultDeliveryTerms',''),
      COALESCE(p_supplier->>'notes',''),
      v_status, 1, v_actor.id, v_actor.id
    ) RETURNING * INTO v_supplier;
    v_action := 'SUPPLIER_CREATED';
  ELSE
    SELECT * INTO v_supplier
    FROM public.commercial_suppliers s
    WHERE s.id = p_supplier_id AND s.org_id = v_actor.org_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'SUPPLIER_NOT_FOUND' USING ERRCODE = '42501';
    END IF;
    IF v_supplier.version <> p_expected_version THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    UPDATE public.commercial_suppliers
    SET company_name = v_name,
        category = COALESCE(NULLIF(btrim(COALESCE(p_supplier->>'category','')),''),'其他'),
        contact_name = COALESCE(p_supplier->>'contactName',''),
        phone = COALESCE(p_supplier->>'phone',''),
        address = COALESCE(p_supplier->>'address',''),
        default_payment_terms = COALESCE(p_supplier->>'defaultPaymentTerms',''),
        default_delivery_terms = COALESCE(p_supplier->>'defaultDeliveryTerms',''),
        notes = COALESCE(p_supplier->>'notes',''),
        status = v_status,
        version = version + 1,
        updated_by_profile_id = v_actor.id,
        updated_at = clock_timestamp()
    WHERE id = v_supplier.id
    RETURNING * INTO v_supplier;
    v_action := 'SUPPLIER_UPDATED';
  END IF;

  v_response := jsonb_build_object(
    'id',v_supplier.id,
    'supplierNo',v_supplier.supplier_no,
    'version',v_supplier.version,
    'status',v_supplier.status
  );
  INSERT INTO public.commercial_supplier_audit_events (
    org_id, supplier_id, request_id, action, actor_profile_id, metadata
  ) VALUES (
    v_actor.org_id, v_supplier.id, p_request_id, v_action, v_actor.id,
    jsonb_build_object(
      'response',v_response,
      'companyName',v_name,
      'requestPayload',p_supplier
    )
  );
  RETURN v_response;
END;
$save_supplier$;

CREATE OR REPLACE FUNCTION public.commercial_supplier_save_product(
  p_product_id uuid,
  p_supplier_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_product jsonb,
  p_change_note text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $save_product$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_supplier public.commercial_suppliers%ROWTYPE;
  v_product public.commercial_supplier_products%ROWTYPE;
  v_event public.commercial_supplier_audit_events%ROWTYPE;
  v_response jsonb;
  v_name text;
  v_price_type text;
  v_base_price bigint;
  v_status text;
  v_action text;
  v_old_price bigint;
BEGIN
  SELECT * INTO v_actor FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager');
  IF NOT FOUND OR p_supplier_id IS NULL OR p_request_id IS NULL
    OR p_product IS NULL OR jsonb_typeof(p_product) <> 'object'
    OR p_expected_version IS NULL OR p_expected_version < 0
  THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-supplier-request:' || p_request_id::text, 0)
  );
  SELECT * INTO v_event
  FROM public.commercial_supplier_audit_events e
  WHERE e.org_id = v_actor.org_id AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_event.actor_profile_id <> v_actor.id
      OR v_event.action NOT IN ('PRODUCT_CREATED','PRODUCT_UPDATED')
      OR (p_product_id IS NOT NULL AND v_event.product_id <> p_product_id)
      OR (p_product_id IS NULL AND v_event.action <> 'PRODUCT_CREATED')
      OR (v_event.metadata->'requestPayload') IS DISTINCT FROM p_product
      OR btrim(COALESCE(v_event.metadata->>'changeNote',''))
        <> btrim(COALESCE(p_change_note,''))
    THEN
      RAISE EXCEPTION 'REQUEST_MISMATCH' USING ERRCODE = '23505';
    END IF;
    RETURN v_event.metadata->'response';
  END IF;

  SELECT * INTO v_supplier
  FROM public.commercial_suppliers s
  WHERE s.id = p_supplier_id AND s.org_id = v_actor.org_id
  FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SUPPLIER_NOT_FOUND' USING ERRCODE = '42501';
  END IF;

  v_name := btrim(COALESCE(p_product->>'name',''));
  v_price_type := COALESCE(NULLIF(p_product->>'priceType',''),'NEGOTIATED');
  v_base_price := NULLIF(p_product->>'basePriceThousandths','')::bigint;
  v_status := COALESCE(NULLIF(p_product->>'status',''),'active');
  IF length(v_name) NOT BETWEEN 1 AND 300
    OR length(COALESCE(p_product->>'category','')) > 100
    OR length(COALESCE(p_product->>'specModel','')) > 2000
    OR length(COALESCE(p_product->>'materialProcess','')) > 2000
    OR length(COALESCE(p_product->>'unit','')) NOT BETWEEN 1 AND 50
    OR length(COALESCE(p_product->>'notes','')) > 3000
    OR v_price_type NOT IN ('FIXED','NEGOTIATED')
    OR v_status NOT IN ('active','inactive')
    OR (v_price_type = 'FIXED' AND (v_base_price IS NULL OR v_base_price < 0))
    OR (v_price_type = 'NEGOTIATED' AND v_base_price IS NOT NULL)
  THEN
    RAISE EXCEPTION 'INVALID_PRODUCT' USING ERRCODE = '22023';
  END IF;

  IF p_product_id IS NULL THEN
    IF p_expected_version <> 0 THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    INSERT INTO public.commercial_supplier_products (
      org_id, supplier_id, product_no, name, category, spec_model,
      material_process, unit, image_path, price_type,
      base_price_thousandths, notes, status, version,
      created_by_profile_id, updated_by_profile_id
    ) VALUES (
      v_actor.org_id, v_supplier.id,
      'HD-SP-' || to_char(clock_timestamp() AT TIME ZONE 'Asia/Shanghai','YYMM')
        || '-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,8)),
      v_name,
      COALESCE(NULLIF(btrim(COALESCE(p_product->>'category','')),''),'其他'),
      COALESCE(p_product->>'specModel',''),
      COALESCE(p_product->>'materialProcess',''),
      btrim(COALESCE(p_product->>'unit','')),
      NULLIF(btrim(COALESCE(p_product->>'imagePath','')),''),
      v_price_type, v_base_price, COALESCE(p_product->>'notes',''),
      v_status, 1, v_actor.id, v_actor.id
    ) RETURNING * INTO v_product;
    v_action := 'PRODUCT_CREATED';
    v_old_price := NULL;
  ELSE
    SELECT * INTO v_product
    FROM public.commercial_supplier_products sp
    WHERE sp.id = p_product_id
      AND sp.org_id = v_actor.org_id
      AND sp.supplier_id = p_supplier_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'PRODUCT_NOT_FOUND' USING ERRCODE = '42501';
    END IF;
    IF v_product.version <> p_expected_version THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    v_old_price := v_product.base_price_thousandths;
    UPDATE public.commercial_supplier_products
    SET name = v_name,
        category = COALESCE(NULLIF(btrim(COALESCE(p_product->>'category','')),''),'其他'),
        spec_model = COALESCE(p_product->>'specModel',''),
        material_process = COALESCE(p_product->>'materialProcess',''),
        unit = btrim(COALESCE(p_product->>'unit','')),
        image_path = NULLIF(btrim(COALESCE(p_product->>'imagePath','')),''),
        price_type = v_price_type,
        base_price_thousandths = v_base_price,
        notes = COALESCE(p_product->>'notes',''),
        status = v_status,
        version = version + 1,
        updated_by_profile_id = v_actor.id,
        updated_at = clock_timestamp()
    WHERE id = v_product.id
    RETURNING * INTO v_product;
    v_action := 'PRODUCT_UPDATED';
  END IF;

  IF v_price_type = 'FIXED'
    AND v_old_price IS DISTINCT FROM v_base_price
  THEN
    IF length(btrim(COALESCE(p_change_note,''))) NOT BETWEEN 2 AND 1000 THEN
      RAISE EXCEPTION 'PRICE_CHANGE_NOTE_REQUIRED' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.commercial_supplier_product_price_history (
      org_id, supplier_id, product_id, old_price_thousandths,
      new_price_thousandths, changed_by_profile_id, change_note, request_id
    ) VALUES (
      v_actor.org_id, v_supplier.id, v_product.id, v_old_price,
      v_base_price, v_actor.id, btrim(p_change_note), p_request_id
    );
  END IF;

  v_response := jsonb_build_object(
    'id',v_product.id,
    'supplierId',v_product.supplier_id,
    'productNo',v_product.product_no,
    'version',v_product.version,
    'status',v_product.status,
    'priceType',v_product.price_type,
    'basePriceThousandths',v_product.base_price_thousandths
  );
  INSERT INTO public.commercial_supplier_audit_events (
    org_id, supplier_id, product_id, request_id, action,
    actor_profile_id, metadata
  ) VALUES (
    v_actor.org_id, v_supplier.id, v_product.id, p_request_id, v_action,
    v_actor.id,
    jsonb_build_object(
      'response',v_response,
      'changeNote',btrim(COALESCE(p_change_note,'')),
      'requestPayload',p_product,
      'oldPriceThousandths',v_old_price,
      'newPriceThousandths',v_base_price
    )
  );
  RETURN v_response;
END;
$save_product$;

CREATE OR REPLACE FUNCTION public.save_supplier_order_version(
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
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $save_order$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_supplier public.commercial_suppliers%ROWTYPE;
  v_product public.commercial_supplier_products%ROWTYPE;
  v_order public.commercial_supplier_orders%ROWTYPE;
  v_version public.commercial_supplier_order_versions%ROWTYPE;
  v_line jsonb;
  v_name text;
  v_no text;
  v_supplier_id uuid;
  v_supplier_mode text;
  v_product_id uuid;
  v_price_type text;
  v_price_source text;
  v_qty text;
  v_price text;
  v_total numeric := 0;
  v_amount bigint;
  v_unit_price bigint;
  v_line_index integer := 0;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager','operator','sales');
  IF NOT FOUND OR p_request_id IS NULL
    OR p_expected_version IS NULL OR p_expected_version < 0
    OR p_total_thousandths IS NULL OR p_total_thousandths < 0
    OR p_snapshot IS NULL OR jsonb_typeof(p_snapshot) <> 'object'
    OR pg_column_size(p_snapshot) > 200000
  THEN
    RAISE EXCEPTION 'INVALID_INPUT' USING ERRCODE = '22023';
  END IF;

  v_name := btrim(COALESCE(p_snapshot #>> '{order,supplier}',''));
  v_supplier_id := NULLIF(p_snapshot #>> '{order,supplierId}','')::uuid;
  v_supplier_mode := CASE
    WHEN v_supplier_id IS NULL THEN 'TEMPORARY'
    ELSE 'REGISTERED'
  END;
  IF length(v_name) NOT BETWEEN 1 AND 300
    OR jsonb_typeof(p_snapshot->'lines') <> 'array'
    OR jsonb_array_length(p_snapshot->'lines') NOT BETWEEN 1 AND 100
    OR COALESCE(p_snapshot #>> '{order,deliveryDate}','')
      !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
  THEN
    RAISE EXCEPTION 'INVALID_ORDER' USING ERRCODE = '22023';
  END IF;

  IF v_supplier_id IS NOT NULL THEN
    SELECT * INTO v_supplier
    FROM public.commercial_suppliers s
    WHERE s.id = v_supplier_id
      AND s.org_id = v_actor.org_id
      AND s.status = 'active';
    IF NOT FOUND OR btrim(v_supplier.company_name) <> v_name THEN
      RAISE EXCEPTION 'SUPPLIER_REFERENCE_INVALID' USING ERRCODE = '42501';
    END IF;
  END IF;

  PERFORM public.commercial_supplier_assert_private_paths(
    p_snapshot, v_actor.org_id
  );

  FOR v_line IN
    SELECT value FROM jsonb_array_elements(p_snapshot->'lines')
  LOOP
    v_line_index := v_line_index + 1;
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
      OR v_price::numeric <= 0
    THEN
      RAISE EXCEPTION 'INVALID_LINE' USING ERRCODE = '22023';
    END IF;

    v_product_id := NULLIF(v_line->>'supplierProductId','')::uuid;
    v_price_type := COALESCE(
      NULLIF(v_line->>'priceType',''),
      CASE WHEN v_product_id IS NULL THEN 'TEMPORARY' ELSE 'NEGOTIATED' END
    );
    v_price_source := COALESCE(
      NULLIF(v_line->>'priceSource',''),
      CASE
        WHEN v_product_id IS NULL THEN 'MANUAL_TEMPORARY'
        WHEN v_price_type = 'FIXED' THEN 'SUPPLIER_FIXED'
        ELSE 'SUPPLIER_NEGOTIATED'
      END
    );
    IF v_price_type NOT IN ('FIXED','NEGOTIATED','TEMPORARY')
      OR length(v_price_source) > 100
    THEN
      RAISE EXCEPTION 'INVALID_PRICE_SOURCE' USING ERRCODE = '22023';
    END IF;

    IF v_product_id IS NOT NULL THEN
      IF v_supplier_id IS NULL THEN
        RAISE EXCEPTION 'SUPPLIER_PRODUCT_WITHOUT_SUPPLIER'
          USING ERRCODE = '42501';
      END IF;
      SELECT * INTO v_product
      FROM public.commercial_supplier_products sp
      WHERE sp.id = v_product_id
        AND sp.org_id = v_actor.org_id
        AND sp.supplier_id = v_supplier_id
        AND sp.status = 'active';
      IF NOT FOUND THEN
        RAISE EXCEPTION 'SUPPLIER_PRODUCT_INVALID' USING ERRCODE = '42501';
      END IF;
      IF v_price_type = 'TEMPORARY' OR v_price_type <> v_product.price_type THEN
        RAISE EXCEPTION 'SUPPLIER_PRICE_TYPE_MISMATCH' USING ERRCODE = '22023';
      END IF;
      IF v_product.price_type = 'FIXED'
        AND round(v_price::numeric,3) * 1000
          <> v_product.base_price_thousandths
      THEN
        RAISE EXCEPTION 'FIXED_PRICE_MISMATCH' USING ERRCODE = '22023';
      END IF;
    ELSIF v_price_type <> 'TEMPORARY' THEN
      RAISE EXCEPTION 'TEMPORARY_PRODUCT_PRICE_TYPE_INVALID'
        USING ERRCODE = '22023';
    END IF;

    v_amount := (round(v_qty::numeric * v_price::numeric,3) * 1000)::bigint;
    v_total := v_total + v_amount;
    IF v_total > 9007199254740991 THEN
      RAISE EXCEPTION 'AMOUNT_OVERFLOW' USING ERRCODE = '22003';
    END IF;
  END LOOP;
  v_amount := v_total::bigint;
  IF p_total_thousandths <> v_amount THEN
    RAISE EXCEPTION 'AMOUNT_MISMATCH' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(6195, hashtext(p_request_id::text));
  SELECT * INTO v_version
  FROM public.commercial_supplier_order_versions
  WHERE id = p_request_id;
  IF FOUND THEN
    SELECT * INTO v_order
    FROM public.commercial_supplier_orders
    WHERE id = v_version.order_id;
    IF NOT FOUND OR v_order.org_id <> v_actor.org_id
      OR (
        v_order.owner_profile_id <> v_actor.id
        AND v_actor.role NOT IN ('admin','manager')
      )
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
    RETURN QUERY SELECT
      v_version.order_id,v_version.version,v_order.order_no,v_version.saved_at;
    RETURN;
  END IF;

  IF p_order_id IS NULL THEN
    IF p_expected_version <> 0 THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    v_no := 'HD-BP-'
      || to_char(now() AT TIME ZONE 'Asia/Shanghai','YYMM')
      || '-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,10));
    INSERT INTO public.commercial_supplier_orders (
      org_id, owner_profile_id, order_no, supplier_id, supplier_mode
    ) VALUES (
      v_actor.org_id, v_actor.id, v_no, v_supplier_id, v_supplier_mode
    ) RETURNING * INTO v_order;
  ELSE
    SELECT * INTO v_order
    FROM public.commercial_supplier_orders
    WHERE id = p_order_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'ORDER_NOT_FOUND' USING ERRCODE = '42501';
    END IF;
    IF v_order.org_id <> v_actor.org_id
      OR (
        v_order.owner_profile_id <> v_actor.id
        AND v_actor.role NOT IN ('admin','manager')
      )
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
    p_request_id, v_actor.org_id, v_order.id, p_expected_version + 1,
    p_snapshot, v_name, v_amount, v_actor.id
  ) RETURNING * INTO v_version;

  FOR v_line IN
    SELECT value FROM jsonb_array_elements(p_snapshot->'lines')
  LOOP
    v_product_id := NULLIF(v_line->>'supplierProductId','')::uuid;
    v_price_type := COALESCE(
      NULLIF(v_line->>'priceType',''),
      CASE WHEN v_product_id IS NULL THEN 'TEMPORARY' ELSE 'NEGOTIATED' END
    );
    v_price_source := COALESCE(
      NULLIF(v_line->>'priceSource',''),
      CASE
        WHEN v_product_id IS NULL THEN 'MANUAL_TEMPORARY'
        WHEN v_price_type = 'FIXED' THEN 'SUPPLIER_FIXED'
        ELSE 'SUPPLIER_NEGOTIATED'
      END
    );
    v_unit_price := (round((v_line->>'price')::numeric,3) * 1000)::bigint;
    INSERT INTO public.commercial_supplier_order_line_snapshots (
      org_id, order_version_id, line_key, supplier_id, supplier_product_id,
      product_name, specification, material_process, unit, quantity,
      price_type, price_source, unit_price_thousandths, amount_thousandths,
      photo_path, note
    ) VALUES (
      v_actor.org_id, v_version.id,
      COALESCE(NULLIF(v_line->>'id',''), gen_random_uuid()::text),
      v_supplier_id, v_product_id,
      btrim(v_line->>'name'),
      COALESCE(v_line->>'spec',''),
      COALESCE(v_line->>'material',''),
      btrim(v_line->>'unit'),
      v_line->>'quantity',
      v_price_type, v_price_source, v_unit_price,
      (round((v_line->>'quantity')::numeric * (v_line->>'price')::numeric,3) * 1000)::bigint,
      NULLIF(btrim(COALESCE(v_line->>'photoPath','')),''),
      COALESCE(v_line->>'note','')
    );
  END LOOP;

  UPDATE public.commercial_supplier_orders
  SET latest_version = v_version.version,
      supplier_id = v_supplier_id,
      supplier_mode = v_supplier_mode
  WHERE id = v_order.id;

  RETURN QUERY SELECT
    v_order.id,v_version.version,v_order.order_no,v_version.saved_at;
END;
$save_order$;

CREATE OR REPLACE FUNCTION public.commercial_supplier_immutable_record()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $immutable$
BEGIN
  RAISE EXCEPTION 'SUPPLIER_HISTORY_IMMUTABLE' USING ERRCODE = '42501';
END;
$immutable$;

REVOKE ALL ON FUNCTION public.commercial_supplier_immutable_record()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS commercial_supplier_price_history_immutable
  ON public.commercial_supplier_product_price_history;
CREATE TRIGGER commercial_supplier_price_history_immutable
BEFORE UPDATE OR DELETE ON public.commercial_supplier_product_price_history
FOR EACH ROW EXECUTE FUNCTION public.commercial_supplier_immutable_record();

DROP TRIGGER IF EXISTS commercial_supplier_audit_immutable
  ON public.commercial_supplier_audit_events;
CREATE TRIGGER commercial_supplier_audit_immutable
BEFORE UPDATE OR DELETE ON public.commercial_supplier_audit_events
FOR EACH ROW EXECUTE FUNCTION public.commercial_supplier_immutable_record();

DROP TRIGGER IF EXISTS commercial_supplier_line_snapshot_immutable
  ON public.commercial_supplier_order_line_snapshots;
CREATE TRIGGER commercial_supplier_line_snapshot_immutable
BEFORE UPDATE OR DELETE ON public.commercial_supplier_order_line_snapshots
FOR EACH ROW EXECUTE FUNCTION public.commercial_supplier_immutable_record();

REVOKE ALL ON FUNCTION public.commercial_supplier_save_supplier(
  uuid,integer,uuid,jsonb
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.commercial_supplier_save_product(
  uuid,uuid,integer,uuid,jsonb,text
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.save_supplier_order_version(
  uuid,uuid,integer,jsonb,bigint
) FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.commercial_supplier_save_supplier(
  uuid,integer,uuid,jsonb
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_save_product(
  uuid,uuid,integer,uuid,jsonb,text
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.save_supplier_order_version(
  uuid,uuid,integer,jsonb,bigint
) TO authenticated;

INSERT INTO storage.buckets (
  id, name, public, file_size_limit, allowed_mime_types
) VALUES (
  'commercial-supplier-order-files',
  'commercial-supplier-order-files',
  false,
  5242880,
  ARRAY['image/jpeg','image/png','image/webp','application/pdf']
)
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS commercial_supplier_files_select ON storage.objects;
CREATE POLICY commercial_supplier_files_select
ON storage.objects FOR SELECT TO authenticated
USING (
  bucket_id = 'commercial-supplier-order-files'
  AND (storage.foldername(name))[1] = 'organizations'
  AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','sales','operator')
      AND p.org_id::text = (storage.foldername(name))[2]
  )
);

DROP POLICY IF EXISTS commercial_supplier_files_insert ON storage.objects;
CREATE POLICY commercial_supplier_files_insert
ON storage.objects FOR INSERT TO authenticated
WITH CHECK (
  bucket_id = 'commercial-supplier-order-files'
  AND (storage.foldername(name))[1] = 'organizations'
  AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','sales','operator')
      AND p.org_id::text = (storage.foldername(name))[2]
  )
);

COMMIT;

NOTIFY pgrst, 'reload schema';
