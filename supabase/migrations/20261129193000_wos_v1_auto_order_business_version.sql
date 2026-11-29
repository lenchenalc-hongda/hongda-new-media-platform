-- WOS V1 automatic order identity and business-version management.
-- Forward-only, non-destructive. Production installation requires a separate
-- owner gate and the explicit authorization setting below.
BEGIN;

DO $guard$
BEGIN
  IF current_setting('wos_v1.auto_order_version_migration_authorized', true)
    IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION
      'WOS_AUTO_ORDER_VERSION_MIGRATION_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass('public.wos_production_orders') IS NULL
    OR to_regclass('public.wos_order_create_receipts') IS NULL
    OR to_regclass('public.wos_office_revisions') IS NULL
    OR to_regprocedure(
      'public.wos_create_production_order(uuid,jsonb)'
    ) IS NULL
    OR to_regprocedure(
      'public.wos_office_save_correction(uuid,integer,uuid,jsonb,text)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'WOS_AUTO_ORDER_VERSION_PREREQUISITE_MISSING'
      USING ERRCODE = '23514';
  END IF;
END;
$guard$;

CREATE TABLE public.wos_auto_order_version_migration_snapshots (
  object_name text PRIMARY KEY,
  definition text NOT NULL,
  owner_name text NOT NULL,
  captured_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

REVOKE ALL ON TABLE public.wos_auto_order_version_migration_snapshots
  FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO public.wos_auto_order_version_migration_snapshots(
  object_name, definition, owner_name
)
SELECT
  p.oid::regprocedure::text,
  pg_get_functiondef(p.oid),
  owner.rolname
FROM pg_proc p
JOIN pg_namespace namespace ON namespace.oid = p.pronamespace
JOIN pg_roles owner ON owner.oid = p.proowner
WHERE namespace.nspname = 'public'
  AND p.oid::regprocedure::text IN (
    'wos_create_production_order(uuid,jsonb)',
    'wos_office_save_correction(uuid,integer,uuid,jsonb,text)',
    'wos_office_resubmit_order(uuid,integer,uuid,text)',
    'wos_v1_m2_spec_digest(uuid)'
  );

INSERT INTO public.wos_auto_order_version_migration_snapshots(
  object_name, definition, owner_name
)
VALUES (
  '__migration_guard__',
  'DATA_RETAINING_ROLLBACK_GUARD',
  current_user
);

CREATE OR REPLACE FUNCTION public.wos_v1_generate_production_order_number()
RETURNS text
LANGUAGE sql
VOLATILE
SET search_path = ''
AS $fn$
  SELECT 'WOS-'
    || pg_catalog.to_char(
      pg_catalog.clock_timestamp() AT TIME ZONE 'Asia/Shanghai',
      'YYYYMMDD'
    )
    || '-'
    || pg_catalog.upper(
      pg_catalog.substr(
        pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''),
        1,
        12
      )
    );
$fn$;

REVOKE ALL ON FUNCTION public.wos_v1_generate_production_order_number()
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.wos_v1_order_number_immutable_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $fn$
BEGIN
  IF NEW.order_number IS DISTINCT FROM OLD.order_number THEN
    RAISE EXCEPTION 'ORDER_NUMBER_IMMUTABLE' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$fn$;

REVOKE ALL ON FUNCTION public.wos_v1_order_number_immutable_guard()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS wos_v1_order_number_immutable
  ON public.wos_production_orders;
CREATE TRIGGER wos_v1_order_number_immutable
BEFORE UPDATE OF order_number
ON public.wos_production_orders
FOR EACH ROW
EXECUTE FUNCTION public.wos_v1_order_number_immutable_guard();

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
  v_order_number text;
  v_attempt integer;
  v_constraint text;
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

  IF length(btrim(COALESCE(p_payload->>'productName', '')))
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

  -- The browser value is intentionally excluded from idempotency. Old
  -- clients may still send it during a rolling deployment, but it is ignored.
  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'requestId', p_request_id,
    'actorUserId', auth.uid(),
    'organizationId', v_actor.org_id,
    'payload', p_payload - ARRAY[
      'orderNumber',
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

  FOR v_attempt IN 1..20
  LOOP
    v_order_number := public.wos_v1_generate_production_order_number();
    BEGIN
      INSERT INTO public.wos_production_orders (
        organization_id, customer_id, customer_name_snapshot, project_id,
        project_name_snapshot, order_number, product_name,
        sales_owner_profile_id, project_owner_profile_id, priority,
        is_urgent, version_label, workflow_status, requested_quantity,
        current_batch_quantity, planned_ship_date, split_delivery,
        product_material, surface_treatment, pattern_scope, seam_tolerance,
        position_reference, customer_acceptance_standard, packaging_method,
        carton_quantity, label_marking_rule, created_by_profile_id, version,
        manufacturing_project_id, manufacturing_variant_id,
        manufacturing_spec_revision_id, material_notes, film_spec_notes,
        fixture_notes
      ) VALUES (
        v_actor.org_id, v_customer_id, v_customer.display_name_snapshot,
        v_project_id, v_project_name, v_order_number, v_product_name,
        v_actor.id, v_project_owner, p_payload->>'priority',
        COALESCE((p_payload->>'isUrgent')::boolean, false), 'V1', 'DRAFT',
        v_requested_quantity, v_batch_quantity, v_planned_ship_date, false,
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
      EXIT;
    EXCEPTION WHEN unique_violation THEN
      GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
      IF v_constraint IS NULL
        OR v_constraint NOT LIKE '%organization_id_order_number%'
      THEN
        RAISE;
      END IF;
      IF v_attempt = 20 THEN
        RAISE;
      END IF;
    END;
  END LOOP;

  INSERT INTO public.wos_status_history (
    organization_id, entity_type, entity_id, previous_status, next_status,
    actor_profile_id, actor_role, reason_code, note, metadata
  ) VALUES (
    v_actor.org_id, 'PRODUCTION_ORDER', v_order.id, NULL, 'DRAFT',
    v_actor.id, v_actor.role, 'V1_ORDER_CREATED',
    v_order.order_number,
    jsonb_build_object(
      'requestId', p_request_id,
      'version', 1,
      'versionLabel', 'V1',
      'orderNumberGenerated', true,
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
      'orderNumber', v_order.order_number,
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

CREATE OR REPLACE FUNCTION public.wos_v1_office_current_image_identities(
  p_order_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $fn$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_images jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales')
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_actor.org_id;
  IF NOT FOUND
    OR (v_actor.role = 'sales' AND v_actor.id NOT IN (
      v_order.created_by_profile_id,
      v_order.sales_owner_profile_id
    ))
  THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'imageId', image.id,
    'category', image.category,
    'storagePath', image.storage_path,
    'verifiedSha256', proof.verified_sha256,
    'storageObjectId', proof.storage_object_id,
    'storageObjectVersion', proof.storage_object_version
  ) ORDER BY image.category), '[]'::jsonb)
  INTO v_images
  FROM public.wos_reference_images image
  JOIN public.wos_verified_image_proofs proof
    ON proof.image_id = image.id
    AND proof.organization_id = image.organization_id
    AND proof.order_id = image.entity_id
    AND proof.storage_bucket = image.storage_bucket
    AND proof.storage_path = image.storage_path
  WHERE image.organization_id = v_actor.org_id
    AND image.entity_type = 'PRODUCTION_ORDER'
    AND image.entity_id = p_order_id
    AND image.version_label = v_order.version_label
    AND image.image_status = 'READY'
    AND image.superseded_at IS NULL;

  RETURN jsonb_build_object(
    'orderId', v_order.id,
    'versionLabel', v_order.version_label,
    'images', v_images
  );
END;
$fn$;

REVOKE ALL ON FUNCTION public.wos_v1_office_current_image_identities(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.wos_v1_office_current_image_identities(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_office_save_correction(
  p_order_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_patch jsonb,
  p_reason text,
  p_image_change boolean
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $save_correction$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_prior public.wos_office_revisions%ROWTYPE;
  v_fingerprint text;
  v_key text;
  v_after public.wos_production_orders%ROWTYPE;
  v_response jsonb;
  v_changed boolean := false;
  v_revision_number integer;
  v_next_label text;
  v_product_name text;
  v_product_material text;
  v_requested_quantity integer;
  v_batch_quantity integer;
  v_priority text;
  v_is_urgent boolean;
  v_planned_ship_date date;
  v_surface_treatment text;
  v_pattern_scope text;
  v_seam_tolerance text;
  v_position_reference text;
  v_customer_acceptance_standard text;
  v_material_notes text;
  v_film_spec_notes text;
  v_fixture_notes text;
  v_packaging_method text;
  v_carton_quantity integer;
  v_label_marking_rule text;
  v_allowed_keys constant text[] := ARRAY[
    'productName', 'productMaterial', 'requestedQuantity',
    'currentBatchQuantity', 'priority', 'isUrgent', 'plannedShipDate',
    'surfaceTreatment', 'patternScope', 'seamTolerance',
    'positionReference', 'customerAcceptanceStandard', 'materialNotes',
    'filmSpecNotes', 'fixtureNotes', 'packagingMethod',
    'cartonQuantity', 'labelMarkingRule'
  ];
BEGIN
  IF auth.uid() IS NULL
    OR p_order_id IS NULL
    OR p_request_id IS NULL
    OR p_expected_version IS NULL
    OR p_expected_version < 1
    OR p_patch IS NULL
    OR jsonb_typeof(p_patch) <> 'object'
    OR (p_patch = '{}'::jsonb AND p_image_change IS NOT TRUE)
    OR octet_length(p_patch::text) > 16384
    OR p_reason IS NULL
    OR length(btrim(p_reason)) NOT BETWEEN 10 AND 500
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
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  FOR v_key IN SELECT jsonb_object_keys(p_patch)
  LOOP
    IF NOT (v_key = ANY (v_allowed_keys)) THEN
      RAISE EXCEPTION 'FIELD_NOT_ALLOWED' USING ERRCODE = '42501';
    END IF;
  END LOOP;

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'orderId', p_order_id,
    'expectedVersion', p_expected_version,
    'requestId', p_request_id,
    'action', 'SAVE_CORRECTION',
    'patch', p_patch,
    'imageChanged', COALESCE(p_image_change, false),
    'reason', btrim(p_reason)
  )::text, 'UTF8')), 'hex');

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-v1-order:' || p_order_id::text, 0)
  );
  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (v_actor.role = 'sales' AND v_actor.id NOT IN (
      v_order.created_by_profile_id, v_order.sales_owner_profile_id
    ))
  THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_prior
  FROM public.wos_office_revisions revision
  WHERE revision.request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.order_id <> p_order_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.action <> 'SAVE_CORRECTION'
      OR v_prior.expected_version <> p_expected_version
      OR v_prior.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json ||
      jsonb_build_object('status', 'REPLAYED');
  END IF;

  IF v_order.workflow_status <> 'NEEDS_INFORMATION'
    OR v_order.version <> p_expected_version
    OR NOT EXISTS (
      SELECT 1
      FROM public.wos_blockers blocker
      WHERE blocker.organization_id = v_actor.org_id
        AND blocker.entity_type = 'PRODUCTION_ORDER'
        AND blocker.entity_id = p_order_id
        AND blocker.blocker_code = 'P2_DOCUMENTS_INCOMPLETE'
        AND blocker.blocker_category = 'DOCUMENT'
        AND blocker.status = 'OPEN'
    )
  THEN
    RAISE EXCEPTION 'RETURN_OR_VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;

  v_product_name := CASE WHEN p_patch ? 'productName'
    THEN NULLIF(btrim(p_patch->>'productName'), '') ELSE v_order.product_name END;
  v_product_material := CASE WHEN p_patch ? 'productMaterial'
    THEN NULLIF(btrim(p_patch->>'productMaterial'), '') ELSE v_order.product_material END;
  v_requested_quantity := CASE WHEN p_patch ? 'requestedQuantity'
    THEN (p_patch->>'requestedQuantity')::integer ELSE v_order.requested_quantity END;
  v_batch_quantity := CASE WHEN p_patch ? 'currentBatchQuantity'
    THEN (p_patch->>'currentBatchQuantity')::integer ELSE v_order.current_batch_quantity END;
  v_priority := CASE WHEN p_patch ? 'priority'
    THEN p_patch->>'priority' ELSE v_order.priority END;
  v_is_urgent := CASE WHEN p_patch ? 'isUrgent'
    THEN (p_patch->>'isUrgent')::boolean ELSE v_order.is_urgent END;
  v_planned_ship_date := CASE WHEN p_patch ? 'plannedShipDate'
    THEN NULLIF(btrim(p_patch->>'plannedShipDate'), '')::date
    ELSE v_order.planned_ship_date END;
  v_surface_treatment := CASE WHEN p_patch ? 'surfaceTreatment'
    THEN NULLIF(btrim(p_patch->>'surfaceTreatment'), '')
    ELSE v_order.surface_treatment END;
  v_pattern_scope := CASE WHEN p_patch ? 'patternScope'
    THEN NULLIF(btrim(p_patch->>'patternScope'), '')
    ELSE v_order.pattern_scope END;
  v_seam_tolerance := CASE WHEN p_patch ? 'seamTolerance'
    THEN NULLIF(btrim(p_patch->>'seamTolerance'), '')
    ELSE v_order.seam_tolerance END;
  v_position_reference := CASE WHEN p_patch ? 'positionReference'
    THEN NULLIF(btrim(p_patch->>'positionReference'), '')
    ELSE v_order.position_reference END;
  v_customer_acceptance_standard := CASE
    WHEN p_patch ? 'customerAcceptanceStandard'
      THEN NULLIF(btrim(p_patch->>'customerAcceptanceStandard'), '')
    ELSE v_order.customer_acceptance_standard END;
  v_material_notes := CASE WHEN p_patch ? 'materialNotes'
    THEN NULLIF(btrim(p_patch->>'materialNotes'), '')
    ELSE v_order.material_notes END;
  v_film_spec_notes := CASE WHEN p_patch ? 'filmSpecNotes'
    THEN NULLIF(btrim(p_patch->>'filmSpecNotes'), '')
    ELSE v_order.film_spec_notes END;
  v_fixture_notes := CASE WHEN p_patch ? 'fixtureNotes'
    THEN NULLIF(btrim(p_patch->>'fixtureNotes'), '')
    ELSE v_order.fixture_notes END;
  v_packaging_method := CASE WHEN p_patch ? 'packagingMethod'
    THEN NULLIF(btrim(p_patch->>'packagingMethod'), '')
    ELSE v_order.packaging_method END;
  v_carton_quantity := CASE WHEN p_patch ? 'cartonQuantity'
    THEN NULLIF(btrim(p_patch->>'cartonQuantity'), '')::integer
    ELSE v_order.carton_quantity END;
  v_label_marking_rule := CASE WHEN p_patch ? 'labelMarkingRule'
    THEN NULLIF(btrim(p_patch->>'labelMarkingRule'), '')
    ELSE v_order.label_marking_rule END;

  IF v_product_name IS NULL OR v_product_material IS NULL
    OR v_requested_quantity IS NULL OR v_requested_quantity < 1
    OR v_batch_quantity IS NULL OR v_batch_quantity < 1
    OR v_batch_quantity > v_requested_quantity
    OR v_priority NOT IN ('LOW', 'MEDIUM', 'HIGH', 'CRITICAL')
    OR (v_carton_quantity IS NOT NULL AND v_carton_quantity < 1)
  THEN
    RAISE EXCEPTION 'INVALID_CORRECTION' USING ERRCODE = '22023';
  END IF;

  v_changed := p_image_change IS TRUE
    OR v_product_name IS DISTINCT FROM v_order.product_name
    OR v_product_material IS DISTINCT FROM v_order.product_material
    OR v_requested_quantity IS DISTINCT FROM v_order.requested_quantity
    OR v_batch_quantity IS DISTINCT FROM v_order.current_batch_quantity
    OR v_priority IS DISTINCT FROM v_order.priority
    OR v_is_urgent IS DISTINCT FROM v_order.is_urgent
    OR v_planned_ship_date IS DISTINCT FROM v_order.planned_ship_date
    OR v_surface_treatment IS DISTINCT FROM v_order.surface_treatment
    OR v_pattern_scope IS DISTINCT FROM v_order.pattern_scope
    OR v_seam_tolerance IS DISTINCT FROM v_order.seam_tolerance
    OR v_position_reference IS DISTINCT FROM v_order.position_reference
    OR v_customer_acceptance_standard
      IS DISTINCT FROM v_order.customer_acceptance_standard
    OR v_material_notes IS DISTINCT FROM v_order.material_notes
    OR v_film_spec_notes IS DISTINCT FROM v_order.film_spec_notes
    OR v_fixture_notes IS DISTINCT FROM v_order.fixture_notes
    OR v_packaging_method IS DISTINCT FROM v_order.packaging_method
    OR v_carton_quantity IS DISTINCT FROM v_order.carton_quantity
    OR v_label_marking_rule IS DISTINCT FROM v_order.label_marking_rule;

  IF NOT v_changed THEN
    RETURN jsonb_build_object(
      'status', 'NO_CHANGE',
      'orderId', p_order_id,
      'requestId', p_request_id,
      'version', v_order.version,
      'versionLabel', v_order.version_label,
      'workflowStatus', v_order.workflow_status,
      'fieldsChanged', false,
      'imageChanged', false,
      'canStart', false
    );
  END IF;

  IF v_order.version_label !~ '^V[1-9][0-9]{0,20}$' THEN
    RAISE EXCEPTION 'UNSUPPORTED_BUSINESS_VERSION'
      USING ERRCODE = '23514';
  END IF;
  v_revision_number := substring(v_order.version_label FROM 2)::integer + 1;
  v_next_label := 'V' || v_revision_number::text;

  UPDATE public.wos_production_orders
  SET product_name = v_product_name,
      product_material = v_product_material,
      requested_quantity = v_requested_quantity,
      current_batch_quantity = v_batch_quantity,
      priority = v_priority,
      is_urgent = v_is_urgent,
      planned_ship_date = v_planned_ship_date,
      surface_treatment = v_surface_treatment,
      pattern_scope = v_pattern_scope,
      seam_tolerance = v_seam_tolerance,
      position_reference = v_position_reference,
      customer_acceptance_standard = v_customer_acceptance_standard,
      material_notes = v_material_notes,
      film_spec_notes = v_film_spec_notes,
      fixture_notes = v_fixture_notes,
      packaging_method = v_packaging_method,
      carton_quantity = v_carton_quantity,
      label_marking_rule = v_label_marking_rule,
      version_label = v_next_label,
      version = version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_order_id
    AND organization_id = v_actor.org_id
    AND version = p_expected_version
    AND workflow_status = 'NEEDS_INFORMATION'
  RETURNING * INTO v_after;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;

  UPDATE public.wos_reference_images
  SET image_status = 'SUPERSEDED',
      superseded_at = clock_timestamp()
  WHERE organization_id = v_actor.org_id
    AND entity_type = 'PRODUCTION_ORDER'
    AND entity_id = p_order_id
    AND version_label = v_order.version_label
    AND image_status = 'READY'
    AND superseded_at IS NULL;

  v_response := jsonb_build_object(
    'status', 'SAVED',
    'orderId', p_order_id,
    'requestId', p_request_id,
    'version', v_after.version,
    'versionLabel', v_after.version_label,
    'workflowStatus', v_after.workflow_status,
    'fieldsChanged', jsonb_strip_nulls(p_patch) <> '{}'::jsonb,
    'imageChanged', COALESCE(p_image_change, false),
    'canStart', false
  );

  INSERT INTO public.wos_office_revisions (
    request_id, organization_id, order_id, actor_profile_id, action,
    expected_version, new_version, payload_fingerprint, reason, patch,
    before_snapshot, after_snapshot, response_json
  ) VALUES (
    p_request_id, v_actor.org_id, p_order_id, v_actor.id,
    'SAVE_CORRECTION', p_expected_version, v_after.version,
    v_fingerprint, btrim(p_reason), p_patch,
    jsonb_build_object(
      'version', v_order.version,
      'versionLabel', v_order.version_label,
      'workflowStatus', v_order.workflow_status,
      'snapshot', to_jsonb(v_order)
    ),
    jsonb_build_object(
      'version', v_after.version,
      'versionLabel', v_after.version_label,
      'workflowStatus', v_after.workflow_status,
      'snapshot', to_jsonb(v_after)
    ),
    v_response
  );

  INSERT INTO public.wos_status_history (
    organization_id, entity_type, entity_id, previous_status, next_status,
    actor_profile_id, actor_role, reason_code, note, metadata
  ) VALUES (
    v_actor.org_id, 'PRODUCTION_ORDER', p_order_id,
    v_order.workflow_status, v_after.workflow_status,
    v_actor.id, v_actor.role, 'P2_OFFICE_SAVE_CORRECTION',
    btrim(p_reason),
    jsonb_build_object(
      'requestId', p_request_id,
      'expectedVersion', p_expected_version,
      'newVersion', v_after.version,
      'previousVersionLabel', v_order.version_label,
      'newVersionLabel', v_after.version_label,
      'imageChanged', COALESCE(p_image_change, false)
    )
  );
  RETURN v_response;
END;
$save_correction$;

CREATE OR REPLACE FUNCTION public.wos_office_save_correction(
  p_order_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_patch jsonb,
  p_reason text
) RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $compat$
  SELECT public.wos_office_save_correction(
    p_order_id, p_expected_version, p_request_id, p_patch, p_reason, false
  );
$compat$;

REVOKE ALL ON FUNCTION public.wos_office_save_correction(
  uuid,integer,uuid,jsonb,text,boolean
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_office_save_correction(
  uuid,integer,uuid,jsonb,text,boolean
) TO authenticated;
REVOKE ALL ON FUNCTION public.wos_office_save_correction(
  uuid,integer,uuid,jsonb,text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_office_save_correction(
  uuid,integer,uuid,jsonb,text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_office_resubmit_order(
  p_order_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $resubmit$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_prior public.wos_office_revisions%ROWTYPE;
  v_fingerprint text;
  v_after public.wos_production_orders%ROWTYPE;
  v_response jsonb;
  v_baseline_id uuid;
BEGIN
  IF auth.uid() IS NULL
    OR p_order_id IS NULL
    OR p_request_id IS NULL
    OR p_expected_version IS NULL
    OR p_expected_version < 1
    OR p_reason IS NULL
    OR length(btrim(p_reason)) NOT BETWEEN 10 AND 500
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
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'orderId', p_order_id,
    'expectedVersion', p_expected_version,
    'requestId', p_request_id,
    'action', 'RESUBMIT_CORRECTION',
    'reason', btrim(p_reason)
  )::text, 'UTF8')), 'hex');

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-v1-order:' || p_order_id::text, 0)
  );
  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (v_actor.role = 'sales' AND v_actor.id NOT IN (
      v_order.created_by_profile_id, v_order.sales_owner_profile_id
    ))
  THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_prior
  FROM public.wos_office_revisions revision
  WHERE revision.request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.order_id <> p_order_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.action <> 'RESUBMIT_CORRECTION'
      OR v_prior.expected_version <> p_expected_version
      OR v_prior.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json ||
      jsonb_build_object('status', 'REPLAYED');
  END IF;

  IF v_order.workflow_status <> 'NEEDS_INFORMATION'
    OR v_order.version <> p_expected_version
    OR NOT EXISTS (
      SELECT 1
      FROM public.wos_blockers blocker
      WHERE blocker.organization_id = v_actor.org_id
        AND blocker.entity_type = 'PRODUCTION_ORDER'
        AND blocker.entity_id = p_order_id
        AND blocker.blocker_code = 'P2_DOCUMENTS_INCOMPLETE'
        AND blocker.blocker_category = 'DOCUMENT'
        AND blocker.status = 'OPEN'
    )
  THEN
    RAISE EXCEPTION 'RETURN_OR_VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;

  PERFORM public.wos_v1_assert_current_image_set(
    p_order_id,
    v_actor.org_id,
    v_order.version_label
  );

  UPDATE public.wos_production_orders
  SET workflow_status = 'WORKSHOP_REVIEW',
      version = version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_order_id
    AND organization_id = v_actor.org_id
    AND version = p_expected_version
    AND workflow_status = 'NEEDS_INFORMATION'
  RETURNING * INTO v_after;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;

  UPDATE public.wos_visual_baselines
  SET status = 'SUPERSEDED',
      superseded_at = clock_timestamp()
  WHERE organization_id = v_actor.org_id
    AND entity_type = 'PRODUCTION_ORDER'
    AND entity_id = p_order_id
    AND status = 'CURRENT'
    AND superseded_at IS NULL;

  v_baseline_id := gen_random_uuid();
  INSERT INTO public.wos_visual_baselines (
    id, organization_id, entity_type, entity_id,
    version_label, status
  ) VALUES (
    v_baseline_id, v_actor.org_id, 'PRODUCTION_ORDER', p_order_id,
    v_after.version_label, 'CURRENT'
  );
  INSERT INTO public.wos_visual_baseline_items (
    baseline_id, reference_image_id, display_order, is_required
  )
  SELECT
    v_baseline_id,
    image.id,
    row_number() OVER (ORDER BY image.category)::integer,
    true
  FROM public.wos_reference_images image
  WHERE image.organization_id = v_actor.org_id
    AND image.entity_type = 'PRODUCTION_ORDER'
    AND image.entity_id = p_order_id
    AND image.version_label = v_after.version_label
    AND image.image_status = 'READY'
    AND image.superseded_at IS NULL;

  v_response := jsonb_build_object(
    'status', 'RESUBMITTED',
    'orderId', p_order_id,
    'requestId', p_request_id,
    'version', v_after.version,
    'versionLabel', v_after.version_label,
    'workflowStatus', v_after.workflow_status,
    'canStart', false
  );

  INSERT INTO public.wos_office_revisions (
    request_id, organization_id, order_id, actor_profile_id, action,
    expected_version, new_version, payload_fingerprint, reason, patch,
    before_snapshot, after_snapshot, response_json
  ) VALUES (
    p_request_id, v_actor.org_id, p_order_id, v_actor.id,
    'RESUBMIT_CORRECTION', p_expected_version, v_after.version,
    v_fingerprint, btrim(p_reason), '{}'::jsonb,
    jsonb_build_object(
      'version', v_order.version,
      'versionLabel', v_order.version_label,
      'workflowStatus', v_order.workflow_status,
      'snapshot', to_jsonb(v_order)
    ),
    jsonb_build_object(
      'version', v_after.version,
      'versionLabel', v_after.version_label,
      'workflowStatus', v_after.workflow_status,
      'snapshot', to_jsonb(v_after)
    ),
    v_response
  );

  INSERT INTO public.wos_status_history (
    organization_id, entity_type, entity_id, previous_status, next_status,
    actor_profile_id, actor_role, reason_code, note, metadata
  ) VALUES (
    v_actor.org_id, 'PRODUCTION_ORDER', p_order_id,
    v_order.workflow_status, v_after.workflow_status,
    v_actor.id, v_actor.role, 'P2_OFFICE_RESUBMIT_CORRECTION',
    btrim(p_reason),
    jsonb_build_object(
      'requestId', p_request_id,
      'expectedVersion', p_expected_version,
      'newVersion', v_after.version,
      'versionLabel', v_after.version_label
    )
  );
  RETURN v_response;
END;
$resubmit$;

REVOKE ALL ON FUNCTION public.wos_office_resubmit_order(
  uuid,integer,uuid,text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_office_resubmit_order(
  uuid,integer,uuid,text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_m2_spec_digest(p_order_id uuid)
RETURNS text
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
STABLE
AS $fn$
  SELECT pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
    pg_catalog.jsonb_build_object(
      'orderId', o.id,
      'orgId', o.organization_id,
      'label', o.version_label,
      'customerId', o.customer_id,
      'customer', o.customer_name_snapshot,
      'projectName', o.project_name_snapshot,
      'manufacturingProjectId', o.manufacturing_project_id,
      'manufacturingVariantId', o.manufacturing_variant_id,
      'manufacturingSpecRevisionId', o.manufacturing_spec_revision_id,
      'product', o.product_name,
      'priority', o.priority,
      'urgent', o.is_urgent,
      'productMaterial', o.product_material,
      'surface', o.surface_treatment,
      'pattern', o.pattern_scope,
      'seam', o.seam_tolerance,
      'position', o.position_reference,
      'acceptance', o.customer_acceptance_standard,
      'packaging', o.packaging_method,
      'cartonQty', o.carton_quantity,
      'labelRule', o.label_marking_rule,
      'materialNotes', o.material_notes,
      'filmSpecNotes', o.film_spec_notes,
      'fixtureNotes', o.fixture_notes,
      'quantity', o.requested_quantity,
      'batchQty', o.current_batch_quantity,
      'plannedShipDate', o.planned_ship_date,
      'currentImages', COALESCE(b.image_proof_set, '[]'::jsonb)
    )::text,
    'UTF8'
  )), 'hex')
  FROM public.wos_production_orders o
  LEFT JOIN LATERAL (
    SELECT pg_catalog.jsonb_agg(
      pg_catalog.jsonb_build_object(
        'id', image.id,
        'category', image.category,
        'version', image.version_label,
        'bucket', image.storage_bucket,
        'path', image.storage_path,
        'proofSha', proof.verified_sha256,
        'objectId', proof.storage_object_id,
        'objectVersion', proof.storage_object_version
      )
      ORDER BY image.category, image.id
    ) AS image_proof_set
    FROM public.wos_visual_baselines baseline
    JOIN public.wos_visual_baseline_items item
      ON item.baseline_id = baseline.id
    JOIN public.wos_reference_images image
      ON image.id = item.reference_image_id
    LEFT JOIN public.wos_verified_image_proofs proof
      ON proof.image_id = image.id
      AND proof.organization_id = o.organization_id
      AND proof.order_id = o.id
      AND proof.storage_bucket = image.storage_bucket
      AND proof.storage_path = image.storage_path
    WHERE baseline.organization_id = o.organization_id
      AND baseline.entity_type = 'PRODUCTION_ORDER'
      AND baseline.entity_id = o.id
      AND baseline.status = 'CURRENT'
  ) b ON true
  WHERE o.id = p_order_id;
$fn$;

REVOKE ALL ON FUNCTION public.wos_v1_m2_spec_digest(uuid)
  FROM PUBLIC, anon, authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
