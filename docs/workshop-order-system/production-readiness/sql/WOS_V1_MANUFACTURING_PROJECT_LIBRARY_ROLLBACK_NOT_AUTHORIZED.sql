-- WOS V1 manufacturing project library, data-retaining rollback.
--
-- This rollback is intentionally unavailable while any manufacturing project,
-- variant, specification, event, or linked production order exists. It never
-- erases a real employee-maintained archive or rewrites historical orders.

BEGIN;

DO $guard$
DECLARE
  v_snapshot public.wos_manufacturing_migration_snapshots%ROWTYPE;
  v_public_execute boolean;
  v_anon_execute boolean;
  v_authenticated_execute boolean;
  v_service_role_execute boolean;
BEGIN
  IF current_database() <> 'wos_v1_manufacturing_rollback_ci'
    AND current_setting(
      'wos_v1.manufacturing_projects_rollback_authorized',
      true
    ) IS DISTINCT FROM 'yes'
  THEN
    RAISE EXCEPTION 'WOS_V1_MANUFACTURING_PROJECTS_ROLLBACK_NOT_AUTHORIZED';
  END IF;

  IF to_regclass('public.wos_manufacturing_migration_snapshots') IS NULL
    OR to_regclass('public.wos_manufacturing_projects') IS NULL
    OR to_regclass('public.wos_manufacturing_product_variants') IS NULL
    OR to_regclass('public.wos_manufacturing_spec_revisions') IS NULL
    OR to_regclass('public.wos_manufacturing_project_events') IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_MANUFACTURING_PROJECTS_ROLLBACK_PREREQUISITE_MISSING';
  END IF;

  IF EXISTS (SELECT 1 FROM public.wos_manufacturing_projects)
    OR EXISTS (SELECT 1 FROM public.wos_manufacturing_product_variants)
    OR EXISTS (SELECT 1 FROM public.wos_manufacturing_spec_revisions)
    OR EXISTS (SELECT 1 FROM public.wos_manufacturing_project_events)
    OR EXISTS (
      SELECT 1
      FROM public.wos_production_orders production_order
      WHERE production_order.manufacturing_project_id IS NOT NULL
        OR production_order.manufacturing_variant_id IS NOT NULL
        OR production_order.manufacturing_spec_revision_id IS NOT NULL
    )
  THEN
    RAISE EXCEPTION
      'WOS_V1_MANUFACTURING_PROJECTS_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION';
  END IF;

  SELECT * INTO v_snapshot
  FROM public.wos_manufacturing_migration_snapshots
  WHERE object_name =
    'public.wos_create_production_order(uuid,jsonb)';
  IF NOT FOUND OR length(v_snapshot.definition) < 100 THEN
    RAISE EXCEPTION 'WOS_V1_MANUFACTURING_PROJECTS_ROLLBACK_SNAPSHOT_INVALID';
  END IF;

  DROP FUNCTION IF EXISTS public.wos_v1_manufacturing_spec_save(
    uuid, integer, boolean, text, text, text, text, text, text, text,
    integer, text, text, text, text, text, uuid
  );
  DROP FUNCTION IF EXISTS public.wos_v1_manufacturing_order_list(
    uuid, uuid, text, text, date, date, text, integer, integer
  );
  DROP FUNCTION IF EXISTS public.wos_v1_manufacturing_order_get(uuid);
  DROP FUNCTION IF EXISTS public.wos_v1_manufacturing_variant_save(
    uuid, uuid, text, text, text, integer, text, uuid
  );
  DROP FUNCTION IF EXISTS public.wos_v1_manufacturing_project_save(
    uuid, uuid, text, text, text, uuid, text, text, text, text, text,
    integer, text, uuid
  );
  DROP FUNCTION IF EXISTS public.wos_v1_manufacturing_project_get(uuid);
  DROP FUNCTION IF EXISTS public.wos_v1_manufacturing_project_list(
    uuid, text, text, integer, integer
  );
  DROP FUNCTION IF EXISTS public.wos_v1_manufacturing_variant_json(uuid);
  DROP FUNCTION IF EXISTS public.wos_v1_manufacturing_project_json(uuid);
  DROP FUNCTION IF EXISTS public.wos_v1_manufacturing_spec_json(uuid);
  DROP FUNCTION IF EXISTS public.wos_v1_manufacturing_profile(uuid);

  ALTER TABLE public.wos_production_orders
    DROP COLUMN IF EXISTS manufacturing_spec_revision_id,
    DROP COLUMN IF EXISTS manufacturing_variant_id,
    DROP COLUMN IF EXISTS manufacturing_project_id,
    DROP COLUMN IF EXISTS material_notes,
    DROP COLUMN IF EXISTS film_spec_notes,
    DROP COLUMN IF EXISTS fixture_notes;

  DROP TABLE public.wos_manufacturing_project_events;
  ALTER TABLE public.wos_manufacturing_product_variants
    DROP CONSTRAINT IF EXISTS wos_manufacturing_variants_current_spec_fk;
  DROP TABLE public.wos_manufacturing_spec_revisions;
  DROP TABLE public.wos_manufacturing_product_variants;
  DROP TABLE public.wos_manufacturing_projects;

  DROP FUNCTION public.wos_v1_reject_immutable_manufacturing_event();
  DROP FUNCTION public.wos_create_production_order(uuid, jsonb);
  EXECUTE v_snapshot.definition;

  IF v_snapshot.owner_name IS DISTINCT FROM current_user THEN
    EXECUTE format(
      'ALTER FUNCTION public.wos_create_production_order(uuid,jsonb)
       OWNER TO %I',
      v_snapshot.owner_name
    );
  END IF;
  REVOKE ALL ON FUNCTION public.wos_create_production_order(uuid, jsonb)
    FROM PUBLIC, anon, authenticated, service_role;

  v_public_execute := has_function_privilege(
    current_user,
    'public.wos_create_production_order(uuid,jsonb)',
    'EXECUTE'
  ) AND v_snapshot.public_execute;
  v_anon_execute := has_function_privilege(
    'anon',
    'public.wos_create_production_order(uuid,jsonb)',
    'EXECUTE'
  ) OR v_snapshot.anon_execute;
  v_authenticated_execute := v_snapshot.authenticated_execute;
  v_service_role_execute := v_snapshot.service_role_execute;

  IF v_snapshot.public_execute THEN
    GRANT EXECUTE ON FUNCTION public.wos_create_production_order(uuid, jsonb)
      TO PUBLIC;
  END IF;
  IF v_snapshot.anon_execute THEN
    GRANT EXECUTE ON FUNCTION public.wos_create_production_order(uuid, jsonb)
      TO anon;
  END IF;
  IF v_snapshot.authenticated_execute THEN
    GRANT EXECUTE ON FUNCTION public.wos_create_production_order(uuid, jsonb)
      TO authenticated;
  END IF;
  IF v_snapshot.service_role_execute THEN
    GRANT EXECUTE ON FUNCTION public.wos_create_production_order(uuid, jsonb)
      TO service_role;
  END IF;

  DROP TABLE public.wos_manufacturing_migration_snapshots;

  PERFORM v_public_execute;
  PERFORM v_anon_execute;
  PERFORM v_authenticated_execute;
  PERFORM v_service_role_execute;
END;
$guard$;

COMMIT;

NOTIFY pgrst, 'reload schema';
