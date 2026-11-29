-- WOS V1 manufacturing project library.
--
-- CPC remains the customer source. Manufacturing projects, product variants
-- and specification revisions are independent production archives and do not
-- reinterpret the legacy wos_production_orders.project_id column.

BEGIN;

DO $guard$
BEGIN
  IF current_database() <> 'wos_prod_bootstrap_ci'
    AND current_database() !~ '^wos_v1_manufacturing_v[0-9]+_ci$'
    AND current_setting(
      'wos_v1.manufacturing_projects_migration_authorized',
      true
    ) IS DISTINCT FROM 'yes'
  THEN
    RAISE EXCEPTION 'WOS_V1_MANUFACTURING_PROJECTS_NOT_AUTHORIZED';
  END IF;
  IF to_regclass('public.wos_production_orders') IS NULL
    OR to_regclass('public.cpc_customer_references') IS NULL
    OR to_regclass('public.profiles') IS NULL
    OR to_regprocedure(
      'public.wos_create_production_order(uuid,jsonb)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_MANUFACTURING_PROJECTS_PREREQUISITE_MISSING';
  END IF;
  IF to_regclass('public.wos_manufacturing_projects') IS NOT NULL
    OR to_regclass('public.wos_manufacturing_product_variants') IS NOT NULL
    OR to_regclass('public.wos_manufacturing_spec_revisions') IS NOT NULL
    OR to_regclass('public.wos_manufacturing_project_events') IS NOT NULL
    OR EXISTS (
      SELECT 1
      FROM information_schema.columns
      WHERE table_schema = 'public'
        AND table_name = 'wos_production_orders'
        AND column_name = 'manufacturing_project_id'
    )
  THEN
    RAISE EXCEPTION 'WOS_V1_MANUFACTURING_PROJECTS_ALREADY_INSTALLED';
  END IF;
END;
$guard$;

CREATE TABLE public.wos_manufacturing_migration_snapshots (
  object_name text PRIMARY KEY,
  definition text NOT NULL,
  owner_name text NOT NULL,
  public_execute boolean NOT NULL,
  anon_execute boolean NOT NULL,
  authenticated_execute boolean NOT NULL,
  service_role_execute boolean NOT NULL,
  captured_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

REVOKE ALL ON TABLE public.wos_manufacturing_migration_snapshots
  FROM PUBLIC, anon, authenticated;

INSERT INTO public.wos_manufacturing_migration_snapshots (
  object_name,
  definition,
  owner_name,
  public_execute,
  anon_execute,
  authenticated_execute,
  service_role_execute
)
SELECT
  'public.wos_create_production_order(uuid,jsonb)',
  pg_get_functiondef(
    'public.wos_create_production_order(uuid,jsonb)'::regprocedure
  ),
  pg_get_userbyid(function_row.proowner),
  COALESCE((
    SELECT bool_or(acl.grantee = 0)
    FROM aclexplode(
      COALESCE(function_row.proacl, acldefault('f', function_row.proowner))
    ) acl
    WHERE acl.privilege_type = 'EXECUTE'
  ), false),
  has_function_privilege(
    'anon',
    'public.wos_create_production_order(uuid,jsonb)',
    'EXECUTE'
  ),
  has_function_privilege(
    'authenticated',
    'public.wos_create_production_order(uuid,jsonb)',
    'EXECUTE'
  ),
  has_function_privilege(
    'service_role',
    'public.wos_create_production_order(uuid,jsonb)',
    'EXECUTE'
  )
FROM pg_proc function_row
WHERE function_row.oid =
  'public.wos_create_production_order(uuid,jsonb)'::regprocedure;

CREATE TABLE IF NOT EXISTS public.wos_manufacturing_projects (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  customer_id uuid NOT NULL REFERENCES public.cpc_customer_references(id),
  project_name text NOT NULL
    CHECK (length(btrim(project_name)) BETWEEN 1 AND 160),
  project_code text
    CHECK (project_code IS NULL OR length(btrim(project_code)) BETWEEN 1 AND 80),
  processing_type text
    CHECK (processing_type IS NULL OR length(btrim(processing_type)) <= 120),
  owner_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  status text NOT NULL DEFAULT 'DRAFT'
    CHECK (status IN ('DRAFT', 'CONFIRMED', 'ARCHIVED')),
  description text
    CHECK (description IS NULL OR length(description) <= 2000),
  source_kind text NOT NULL DEFAULT 'MANUAL'
    CHECK (source_kind IN (
      'MANUAL',
      'WOS_ORDER',
      'LEGACY_PRODUCTION_RECORD',
      'PRODUCTION_SHEET',
      'EXCEL',
      'OWNER_CONFIRMED',
      'OTHER'
    )),
  source_reference text
    CHECK (source_reference IS NULL OR length(btrim(source_reference)) BETWEEN 1 AND 500),
  verification_status text NOT NULL DEFAULT 'VERIFIED'
    CHECK (verification_status IN ('VERIFIED', 'PENDING', 'REJECTED')),
  imported_by_profile_id uuid REFERENCES public.profiles(id),
  imported_at timestamptz,
  revision integer NOT NULL DEFAULT 1 CHECK (revision > 0),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  updated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  archived_at timestamptz
);

CREATE UNIQUE INDEX IF NOT EXISTS wos_manufacturing_projects_customer_code_unique
  ON public.wos_manufacturing_projects (
    organization_id,
    customer_id,
    lower(btrim(project_code))
  )
  WHERE project_code IS NOT NULL AND status <> 'ARCHIVED';

CREATE UNIQUE INDEX IF NOT EXISTS wos_manufacturing_projects_customer_name_unique
  ON public.wos_manufacturing_projects (
    organization_id,
    customer_id,
    lower(btrim(project_name))
  )
  WHERE status <> 'ARCHIVED';

CREATE INDEX IF NOT EXISTS wos_manufacturing_projects_lookup
  ON public.wos_manufacturing_projects (
    organization_id,
    customer_id,
    status,
    updated_at DESC,
    id
  );

CREATE TABLE IF NOT EXISTS public.wos_manufacturing_product_variants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  project_id uuid NOT NULL
    REFERENCES public.wos_manufacturing_projects(id),
  product_name text NOT NULL
    CHECK (length(btrim(product_name)) BETWEEN 1 AND 160),
  sku_code text
    CHECK (sku_code IS NULL OR length(btrim(sku_code)) BETWEEN 1 AND 80),
  status text NOT NULL DEFAULT 'DRAFT'
    CHECK (status IN ('DRAFT', 'CONFIRMED', 'ARCHIVED')),
  revision integer NOT NULL DEFAULT 1 CHECK (revision > 0),
  current_spec_revision_id uuid,
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  updated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  archived_at timestamptz
);

CREATE UNIQUE INDEX IF NOT EXISTS wos_manufacturing_variants_project_name_unique
  ON public.wos_manufacturing_product_variants (
    project_id,
    lower(btrim(product_name))
  )
  WHERE status <> 'ARCHIVED';

CREATE UNIQUE INDEX IF NOT EXISTS wos_manufacturing_variants_project_sku_unique
  ON public.wos_manufacturing_product_variants (
    project_id,
    lower(btrim(sku_code))
  )
  WHERE sku_code IS NOT NULL AND status <> 'ARCHIVED';

CREATE INDEX IF NOT EXISTS wos_manufacturing_variants_lookup
  ON public.wos_manufacturing_product_variants (
    organization_id,
    project_id,
    status,
    updated_at DESC,
    id
  );

CREATE TABLE IF NOT EXISTS public.wos_manufacturing_spec_revisions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  project_id uuid NOT NULL
    REFERENCES public.wos_manufacturing_projects(id),
  variant_id uuid NOT NULL
    REFERENCES public.wos_manufacturing_product_variants(id),
  revision_number integer NOT NULL CHECK (revision_number > 0),
  status text NOT NULL
    CHECK (status IN ('DRAFT', 'CONFIRMED', 'SUPERSEDED')),
  product_material text NOT NULL
    CHECK (length(btrim(product_material)) BETWEEN 1 AND 200),
  surface_treatment text
    CHECK (surface_treatment IS NULL OR length(surface_treatment) <= 200),
  pattern_scope text
    CHECK (pattern_scope IS NULL OR length(pattern_scope) <= 200),
  seam_tolerance text
    CHECK (seam_tolerance IS NULL OR length(seam_tolerance) <= 200),
  position_reference text
    CHECK (position_reference IS NULL OR length(position_reference) <= 2000),
  customer_acceptance_standard text
    CHECK (customer_acceptance_standard IS NULL
      OR length(customer_acceptance_standard) <= 2000),
  packaging_method text
    CHECK (packaging_method IS NULL OR length(packaging_method) <= 300),
  carton_quantity integer CHECK (carton_quantity IS NULL OR carton_quantity > 0),
  label_marking_rule text
    CHECK (label_marking_rule IS NULL OR length(label_marking_rule) <= 1000),
  material_notes text
    CHECK (material_notes IS NULL OR length(material_notes) <= 2000),
  film_spec_notes text
    CHECK (film_spec_notes IS NULL OR length(film_spec_notes) <= 2000),
  fixture_notes text
    CHECK (fixture_notes IS NULL OR length(fixture_notes) <= 2000),
  change_reason text NOT NULL
    CHECK (length(btrim(change_reason)) BETWEEN 5 AND 500),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  confirmed_by_profile_id uuid REFERENCES public.profiles(id),
  confirmed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (variant_id, revision_number)
);

ALTER TABLE public.wos_manufacturing_product_variants
  DROP CONSTRAINT IF EXISTS wos_manufacturing_variants_current_spec_fk;
ALTER TABLE public.wos_manufacturing_product_variants
  ADD CONSTRAINT wos_manufacturing_variants_current_spec_fk
  FOREIGN KEY (current_spec_revision_id)
  REFERENCES public.wos_manufacturing_spec_revisions(id);

CREATE INDEX IF NOT EXISTS wos_manufacturing_specs_variant
  ON public.wos_manufacturing_spec_revisions (
    organization_id,
    variant_id,
    revision_number DESC
  );

CREATE TABLE IF NOT EXISTS public.wos_manufacturing_project_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  entity_type text NOT NULL
    CHECK (entity_type IN ('PROJECT', 'VARIANT', 'SPEC')),
  entity_id uuid NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  action text NOT NULL,
  old_values jsonb,
  new_values jsonb NOT NULL,
  change_reason text,
  request_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (organization_id, request_id)
);

CREATE INDEX IF NOT EXISTS wos_manufacturing_events_entity
  ON public.wos_manufacturing_project_events (
    organization_id,
    entity_type,
    entity_id,
    created_at DESC
  );

ALTER TABLE public.wos_production_orders
  ADD COLUMN IF NOT EXISTS manufacturing_project_id uuid
    REFERENCES public.wos_manufacturing_projects(id),
  ADD COLUMN IF NOT EXISTS manufacturing_variant_id uuid
    REFERENCES public.wos_manufacturing_product_variants(id),
  ADD COLUMN IF NOT EXISTS manufacturing_spec_revision_id uuid
    REFERENCES public.wos_manufacturing_spec_revisions(id),
  ADD COLUMN IF NOT EXISTS material_notes text
    CHECK (material_notes IS NULL OR length(material_notes) <= 2000),
  ADD COLUMN IF NOT EXISTS film_spec_notes text
    CHECK (film_spec_notes IS NULL OR length(film_spec_notes) <= 2000),
  ADD COLUMN IF NOT EXISTS fixture_notes text
    CHECK (fixture_notes IS NULL OR length(fixture_notes) <= 2000);

CREATE INDEX IF NOT EXISTS wos_production_orders_manufacturing_project
  ON public.wos_production_orders (
    organization_id,
    manufacturing_project_id,
    created_at DESC
  )
  WHERE manufacturing_project_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS wos_production_orders_manufacturing_variant
  ON public.wos_production_orders (
    organization_id,
    manufacturing_variant_id,
    created_at DESC
  )
  WHERE manufacturing_variant_id IS NOT NULL;

ALTER TABLE public.wos_manufacturing_projects ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_manufacturing_product_variants ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_manufacturing_spec_revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_manufacturing_project_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.wos_manufacturing_projects
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_manufacturing_product_variants
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_manufacturing_spec_revisions
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_manufacturing_project_events
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_reject_immutable_manufacturing_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $immutable$
BEGIN
  RAISE EXCEPTION 'WOS_MANUFACTURING_EVENT_IS_IMMUTABLE'
    USING ERRCODE = '42501';
END;
$immutable$;

REVOKE ALL ON FUNCTION public.wos_v1_reject_immutable_manufacturing_event()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS wos_manufacturing_event_no_update
  ON public.wos_manufacturing_project_events;
CREATE TRIGGER wos_manufacturing_event_no_update
BEFORE UPDATE OR DELETE ON public.wos_manufacturing_project_events
FOR EACH ROW EXECUTE FUNCTION public.wos_v1_reject_immutable_manufacturing_event();

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_profile(
  p_profile_id uuid
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $profile$
  SELECT jsonb_build_object(
    'id', profile.id,
    'fullName', profile.full_name,
    'role', profile.role
  )
  FROM public.profiles profile
  WHERE profile.id = p_profile_id;
$profile$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_profile(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_spec_json(
  p_spec_id uuid
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $spec$
  SELECT jsonb_build_object(
    'id', spec.id,
    'variantId', spec.variant_id,
    'revisionNumber', spec.revision_number,
    'status', spec.status,
    'productMaterial', spec.product_material,
    'surfaceTreatment', spec.surface_treatment,
    'patternScope', spec.pattern_scope,
    'seamTolerance', spec.seam_tolerance,
    'positionReference', spec.position_reference,
    'customerAcceptanceStandard', spec.customer_acceptance_standard,
    'packagingMethod', spec.packaging_method,
    'cartonQuantity', spec.carton_quantity,
    'labelMarkingRule', spec.label_marking_rule,
    'materialNotes', spec.material_notes,
    'filmSpecNotes', spec.film_spec_notes,
    'fixtureNotes', spec.fixture_notes,
    'changeReason', spec.change_reason,
    'confirmedAt', spec.confirmed_at,
    'createdAt', spec.created_at
  )
  FROM public.wos_manufacturing_spec_revisions spec
  WHERE spec.id = p_spec_id;
$spec$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_spec_json(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_project_json(
  p_project_id uuid
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $project$
  SELECT jsonb_build_object(
    'id', project.id,
    'organizationId', project.organization_id,
    'customerId', project.customer_id,
    'customerName', customer.display_name_snapshot,
    'projectName', project.project_name,
    'projectCode', project.project_code,
    'processingType', project.processing_type,
    'ownerProfileId', project.owner_profile_id,
    'ownerProfile', public.wos_v1_manufacturing_profile(
      project.owner_profile_id
    ),
    'status', project.status,
    'description', project.description,
    'sourceKind', project.source_kind,
    'sourceReference', project.source_reference,
    'verificationStatus', project.verification_status,
    'importedByProfileId', project.imported_by_profile_id,
    'importedAt', project.imported_at,
    'revision', project.revision,
    'createdAt', project.created_at,
    'updatedAt', project.updated_at,
    'archivedAt', project.archived_at,
    'variantCount', (
      SELECT count(*)
      FROM public.wos_manufacturing_product_variants variant
      WHERE variant.project_id = project.id
        AND variant.status <> 'ARCHIVED'
    ),
    'orderCount', (
      SELECT count(*)
      FROM public.wos_production_orders production_order
      WHERE production_order.manufacturing_project_id = project.id
    ),
    'lastOrderAt', (
      SELECT max(production_order.created_at)
      FROM public.wos_production_orders production_order
      WHERE production_order.manufacturing_project_id = project.id
    ),
    'firstOrderAt', (
      SELECT min(production_order.created_at)
      FROM public.wos_production_orders production_order
      WHERE production_order.manufacturing_project_id = project.id
    ),
    'lastOrderStatus', (
      SELECT production_order.workflow_status
      FROM public.wos_production_orders production_order
      WHERE production_order.manufacturing_project_id = project.id
      ORDER BY production_order.created_at DESC, production_order.id DESC
      LIMIT 1
    )
  )
  FROM public.wos_manufacturing_projects project
  JOIN public.cpc_customer_references customer
    ON customer.id = project.customer_id
  WHERE project.id = p_project_id;
$project$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_project_json(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_variant_json(
  p_variant_id uuid
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $variant$
  SELECT jsonb_build_object(
    'id', variant.id,
    'projectId', variant.project_id,
    'productName', variant.product_name,
    'skuCode', variant.sku_code,
    'status', variant.status,
    'revision', variant.revision,
    'currentSpecRevisionId', variant.current_spec_revision_id,
    'currentSpec', public.wos_v1_manufacturing_spec_json(
      variant.current_spec_revision_id
    ),
    'orderCount', (
      SELECT count(*)
      FROM public.wos_production_orders production_order
      WHERE production_order.manufacturing_variant_id = variant.id
    ),
    'lastOrderAt', (
      SELECT max(production_order.created_at)
      FROM public.wos_production_orders production_order
      WHERE production_order.manufacturing_variant_id = variant.id
    ),
    'createdAt', variant.created_at,
    'updatedAt', variant.updated_at
  )
  FROM public.wos_manufacturing_product_variants variant
  WHERE variant.id = p_variant_id;
$variant$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_variant_json(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_project_list(
  p_customer_id uuid DEFAULT NULL,
  p_query text DEFAULT NULL,
  p_status text DEFAULT NULL,
  p_limit integer DEFAULT 50,
  p_offset integer DEFAULT 0
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $list$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_query text := NULLIF(btrim(COALESCE(p_query, '')), '');
  v_status text := NULLIF(btrim(COALESCE(p_status, '')), '');
  v_projects jsonb;
  v_total integer;
BEGIN
  IF auth.uid() IS NULL
    OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50
    OR p_offset IS NULL OR p_offset < 0
    OR (v_status IS NOT NULL
      AND v_status NOT IN ('DRAFT', 'CONFIRMED', 'ARCHIVED'))
  THEN
    RAISE EXCEPTION 'INVALID_INPUT' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_actor
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  SELECT count(*)::integer INTO v_total
  FROM public.wos_manufacturing_projects project
  WHERE project.organization_id = v_actor.org_id
    AND (p_customer_id IS NULL OR project.customer_id = p_customer_id)
    AND (v_status IS NULL OR project.status = v_status)
    AND (
      v_actor.role IN ('admin', 'manager', 'operator')
      OR public.cpc_can_read_customer_reference(
        project.customer_id,
        v_actor.org_id
      )
    )
    AND (
      v_query IS NULL
      OR project.project_name ILIKE '%' || v_query || '%'
      OR COALESCE(project.project_code, '') ILIKE '%' || v_query || '%'
      OR EXISTS (
        SELECT 1
        FROM public.wos_manufacturing_product_variants variant
        WHERE variant.project_id = project.id
          AND variant.status <> 'ARCHIVED'
          AND variant.product_name ILIKE '%' || v_query || '%'
      )
    );

  SELECT COALESCE(jsonb_agg(
    public.wos_v1_manufacturing_project_json(project.id)
    ORDER BY project.updated_at DESC, project.id
  ), '[]'::jsonb)
  INTO v_projects
  FROM (
    SELECT project.id, project.updated_at
    FROM public.wos_manufacturing_projects project
    WHERE project.organization_id = v_actor.org_id
      AND (p_customer_id IS NULL OR project.customer_id = p_customer_id)
      AND (v_status IS NULL OR project.status = v_status)
      AND (
        v_actor.role IN ('admin', 'manager', 'operator')
        OR public.cpc_can_read_customer_reference(
          project.customer_id,
          v_actor.org_id
        )
      )
      AND (
        v_query IS NULL
        OR project.project_name ILIKE '%' || v_query || '%'
        OR COALESCE(project.project_code, '') ILIKE '%' || v_query || '%'
        OR EXISTS (
          SELECT 1
          FROM public.wos_manufacturing_product_variants variant
          WHERE variant.project_id = project.id
            AND variant.status <> 'ARCHIVED'
            AND variant.product_name ILIKE '%' || v_query || '%'
        )
      )
    ORDER BY project.updated_at DESC, project.id
    LIMIT p_limit OFFSET p_offset
  ) project;

  RETURN jsonb_build_object(
    'status', 'OK',
    'projects', v_projects,
    'count', jsonb_array_length(v_projects),
    'total', v_total,
    'limit', p_limit,
    'offset', p_offset
  );
END;
$list$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_project_list(
  uuid, text, text, integer, integer
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_project_list(
  uuid, text, text, integer, integer
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_project_get(
  p_project_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $get$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_project public.wos_manufacturing_projects%ROWTYPE;
  v_variants jsonb;
  v_orders jsonb;
  v_spec_history jsonb;
  v_events jsonb;
BEGIN
  IF auth.uid() IS NULL OR p_project_id IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_actor
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_project
  FROM public.wos_manufacturing_projects project
  WHERE project.id = p_project_id
    AND project.organization_id = v_actor.org_id;
  IF NOT FOUND
    OR (
      v_actor.role = 'sales'
      AND NOT public.cpc_can_read_customer_reference(
        v_project.customer_id,
        v_actor.org_id
      )
    )
  THEN
    RAISE EXCEPTION 'PROJECT_NOT_FOUND' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(jsonb_agg(
    public.wos_v1_manufacturing_variant_json(variant.id)
    ORDER BY variant.updated_at DESC, variant.id
  ), '[]'::jsonb)
  INTO v_variants
  FROM public.wos_manufacturing_product_variants variant
  WHERE variant.organization_id = v_actor.org_id
    AND variant.project_id = v_project.id;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', production_order.id,
    'orderNumber', production_order.order_number,
    'workflowStatus', production_order.workflow_status,
    'version', production_order.version,
    'versionLabel', production_order.version_label,
    'requestedQuantity', production_order.requested_quantity,
    'currentBatchQuantity', production_order.current_batch_quantity,
    'plannedShipDate', production_order.planned_ship_date,
    'variantId', production_order.manufacturing_variant_id,
    'productName', production_order.product_name,
    'specRevisionId', production_order.manufacturing_spec_revision_id,
    'createdAt', production_order.created_at,
    'submittedAt', production_order.submitted_at,
    'updatedAt', production_order.updated_at
  ) ORDER BY production_order.created_at DESC), '[]'::jsonb)
  INTO v_orders
  FROM (
    SELECT *
    FROM public.wos_production_orders production_order
    WHERE production_order.organization_id = v_actor.org_id
      AND production_order.manufacturing_project_id = v_project.id
    ORDER BY production_order.created_at DESC
    LIMIT 50
  ) production_order;

  SELECT COALESCE(jsonb_agg(
    public.wos_v1_manufacturing_spec_json(spec.id)
    ORDER BY spec.created_at DESC
  ), '[]'::jsonb)
  INTO v_spec_history
  FROM public.wos_manufacturing_spec_revisions spec
  WHERE spec.organization_id = v_actor.org_id
    AND spec.project_id = v_project.id;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', event.id,
    'entityType', event.entity_type,
    'entityId', event.entity_id,
    'action', event.action,
    'oldValues', event.old_values,
    'newValues', event.new_values,
    'changeReason', event.change_reason,
    'actorProfileId', event.actor_profile_id,
    'actorProfile', public.wos_v1_manufacturing_profile(
      event.actor_profile_id
    ),
    'createdAt', event.created_at
  ) ORDER BY event.created_at DESC), '[]'::jsonb)
  INTO v_events
  FROM (
    SELECT *
    FROM public.wos_manufacturing_project_events event
    WHERE event.organization_id = v_actor.org_id
      AND (
        event.entity_id = v_project.id
        OR event.entity_id IN (
          SELECT variant.id
          FROM public.wos_manufacturing_product_variants variant
          WHERE variant.project_id = v_project.id
        )
        OR event.entity_id IN (
          SELECT spec.id
          FROM public.wos_manufacturing_spec_revisions spec
          WHERE spec.project_id = v_project.id
        )
      )
    ORDER BY event.created_at DESC
    LIMIT 50
  ) event;

  RETURN jsonb_build_object(
    'status', 'OK',
    'project', public.wos_v1_manufacturing_project_json(v_project.id),
    'variants', v_variants,
    'specRevisions', v_spec_history,
    'recentOrders', v_orders,
    'events', v_events
  );
END;
$get$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_project_get(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_project_get(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_project_save(
  p_project_id uuid,
  p_customer_id uuid,
  p_project_name text,
  p_project_code text,
  p_processing_type text,
  p_owner_profile_id uuid,
  p_status text,
  p_description text,
  p_source_kind text,
  p_source_reference text,
  p_verification_status text,
  p_expected_revision integer,
  p_change_reason text,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $save_project$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_project public.wos_manufacturing_projects%ROWTYPE;
  v_customer public.cpc_customer_references%ROWTYPE;
  v_owner public.profiles%ROWTYPE;
  v_replay jsonb;
  v_fingerprint text;
  v_before jsonb;
  v_result jsonb;
  v_name text := btrim(COALESCE(p_project_name, ''));
  v_code text := NULLIF(btrim(COALESCE(p_project_code, '')), '');
  v_type text := NULLIF(btrim(COALESCE(p_processing_type, '')), '');
  v_description text := NULLIF(btrim(COALESCE(p_description, '')), '');
  v_source_kind text := UPPER(COALESCE(NULLIF(btrim(p_source_kind), ''), 'MANUAL'));
  v_source_reference text :=
    NULLIF(btrim(COALESCE(p_source_reference, '')), '');
  v_verification_status text :=
    UPPER(COALESCE(NULLIF(btrim(p_verification_status), ''), 'VERIFIED'));
  v_reason text := NULLIF(btrim(COALESCE(p_change_reason, '')), '');
BEGIN
  IF auth.uid() IS NULL OR p_request_id IS NULL
    OR p_customer_id IS NULL
    OR length(v_name) NOT BETWEEN 1 AND 160
    OR (v_code IS NOT NULL AND length(v_code) > 80)
    OR (v_type IS NOT NULL AND length(v_type) > 120)
    OR (v_description IS NOT NULL AND length(v_description) > 2000)
    OR v_source_kind NOT IN (
      'MANUAL',
      'WOS_ORDER',
      'LEGACY_PRODUCTION_RECORD',
      'PRODUCTION_SHEET',
      'EXCEL',
      'OWNER_CONFIRMED',
      'OTHER'
    )
    OR (v_source_reference IS NOT NULL AND length(v_source_reference) > 500)
    OR (v_source_kind <> 'MANUAL' AND v_source_reference IS NULL)
    OR v_verification_status NOT IN ('VERIFIED', 'PENDING', 'REJECTED')
    OR (p_status = 'CONFIRMED' AND v_verification_status <> 'VERIFIED')
    OR p_status NOT IN ('DRAFT', 'CONFIRMED', 'ARCHIVED')
    OR p_expected_revision IS NULL OR p_expected_revision < 0
    OR (v_reason IS NOT NULL AND length(v_reason) > 500)
  THEN
    RAISE EXCEPTION 'MANUFACTURING_PROJECT_INVALID' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_actor
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales')
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MANUFACTURING_PROJECT_WRITE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_customer
  FROM public.cpc_customer_references customer
  WHERE customer.id = p_customer_id
    AND customer.org_id = v_actor.org_id
    AND customer.status IN ('active', 'pending_review')
    AND (
      v_actor.role IN ('admin', 'manager')
      OR public.cpc_can_read_customer_reference(
        customer.id,
        v_actor.org_id
      )
    );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MANUFACTURING_CUSTOMER_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_owner
  FROM public.profiles owner_profile
  WHERE owner_profile.id = COALESCE(p_owner_profile_id, v_actor.id)
    AND owner_profile.org_id = v_actor.org_id
    AND owner_profile.is_active = true
    AND owner_profile.role IN ('admin', 'manager', 'sales')
    AND (
      v_actor.role IN ('admin', 'manager')
      OR owner_profile.id = v_actor.id
    );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MANUFACTURING_PROJECT_OWNER_INVALID' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(
    'wos-manufacturing-project-request:' || p_request_id::text,
    0
  ));
  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'projectId', p_project_id,
    'customerId', p_customer_id,
    'projectName', v_name,
    'projectCode', v_code,
    'processingType', v_type,
    'ownerProfileId', v_owner.id,
    'status', p_status,
    'description', v_description,
    'sourceKind', v_source_kind,
    'sourceReference', v_source_reference,
    'verificationStatus', v_verification_status,
    'expectedRevision', p_expected_revision,
    'changeReason', v_reason
  )::text, 'UTF8')), 'hex');
  SELECT event.new_values INTO v_replay
  FROM public.wos_manufacturing_project_events event
  WHERE event.organization_id = v_actor.org_id
    AND event.request_id = p_request_id;
  IF FOUND THEN
    IF v_replay->>'fingerprint' IS DISTINCT FROM v_fingerprint
      OR v_replay->'result'->>'entityType' IS DISTINCT FROM 'PROJECT'
    THEN
      RAISE EXCEPTION 'MANUFACTURING_IDEMPOTENCY_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    RETURN jsonb_set(v_replay->'result', '{status}', '"REPLAYED"'::jsonb, true);
  END IF;

  IF p_project_id IS NULL THEN
    IF p_expected_revision <> 0 THEN
      RAISE EXCEPTION 'MANUFACTURING_PROJECT_REVISION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    INSERT INTO public.wos_manufacturing_projects (
      organization_id, customer_id, project_name, project_code,
      processing_type, owner_profile_id, status, description,
      source_kind, source_reference, verification_status,
      imported_by_profile_id, imported_at,
      revision, created_by_profile_id, updated_by_profile_id, archived_at
    ) VALUES (
      v_actor.org_id, p_customer_id, v_name, v_code,
      v_type, v_owner.id, p_status, v_description,
      v_source_kind, v_source_reference, v_verification_status,
      CASE WHEN v_source_kind = 'MANUAL' THEN NULL ELSE v_actor.id END,
      CASE WHEN v_source_kind = 'MANUAL' THEN NULL ELSE clock_timestamp() END,
      1, v_actor.id, v_actor.id,
      CASE WHEN p_status = 'ARCHIVED' THEN clock_timestamp() ELSE NULL END
    ) RETURNING * INTO v_project;
  ELSE
    SELECT * INTO v_project
    FROM public.wos_manufacturing_projects project
    WHERE project.id = p_project_id
      AND project.organization_id = v_actor.org_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'MANUFACTURING_PROJECT_NOT_FOUND' USING ERRCODE = '42501';
    END IF;
    IF v_actor.role = 'sales'
      AND NOT public.cpc_can_read_customer_reference(
        v_project.customer_id,
        v_actor.org_id
      )
    THEN
      RAISE EXCEPTION 'MANUFACTURING_PROJECT_NOT_FOUND' USING ERRCODE = '42501';
    END IF;
    IF v_project.revision <> p_expected_revision THEN
      RAISE EXCEPTION 'MANUFACTURING_PROJECT_REVISION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    IF p_customer_id <> v_project.customer_id
      AND EXISTS (
        SELECT 1
        FROM public.wos_production_orders production_order
        WHERE production_order.manufacturing_project_id = v_project.id
      )
    THEN
      RAISE EXCEPTION 'MANUFACTURING_PROJECT_CUSTOMER_LOCKED' USING ERRCODE = '23514';
    END IF;
    v_before := public.wos_v1_manufacturing_project_json(v_project.id);
    UPDATE public.wos_manufacturing_projects
    SET customer_id = p_customer_id,
        project_name = v_name,
        project_code = v_code,
        processing_type = v_type,
        owner_profile_id = v_owner.id,
        status = p_status,
        description = v_description,
        source_kind = v_source_kind,
        source_reference = v_source_reference,
        verification_status = v_verification_status,
        imported_by_profile_id = CASE
          WHEN v_source_kind = 'MANUAL' THEN NULL
          ELSE COALESCE(imported_by_profile_id, v_actor.id)
        END,
        imported_at = CASE
          WHEN v_source_kind = 'MANUAL' THEN NULL
          ELSE COALESCE(imported_at, clock_timestamp())
        END,
        revision = revision + 1,
        updated_by_profile_id = v_actor.id,
        updated_at = clock_timestamp(),
        archived_at = CASE
          WHEN p_status = 'ARCHIVED' THEN COALESCE(archived_at, clock_timestamp())
          ELSE NULL
        END
    WHERE id = v_project.id
    RETURNING * INTO v_project;
  END IF;

  v_result := jsonb_build_object(
    'status', 'SAVED',
    'entityType', 'PROJECT',
    'project', public.wos_v1_manufacturing_project_json(v_project.id)
  );
  INSERT INTO public.wos_manufacturing_project_events (
    organization_id, entity_type, entity_id, actor_profile_id,
    action, old_values, new_values, change_reason, request_id
  ) VALUES (
    v_actor.org_id, 'PROJECT', v_project.id, v_actor.id,
    CASE WHEN p_project_id IS NULL THEN 'CREATED' ELSE 'UPDATED' END,
    v_before,
    jsonb_build_object('fingerprint', v_fingerprint, 'result', v_result),
    v_reason,
    p_request_id
  );
  RETURN v_result;
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'MANUFACTURING_PROJECT_DUPLICATE' USING ERRCODE = '23505';
END;
$save_project$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_project_save(
  uuid, uuid, text, text, text, uuid, text, text, text, text, text,
  integer, text, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_project_save(
  uuid, uuid, text, text, text, uuid, text, text, text, text, text,
  integer, text, uuid
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_variant_save(
  p_variant_id uuid,
  p_project_id uuid,
  p_product_name text,
  p_sku_code text,
  p_status text,
  p_expected_revision integer,
  p_change_reason text,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $save_variant$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_project public.wos_manufacturing_projects%ROWTYPE;
  v_variant public.wos_manufacturing_product_variants%ROWTYPE;
  v_replay jsonb;
  v_fingerprint text;
  v_before jsonb;
  v_result jsonb;
  v_name text := btrim(COALESCE(p_product_name, ''));
  v_code text := NULLIF(btrim(COALESCE(p_sku_code, '')), '');
  v_reason text := NULLIF(btrim(COALESCE(p_change_reason, '')), '');
BEGIN
  IF auth.uid() IS NULL OR p_request_id IS NULL OR p_project_id IS NULL
    OR length(v_name) NOT BETWEEN 1 AND 160
    OR (v_code IS NOT NULL AND length(v_code) > 80)
    OR p_status NOT IN ('DRAFT', 'CONFIRMED', 'ARCHIVED')
    OR p_expected_revision IS NULL OR p_expected_revision < 0
    OR (v_reason IS NOT NULL AND length(v_reason) > 500)
  THEN
    RAISE EXCEPTION 'MANUFACTURING_VARIANT_INVALID' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_actor
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales')
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MANUFACTURING_VARIANT_WRITE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_project
  FROM public.wos_manufacturing_projects project
  WHERE project.id = p_project_id
    AND project.organization_id = v_actor.org_id
    AND project.status <> 'ARCHIVED'
    AND (
      v_actor.role IN ('admin', 'manager')
      OR public.cpc_can_read_customer_reference(
        project.customer_id,
        v_actor.org_id
      )
    );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MANUFACTURING_PROJECT_NOT_FOUND' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(
    'wos-manufacturing-variant-request:' || p_request_id::text,
    0
  ));
  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'variantId', p_variant_id,
    'projectId', p_project_id,
    'productName', v_name,
    'skuCode', v_code,
    'status', p_status,
    'expectedRevision', p_expected_revision,
    'changeReason', v_reason
  )::text, 'UTF8')), 'hex');
  SELECT event.new_values INTO v_replay
  FROM public.wos_manufacturing_project_events event
  WHERE event.organization_id = v_actor.org_id
    AND event.request_id = p_request_id;
  IF FOUND THEN
    IF v_replay->>'fingerprint' IS DISTINCT FROM v_fingerprint
      OR v_replay->'result'->>'entityType' IS DISTINCT FROM 'VARIANT'
    THEN
      RAISE EXCEPTION 'MANUFACTURING_IDEMPOTENCY_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    RETURN jsonb_set(v_replay->'result', '{status}', '"REPLAYED"'::jsonb, true);
  END IF;

  IF p_variant_id IS NULL THEN
    IF p_expected_revision <> 0 THEN
      RAISE EXCEPTION 'MANUFACTURING_VARIANT_REVISION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    INSERT INTO public.wos_manufacturing_product_variants (
      organization_id, project_id, product_name, sku_code, status,
      revision, created_by_profile_id, updated_by_profile_id, archived_at
    ) VALUES (
      v_actor.org_id, p_project_id, v_name, v_code, p_status,
      1, v_actor.id, v_actor.id,
      CASE WHEN p_status = 'ARCHIVED' THEN clock_timestamp() ELSE NULL END
    ) RETURNING * INTO v_variant;
  ELSE
    SELECT * INTO v_variant
    FROM public.wos_manufacturing_product_variants variant
    WHERE variant.id = p_variant_id
      AND variant.organization_id = v_actor.org_id
      AND variant.project_id = p_project_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'MANUFACTURING_VARIANT_NOT_FOUND' USING ERRCODE = '42501';
    END IF;
    IF v_variant.revision <> p_expected_revision THEN
      RAISE EXCEPTION 'MANUFACTURING_VARIANT_REVISION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    v_before := public.wos_v1_manufacturing_variant_json(v_variant.id);
    UPDATE public.wos_manufacturing_product_variants
    SET product_name = v_name,
        sku_code = v_code,
        status = p_status,
        revision = revision + 1,
        updated_by_profile_id = v_actor.id,
        updated_at = clock_timestamp(),
        archived_at = CASE
          WHEN p_status = 'ARCHIVED' THEN COALESCE(archived_at, clock_timestamp())
          ELSE NULL
        END
    WHERE id = v_variant.id
    RETURNING * INTO v_variant;
  END IF;

  v_result := jsonb_build_object(
    'status', 'SAVED',
    'entityType', 'VARIANT',
    'variant', public.wos_v1_manufacturing_variant_json(v_variant.id)
  );
  INSERT INTO public.wos_manufacturing_project_events (
    organization_id, entity_type, entity_id, actor_profile_id,
    action, old_values, new_values, change_reason, request_id
  ) VALUES (
    v_actor.org_id, 'VARIANT', v_variant.id, v_actor.id,
    CASE WHEN p_variant_id IS NULL THEN 'CREATED' ELSE 'UPDATED' END,
    v_before,
    jsonb_build_object('fingerprint', v_fingerprint, 'result', v_result),
    v_reason,
    p_request_id
  );
  RETURN v_result;
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'MANUFACTURING_VARIANT_DUPLICATE' USING ERRCODE = '23505';
END;
$save_variant$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_variant_save(
  uuid, uuid, text, text, text, integer, text, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_variant_save(
  uuid, uuid, text, text, text, integer, text, uuid
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_spec_save(
  p_variant_id uuid,
  p_expected_revision integer,
  p_confirm boolean,
  p_product_material text,
  p_surface_treatment text,
  p_pattern_scope text,
  p_seam_tolerance text,
  p_position_reference text,
  p_customer_acceptance_standard text,
  p_packaging_method text,
  p_carton_quantity integer,
  p_label_marking_rule text,
  p_material_notes text,
  p_film_spec_notes text,
  p_fixture_notes text,
  p_change_reason text,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $save_spec$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_project public.wos_manufacturing_projects%ROWTYPE;
  v_variant public.wos_manufacturing_product_variants%ROWTYPE;
  v_spec public.wos_manufacturing_spec_revisions%ROWTYPE;
  v_replay jsonb;
  v_fingerprint text;
  v_next_revision integer;
  v_result jsonb;
  v_reason text := btrim(COALESCE(p_change_reason, ''));
  v_material text := btrim(COALESCE(p_product_material, ''));
BEGIN
  IF auth.uid() IS NULL OR p_request_id IS NULL OR p_variant_id IS NULL
    OR p_expected_revision IS NULL OR p_expected_revision < 0
    OR p_confirm IS NULL
    OR length(v_material) NOT BETWEEN 1 AND 200
    OR length(v_reason) NOT BETWEEN 5 AND 500
    OR (p_carton_quantity IS NOT NULL AND p_carton_quantity < 1)
  THEN
    RAISE EXCEPTION 'MANUFACTURING_SPEC_INVALID' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_actor
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales')
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MANUFACTURING_SPEC_WRITE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(
    'wos-manufacturing-spec-request:' || p_request_id::text,
    0
  ));
  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'variantId', p_variant_id,
    'expectedRevision', p_expected_revision,
    'confirm', p_confirm,
    'productMaterial', v_material,
    'surfaceTreatment', p_surface_treatment,
    'patternScope', p_pattern_scope,
    'seamTolerance', p_seam_tolerance,
    'positionReference', p_position_reference,
    'customerAcceptanceStandard', p_customer_acceptance_standard,
    'packagingMethod', p_packaging_method,
    'cartonQuantity', p_carton_quantity,
    'labelMarkingRule', p_label_marking_rule,
    'materialNotes', p_material_notes,
    'filmSpecNotes', p_film_spec_notes,
    'fixtureNotes', p_fixture_notes,
    'changeReason', v_reason
  )::text, 'UTF8')), 'hex');
  SELECT event.new_values INTO v_replay
  FROM public.wos_manufacturing_project_events event
  WHERE event.organization_id = v_actor.org_id
    AND event.request_id = p_request_id;
  IF FOUND THEN
    IF v_replay->>'fingerprint' IS DISTINCT FROM v_fingerprint
      OR v_replay->'result'->>'entityType' IS DISTINCT FROM 'SPEC'
    THEN
      RAISE EXCEPTION 'MANUFACTURING_IDEMPOTENCY_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    RETURN jsonb_set(v_replay->'result', '{status}', '"REPLAYED"'::jsonb, true);
  END IF;

  SELECT * INTO v_variant
  FROM public.wos_manufacturing_product_variants variant
  WHERE variant.id = p_variant_id
    AND variant.organization_id = v_actor.org_id
    AND variant.status <> 'ARCHIVED'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MANUFACTURING_VARIANT_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_project
  FROM public.wos_manufacturing_projects project
  WHERE project.id = v_variant.project_id
    AND project.organization_id = v_actor.org_id
    AND project.status <> 'ARCHIVED'
    AND (
      v_actor.role IN ('admin', 'manager')
      OR public.cpc_can_read_customer_reference(
        project.customer_id,
        v_actor.org_id
      )
    );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MANUFACTURING_PROJECT_NOT_FOUND' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(max(spec.revision_number), 0)
  INTO v_next_revision
  FROM public.wos_manufacturing_spec_revisions spec
  WHERE spec.variant_id = v_variant.id;
  IF v_next_revision <> p_expected_revision THEN
    RAISE EXCEPTION 'MANUFACTURING_SPEC_REVISION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;
  v_next_revision := v_next_revision + 1;

  IF p_confirm THEN
    UPDATE public.wos_manufacturing_spec_revisions
    SET status = 'SUPERSEDED'
    WHERE variant_id = v_variant.id
      AND status = 'CONFIRMED';
  END IF;

  INSERT INTO public.wos_manufacturing_spec_revisions (
    organization_id, project_id, variant_id, revision_number, status,
    product_material, surface_treatment, pattern_scope, seam_tolerance,
    position_reference, customer_acceptance_standard, packaging_method,
    carton_quantity, label_marking_rule, material_notes, film_spec_notes,
    fixture_notes, change_reason, created_by_profile_id,
    confirmed_by_profile_id, confirmed_at
  ) VALUES (
    v_actor.org_id, v_project.id, v_variant.id, v_next_revision,
    CASE WHEN p_confirm THEN 'CONFIRMED' ELSE 'DRAFT' END,
    v_material,
    NULLIF(btrim(COALESCE(p_surface_treatment, '')), ''),
    NULLIF(btrim(COALESCE(p_pattern_scope, '')), ''),
    NULLIF(btrim(COALESCE(p_seam_tolerance, '')), ''),
    NULLIF(btrim(COALESCE(p_position_reference, '')), ''),
    NULLIF(btrim(COALESCE(p_customer_acceptance_standard, '')), ''),
    NULLIF(btrim(COALESCE(p_packaging_method, '')), ''),
    p_carton_quantity,
    NULLIF(btrim(COALESCE(p_label_marking_rule, '')), ''),
    NULLIF(btrim(COALESCE(p_material_notes, '')), ''),
    NULLIF(btrim(COALESCE(p_film_spec_notes, '')), ''),
    NULLIF(btrim(COALESCE(p_fixture_notes, '')), ''),
    v_reason, v_actor.id,
    CASE WHEN p_confirm THEN v_actor.id ELSE NULL END,
    CASE WHEN p_confirm THEN clock_timestamp() ELSE NULL END
  ) RETURNING * INTO v_spec;

  IF p_confirm THEN
    UPDATE public.wos_manufacturing_product_variants
    SET current_spec_revision_id = v_spec.id,
        revision = revision + 1,
        updated_by_profile_id = v_actor.id,
        updated_at = clock_timestamp()
    WHERE id = v_variant.id
    RETURNING * INTO v_variant;
  END IF;

  v_result := jsonb_build_object(
    'status', 'SAVED',
    'entityType', 'SPEC',
    'spec', public.wos_v1_manufacturing_spec_json(v_spec.id),
    'variant', public.wos_v1_manufacturing_variant_json(v_variant.id)
  );
  INSERT INTO public.wos_manufacturing_project_events (
    organization_id, entity_type, entity_id, actor_profile_id,
    action, old_values, new_values, change_reason, request_id
  ) VALUES (
    v_actor.org_id, 'SPEC', v_spec.id, v_actor.id,
    CASE WHEN p_confirm THEN 'CONFIRMED' ELSE 'DRAFT_CREATED' END,
    NULL,
    jsonb_build_object('fingerprint', v_fingerprint, 'result', v_result),
    v_reason,
    p_request_id
  );
  RETURN v_result;
END;
$save_spec$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_spec_save(
  uuid, integer, boolean, text, text, text, text, text, text, text,
  integer, text, text, text, text, text, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_spec_save(
  uuid, integer, boolean, text, text, text, text, text, text, text,
  integer, text, text, text, text, text, uuid
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_order_list(
  p_customer_id uuid DEFAULT NULL,
  p_project_id uuid DEFAULT NULL,
  p_query text DEFAULT NULL,
  p_status text DEFAULT NULL,
  p_date_from date DEFAULT NULL,
  p_date_to date DEFAULT NULL,
  p_owner_query text DEFAULT NULL,
  p_limit integer DEFAULT 50,
  p_offset integer DEFAULT 0
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $order_list$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_query text := NULLIF(btrim(COALESCE(p_query, '')), '');
  v_status text := NULLIF(btrim(COALESCE(p_status, '')), '');
  v_owner_query text := NULLIF(btrim(COALESCE(p_owner_query, '')), '');
  v_orders jsonb;
  v_total integer;
BEGIN
  IF auth.uid() IS NULL
    OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50
    OR p_offset IS NULL OR p_offset < 0
    OR (p_date_from IS NOT NULL AND p_date_to IS NOT NULL
      AND p_date_from > p_date_to)
    OR (v_status IS NOT NULL AND v_status NOT IN (
      'DRAFT', 'SUBMITTED', 'WORKSHOP_REVIEW', 'NEEDS_INFORMATION',
      'WAITING_MATERIAL', 'READINESS_CHECK', 'READY_TO_START',
      'COMPLETED', 'CANCELLED'
    ))
  THEN
    RAISE EXCEPTION 'INVALID_INPUT' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_actor
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  SELECT count(*)::integer INTO v_total
  FROM public.wos_production_orders production_order
  JOIN public.wos_manufacturing_projects project
    ON project.id = production_order.manufacturing_project_id
  JOIN public.cpc_customer_references customer
    ON customer.id = project.customer_id
  LEFT JOIN public.profiles owner_profile
    ON owner_profile.id = production_order.sales_owner_profile_id
  WHERE production_order.organization_id = v_actor.org_id
    AND production_order.manufacturing_project_id IS NOT NULL
    AND (
      v_actor.role IN ('admin', 'manager', 'operator')
      OR public.cpc_can_read_customer_reference(
        project.customer_id,
        v_actor.org_id
      )
    )
    AND (p_customer_id IS NULL OR project.customer_id = p_customer_id)
    AND (p_project_id IS NULL
      OR production_order.manufacturing_project_id = p_project_id)
    AND (v_status IS NULL OR production_order.workflow_status = v_status)
    AND (p_date_from IS NULL OR production_order.created_at >= p_date_from)
    AND (p_date_to IS NULL
      OR production_order.created_at < p_date_to + interval '1 day')
    AND (
      v_owner_query IS NULL
      OR COALESCE(owner_profile.full_name, '') ILIKE '%' || v_owner_query || '%'
    )
    AND (
      v_query IS NULL
      OR production_order.order_number ILIKE '%' || v_query || '%'
      OR production_order.product_name ILIKE '%' || v_query || '%'
      OR project.project_name ILIKE '%' || v_query || '%'
      OR customer.display_name_snapshot ILIKE '%' || v_query || '%'
    );

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', production_order.id,
    'orderNumber', production_order.order_number,
    'customerId', project.customer_id,
    'customerName', customer.display_name_snapshot,
    'projectId', production_order.manufacturing_project_id,
    'projectName', project.project_name,
    'variantId', production_order.manufacturing_variant_id,
    'productName', production_order.product_name,
    'requestedQuantity', production_order.requested_quantity,
    'currentBatchQuantity', production_order.current_batch_quantity,
    'plannedShipDate', production_order.planned_ship_date,
    'workflowStatus', production_order.workflow_status,
    'version', production_order.version,
    'versionLabel', production_order.version_label,
    'salesOwnerProfileId', production_order.sales_owner_profile_id,
    'salesOwnerProfile', public.wos_v1_manufacturing_profile(
      production_order.sales_owner_profile_id
    ),
    'createdAt', production_order.created_at,
    'submittedAt', production_order.submitted_at,
    'updatedAt', production_order.updated_at
  ) ORDER BY production_order.created_at DESC, production_order.id DESC),
  '[]'::jsonb)
  INTO v_orders
  FROM (
    SELECT production_order.*
    FROM public.wos_production_orders production_order
    JOIN public.wos_manufacturing_projects project
      ON project.id = production_order.manufacturing_project_id
    JOIN public.cpc_customer_references customer
      ON customer.id = project.customer_id
    LEFT JOIN public.profiles owner_profile
      ON owner_profile.id = production_order.sales_owner_profile_id
    WHERE production_order.organization_id = v_actor.org_id
      AND production_order.manufacturing_project_id IS NOT NULL
      AND (
        v_actor.role IN ('admin', 'manager', 'operator')
        OR public.cpc_can_read_customer_reference(
          project.customer_id,
          v_actor.org_id
        )
      )
      AND (p_customer_id IS NULL OR project.customer_id = p_customer_id)
      AND (p_project_id IS NULL
        OR production_order.manufacturing_project_id = p_project_id)
      AND (v_status IS NULL OR production_order.workflow_status = v_status)
      AND (p_date_from IS NULL OR production_order.created_at >= p_date_from)
      AND (p_date_to IS NULL
        OR production_order.created_at < p_date_to + interval '1 day')
      AND (
        v_owner_query IS NULL
        OR COALESCE(owner_profile.full_name, '') ILIKE '%' || v_owner_query || '%'
      )
      AND (
        v_query IS NULL
        OR production_order.order_number ILIKE '%' || v_query || '%'
        OR production_order.product_name ILIKE '%' || v_query || '%'
        OR project.project_name ILIKE '%' || v_query || '%'
        OR customer.display_name_snapshot ILIKE '%' || v_query || '%'
      )
    ORDER BY production_order.created_at DESC, production_order.id DESC
    LIMIT p_limit OFFSET p_offset
  ) production_order
  JOIN public.wos_manufacturing_projects project
    ON project.id = production_order.manufacturing_project_id
  JOIN public.cpc_customer_references customer
    ON customer.id = project.customer_id;

  RETURN jsonb_build_object(
    'status', 'OK',
    'orders', v_orders,
    'count', jsonb_array_length(v_orders),
    'total', v_total,
    'limit', p_limit,
    'offset', p_offset
  );
END;
$order_list$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_order_list(
  uuid, uuid, text, text, date, date, text, integer, integer
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_order_list(
  uuid, uuid, text, text, date, date, text, integer, integer
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_order_get(
  p_order_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $order_get$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_project public.wos_manufacturing_projects%ROWTYPE;
  v_customer public.cpc_customer_references%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR p_order_id IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_actor
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_actor.org_id
    AND production_order.manufacturing_project_id IS NOT NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ORDER_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_project
  FROM public.wos_manufacturing_projects project
  WHERE project.id = v_order.manufacturing_project_id
    AND project.organization_id = v_actor.org_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ORDER_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_customer
  FROM public.cpc_customer_references customer
  WHERE customer.id = v_project.customer_id
    AND customer.org_id = v_actor.org_id;
  IF NOT FOUND
    OR (
      v_actor.role = 'sales'
      AND NOT public.cpc_can_read_customer_reference(
        v_customer.id,
        v_actor.org_id
      )
    )
  THEN
    RAISE EXCEPTION 'ORDER_NOT_FOUND' USING ERRCODE = '42501';
  END IF;

  RETURN jsonb_build_object(
    'status', 'OK',
    'order', jsonb_build_object(
      'id', v_order.id,
      'orderNumber', v_order.order_number,
      'customerId', v_customer.id,
      'customerName', v_customer.display_name_snapshot,
      'projectId', v_project.id,
      'projectName', v_project.project_name,
      'variantId', v_order.manufacturing_variant_id,
      'productName', v_order.product_name,
      'productMaterial', v_order.product_material,
      'surfaceTreatment', v_order.surface_treatment,
      'patternScope', v_order.pattern_scope,
      'seamTolerance', v_order.seam_tolerance,
      'positionReference', v_order.position_reference,
      'customerAcceptanceStandard',
        v_order.customer_acceptance_standard,
      'packagingMethod', v_order.packaging_method,
      'cartonQuantity', v_order.carton_quantity,
      'labelMarkingRule', v_order.label_marking_rule,
      'materialNotes', v_order.material_notes,
      'filmSpecNotes', v_order.film_spec_notes,
      'fixtureNotes', v_order.fixture_notes,
      'requestedQuantity', v_order.requested_quantity,
      'currentBatchQuantity', v_order.current_batch_quantity,
      'plannedShipDate', v_order.planned_ship_date,
      'workflowStatus', v_order.workflow_status,
      'version', v_order.version,
      'versionLabel', v_order.version_label,
      'salesOwnerProfileId', v_order.sales_owner_profile_id,
      'salesOwnerProfile', public.wos_v1_manufacturing_profile(
        v_order.sales_owner_profile_id
      ),
      'createdAt', v_order.created_at,
      'submittedAt', v_order.submitted_at,
      'updatedAt', v_order.updated_at,
      'imageCount', (
        SELECT count(*)
        FROM public.wos_reference_images image
        WHERE image.organization_id = v_actor.org_id
          AND image.entity_type = 'PRODUCTION_ORDER'
          AND image.entity_id = v_order.id
      ),
      'resourceCount', (
        SELECT count(*)
        FROM public.wos_resource_readiness resource
        WHERE resource.organization_id = v_actor.org_id
          AND resource.entity_type = 'PRODUCTION_ORDER'
          AND resource.entity_id = v_order.id
      ),
      'baselineCount', (
        SELECT count(*)
        FROM public.wos_visual_baselines baseline
        WHERE baseline.organization_id = v_actor.org_id
          AND baseline.entity_type = 'PRODUCTION_ORDER'
          AND baseline.entity_id = v_order.id
      ),
      'confirmationCount', (
        SELECT count(*)
        FROM public.wos_confirmations confirmation
        WHERE confirmation.organization_id = v_actor.org_id
          AND confirmation.entity_type = 'PRODUCTION_ORDER'
          AND confirmation.entity_id = v_order.id
      ),
      'historyCount', (
        SELECT count(*)
        FROM public.wos_status_history history
        WHERE history.organization_id = v_actor.org_id
          AND history.entity_type = 'PRODUCTION_ORDER'
          AND history.entity_id = v_order.id
      )
    )
  );
END;
$order_get$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_order_get(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_order_get(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_create_production_order(
  p_request_id uuid,
  p_payload jsonb
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $create_order$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_prior public.wos_order_create_receipts%ROWTYPE;
  v_fingerprint text;
  v_order public.wos_production_orders%ROWTYPE;
  v_allowed_keys constant text[] := ARRAY[
    'orderNumber', 'customerId', 'customerNameSnapshot', 'projectId',
    'projectNameSnapshot', 'productName', 'salesOwnerProfileId',
    'projectOwnerProfileId', 'manufacturingProjectId',
    'manufacturingVariantId', 'manufacturingSpecRevisionId',
    'priority', 'isUrgent', 'requestedQuantity',
    'currentBatchQuantity', 'plannedShipDate', 'splitDelivery',
    'productMaterial', 'surfaceTreatment', 'patternScope', 'seamTolerance',
    'positionReference', 'customerAcceptanceStandard', 'packagingMethod',
    'cartonQuantity', 'labelMarkingRule', 'materialNotes',
    'filmSpecNotes', 'fixtureNotes'
  ];
  v_key text;
  v_customer_id uuid;
  v_legacy_project_id uuid;
  v_manufacturing_project_id uuid;
  v_manufacturing_variant_id uuid;
  v_manufacturing_spec_revision_id uuid;
  v_using_manufacturing boolean;
  v_customer public.cpc_customer_references%ROWTYPE;
  v_legacy_project public.cpc_projects%ROWTYPE;
  v_manufacturing_project public.wos_manufacturing_projects%ROWTYPE;
  v_manufacturing_variant public.wos_manufacturing_product_variants%ROWTYPE;
  v_manufacturing_spec public.wos_manufacturing_spec_revisions%ROWTYPE;
  v_project_owner_profile public.profiles%ROWTYPE;
  v_project_id uuid;
  v_project_name text;
  v_product_name text;
  v_project_owner uuid;
  v_requested_quantity integer;
  v_batch_quantity integer;
  v_carton_quantity integer;
  v_planned_ship_date date;
BEGIN
  IF auth.uid() IS NULL
    OR p_request_id IS NULL
    OR p_payload IS NULL
    OR jsonb_typeof(p_payload) <> 'object'
    OR octet_length(p_payload::text) > 16384
  THEN
    RAISE EXCEPTION 'INVALID_INPUT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_actor
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales')
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;

  FOR v_key IN SELECT jsonb_object_keys(p_payload)
  LOOP
    IF NOT (v_key = ANY (v_allowed_keys)) THEN
      RAISE EXCEPTION 'FIELD_NOT_ALLOWED' USING ERRCODE = '42501';
    END IF;
  END LOOP;

  IF length(btrim(COALESCE(p_payload->>'orderNumber', ''))) NOT BETWEEN 1 AND 80
    OR length(btrim(COALESCE(p_payload->>'productName', '')))
      NOT BETWEEN 1 AND 300
    OR length(btrim(COALESCE(p_payload->>'productMaterial', '')))
      NOT BETWEEN 1 AND 200
    OR (p_payload->>'priority') NOT IN ('LOW', 'MEDIUM', 'HIGH', 'CRITICAL')
    OR (p_payload->>'requestedQuantity') !~ '^[1-9][0-9]{0,9}$'
    OR (p_payload->>'currentBatchQuantity') !~ '^[1-9][0-9]{0,9}$'
  THEN
    RAISE EXCEPTION 'INVALID_INPUT' USING ERRCODE = '22023';
  END IF;
  IF p_payload ? 'splitDelivery'
    AND p_payload->'splitDelivery' IS DISTINCT FROM 'false'::jsonb
  THEN
    RAISE EXCEPTION 'SPLIT_DELIVERY_NOT_SUPPORTED' USING ERRCODE = '22023';
  END IF;

  v_customer_id := NULLIF(p_payload->>'customerId', '')::uuid;
  v_legacy_project_id := NULLIF(p_payload->>'projectId', '')::uuid;
  v_manufacturing_project_id :=
    NULLIF(p_payload->>'manufacturingProjectId', '')::uuid;
  v_manufacturing_variant_id :=
    NULLIF(p_payload->>'manufacturingVariantId', '')::uuid;
  v_manufacturing_spec_revision_id :=
    NULLIF(p_payload->>'manufacturingSpecRevisionId', '')::uuid;
  v_using_manufacturing := v_manufacturing_project_id IS NOT NULL
    OR v_manufacturing_variant_id IS NOT NULL
    OR v_manufacturing_spec_revision_id IS NOT NULL;
  v_requested_quantity := (p_payload->>'requestedQuantity')::integer;
  v_batch_quantity := (p_payload->>'currentBatchQuantity')::integer;
  v_carton_quantity := CASE
    WHEN NULLIF(p_payload->>'cartonQuantity', '') IS NULL THEN NULL
    ELSE (p_payload->>'cartonQuantity')::integer
  END;
  v_planned_ship_date := CASE
    WHEN NULLIF(p_payload->>'plannedShipDate', '') IS NULL THEN NULL
    ELSE (p_payload->>'plannedShipDate')::date
  END;

  IF v_customer_id IS NULL
    OR (v_using_manufacturing AND (
      v_manufacturing_project_id IS NULL
      OR v_manufacturing_variant_id IS NULL
    ))
    OR (NOT v_using_manufacturing AND v_legacy_project_id IS NULL)
  THEN
    RAISE EXCEPTION 'PRODUCTION_PROJECT_LINK_REQUIRED' USING ERRCODE = '42501';
  END IF;
  IF v_batch_quantity > v_requested_quantity
    OR (v_carton_quantity IS NOT NULL AND v_carton_quantity < 1)
  THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'requestId', p_request_id,
    'actorUserId', auth.uid(),
    'organizationId', v_actor.org_id,
    'payload', p_payload - ARRAY[
      'customerNameSnapshot',
      'projectNameSnapshot',
      'salesOwnerProfileId',
      'projectOwnerProfileId'
    ]
  )::text, 'UTF8')), 'hex');

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-v1-create:' || p_request_id::text, 0)
  );
  SELECT * INTO v_prior
  FROM public.wos_order_create_receipts receipt
  WHERE receipt.request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json ||
      jsonb_build_object('status', 'REPLAYED');
  END IF;

  SELECT * INTO v_customer
  FROM public.cpc_customer_references customer
  WHERE customer.id = v_customer_id
    AND customer.org_id = v_actor.org_id
    AND customer.status IN ('active', 'pending_review')
    AND public.cpc_can_read_customer_reference(
      customer.id, v_actor.org_id
    );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'CUSTOMER_ORGANIZATION_MISMATCH' USING ERRCODE = '42501';
  END IF;

  IF v_using_manufacturing THEN
    SELECT * INTO v_manufacturing_project
    FROM public.wos_manufacturing_projects project
    WHERE project.id = v_manufacturing_project_id
      AND project.organization_id = v_actor.org_id
      AND project.customer_id = v_customer_id
      AND project.status = 'CONFIRMED'
      AND project.archived_at IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'MANUFACTURING_PROJECT_LINK_DENIED' USING ERRCODE = '42501';
    END IF;

    SELECT * INTO v_manufacturing_variant
    FROM public.wos_manufacturing_product_variants variant
    WHERE variant.id = v_manufacturing_variant_id
      AND variant.organization_id = v_actor.org_id
      AND variant.project_id = v_manufacturing_project.id
      AND variant.status = 'CONFIRMED'
      AND variant.archived_at IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'MANUFACTURING_VARIANT_LINK_DENIED' USING ERRCODE = '42501';
    END IF;
    IF btrim(p_payload->>'productName') <> v_manufacturing_variant.product_name THEN
      RAISE EXCEPTION 'MANUFACTURING_VARIANT_SNAPSHOT_MISMATCH'
        USING ERRCODE = '22023';
    END IF;

    v_manufacturing_spec_revision_id := COALESCE(
      v_manufacturing_spec_revision_id,
      v_manufacturing_variant.current_spec_revision_id
    );
    SELECT * INTO v_manufacturing_spec
    FROM public.wos_manufacturing_spec_revisions spec
    WHERE spec.id = v_manufacturing_spec_revision_id
      AND spec.organization_id = v_actor.org_id
      AND spec.project_id = v_manufacturing_project.id
      AND spec.variant_id = v_manufacturing_variant.id
      AND spec.status = 'CONFIRMED';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'MANUFACTURING_SPEC_LINK_DENIED' USING ERRCODE = '42501';
    END IF;

    SELECT * INTO v_project_owner_profile
    FROM public.profiles owner_profile
    WHERE owner_profile.id = v_manufacturing_project.owner_profile_id
      AND owner_profile.org_id = v_actor.org_id
      AND owner_profile.is_active = true
      AND owner_profile.role IN ('admin', 'manager', 'sales');
    IF NOT FOUND THEN
      RAISE EXCEPTION 'INVALID_PROJECT_OWNER' USING ERRCODE = '42501';
    END IF;

    v_project_id := NULL;
    v_project_name := v_manufacturing_project.project_name;
    v_product_name := v_manufacturing_variant.product_name;
    v_project_owner := v_manufacturing_project.owner_profile_id;
  ELSE
    SELECT * INTO v_legacy_project
    FROM public.cpc_projects project
    WHERE project.id = v_legacy_project_id
      AND project.org_id = v_actor.org_id
      AND project.customer_reference_id = v_customer_id
      AND project.status = 'active'
      AND project.archived_at IS NULL
      AND public.cpc_can_read_project(project.id, v_actor.org_id);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'PROJECT_CUSTOMER_MISMATCH' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO v_project_owner_profile
    FROM public.profiles owner_profile
    WHERE owner_profile.id = v_legacy_project.owner_profile_id
      AND owner_profile.org_id = v_actor.org_id
      AND owner_profile.is_active = true
      AND owner_profile.role IN ('admin', 'manager', 'sales');
    IF NOT FOUND THEN
      RAISE EXCEPTION 'INVALID_PROJECT_OWNER' USING ERRCODE = '42501';
    END IF;
    v_project_id := v_legacy_project.id;
    v_project_name := v_legacy_project.title;
    v_product_name := btrim(p_payload->>'productName');
    v_project_owner := v_legacy_project.owner_profile_id;
  END IF;

  PERFORM set_config('wos.v1.create_request_id', p_request_id::text, true);
  PERFORM set_config(
    'wos.v1.create_payload_fingerprint',
    v_fingerprint,
    true
  );

  INSERT INTO public.wos_production_orders (
    organization_id, customer_id, customer_name_snapshot, project_id,
    project_name_snapshot, order_number, product_name, sales_owner_profile_id,
    project_owner_profile_id, priority, is_urgent, version_label,
    workflow_status, requested_quantity, current_batch_quantity,
    planned_ship_date, split_delivery, product_material, surface_treatment,
    pattern_scope, seam_tolerance, position_reference,
    customer_acceptance_standard, packaging_method, carton_quantity,
    label_marking_rule, created_by_profile_id, version,
    manufacturing_project_id, manufacturing_variant_id,
    manufacturing_spec_revision_id, material_notes, film_spec_notes,
    fixture_notes
  ) VALUES (
    v_actor.org_id, v_customer_id,
    v_customer.display_name_snapshot, v_project_id,
    v_project_name,
    btrim(p_payload->>'orderNumber'), v_product_name,
    v_actor.id, v_project_owner, p_payload->>'priority',
    COALESCE((p_payload->>'isUrgent')::boolean, false), 'V1', 'DRAFT',
    v_requested_quantity, v_batch_quantity, v_planned_ship_date,
    COALESCE((p_payload->>'splitDelivery')::boolean, false),
    btrim(p_payload->>'productMaterial'),
    NULLIF(btrim(p_payload->>'surfaceTreatment'), ''),
    NULLIF(btrim(p_payload->>'patternScope'), ''),
    NULLIF(btrim(p_payload->>'seamTolerance'), ''),
    NULLIF(btrim(p_payload->>'positionReference'), ''),
    NULLIF(btrim(p_payload->>'customerAcceptanceStandard'), ''),
    NULLIF(btrim(p_payload->>'packagingMethod'), ''),
    v_carton_quantity,
    NULLIF(btrim(p_payload->>'labelMarkingRule'), ''),
    v_actor.id, 1,
    v_manufacturing_project_id, v_manufacturing_variant_id,
    v_manufacturing_spec_revision_id,
    NULLIF(btrim(p_payload->>'materialNotes'), ''),
    NULLIF(btrim(p_payload->>'filmSpecNotes'), ''),
    NULLIF(btrim(p_payload->>'fixtureNotes'), '')
  ) RETURNING * INTO v_order;

  INSERT INTO public.wos_status_history (
    organization_id, entity_type, entity_id, previous_status, next_status,
    actor_profile_id, actor_role, reason_code, note, metadata
  ) VALUES (
    v_actor.org_id, 'PRODUCTION_ORDER', v_order.id, NULL, 'DRAFT',
    v_actor.id, v_actor.role, 'V1_ORDER_CREATED',
    btrim(p_payload->>'orderNumber'),
    jsonb_build_object(
      'requestId', p_request_id,
      'version', 1,
      'versionLabel', 'V1',
      'manufacturingProjectId', v_manufacturing_project_id,
      'manufacturingVariantId', v_manufacturing_variant_id,
      'manufacturingSpecRevisionId', v_manufacturing_spec_revision_id
    )
  );

  INSERT INTO public.wos_order_create_receipts (
    request_id, organization_id, order_id, actor_profile_id,
    payload_fingerprint, response_json
  ) VALUES (
    p_request_id, v_actor.org_id, v_order.id, v_actor.id,
    v_fingerprint,
    jsonb_build_object(
      'status', 'CREATED',
      'orderId', v_order.id,
      'requestId', p_request_id,
      'version', v_order.version,
      'versionLabel', v_order.version_label,
      'workflowStatus', v_order.workflow_status,
      'manufacturingProjectId', v_order.manufacturing_project_id,
      'manufacturingVariantId', v_order.manufacturing_variant_id,
      'manufacturingSpecRevisionId',
        v_order.manufacturing_spec_revision_id
    )
  );

  RETURN (
    SELECT response_json
    FROM public.wos_order_create_receipts
    WHERE request_id = p_request_id
  );
END;
$create_order$;

REVOKE ALL ON FUNCTION public.wos_create_production_order(uuid, jsonb)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_create_production_order(uuid, jsonb)
  TO authenticated, service_role;

COMMIT;

NOTIFY pgrst, 'reload schema';
