-- Restore Operator access to ordinary supplier production orders while keeping
-- machine-lock snapshots inaccessible to Operator through APIs or direct reads.
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.commercial_supplier_order_drafts') IS NULL
    OR to_regclass('public.commercial_supplier_orders') IS NULL
    OR to_regclass('public.commercial_supplier_order_versions') IS NULL
    OR to_regprocedure(
      'public.save_supplier_order_version(uuid,uuid,integer,jsonb,bigint)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'SUPPLIER_ORDER_LOCK_PERMISSION_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_snapshot_has_lock_data(
  p_snapshot jsonb
) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $has_lock$
DECLARE
  v_order jsonb;
  v_key text;
BEGIN
  IF p_snapshot IS NULL OR jsonb_typeof(p_snapshot) <> 'object' THEN
    RETURN true;
  END IF;
  IF EXISTS (
    SELECT 1
    FROM jsonb_object_keys(p_snapshot) key
    WHERE lower(key) LIKE '%systemlock%'
  ) THEN
    RETURN true;
  END IF;

  v_order := p_snapshot->'order';
  IF v_order IS NULL OR jsonb_typeof(v_order) <> 'object' THEN
    RETURN true;
  END IF;
  IF v_order ? 'systemLockEnabled'
    AND jsonb_typeof(v_order->'systemLockEnabled') <> 'string'
  THEN
    RETURN true;
  END IF;
  IF v_order ? 'systemLockTime'
    AND jsonb_typeof(v_order->'systemLockTime') <> 'string'
  THEN
    RETURN true;
  END IF;
  IF v_order ? 'systemLockPassword'
    AND jsonb_typeof(v_order->'systemLockPassword') <> 'string'
  THEN
    RETURN true;
  END IF;

  IF lower(btrim(COALESCE(v_order->>'systemLockEnabled','')))
      IN ('true','1','yes')
    OR btrim(COALESCE(v_order->>'systemLockTime','')) <> ''
    OR btrim(COALESCE(v_order->>'systemLockPassword','')) <> ''
  THEN
    RETURN true;
  END IF;

  FOR v_key IN
    SELECT jsonb_object_keys(v_order)
  LOOP
    IF lower(v_key) LIKE '%systemlock%'
      AND v_key NOT IN (
        'systemLockEnabled','systemLockTime','systemLockPassword'
      )
      AND jsonb_typeof(v_order->v_key) <> 'null'
    THEN
      RETURN true;
    END IF;
  END LOOP;
  RETURN false;
END;
$has_lock$;

REVOKE ALL ON FUNCTION
  public.commercial_supplier_order_snapshot_has_lock_data(jsonb)
FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION
  public.commercial_supplier_order_snapshot_has_lock_data(jsonb)
TO authenticated;

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_operator_safe(
  p_order_id uuid
) RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $operator_safe$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.commercial_supplier_orders%ROWTYPE;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = (SELECT auth.uid())
    AND p.is_active
    AND p.role = 'operator';
  IF NOT FOUND OR p_order_id IS NULL THEN
    RETURN false;
  END IF;
  SELECT * INTO v_order
  FROM public.commercial_supplier_orders o
  WHERE o.id = p_order_id
    AND o.org_id = v_actor.org_id
    AND o.owner_profile_id = v_actor.id;
  IF NOT FOUND THEN
    RETURN false;
  END IF;
  RETURN NOT EXISTS (
    SELECT 1
    FROM public.commercial_supplier_order_versions v
    WHERE v.order_id = v_order.id
      AND v.org_id = v_order.org_id
      AND public.commercial_supplier_order_snapshot_has_lock_data(v.snapshot)
  );
END;
$operator_safe$;

REVOKE ALL ON FUNCTION public.commercial_supplier_order_operator_safe(uuid)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.commercial_supplier_order_operator_safe(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_assert_lock_target(
  p_snapshot jsonb,
  p_org_id uuid
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $lock_target$
DECLARE
  v_supplier_id uuid;
  v_supplier public.commercial_suppliers%ROWTYPE;
  v_name text;
BEGIN
  IF COALESCE(p_snapshot #>> '{order,supplierMode}','') <> 'REGISTERED' THEN
    RAISE EXCEPTION 'EQUIPMENT_SUPPLIER_REQUIRED' USING ERRCODE = '42501';
  END IF;
  BEGIN
    v_supplier_id := NULLIF(p_snapshot #>> '{order,supplierId}','')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN
    RAISE EXCEPTION 'EQUIPMENT_SUPPLIER_REQUIRED' USING ERRCODE = '42501';
  END;
  IF v_supplier_id IS NULL THEN
    RAISE EXCEPTION 'EQUIPMENT_SUPPLIER_REQUIRED' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_supplier
  FROM public.commercial_suppliers s
  WHERE s.id = v_supplier_id
    AND s.org_id = p_org_id
    AND s.status = 'active'
    AND s.category = '设备供应商';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'EQUIPMENT_SUPPLIER_REQUIRED' USING ERRCODE = '42501';
  END IF;
  v_name := btrim(COALESCE(p_snapshot #>> '{order,supplier}',''));
  IF v_name = '' OR v_name <> btrim(v_supplier.company_name) THEN
    RAISE EXCEPTION 'EQUIPMENT_SUPPLIER_REQUIRED' USING ERRCODE = '42501';
  END IF;
END;
$lock_target$;

REVOKE ALL ON FUNCTION
  public.commercial_supplier_order_assert_lock_target(jsonb,uuid)
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_operator_draft_guard()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $draft_guard$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role = 'operator'
  ) AND public.commercial_supplier_order_snapshot_has_lock_data(NEW.draft_json)
  THEN
    RAISE EXCEPTION 'OPERATOR_SYSTEM_LOCK_DENIED' USING ERRCODE = '42501';
  END IF;
  IF public.commercial_supplier_order_snapshot_has_lock_data(NEW.draft_json) THEN
    IF lower(btrim(COALESCE(NEW.draft_json #>> '{order,systemLockEnabled}','')))
        <> 'true'
    THEN
      RAISE EXCEPTION 'INVALID_SYSTEM_LOCK_SNAPSHOT' USING ERRCODE = '22023';
    END IF;
    PERFORM public.commercial_supplier_order_assert_lock_target(
      NEW.draft_json, NEW.org_id
    );
  END IF;
  RETURN NEW;
END;
$draft_guard$;

REVOKE ALL ON FUNCTION
  public.commercial_supplier_order_operator_draft_guard()
FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS commercial_supplier_order_operator_draft_guard
  ON public.commercial_supplier_order_drafts;
CREATE TRIGGER commercial_supplier_order_operator_draft_guard
BEFORE INSERT OR UPDATE ON public.commercial_supplier_order_drafts
FOR EACH ROW EXECUTE FUNCTION
  public.commercial_supplier_order_operator_draft_guard();

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_operator_version_guard()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $version_guard$
DECLARE
  v_operator boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role = 'operator'
  ) INTO v_operator;
  IF NOT v_operator THEN
    RETURN NEW;
  END IF;
  IF public.commercial_supplier_order_snapshot_has_lock_data(NEW.snapshot)
    OR EXISTS (
      SELECT 1
      FROM public.commercial_supplier_order_versions v
      WHERE v.org_id = NEW.org_id
        AND v.order_id = NEW.order_id
        AND public.commercial_supplier_order_snapshot_has_lock_data(v.snapshot)
    )
  THEN
    RAISE EXCEPTION 'OPERATOR_SYSTEM_LOCK_DENIED' USING ERRCODE = '42501';
  END IF;
  IF public.commercial_supplier_order_snapshot_has_lock_data(NEW.snapshot) THEN
    IF lower(btrim(COALESCE(NEW.snapshot #>> '{order,systemLockEnabled}','')))
        <> 'true'
      OR btrim(COALESCE(NEW.snapshot #>> '{order,systemLockTime}','')) = ''
      OR COALESCE(NEW.snapshot #>> '{order,systemLockPassword}','')
        !~ '^[0-9]{8}$'
    THEN
      RAISE EXCEPTION 'INVALID_SYSTEM_LOCK_SNAPSHOT' USING ERRCODE = '22023';
    END IF;
    PERFORM public.commercial_supplier_order_assert_lock_target(
      NEW.snapshot, NEW.org_id
    );
  END IF;
  RETURN NEW;
END;
$version_guard$;

REVOKE ALL ON FUNCTION
  public.commercial_supplier_order_operator_version_guard()
FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS commercial_supplier_order_operator_version_guard
  ON public.commercial_supplier_order_versions;
CREATE TRIGGER commercial_supplier_order_operator_version_guard
BEFORE INSERT ON public.commercial_supplier_order_versions
FOR EACH ROW EXECUTE FUNCTION
  public.commercial_supplier_order_operator_version_guard();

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
        p.role IN ('admin','manager')
        OR (
          p.id = commercial_supplier_order_drafts.owner_profile_id
          AND (
            p.role = 'sales'
            OR (
              p.role = 'operator'
              AND NOT public.commercial_supplier_order_snapshot_has_lock_data(
                commercial_supplier_order_drafts.draft_json
              )
            )
          )
        )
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
      AND (
        p.role <> 'operator'
        OR NOT public.commercial_supplier_order_snapshot_has_lock_data(
          commercial_supplier_order_drafts.draft_json
        )
      )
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
      AND p.role IN ('admin','manager','operator','sales')
      AND p.org_id = commercial_supplier_order_drafts.org_id
      AND p.id = commercial_supplier_order_drafts.owner_profile_id
      AND (
        p.role <> 'operator'
        OR NOT public.commercial_supplier_order_snapshot_has_lock_data(
          commercial_supplier_order_drafts.draft_json
        )
      )
  )
)
WITH CHECK (
  status IN ('active','deleted')
  AND EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','operator','sales')
      AND p.org_id = commercial_supplier_order_drafts.org_id
      AND p.id = commercial_supplier_order_drafts.owner_profile_id
      AND p.id = commercial_supplier_order_drafts.updated_by_profile_id
      AND (
        p.role <> 'operator'
        OR NOT public.commercial_supplier_order_snapshot_has_lock_data(
          commercial_supplier_order_drafts.draft_json
        )
      )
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
      AND p.role IN ('admin','manager','operator','sales')
      AND (
        p.role IN ('admin','manager')
        OR (
          p.id = commercial_supplier_orders.owner_profile_id
          AND (
            p.role = 'sales'
            OR (
              p.role = 'operator'
              AND public.commercial_supplier_order_operator_safe(
                commercial_supplier_orders.id
              )
            )
          )
        )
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
    JOIN public.profiles p
      ON p.org_id = o.org_id
    WHERE o.id = commercial_supplier_order_versions.order_id
      AND o.org_id = commercial_supplier_order_versions.org_id
      AND p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','operator','sales')
      AND (
        p.role IN ('admin','manager')
        OR (
          p.id = o.owner_profile_id
          AND (
            p.role = 'sales'
            OR (
              p.role = 'operator'
              AND public.commercial_supplier_order_operator_safe(o.id)
              AND NOT public.commercial_supplier_order_snapshot_has_lock_data(
                commercial_supplier_order_versions.snapshot
              )
            )
          )
        )
      )
  )
);

COMMIT;

NOTIFY pgrst, 'reload schema';
