-- Extend immutable supplier-order snapshots from one system lock to up to three
-- locks while preserving the original single-lock fields as a V1 compatibility
-- mirror for historical and mixed-version readers.
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.commercial_supplier_order_drafts') IS NULL
    OR to_regclass('public.commercial_supplier_orders') IS NULL
    OR to_regclass('public.commercial_supplier_order_versions') IS NULL
    OR to_regprocedure(
      'public.save_supplier_order_version(uuid,uuid,integer,jsonb,bigint)'
    ) IS NULL
    OR to_regprocedure(
      'public.commercial_supplier_order_snapshot_has_lock_data(jsonb)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'SUPPLIER_ORDER_MULTI_LOCK_DEPENDENCIES_MISSING'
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

  IF p_snapshot ? 'systemLocks' THEN
    IF jsonb_typeof(p_snapshot->'systemLocks') <> 'array'
      OR jsonb_array_length(p_snapshot->'systemLocks') > 0
    THEN
      RETURN true;
    END IF;
  END IF;

  FOR v_key IN SELECT jsonb_object_keys(p_snapshot)
  LOOP
    IF lower(v_key) LIKE '%systemlock%'
      AND v_key NOT IN ('systemLocks')
    THEN
      RETURN true;
    END IF;
  END LOOP;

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

  FOR v_key IN SELECT jsonb_object_keys(v_order)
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
  v_raw_locks jsonb;
  v_lock jsonb;
  v_lock_time text;
  v_password text;
  v_parsed_time timestamptz;
  v_previous_time timestamptz;
  v_index integer := 0;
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
  IF lower(btrim(COALESCE(
    p_snapshot #>> '{order,systemLockEnabled}',''
  ))) <> 'true' THEN
    RAISE EXCEPTION 'INVALID_SYSTEM_LOCK_SNAPSHOT' USING ERRCODE = '22023';
  END IF;

  v_raw_locks := p_snapshot->'systemLocks';
  IF v_raw_locks IS NOT NULL THEN
    IF jsonb_typeof(v_raw_locks) <> 'array'
      OR jsonb_array_length(v_raw_locks) NOT BETWEEN 1 AND 3
    THEN
      RAISE EXCEPTION 'INVALID_SYSTEM_LOCK_SNAPSHOT' USING ERRCODE = '22023';
    END IF;
    FOR v_lock IN SELECT value FROM jsonb_array_elements(v_raw_locks)
    LOOP
      v_index := v_index + 1;
      IF v_lock IS NULL
        OR jsonb_typeof(v_lock) <> 'object'
        OR jsonb_typeof(v_lock->'lockTime') <> 'string'
        OR jsonb_typeof(v_lock->'password') <> 'string'
      THEN
        RAISE EXCEPTION 'INVALID_SYSTEM_LOCK_SNAPSHOT' USING ERRCODE = '22023';
      END IF;
      v_lock_time := btrim(COALESCE(v_lock->>'lockTime',''));
      v_password := COALESCE(v_lock->>'password','');
      IF v_lock_time = '' OR v_password !~ '^[0-9]{8}$' THEN
        RAISE EXCEPTION 'INVALID_SYSTEM_LOCK_SNAPSHOT' USING ERRCODE = '22023';
      END IF;
      BEGIN
        v_parsed_time := v_lock_time::timestamptz;
      EXCEPTION WHEN invalid_datetime_format OR datetime_field_overflow THEN
        RAISE EXCEPTION 'INVALID_SYSTEM_LOCK_SNAPSHOT' USING ERRCODE = '22023';
      END;
      IF v_previous_time IS NOT NULL AND v_parsed_time <= v_previous_time THEN
        RAISE EXCEPTION 'SYSTEM_LOCK_TIMES_NOT_ASCENDING' USING ERRCODE = '22023';
      END IF;
      v_previous_time := v_parsed_time;
      IF v_index = 1 AND (
        btrim(COALESCE(p_snapshot #>> '{order,systemLockTime}','')) <> v_lock_time
        OR COALESCE(p_snapshot #>> '{order,systemLockPassword}','') <> v_password
      ) THEN
        RAISE EXCEPTION 'SYSTEM_LOCK_COMPATIBILITY_MIRROR_MISMATCH'
          USING ERRCODE = '22023';
      END IF;
    END LOOP;
    RETURN;
  END IF;

  -- Historical V1 snapshots contain one lock in the original order fields only.
  v_lock_time := btrim(COALESCE(
    p_snapshot #>> '{order,systemLockTime}',''
  ));
  v_password := COALESCE(
    p_snapshot #>> '{order,systemLockPassword}',''
  );
  IF v_lock_time = '' OR v_password !~ '^[0-9]{8}$' THEN
    RAISE EXCEPTION 'INVALID_SYSTEM_LOCK_SNAPSHOT' USING ERRCODE = '22023';
  END IF;
  BEGIN
    PERFORM v_lock_time::timestamptz;
  EXCEPTION WHEN invalid_datetime_format OR datetime_field_overflow THEN
    RAISE EXCEPTION 'INVALID_SYSTEM_LOCK_SNAPSHOT' USING ERRCODE = '22023';
  END;
END;
$lock_target$;

REVOKE ALL ON FUNCTION
  public.commercial_supplier_order_assert_lock_target(jsonb,uuid)
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.commercial_supplier_order_operator_draft_guard()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $draft_guard$
DECLARE
  v_operator boolean;
  v_has_lock boolean;
  v_supplier_id uuid;
  v_supplier public.commercial_suppliers%ROWTYPE;
  v_name text;
BEGIN
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role = 'operator'
  ) INTO v_operator;
  v_has_lock := public.commercial_supplier_order_snapshot_has_lock_data(
    NEW.draft_json
  );
  IF v_operator AND v_has_lock THEN
    RAISE EXCEPTION 'OPERATOR_SYSTEM_LOCK_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_has_lock THEN
    IF lower(btrim(COALESCE(
      NEW.draft_json #>> '{order,systemLockEnabled}',''
    ))) <> 'true'
      OR COALESCE(NEW.draft_json #>> '{order,supplierMode}','') <> 'REGISTERED'
    THEN
      RAISE EXCEPTION 'INVALID_SYSTEM_LOCK_SNAPSHOT' USING ERRCODE = '22023';
    END IF;
    BEGIN
      v_supplier_id := NULLIF(
        NEW.draft_json #>> '{order,supplierId}',''
      )::uuid;
    EXCEPTION WHEN invalid_text_representation THEN
      RAISE EXCEPTION 'EQUIPMENT_SUPPLIER_REQUIRED' USING ERRCODE = '42501';
    END;
    SELECT * INTO v_supplier
    FROM public.commercial_suppliers s
    WHERE s.id = v_supplier_id
      AND s.org_id = NEW.org_id
      AND s.status = 'active'
      AND s.category = '设备供应商';
    v_name := btrim(COALESCE(
      NEW.draft_json #>> '{order,supplier}',''
    ));
    IF NOT FOUND OR v_name = '' OR v_name <> btrim(v_supplier.company_name) THEN
      RAISE EXCEPTION 'EQUIPMENT_SUPPLIER_REQUIRED' USING ERRCODE = '42501';
    END IF;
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
  v_has_lock boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role = 'operator'
  ) INTO v_operator;
  v_has_lock := public.commercial_supplier_order_snapshot_has_lock_data(
    NEW.snapshot
  );
  IF v_operator AND (
    v_has_lock
    OR EXISTS (
      SELECT 1
      FROM public.commercial_supplier_order_versions v
      WHERE v.org_id = NEW.org_id
        AND v.order_id = NEW.order_id
        AND public.commercial_supplier_order_snapshot_has_lock_data(v.snapshot)
    )
  ) THEN
    RAISE EXCEPTION 'OPERATOR_SYSTEM_LOCK_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_has_lock THEN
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

COMMIT;

NOTIFY pgrst, 'reload schema';
