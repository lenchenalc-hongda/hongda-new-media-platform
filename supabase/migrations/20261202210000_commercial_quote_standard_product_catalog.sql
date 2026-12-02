-- HongdaOS quotation V2: supplier standard sales prices and generic optional
-- add-on products. Purchase prices remain an internal supplier-order concern
-- and are never returned by the quotation catalogue search RPC.
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.profiles') IS NULL
    OR to_regclass('public.commercial_suppliers') IS NULL
    OR to_regclass('public.commercial_supplier_products') IS NULL
    OR to_regclass('public.commercial_supplier_product_price_history') IS NULL
    OR to_regclass(
      'public.commercial_supplier_product_price_history'
    ) IS NULL
    OR to_regprocedure(
      'public.commercial_supplier_save_product(uuid,uuid,integer,uuid,jsonb,text)'
    ) IS NULL
    OR to_regprocedure('public.commercial_supplier_immutable_record()') IS NULL
  THEN
    RAISE EXCEPTION 'STANDARD_PRODUCT_CATALOG_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

-- Change the default only. Existing product units and historical snapshots are
-- intentionally preserved without a data backfill.
ALTER TABLE public.commercial_supplier_products
  ALTER COLUMN unit SET DEFAULT '';

ALTER TABLE public.commercial_supplier_products
  ADD COLUMN IF NOT EXISTS sales_price_enabled boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS standard_sales_price_cny_ten_thousandths bigint,
  ADD COLUMN IF NOT EXISTS standard_sales_price_usd_ten_thousandths bigint,
  ADD COLUMN IF NOT EXISTS standard_sales_price_eur_ten_thousandths bigint,
  ADD COLUMN IF NOT EXISTS sales_price_version integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS sales_price_updated_by_profile_id uuid
    REFERENCES public.profiles(id),
  ADD COLUMN IF NOT EXISTS sales_price_updated_at timestamptz;

DO $sales_constraints$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'commercial_supplier_product_sales_price_nonnegative'
  ) THEN
    ALTER TABLE public.commercial_supplier_products
      ADD CONSTRAINT commercial_supplier_product_sales_price_nonnegative
      CHECK (
        (standard_sales_price_cny_ten_thousandths IS NULL
          OR standard_sales_price_cny_ten_thousandths >= 0)
        AND (standard_sales_price_usd_ten_thousandths IS NULL
          OR standard_sales_price_usd_ten_thousandths >= 0)
        AND (standard_sales_price_eur_ten_thousandths IS NULL
          OR standard_sales_price_eur_ten_thousandths >= 0)
        AND sales_price_version >= 0
      );
  END IF;
END;
$sales_constraints$;

CREATE TABLE IF NOT EXISTS public.commercial_supplier_product_sales_price_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  supplier_id uuid NOT NULL,
  product_id uuid NOT NULL,
  currency text NOT NULL CHECK (currency IN ('CNY','USD','EUR')),
  old_price_ten_thousandths bigint,
  new_price_ten_thousandths bigint,
  old_sales_price_enabled boolean NOT NULL,
  new_sales_price_enabled boolean NOT NULL,
  sales_price_version integer NOT NULL CHECK (sales_price_version >= 1),
  changed_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  change_note text NOT NULL,
  request_id uuid NOT NULL,
  effective_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, request_id, currency),
  CHECK (
    (old_price_ten_thousandths IS NULL OR old_price_ten_thousandths >= 0)
    AND (new_price_ten_thousandths IS NULL OR new_price_ten_thousandths >= 0)
  ),
  FOREIGN KEY (supplier_id, org_id)
    REFERENCES public.commercial_suppliers(id, org_id),
  FOREIGN KEY (product_id, org_id)
    REFERENCES public.commercial_supplier_products(id, org_id)
);

CREATE INDEX IF NOT EXISTS commercial_supplier_sales_price_history_idx
  ON public.commercial_supplier_product_sales_price_history(
    org_id, product_id, effective_at DESC
  );

CREATE TABLE IF NOT EXISTS public.commercial_supplier_product_addons (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  supplier_id uuid NOT NULL,
  main_product_id uuid NOT NULL,
  addon_product_id uuid NOT NULL,
  quantity_mode text NOT NULL DEFAULT 'LINKED'
    CHECK (quantity_mode IN ('LINKED','INDEPENDENT')),
  sort_order integer NOT NULL DEFAULT 0,
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (main_product_id, addon_product_id),
  CHECK (main_product_id <> addon_product_id),
  FOREIGN KEY (supplier_id, org_id)
    REFERENCES public.commercial_suppliers(id, org_id),
  FOREIGN KEY (main_product_id, org_id)
    REFERENCES public.commercial_supplier_products(id, org_id),
  FOREIGN KEY (addon_product_id, org_id)
    REFERENCES public.commercial_supplier_products(id, org_id)
);

CREATE INDEX IF NOT EXISTS commercial_supplier_product_addons_main_idx
  ON public.commercial_supplier_product_addons(
    org_id, main_product_id, sort_order, created_at
  );

ALTER TABLE public.commercial_supplier_product_sales_price_history
  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_supplier_product_addons
  ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
  public.commercial_supplier_product_sales_price_history,
  public.commercial_supplier_product_addons
FROM PUBLIC, anon, authenticated;

GRANT SELECT ON
  public.commercial_supplier_product_sales_price_history,
  public.commercial_supplier_product_addons
TO authenticated;

-- Supplier products still expose internal purchase prices to procurement UI.
-- Direct row reads are therefore restricted to management; sales/operators use
-- explicit RPCs for their supplier-order or quotation responsibilities.
DROP POLICY IF EXISTS commercial_supplier_products_read
  ON public.commercial_supplier_products;
CREATE POLICY commercial_supplier_products_read
ON public.commercial_supplier_products
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_products.org_id
      AND p.role IN ('admin','manager')
  )
);

DROP POLICY IF EXISTS commercial_supplier_price_history_read
  ON public.commercial_supplier_product_price_history;
CREATE POLICY commercial_supplier_price_history_read
ON public.commercial_supplier_product_price_history
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_product_price_history.org_id
      AND p.role IN ('admin','manager')
  )
);

DROP POLICY IF EXISTS commercial_supplier_sales_price_history_read
  ON public.commercial_supplier_product_sales_price_history;
CREATE POLICY commercial_supplier_sales_price_history_read
ON public.commercial_supplier_product_sales_price_history
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_product_sales_price_history.org_id
      AND p.role IN ('admin','manager')
  )
);

DROP POLICY IF EXISTS commercial_supplier_product_addons_read
  ON public.commercial_supplier_product_addons;
CREATE POLICY commercial_supplier_product_addons_read
ON public.commercial_supplier_product_addons
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = commercial_supplier_product_addons.org_id
      AND p.role IN ('admin','manager')
  )
);

DROP TRIGGER IF EXISTS commercial_supplier_sales_price_history_immutable
  ON public.commercial_supplier_product_sales_price_history;
CREATE TRIGGER commercial_supplier_sales_price_history_immutable
BEFORE UPDATE OR DELETE
ON public.commercial_supplier_product_sales_price_history
FOR EACH ROW
EXECUTE FUNCTION public.commercial_supplier_immutable_record();

CREATE OR REPLACE FUNCTION public.commercial_supplier_assert_addon_acyclic()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $acyclic$
BEGIN
  IF NEW.main_product_id = NEW.addon_product_id THEN
    RAISE EXCEPTION 'ADDON_SELF_REFERENCE' USING ERRCODE = '23514';
  END IF;
  IF EXISTS (
    WITH RECURSIVE reachable(product_id) AS (
      SELECT relation.addon_product_id
      FROM public.commercial_supplier_product_addons relation
      WHERE relation.main_product_id = NEW.addon_product_id
        AND relation.org_id = NEW.org_id
      UNION
      SELECT relation.addon_product_id
      FROM public.commercial_supplier_product_addons relation
      JOIN reachable previous
        ON previous.product_id = relation.main_product_id
      WHERE relation.org_id = NEW.org_id
    )
    SELECT 1 FROM reachable WHERE product_id = NEW.main_product_id
  ) THEN
    RAISE EXCEPTION 'ADDON_CYCLE_REJECTED' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$acyclic$;

REVOKE ALL ON FUNCTION public.commercial_supplier_assert_addon_acyclic()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS commercial_supplier_addon_acyclic
  ON public.commercial_supplier_product_addons;
CREATE TRIGGER commercial_supplier_addon_acyclic
BEFORE INSERT OR UPDATE
ON public.commercial_supplier_product_addons
FOR EACH ROW
EXECUTE FUNCTION public.commercial_supplier_assert_addon_acyclic();

CREATE OR REPLACE FUNCTION public.commercial_supplier_save_product(
  p_product_id uuid,
  p_supplier_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_product jsonb,
  p_change_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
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
  v_catalog_payload boolean;
  v_sales_enabled boolean;
  v_sales_prices jsonb;
  v_sales_changes jsonb := '[]'::jsonb;
  v_currency text;
  v_new_sales_price bigint;
  v_old_sales_price bigint;
  v_old_sales_enabled boolean;
  v_sales_version integer;
  v_note text;
  v_addons jsonb;
  v_addon jsonb;
  v_addon_id uuid;
  v_addon_mode text;
  v_sort_order integer := 0;
BEGIN
  SELECT * INTO v_actor FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager');
  IF NOT FOUND OR p_supplier_id IS NULL OR p_request_id IS NULL
    OR p_product IS NULL OR jsonb_typeof(p_product) <> 'object'
    OR pg_column_size(p_product) > 100000
    OR length(COALESCE(p_change_note,'')) > 1000
    OR p_expected_version IS NULL OR p_expected_version < 0
    OR EXISTS (
      SELECT 1 FROM jsonb_object_keys(p_product) key
      WHERE key NOT IN (
        'name','category','specModel','materialProcess','unit','imagePath',
        'priceType','basePriceThousandths','notes','status',
        'salesPriceEnabled','salesPrices','addons'
      )
    )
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
  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-supplier-addons:' || v_supplier.id::text, 0)
  );

  v_name := btrim(COALESCE(p_product->>'name',''));
  v_price_type := COALESCE(NULLIF(p_product->>'priceType',''),'NEGOTIATED');
  v_base_price := NULLIF(p_product->>'basePriceThousandths','')::bigint;
  v_status := COALESCE(NULLIF(p_product->>'status',''),'active');
  IF length(v_name) NOT BETWEEN 1 AND 300
    OR length(COALESCE(p_product->>'category','')) > 100
    OR length(COALESCE(p_product->>'specModel','')) > 2000
    OR length(COALESCE(p_product->>'materialProcess','')) > 2000
    OR length(COALESCE(p_product->>'unit','')) > 50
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

  v_catalog_payload := (p_product ? 'salesPriceEnabled')
    OR (p_product ? 'salesPrices')
    OR (p_product ? 'addons');
  IF v_catalog_payload THEN
    v_note := btrim(COALESCE(p_change_note,''));
    v_old_sales_enabled := v_product.sales_price_enabled;
    v_sales_enabled := v_old_sales_enabled;
    IF p_product ? 'salesPriceEnabled' THEN
      IF jsonb_typeof(p_product->'salesPriceEnabled') <> 'boolean' THEN
        RAISE EXCEPTION 'INVALID_SALES_PRICE' USING ERRCODE = '22023';
      END IF;
      v_sales_enabled := (p_product->>'salesPriceEnabled')::boolean;
    END IF;

    v_sales_prices := COALESCE(p_product->'salesPrices','{}'::jsonb);
    IF jsonb_typeof(v_sales_prices) <> 'object'
      OR EXISTS (
        SELECT 1 FROM jsonb_object_keys(v_sales_prices) key
        WHERE key NOT IN ('CNY','USD','EUR')
      )
    THEN
      RAISE EXCEPTION 'INVALID_SALES_PRICE' USING ERRCODE = '22023';
    END IF;

    FOR v_currency IN SELECT unnest(ARRAY['CNY','USD','EUR'])
    LOOP
      v_old_sales_price := CASE v_currency
        WHEN 'CNY' THEN v_product.standard_sales_price_cny_ten_thousandths
        WHEN 'USD' THEN v_product.standard_sales_price_usd_ten_thousandths
        ELSE v_product.standard_sales_price_eur_ten_thousandths
      END;
      v_new_sales_price := v_old_sales_price;
      IF v_sales_prices ? v_currency THEN
        IF jsonb_typeof(v_sales_prices->v_currency) = 'null' THEN
          v_new_sales_price := NULL;
        ELSIF jsonb_typeof(v_sales_prices->v_currency) = 'number'
          AND (v_sales_prices->>v_currency) ~ '^[0-9]{1,15}$'
        THEN
          v_new_sales_price := (v_sales_prices->>v_currency)::bigint;
        ELSE
          RAISE EXCEPTION 'INVALID_SALES_PRICE' USING ERRCODE = '22023';
        END IF;
      END IF;
      IF v_new_sales_price IS NOT NULL AND v_new_sales_price < 0 THEN
        RAISE EXCEPTION 'INVALID_SALES_PRICE' USING ERRCODE = '22023';
      END IF;
      IF v_old_sales_price IS DISTINCT FROM v_new_sales_price
        OR v_old_sales_enabled IS DISTINCT FROM v_sales_enabled
      THEN
        v_sales_changes := v_sales_changes || jsonb_build_array(
          jsonb_build_object(
            'currency',v_currency,
            'oldPrice',v_old_sales_price,
            'newPrice',v_new_sales_price
          )
        );
      END IF;
    END LOOP;

    IF jsonb_array_length(v_sales_changes) > 0 THEN
      IF length(v_note) NOT BETWEEN 2 AND 1000 THEN
        RAISE EXCEPTION 'SALES_PRICE_CHANGE_NOTE_REQUIRED' USING ERRCODE = '22023';
      END IF;
      v_sales_version := v_product.sales_price_version + 1;
      UPDATE public.commercial_supplier_products
      SET sales_price_enabled = v_sales_enabled,
          standard_sales_price_cny_ten_thousandths = CASE
            WHEN v_sales_prices ? 'CNY'
              AND jsonb_typeof(v_sales_prices->'CNY') = 'number'
              THEN (v_sales_prices->>'CNY')::bigint
            ELSE NULL END,
          standard_sales_price_usd_ten_thousandths = CASE
            WHEN v_sales_prices ? 'USD'
              AND jsonb_typeof(v_sales_prices->'USD') = 'number'
              THEN (v_sales_prices->>'USD')::bigint
            ELSE NULL END,
          standard_sales_price_eur_ten_thousandths = CASE
            WHEN v_sales_prices ? 'EUR'
              AND jsonb_typeof(v_sales_prices->'EUR') = 'number'
              THEN (v_sales_prices->>'EUR')::bigint
            ELSE NULL END,
          sales_price_version = v_sales_version,
          sales_price_updated_by_profile_id = v_actor.id,
          sales_price_updated_at = clock_timestamp()
      WHERE id = v_product.id;

      FOR v_addon IN SELECT value FROM jsonb_array_elements(v_sales_changes)
      LOOP
        INSERT INTO public.commercial_supplier_product_sales_price_history (
          org_id, supplier_id, product_id, currency,
          old_price_ten_thousandths, new_price_ten_thousandths,
          old_sales_price_enabled, new_sales_price_enabled,
          sales_price_version, changed_by_profile_id, change_note, request_id
        ) VALUES (
          v_actor.org_id, v_supplier.id, v_product.id,
          v_addon->>'currency',
          NULLIF(v_addon->>'oldPrice','')::bigint,
          NULLIF(v_addon->>'newPrice','')::bigint,
          v_old_sales_enabled, v_sales_enabled, v_sales_version,
          v_actor.id, v_note, p_request_id
        );
      END LOOP;
      SELECT * INTO v_product
      FROM public.commercial_supplier_products
      WHERE id = v_product.id;
    END IF;

    IF p_product ? 'addons' THEN
      v_addons := p_product->'addons';
      IF jsonb_typeof(v_addons) <> 'array'
        OR jsonb_array_length(v_addons) > 100
      THEN
        RAISE EXCEPTION 'INVALID_ADDONS' USING ERRCODE = '22023';
      END IF;
      DELETE FROM public.commercial_supplier_product_addons
      WHERE org_id = v_actor.org_id
        AND main_product_id = v_product.id;
      v_sort_order := 0;
      FOR v_addon IN SELECT value FROM jsonb_array_elements(v_addons)
      LOOP
        IF jsonb_typeof(v_addon) <> 'object' THEN
          RAISE EXCEPTION 'INVALID_ADDONS' USING ERRCODE = '22023';
        END IF;
        BEGIN
          v_addon_id := (v_addon->>'productId')::uuid;
        EXCEPTION WHEN others THEN
          RAISE EXCEPTION 'INVALID_ADDONS' USING ERRCODE = '22023';
        END;
        v_addon_mode := COALESCE(NULLIF(v_addon->>'quantityMode',''),'LINKED');
        IF v_addon_mode NOT IN ('LINKED','INDEPENDENT')
          OR NOT EXISTS (
            SELECT 1 FROM public.commercial_supplier_products addon
            WHERE addon.id = v_addon_id
              AND addon.org_id = v_actor.org_id
              AND addon.supplier_id = v_supplier.id
          )
        THEN
          RAISE EXCEPTION 'INVALID_ADDONS' USING ERRCODE = '22023';
        END IF;
        INSERT INTO public.commercial_supplier_product_addons (
          org_id, supplier_id, main_product_id, addon_product_id,
          quantity_mode, sort_order, created_by_profile_id
        ) VALUES (
          v_actor.org_id, v_supplier.id, v_product.id, v_addon_id,
          v_addon_mode, v_sort_order, v_actor.id
        );
        v_sort_order := v_sort_order + 1;
      END LOOP;
    END IF;
  END IF;

  v_response := jsonb_build_object(
    'id',v_product.id,
    'supplierId',v_product.supplier_id,
    'productNo',v_product.product_no,
    'version',v_product.version,
    'status',v_product.status,
    'priceType',v_product.price_type,
    'basePriceThousandths',v_product.base_price_thousandths,
    'salesPriceEnabled',v_product.sales_price_enabled,
    'salesPriceVersion',v_product.sales_price_version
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

CREATE OR REPLACE FUNCTION public.commercial_supplier_catalog_search(
  p_query text,
  p_currency text
) RETURNS TABLE(
  product_id uuid,
  supplier_id uuid,
  supplier_name text,
  product_no text,
  product_name text,
  category text,
  spec_model text,
  material_process text,
  unit text,
  notes text,
  sales_price_enabled boolean,
  sales_price_ten_thousandths bigint,
  sales_price_version integer,
  has_image boolean,
  addons jsonb
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $catalog$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_query text := btrim(COALESCE(p_query,''));
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager','sales','operator');
  IF NOT FOUND
    OR p_currency NOT IN ('CNY','USD','EUR')
    OR length(v_query) > 80
  THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT
    product.id,
    product.supplier_id,
    supplier.company_name,
    product.product_no,
    product.name,
    product.category,
    product.spec_model,
    product.material_process,
    product.unit,
    product.notes,
    product.sales_price_enabled,
    CASE WHEN product.sales_price_enabled THEN
      CASE p_currency
        WHEN 'CNY' THEN product.standard_sales_price_cny_ten_thousandths
        WHEN 'USD' THEN product.standard_sales_price_usd_ten_thousandths
        ELSE product.standard_sales_price_eur_ten_thousandths
      END
    ELSE NULL END,
    product.sales_price_version,
    product.image_path IS NOT NULL,
    COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'productId', addon_product.id,
        'productNo', addon_product.product_no,
        'name', addon_product.name,
        'specModel', addon_product.spec_model,
        'materialProcess', addon_product.material_process,
        'unit', addon_product.unit,
        'notes', addon_product.notes,
        'quantityMode', relation.quantity_mode,
        'salesPriceEnabled', addon_product.sales_price_enabled,
        'salesPriceTenThousandths', CASE WHEN addon_product.sales_price_enabled THEN
          CASE p_currency
            WHEN 'CNY' THEN addon_product.standard_sales_price_cny_ten_thousandths
            WHEN 'USD' THEN addon_product.standard_sales_price_usd_ten_thousandths
            ELSE addon_product.standard_sales_price_eur_ten_thousandths
          END
        ELSE NULL END,
        'salesPriceVersion', addon_product.sales_price_version
      ) ORDER BY relation.sort_order, addon_product.name)
      FROM public.commercial_supplier_product_addons relation
      JOIN public.commercial_supplier_products addon_product
        ON addon_product.id = relation.addon_product_id
        AND addon_product.org_id = relation.org_id
      WHERE relation.org_id = v_actor.org_id
        AND relation.main_product_id = product.id
        AND addon_product.status = 'active'
    ),'[]'::jsonb)
  FROM public.commercial_supplier_products product
  JOIN public.commercial_suppliers supplier
    ON supplier.id = product.supplier_id
    AND supplier.org_id = product.org_id
  WHERE product.org_id = v_actor.org_id
    AND product.status = 'active'
    AND supplier.status = 'active'
    AND (
      v_query = ''
      OR product.product_no ILIKE '%' || v_query || '%'
      OR product.name ILIKE '%' || v_query || '%'
      OR product.category ILIKE '%' || v_query || '%'
      OR product.spec_model ILIKE '%' || v_query || '%'
      OR supplier.company_name ILIKE '%' || v_query || '%'
    )
  ORDER BY supplier.company_name, product.category, product.name
  LIMIT 200;
END;
$catalog$;

CREATE OR REPLACE FUNCTION public.commercial_supplier_catalog_prices(
  p_product_ids uuid[],
  p_currency text
) RETURNS TABLE(
  product_id uuid,
  sales_price_enabled boolean,
  sales_price_ten_thousandths bigint,
  sales_price_version integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $catalog_prices$
DECLARE
  v_actor public.profiles%ROWTYPE;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager','sales','operator');
  IF NOT FOUND
    OR p_currency NOT IN ('CNY','USD','EUR')
    OR p_product_ids IS NULL
    OR array_length(p_product_ids,1) NOT BETWEEN 1 AND 100
  THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT
    product.id,
    product.sales_price_enabled,
    CASE
      WHEN product.sales_price_enabled IS NOT TRUE THEN NULL
      WHEN p_currency = 'CNY'
        THEN product.standard_sales_price_cny_ten_thousandths
      WHEN p_currency = 'USD'
        THEN product.standard_sales_price_usd_ten_thousandths
      ELSE product.standard_sales_price_eur_ten_thousandths
    END,
    product.sales_price_version
  FROM public.commercial_supplier_products product
  WHERE product.org_id = v_actor.org_id
    AND product.id = ANY(p_product_ids)
    AND product.status = 'active';
END;
$catalog_prices$;

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_product_options(
  p_supplier_id uuid
) RETURNS TABLE(
  id uuid,
  supplier_id uuid,
  product_no text,
  name text,
  category text,
  spec_model text,
  material_process text,
  unit text,
  image_path text,
  price_type text,
  base_price_thousandths bigint,
  notes text,
  status text,
  version integer,
  updated_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $order_options$
DECLARE
  v_actor public.profiles%ROWTYPE;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager','sales','operator');
  IF NOT FOUND OR p_supplier_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.commercial_suppliers supplier
    WHERE supplier.id = p_supplier_id
      AND supplier.org_id = v_actor.org_id
  ) THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT
    product.id,
    product.supplier_id,
    product.product_no,
    product.name,
    product.category,
    product.spec_model,
    product.material_process,
    product.unit,
    product.image_path,
    product.price_type,
    product.base_price_thousandths,
    product.notes,
    product.status,
    product.version,
    product.updated_at
  FROM public.commercial_supplier_products product
  WHERE product.org_id = v_actor.org_id
    AND product.supplier_id = p_supplier_id
  ORDER BY product.updated_at DESC
  LIMIT 200;
END;
$order_options$;

CREATE OR REPLACE FUNCTION public.commercial_supplier_catalog_image_path(
  p_product_id uuid
) RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $image_path$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_path text;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager','sales','operator');
  IF NOT FOUND OR p_product_id IS NULL THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;
  SELECT product.image_path INTO v_path
  FROM public.commercial_supplier_products product
  JOIN public.commercial_suppliers supplier
    ON supplier.id = product.supplier_id
    AND supplier.org_id = product.org_id
  WHERE product.id = p_product_id
    AND product.org_id = v_actor.org_id
    AND product.status = 'active'
    AND supplier.status = 'active';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PRODUCT_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;
  RETURN v_path;
END;
$image_path$;

REVOKE ALL ON FUNCTION public.commercial_supplier_save_product(
  uuid,uuid,integer,uuid,jsonb,text
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_save_product(
  uuid,uuid,integer,uuid,jsonb,text
) TO authenticated;

REVOKE ALL ON FUNCTION public.commercial_supplier_catalog_search(text,text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_catalog_search(text,text)
  TO authenticated;

REVOKE ALL ON FUNCTION public.commercial_supplier_catalog_prices(uuid[],text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_catalog_prices(uuid[],text)
  TO authenticated;

REVOKE ALL ON FUNCTION public.commercial_supplier_order_product_options(uuid)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_order_product_options(uuid)
  TO authenticated;

REVOKE ALL ON FUNCTION public.commercial_supplier_catalog_image_path(uuid)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_catalog_image_path(uuid)
  TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
