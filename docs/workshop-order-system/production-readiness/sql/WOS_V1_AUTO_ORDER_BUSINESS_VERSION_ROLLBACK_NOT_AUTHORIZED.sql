-- Data-retaining rollback for 20261129193000_wos_v1_auto_order_business_version.sql.
-- Refuses when any production order was created or changed after migration.
BEGIN;

DO $guard$
DECLARE
  v_captured_at timestamptz;
  v_definition text;
  v_owner text;
BEGIN
  IF current_setting(
    'wos_v1.auto_order_version_rollback_authorized',
    true
  ) IS DISTINCT FROM 'YES' THEN
    RAISE EXCEPTION
      'WOS_AUTO_ORDER_VERSION_ROLLBACK_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass(
    'public.wos_auto_order_version_migration_snapshots'
  ) IS NULL THEN
    RAISE EXCEPTION 'WOS_AUTO_ORDER_VERSION_SNAPSHOT_MISSING'
      USING ERRCODE = '23514';
  END IF;

  SELECT captured_at INTO v_captured_at
  FROM public.wos_auto_order_version_migration_snapshots
  WHERE object_name = '__migration_guard__';
  IF v_captured_at IS NULL THEN
    RAISE EXCEPTION 'WOS_AUTO_ORDER_VERSION_GUARD_MISSING'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.wos_production_orders production_order
    WHERE production_order.created_at >= v_captured_at
      OR production_order.updated_at >= v_captured_at
  ) THEN
    RAISE EXCEPTION
      'WOS_AUTO_ORDER_VERSION_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION'
      USING ERRCODE = '23514';
  END IF;

  DROP FUNCTION IF EXISTS public.wos_office_save_correction(
    uuid,integer,uuid,jsonb,text,boolean
  );
  DROP FUNCTION IF EXISTS public.wos_v1_office_current_image_identities(uuid);
  DROP FUNCTION IF EXISTS public.wos_v1_generate_production_order_number();

  DROP TRIGGER IF EXISTS wos_v1_order_number_immutable
    ON public.wos_production_orders;
  DROP FUNCTION IF EXISTS public.wos_v1_order_number_immutable_guard();

  FOR v_definition, v_owner IN
    SELECT definition, owner_name
    FROM public.wos_auto_order_version_migration_snapshots
    WHERE object_name <> '__migration_guard__'
    ORDER BY CASE object_name
      WHEN 'wos_office_save_correction(uuid,integer,uuid,jsonb,text)' THEN 1
      WHEN 'wos_office_resubmit_order(uuid,integer,uuid,text)' THEN 2
      WHEN 'wos_v1_m2_spec_digest(uuid)' THEN 3
      WHEN 'wos_create_production_order(uuid,jsonb)' THEN 4
      ELSE 5
    END
  LOOP
    EXECUTE v_definition;
    EXECUTE format(
      'ALTER FUNCTION %s OWNER TO %I',
      substring(v_definition FROM 'FUNCTION ([^(]+)'),
      v_owner
    );
  END LOOP;

  REVOKE ALL ON FUNCTION public.wos_create_production_order(uuid,jsonb)
    FROM PUBLIC, anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.wos_create_production_order(uuid,jsonb)
    TO authenticated, service_role;
  REVOKE ALL ON FUNCTION public.wos_office_save_correction(
    uuid,integer,uuid,jsonb,text
  ) FROM PUBLIC, anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.wos_office_save_correction(
    uuid,integer,uuid,jsonb,text
  ) TO authenticated;
  REVOKE ALL ON FUNCTION public.wos_office_resubmit_order(
    uuid,integer,uuid,text
  ) FROM PUBLIC, anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.wos_office_resubmit_order(
    uuid,integer,uuid,text
  ) TO authenticated;
  REVOKE ALL ON FUNCTION public.wos_v1_m2_spec_digest(uuid)
    FROM PUBLIC, anon, authenticated;

  DROP TABLE public.wos_auto_order_version_migration_snapshots;
END;
$guard$;

COMMIT;

NOTIFY pgrst, 'reload schema';
