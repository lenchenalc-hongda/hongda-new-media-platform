BEGIN;

DO $guard$
BEGIN
  IF current_setting(
    'wos_v1.incoming_material_migration_authorized',
    true
  ) IS DISTINCT FROM 'YES' THEN
    RAISE EXCEPTION 'WOS_INCOMING_MATERIAL_MIGRATION_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;
  IF to_regclass('public.wos_production_orders') IS NULL
    OR to_regclass('public.wos_manufacturing_spec_revisions') IS NULL
    OR to_regprocedure('public.wos_create_production_order(uuid,jsonb)') IS NULL
    OR to_regprocedure(
      'public.wos_office_save_correction(uuid,integer,uuid,jsonb,text,boolean)'
    ) IS NULL
    OR to_regprocedure(
      'public.wos_v1_manufacturing_spec_save(uuid,integer,boolean,text,text,text,text,text,text,text,integer,text,text,text,text,text,uuid)'
    ) IS NULL
    OR to_regprocedure('public.wos_v1_m2_spec_digest(uuid)') IS NULL
  THEN
    RAISE EXCEPTION 'WOS_INCOMING_MATERIAL_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'wos_production_orders'
      AND column_name = 'incoming_material_quantity'
  ) THEN
    RAISE EXCEPTION 'WOS_INCOMING_MATERIAL_ALREADY_INSTALLED'
      USING ERRCODE = '55000';
  END IF;
  IF has_table_privilege(
      'authenticated',
      'public.wos_production_orders',
      'INSERT'
    )
    OR has_table_privilege(
      'anon',
      'public.wos_production_orders',
      'INSERT'
    )
    OR EXISTS (
      SELECT 1
      FROM pg_catalog.pg_policies policy
      WHERE policy.schemaname = 'public'
        AND policy.tablename = 'wos_production_orders'
        AND policy.policyname = 'wos_production_orders_insert_draft_same_org'
    )
  THEN
    RAISE EXCEPTION 'WOS_PRODUCTION_ORDER_DIRECT_WRITE_NOT_CONTAINED'
      USING ERRCODE = '42501';
  END IF;
END;
$guard$;

-- Image rows are evidence, not browser-maintained metadata. Every image must be
-- registered through a reviewed proof/service path.
DROP POLICY IF EXISTS wos_reference_images_insert_same_org
  ON public.wos_reference_images;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE
  ON public.wos_reference_images
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.wos_reference_images TO authenticated;

DO $image_write_containment$
BEGIN
  IF pg_catalog.has_table_privilege(
      'authenticated', 'public.wos_reference_images', 'INSERT'
    )
    OR pg_catalog.has_table_privilege(
      'authenticated', 'public.wos_reference_images', 'UPDATE'
    )
    OR pg_catalog.has_table_privilege(
      'authenticated', 'public.wos_reference_images', 'DELETE'
    )
    OR pg_catalog.has_table_privilege(
      'authenticated', 'public.wos_reference_images', 'TRUNCATE'
    )
  THEN
    RAISE EXCEPTION 'WOS_REFERENCE_IMAGE_DIRECT_WRITE_NOT_CONTAINED'
      USING ERRCODE = '42501';
  END IF;
END;
$image_write_containment$;

ALTER TABLE public.wos_production_orders
  ADD COLUMN incoming_material_quantity integer;
ALTER TABLE public.wos_production_orders
  ADD COLUMN incoming_material_arrival_date date,
  ADD COLUMN incoming_material_arrival_status text,
  ADD COLUMN film_quantity numeric(12,3),
  ADD COLUMN film_quantity_unit text,
  ADD COLUMN film_arrival_date date,
  ADD COLUMN film_arrival_status text,
  ADD COLUMN fixture_arrival_status text,
  ADD COLUMN fixture_expected_date date,
  ADD COLUMN roller_required boolean NOT NULL DEFAULT false,
  ADD COLUMN roller_arrival_status text,
  ADD COLUMN roller_expected_date date;

ALTER TABLE public.wos_production_orders
  ADD CONSTRAINT wos_production_orders_incoming_material_quantity_check
  CHECK (
    incoming_material_quantity IS NULL
    OR incoming_material_quantity >= 0
  );
ALTER TABLE public.wos_production_orders
  ADD CONSTRAINT wos_production_orders_material_arrival_check
  CHECK (
    (incoming_material_arrival_status IS NULL
      AND incoming_material_arrival_date IS NULL)
    OR (incoming_material_arrival_status IN ('EXPECTED', 'ARRIVED')
      AND incoming_material_arrival_date IS NOT NULL)
  ),
  ADD CONSTRAINT wos_production_orders_film_arrival_check
  CHECK (
    (film_quantity IS NULL
      AND film_quantity_unit IS NULL
      AND film_arrival_date IS NULL
      AND film_arrival_status IS NULL)
    OR (film_quantity > 0
      AND film_quantity_unit IN ('METER', 'SQUARE_METER', 'SHEET', 'ROLL')
      AND film_arrival_date IS NOT NULL
      AND film_arrival_status IN ('EXPECTED', 'ARRIVED'))
  ),
  ADD CONSTRAINT wos_production_orders_fixture_arrival_check
  CHECK (
    fixture_arrival_status IS NULL
    OR (fixture_arrival_status = 'ARRIVED'
      AND fixture_expected_date IS NULL)
    OR (fixture_arrival_status = 'EXPECTED'
      AND fixture_expected_date IS NOT NULL)
  ),
  ADD CONSTRAINT wos_production_orders_roller_arrival_check
  CHECK (
    (roller_required = false
      AND roller_arrival_status IS NULL
      AND roller_expected_date IS NULL)
    OR (roller_required = true
      AND roller_arrival_status = 'ARRIVED'
      AND roller_expected_date IS NULL)
    OR (roller_required = true
      AND roller_arrival_status = 'EXPECTED'
      AND roller_expected_date IS NOT NULL)
  );

CREATE TABLE public.wos_production_order_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  version_label text NOT NULL CHECK (version_label ~ '^V[1-9][0-9]{0,20}$'),
  batch_number integer NOT NULL CHECK (batch_number BETWEEN 1 AND 20),
  batch_quantity integer NOT NULL CHECK (batch_quantity > 0),
  planned_ship_date date NOT NULL,
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  request_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (order_id, version_label, batch_number)
);

CREATE INDEX wos_production_order_batches_current_idx
  ON public.wos_production_order_batches (
    organization_id, order_id, version_label, batch_number
  );

ALTER TABLE public.wos_production_order_batches ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.wos_production_order_batches
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.wos_production_order_batches TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_order_batch_readable(
  p_organization_id uuid,
  p_order_id uuid
) RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
STABLE
AS $batch_readable$
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles profile
    JOIN public.wos_production_orders production_order
      ON production_order.id = p_order_id
      AND production_order.organization_id = p_organization_id
    WHERE profile.user_id = auth.uid()
      AND profile.is_active = true
      AND profile.org_id = p_organization_id
      AND profile.role IN ('admin', 'manager', 'sales', 'operator')
      AND (
        profile.role <> 'sales'
        OR profile.id IN (
          production_order.created_by_profile_id,
          production_order.sales_owner_profile_id
        )
      )
  );
$batch_readable$;

REVOKE ALL ON FUNCTION public.wos_v1_order_batch_readable(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_order_batch_readable(uuid, uuid)
  TO authenticated;

CREATE POLICY wos_production_order_batches_select_same_org
  ON public.wos_production_order_batches FOR SELECT TO authenticated
  USING (
    public.wos_v1_order_batch_readable(
      wos_production_order_batches.organization_id,
      wos_production_order_batches.order_id
    )
  );

CREATE OR REPLACE FUNCTION public.wos_v1_reject_batch_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $reject_batch_mutation$
BEGIN
  RAISE EXCEPTION 'WOS_PRODUCTION_BATCH_IMMUTABLE'
    USING ERRCODE = '42501';
END;
$reject_batch_mutation$;

REVOKE ALL ON FUNCTION public.wos_v1_reject_batch_mutation()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER wos_production_order_batches_no_update
BEFORE UPDATE OR DELETE ON public.wos_production_order_batches
FOR EACH ROW EXECUTE FUNCTION public.wos_v1_reject_batch_mutation();

CREATE OR REPLACE FUNCTION public.wos_v1_normalize_delivery_batches(
  p_requested_quantity integer,
  p_split_delivery boolean,
  p_planned_ship_date date,
  p_follow_up_batches jsonb
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $normalize_delivery$
DECLARE
  v_follow_count integer;
  v_follow_total integer := 0;
  v_first_quantity integer;
  v_previous_date date;
  v_batch jsonb;
  v_quantity integer;
  v_date date;
  v_batches jsonb := '[]'::jsonb;
  v_index integer := 0;
BEGIN
  IF p_requested_quantity IS NULL OR p_requested_quantity < 1
    OR p_planned_ship_date IS NULL THEN
    RAISE EXCEPTION 'DELIVERY_PLAN_INVALID' USING ERRCODE = '22023';
  END IF;
  IF p_follow_up_batches IS NULL THEN
    p_follow_up_batches := '[]'::jsonb;
  END IF;
  IF jsonb_typeof(p_follow_up_batches) <> 'array' THEN
    RAISE EXCEPTION 'DELIVERY_PLAN_INVALID' USING ERRCODE = '22023';
  END IF;
  v_follow_count := jsonb_array_length(p_follow_up_batches);
  IF (p_split_delivery = false AND v_follow_count <> 0)
    OR (p_split_delivery = true AND v_follow_count NOT BETWEEN 1 AND 19)
  THEN
    RAISE EXCEPTION 'DELIVERY_PLAN_INVALID' USING ERRCODE = '22023';
  END IF;
  v_previous_date := p_planned_ship_date;
  FOR v_batch IN SELECT value FROM jsonb_array_elements(p_follow_up_batches)
  LOOP
    IF jsonb_typeof(v_batch) <> 'object'
      OR jsonb_typeof(v_batch->'quantity') <> 'number'
      OR jsonb_typeof(v_batch->'plannedShipDate') <> 'string'
    THEN
      RAISE EXCEPTION 'DELIVERY_PLAN_INVALID' USING ERRCODE = '22023';
    END IF;
    v_quantity := (v_batch->>'quantity')::integer;
    v_date := (v_batch->>'plannedShipDate')::date;
    IF v_quantity < 1 OR v_date < v_previous_date THEN
      RAISE EXCEPTION 'DELIVERY_PLAN_INVALID' USING ERRCODE = '22023';
    END IF;
    v_follow_total := v_follow_total + v_quantity;
    IF v_follow_total >= p_requested_quantity THEN
      RAISE EXCEPTION 'DELIVERY_PLAN_INVALID' USING ERRCODE = '22023';
    END IF;
    v_index := v_index + 1;
    v_batches := v_batches || jsonb_build_array(jsonb_build_object(
      'batchNumber', v_index + 1,
      'quantity', v_quantity,
      'plannedShipDate', v_date,
      'firstBatch', false
    ));
    v_previous_date := v_date;
  END LOOP;
  v_first_quantity := p_requested_quantity - v_follow_total;
  IF v_first_quantity < 1 THEN
    RAISE EXCEPTION 'DELIVERY_PLAN_INVALID' USING ERRCODE = '22023';
  END IF;
  RETURN jsonb_build_array(jsonb_build_object(
    'batchNumber', 1,
    'quantity', v_first_quantity,
    'plannedShipDate', p_planned_ship_date,
    'firstBatch', true
  )) || v_batches;
END;
$normalize_delivery$;

REVOKE ALL ON FUNCTION public.wos_v1_normalize_delivery_batches(
  integer, boolean, date, jsonb
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_write_delivery_batches(
  p_organization_id uuid,
  p_order_id uuid,
  p_version_label text,
  p_request_id uuid,
  p_actor_profile_id uuid,
  p_batches jsonb
) RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $write_delivery$
  INSERT INTO public.wos_production_order_batches (
    organization_id, order_id, version_label, batch_number,
    batch_quantity, planned_ship_date, created_by_profile_id, request_id
  )
  SELECT
    p_organization_id,
    p_order_id,
    p_version_label,
    (batch->>'batchNumber')::integer,
    (batch->>'quantity')::integer,
    (batch->>'plannedShipDate')::date,
    p_actor_profile_id,
    p_request_id
  FROM jsonb_array_elements(p_batches) AS batch;
$write_delivery$;

REVOKE ALL ON FUNCTION public.wos_v1_write_delivery_batches(
  uuid, uuid, text, uuid, uuid, jsonb
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_delivery_batches_json(
  p_organization_id uuid,
  p_order_id uuid,
  p_version_label text
) RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
STABLE
AS $delivery_batches_json$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', batch.id,
    'batchNumber', batch.batch_number,
    'quantity', batch.batch_quantity,
    'plannedShipDate', batch.planned_ship_date,
    'firstBatch', batch.batch_number = 1
  ) ORDER BY batch.batch_number), '[]'::jsonb)
  FROM public.wos_production_order_batches batch
  WHERE batch.organization_id = p_organization_id
    AND batch.order_id = p_order_id
    AND batch.version_label = p_version_label;
$delivery_batches_json$;

REVOKE ALL ON FUNCTION public.wos_v1_delivery_batches_json(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;

CREATE TABLE public.wos_incoming_material_create_staging (
  request_id uuid PRIMARY KEY,
  incoming_material_quantity integer NOT NULL
    CHECK (incoming_material_quantity >= 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE public.wos_incoming_material_create_staging ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.wos_incoming_material_create_staging
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_validate_new_order_quantities()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $validate_new_order_quantities$
DECLARE
  v_request_id text;
  v_incoming integer;
BEGIN
  IF NEW.incoming_material_quantity IS NULL THEN
    v_request_id := current_setting(
      'wos_v1.incoming_material_create_request_id',
      true
    );
    IF v_request_id IS NOT NULL AND v_request_id <> '' THEN
      SELECT staging.incoming_material_quantity
      INTO v_incoming
      FROM public.wos_incoming_material_create_staging staging
      WHERE staging.request_id::text = v_request_id;
    END IF;
    IF v_incoming IS NULL THEN
      RAISE EXCEPTION 'INCOMING_MATERIAL_QUANTITY_REQUIRED'
        USING ERRCODE = '23514';
    END IF;
    NEW.incoming_material_quantity := v_incoming;
  END IF;
  IF NEW.current_batch_quantity <> NEW.requested_quantity THEN
    RAISE EXCEPTION 'SINGLE_BATCH_MUST_EQUAL_ORDER_QUANTITY'
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$validate_new_order_quantities$;

REVOKE ALL ON FUNCTION public.wos_v1_validate_new_order_quantities()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER wos_v1_new_order_quantities_guard
BEFORE INSERT ON public.wos_production_orders
FOR EACH ROW
EXECUTE FUNCTION public.wos_v1_validate_new_order_quantities();

CREATE TABLE public.wos_incoming_material_migration_snapshots (
  migration_id text NOT NULL,
  function_identity text NOT NULL,
  function_definition text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (migration_id, function_identity)
);

INSERT INTO public.wos_incoming_material_migration_snapshots (
  migration_id, function_identity, function_definition
)
SELECT
  '20261129200000_wos_v1_incoming_material_and_spec_ux',
  signature,
  pg_get_functiondef(to_regprocedure(signature))
FROM unnest(ARRAY[
  'public.wos_create_production_order(uuid,jsonb)',
  'public.wos_office_save_correction(uuid,integer,uuid,jsonb,text,boolean)',
  'public.wos_office_save_correction(uuid,integer,uuid,jsonb,text)',
  'public.wos_v1_manufacturing_spec_save(uuid,integer,boolean,text,text,text,text,text,text,text,integer,text,text,text,text,text,uuid)',
  'public.wos_v1_m2_spec_digest(uuid)',
  'public.wos_v1_manufacturing_order_list(uuid,uuid,text,text,date,date,text,integer,integer)',
  'public.wos_v1_manufacturing_order_get(uuid)',
  'public.wos_v1_manufacturing_project_get(uuid)'
]) AS functions(signature);

ALTER TABLE public.wos_incoming_material_migration_snapshots
  ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.wos_incoming_material_migration_snapshots
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.wos_incoming_material_migration_snapshots
  TO service_role;

CREATE TABLE public.wos_office_no_change_receipts (
  request_id uuid PRIMARY KEY,
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  expected_version integer NOT NULL CHECK (expected_version > 0),
  payload_fingerprint text NOT NULL
    CHECK (payload_fingerprint ~ '^[a-f0-9]{64}$'),
  reason text NOT NULL,
  patch jsonb NOT NULL,
  response_json jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE public.wos_office_no_change_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.wos_office_no_change_receipts
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.wos_office_no_change_receipts
  TO service_role;

ALTER FUNCTION public.wos_create_production_order(uuid,jsonb)
  RENAME TO wos_create_production_order_pre_incoming;

REVOKE ALL ON FUNCTION public.wos_create_production_order_pre_incoming(uuid,jsonb)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_create_production_order(
  p_request_id uuid,
  p_payload jsonb
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $create_incoming$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_prior public.wos_order_create_receipts%ROWTYPE;
  v_payload jsonb;
  v_incoming integer;
  v_requested integer;
  v_batch integer;
  v_split_delivery boolean;
  v_follow_up_batches jsonb;
  v_delivery_batches jsonb;
  v_first_batch_quantity integer;
  v_incoming_arrival_date date;
  v_incoming_arrival_status text;
  v_film_quantity numeric(12,3);
  v_film_quantity_unit text;
  v_film_arrival_date date;
  v_film_arrival_status text;
  v_fixture_arrival_status text;
  v_fixture_expected_date date;
  v_roller_required boolean;
  v_roller_arrival_status text;
  v_roller_expected_date date;
  v_fingerprint text;
  v_result jsonb;
BEGIN
  IF auth.uid() IS NULL
    OR p_request_id IS NULL
    OR p_payload IS NULL
    OR jsonb_typeof(p_payload) <> 'object'
    OR NOT (p_payload ? 'requestedQuantity')
    OR NOT (p_payload ? 'currentBatchQuantity')
    OR NOT (p_payload ? 'plannedShipDate')
    OR NOT (p_payload ? 'splitDelivery')
    OR NOT (p_payload ? 'incomingMaterialQuantity')
    OR NOT (p_payload ? 'incomingMaterialArrivalDate')
    OR NOT (p_payload ? 'incomingMaterialArrivalStatus')
    OR NOT (p_payload ? 'filmQuantity')
    OR NOT (p_payload ? 'filmQuantityUnit')
    OR NOT (p_payload ? 'filmArrivalDate')
    OR NOT (p_payload ? 'filmArrivalStatus')
    OR NOT (p_payload ? 'fixtureArrivalStatus')
    OR NOT (p_payload ? 'rollerRequired')
    OR jsonb_typeof(p_payload->'incomingMaterialQuantity') <> 'number'
    OR COALESCE(p_payload->>'incomingMaterialQuantity', '')
      !~ '^[0-9]{1,10}$'
    OR COALESCE(p_payload->>'requestedQuantity', '')
      !~ '^[1-9][0-9]{0,9}$'
    OR COALESCE(p_payload->>'currentBatchQuantity', '')
      !~ '^[1-9][0-9]{0,9}$'
    OR jsonb_typeof(p_payload->'splitDelivery') <> 'boolean'
    OR jsonb_typeof(p_payload->'incomingMaterialArrivalStatus') <> 'string'
    OR jsonb_typeof(p_payload->'incomingMaterialArrivalDate') <> 'string'
    OR jsonb_typeof(p_payload->'filmQuantity') <> 'number'
    OR jsonb_typeof(p_payload->'filmQuantityUnit') <> 'string'
    OR jsonb_typeof(p_payload->'filmArrivalDate') <> 'string'
    OR jsonb_typeof(p_payload->'filmArrivalStatus') <> 'string'
    OR jsonb_typeof(p_payload->'fixtureArrivalStatus') <> 'string'
    OR jsonb_typeof(p_payload->'rollerRequired') <> 'boolean'
    OR (p_payload ? 'fixtureExpectedDate'
      AND jsonb_typeof(p_payload->'fixtureExpectedDate')
        NOT IN ('string', 'null'))
    OR (p_payload ? 'rollerArrivalStatus'
      AND jsonb_typeof(p_payload->'rollerArrivalStatus')
        NOT IN ('string', 'null'))
    OR (p_payload ? 'rollerExpectedDate'
      AND jsonb_typeof(p_payload->'rollerExpectedDate')
        NOT IN ('string', 'null'))
  THEN
    RAISE EXCEPTION 'INVALID_INPUT' USING ERRCODE = '22023';
  END IF;

  IF (p_payload->>'incomingMaterialQuantity')::numeric > 2147483647
    OR (p_payload->>'requestedQuantity')::numeric > 2147483647
    OR (p_payload->>'currentBatchQuantity')::numeric > 2147483647
  THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  v_incoming := (p_payload->>'incomingMaterialQuantity')::integer;
  v_requested := (p_payload->>'requestedQuantity')::integer;
  v_batch := (p_payload->>'currentBatchQuantity')::integer;
  v_split_delivery := (p_payload->>'splitDelivery')::boolean;
  v_follow_up_batches := p_payload->'followUpBatches';
  v_delivery_batches := public.wos_v1_normalize_delivery_batches(
    v_requested,
    v_split_delivery,
    (p_payload->>'plannedShipDate')::date,
    v_follow_up_batches
  );
  v_first_batch_quantity :=
    (v_delivery_batches->0->>'quantity')::integer;
  IF v_batch <> v_first_batch_quantity THEN
    RAISE EXCEPTION 'CURRENT_BATCH_MUST_EQUAL_FIRST_BATCH'
      USING ERRCODE = '22023';
  END IF;
  v_incoming_arrival_date :=
    (p_payload->>'incomingMaterialArrivalDate')::date;
  v_incoming_arrival_status :=
    p_payload->>'incomingMaterialArrivalStatus';
  v_film_quantity := (p_payload->>'filmQuantity')::numeric;
  v_film_quantity_unit := p_payload->>'filmQuantityUnit';
  v_film_arrival_date := (p_payload->>'filmArrivalDate')::date;
  v_film_arrival_status := p_payload->>'filmArrivalStatus';
  v_fixture_arrival_status := p_payload->>'fixtureArrivalStatus';
  v_fixture_expected_date :=
    NULLIF(p_payload->>'fixtureExpectedDate', '')::date;
  v_roller_required := (p_payload->>'rollerRequired')::boolean;
  v_roller_arrival_status :=
    NULLIF(p_payload->>'rollerArrivalStatus', '');
  v_roller_expected_date :=
    NULLIF(p_payload->>'rollerExpectedDate', '')::date;
  IF v_incoming_arrival_status NOT IN ('EXPECTED', 'ARRIVED')
    OR v_film_quantity <= 0
    OR v_film_quantity_unit NOT IN ('METER', 'SQUARE_METER', 'SHEET', 'ROLL')
    OR v_film_arrival_status NOT IN ('EXPECTED', 'ARRIVED')
    OR v_fixture_arrival_status NOT IN ('EXPECTED', 'ARRIVED')
    OR (v_fixture_arrival_status = 'EXPECTED'
      AND v_fixture_expected_date IS NULL)
    OR (v_fixture_arrival_status = 'ARRIVED'
      AND v_fixture_expected_date IS NOT NULL)
    OR (v_roller_required = false
      AND (v_roller_arrival_status IS NOT NULL
        OR v_roller_expected_date IS NOT NULL))
    OR (v_roller_required = true
      AND v_roller_arrival_status NOT IN ('EXPECTED', 'ARRIVED'))
    OR (v_roller_required = true
      AND v_roller_arrival_status = 'EXPECTED'
      AND v_roller_expected_date IS NULL)
    OR (v_roller_required = true
      AND v_roller_arrival_status = 'ARRIVED'
      AND v_roller_expected_date IS NOT NULL)
  THEN
    RAISE EXCEPTION 'MATERIAL_REQUIREMENTS_INVALID' USING ERRCODE = '22023';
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
    hashtextextended('wos-v1-create-incoming:' || p_request_id::text, 0)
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

  v_payload := (p_payload - ARRAY[
    'incomingMaterialQuantity',
    'incomingMaterialArrivalDate',
    'incomingMaterialArrivalStatus',
    'filmQuantity',
    'filmQuantityUnit',
    'filmArrivalDate',
    'filmArrivalStatus',
    'fixtureArrivalStatus',
    'fixtureExpectedDate',
    'rollerRequired',
    'rollerArrivalStatus',
    'rollerExpectedDate',
    'followUpBatches',
    'seamTolerance'
  ]) || jsonb_build_object(
    'currentBatchQuantity', v_requested,
    'splitDelivery', false
  );
  PERFORM set_config(
    'wos_v1.incoming_material_create_request_id',
    p_request_id::text,
    true
  );
  INSERT INTO public.wos_incoming_material_create_staging (
    request_id, incoming_material_quantity
  ) VALUES (
    p_request_id, v_incoming
  );
  v_result := public.wos_create_production_order_pre_incoming(
    p_request_id,
    v_payload
  );
  DELETE FROM public.wos_incoming_material_create_staging
  WHERE request_id = p_request_id;
  PERFORM set_config(
    'wos_v1.incoming_material_create_request_id',
    '',
    true
  );

  UPDATE public.wos_production_orders
  SET incoming_material_quantity = v_incoming,
      incoming_material_arrival_date = v_incoming_arrival_date,
      incoming_material_arrival_status = v_incoming_arrival_status,
      film_quantity = v_film_quantity,
      film_quantity_unit = v_film_quantity_unit,
      film_arrival_date = v_film_arrival_date,
      film_arrival_status = v_film_arrival_status,
      fixture_arrival_status = v_fixture_arrival_status,
      fixture_expected_date = v_fixture_expected_date,
      roller_required = v_roller_required,
      roller_arrival_status = v_roller_arrival_status,
      roller_expected_date = v_roller_expected_date,
      split_delivery = v_split_delivery,
      planned_ship_date = (v_delivery_batches->0->>'plannedShipDate')::date,
      current_batch_quantity = v_first_batch_quantity,
      updated_at = clock_timestamp()
  WHERE id = (v_result->>'orderId')::uuid
    AND organization_id = v_actor.org_id
    AND version = 1
    AND workflow_status = 'DRAFT';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'CREATE_ORDER_INCOMING_UPDATE_FAILED'
      USING ERRCODE = 'PT409';
  END IF;

  PERFORM public.wos_v1_write_delivery_batches(
    v_actor.org_id,
    (v_result->>'orderId')::uuid,
    'V1',
    p_request_id,
    v_actor.id,
    v_delivery_batches
  );

  UPDATE public.wos_status_history
  SET metadata = metadata || jsonb_build_object(
    'incomingMaterialQuantity', v_incoming,
    'incomingMaterialArrivalDate', v_incoming_arrival_date,
    'incomingMaterialArrivalStatus', v_incoming_arrival_status,
    'filmQuantity', v_film_quantity,
    'filmQuantityUnit', v_film_quantity_unit,
    'filmArrivalDate', v_film_arrival_date,
    'filmArrivalStatus', v_film_arrival_status,
    'fixtureArrivalStatus', v_fixture_arrival_status,
    'fixtureExpectedDate', v_fixture_expected_date,
    'rollerRequired', v_roller_required,
    'rollerArrivalStatus', v_roller_arrival_status,
    'rollerExpectedDate', v_roller_expected_date,
    'splitDelivery', v_split_delivery,
    'deliveryBatches', v_delivery_batches,
    'orderQuantity', v_requested
  )
  WHERE organization_id = v_actor.org_id
    AND entity_type = 'PRODUCTION_ORDER'
    AND entity_id = (v_result->>'orderId')::uuid
    AND reason_code = 'V1_ORDER_CREATED'
    AND metadata->>'requestId' = p_request_id::text;

  v_result := v_result || jsonb_build_object(
    'incomingMaterialQuantity', v_incoming,
    'incomingMaterialArrivalDate', v_incoming_arrival_date,
    'incomingMaterialArrivalStatus', v_incoming_arrival_status,
    'filmQuantity', v_film_quantity,
    'filmQuantityUnit', v_film_quantity_unit,
    'filmArrivalDate', v_film_arrival_date,
    'filmArrivalStatus', v_film_arrival_status,
    'fixtureArrivalStatus', v_fixture_arrival_status,
    'fixtureExpectedDate', v_fixture_expected_date,
    'rollerRequired', v_roller_required,
    'rollerArrivalStatus', v_roller_arrival_status,
    'rollerExpectedDate', v_roller_expected_date,
    'splitDelivery', v_split_delivery,
    'deliveryBatches', v_delivery_batches
  );
  UPDATE public.wos_order_create_receipts
  SET payload_fingerprint = v_fingerprint,
      response_json = v_result
  WHERE request_id = p_request_id
    AND organization_id = v_actor.org_id
    AND actor_profile_id = v_actor.id;
  RETURN v_result;
END;
$create_incoming$;

REVOKE ALL ON FUNCTION public.wos_create_production_order(uuid,jsonb)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_create_production_order(uuid,jsonb)
  TO authenticated, service_role;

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
AS $save_correction_incoming$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_prior public.wos_office_revisions%ROWTYPE;
  v_prior_no_change public.wos_office_no_change_receipts%ROWTYPE;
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
  v_incoming_material_quantity integer;
  v_incoming_material_arrival_date date;
  v_incoming_material_arrival_status text;
  v_film_quantity numeric(12,3);
  v_film_quantity_unit text;
  v_film_arrival_date date;
  v_film_arrival_status text;
  v_fixture_arrival_status text;
  v_fixture_expected_date date;
  v_roller_required boolean;
  v_roller_arrival_status text;
  v_roller_expected_date date;
  v_split_delivery boolean;
  v_delivery_batches jsonb;
  v_existing_follow_up_batches jsonb;
  v_current_delivery_batches jsonb;
  v_delivery_batches_changed boolean;
  v_batch_quantity integer;
  v_priority text;
  v_is_urgent boolean;
  v_planned_ship_date date;
  v_surface_treatment text;
  v_pattern_scope text;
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
    'incomingMaterialQuantity', 'incomingMaterialArrivalDate',
    'incomingMaterialArrivalStatus', 'filmQuantity', 'filmQuantityUnit',
    'filmArrivalDate', 'filmArrivalStatus', 'fixtureArrivalStatus',
    'fixtureExpectedDate', 'rollerRequired', 'rollerArrivalStatus',
    'rollerExpectedDate', 'currentBatchQuantity', 'priority',
    'isUrgent', 'plannedShipDate', 'splitDelivery', 'followUpBatches',
    'surfaceTreatment', 'patternScope',
    'positionReference', 'customerAcceptanceStandard',
    'materialNotes', 'filmSpecNotes', 'fixtureNotes', 'packagingMethod',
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

  IF p_patch ? 'incomingMaterialQuantity' THEN
    IF jsonb_typeof(p_patch->'incomingMaterialQuantity') <> 'number'
      OR COALESCE(p_patch->>'incomingMaterialQuantity', '')
        !~ '^[0-9]{1,10}$'
      OR (p_patch->>'incomingMaterialQuantity')::numeric > 2147483647
    THEN
      RAISE EXCEPTION 'INVALID_CORRECTION' USING ERRCODE = '22023';
    END IF;
  END IF;
  IF (p_patch ? 'incomingMaterialArrivalStatus'
      AND jsonb_typeof(p_patch->'incomingMaterialArrivalStatus') <> 'string')
    OR (p_patch ? 'incomingMaterialArrivalDate'
      AND jsonb_typeof(p_patch->'incomingMaterialArrivalDate') <> 'string')
    OR (p_patch ? 'filmQuantity'
      AND jsonb_typeof(p_patch->'filmQuantity') <> 'number')
    OR (p_patch ? 'filmQuantityUnit'
      AND jsonb_typeof(p_patch->'filmQuantityUnit') <> 'string')
    OR (p_patch ? 'filmArrivalDate'
      AND jsonb_typeof(p_patch->'filmArrivalDate') <> 'string')
    OR (p_patch ? 'filmArrivalStatus'
      AND jsonb_typeof(p_patch->'filmArrivalStatus') <> 'string')
    OR (p_patch ? 'fixtureArrivalStatus'
      AND jsonb_typeof(p_patch->'fixtureArrivalStatus') <> 'string')
    OR (p_patch ? 'fixtureExpectedDate'
      AND jsonb_typeof(p_patch->'fixtureExpectedDate')
        NOT IN ('string', 'null'))
    OR (p_patch ? 'rollerExpectedDate'
      AND jsonb_typeof(p_patch->'rollerExpectedDate')
        NOT IN ('string', 'null'))
    OR (p_patch ? 'rollerRequired'
      AND jsonb_typeof(p_patch->'rollerRequired') <> 'boolean')
    OR (p_patch ? 'splitDelivery'
      AND jsonb_typeof(p_patch->'splitDelivery') <> 'boolean')
    OR (p_patch ? 'followUpBatches'
      AND jsonb_typeof(p_patch->'followUpBatches') <> 'array')
  THEN
    RAISE EXCEPTION 'INVALID_CORRECTION' USING ERRCODE = '22023';
  END IF;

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

  SELECT * INTO v_prior_no_change
  FROM public.wos_office_no_change_receipts receipt
  WHERE receipt.request_id = p_request_id;
  IF FOUND THEN
    IF v_prior_no_change.organization_id <> v_actor.org_id
      OR v_prior_no_change.order_id <> p_order_id
      OR v_prior_no_change.actor_profile_id <> v_actor.id
      OR v_prior_no_change.expected_version <> p_expected_version
      OR v_prior_no_change.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN v_prior_no_change.response_json ||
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
  v_incoming_material_quantity := CASE
    WHEN p_patch ? 'incomingMaterialQuantity'
      THEN (p_patch->>'incomingMaterialQuantity')::integer
    ELSE v_order.incoming_material_quantity END;
  v_incoming_material_arrival_date := CASE
    WHEN p_patch ? 'incomingMaterialArrivalDate'
      THEN (p_patch->>'incomingMaterialArrivalDate')::date
    ELSE v_order.incoming_material_arrival_date END;
  v_incoming_material_arrival_status := CASE
    WHEN p_patch ? 'incomingMaterialArrivalStatus'
      THEN p_patch->>'incomingMaterialArrivalStatus'
    ELSE v_order.incoming_material_arrival_status END;
  v_film_quantity := CASE
    WHEN p_patch ? 'filmQuantity'
      THEN (p_patch->>'filmQuantity')::numeric
    ELSE v_order.film_quantity END;
  v_film_quantity_unit := CASE
    WHEN p_patch ? 'filmQuantityUnit'
      THEN p_patch->>'filmQuantityUnit'
    ELSE v_order.film_quantity_unit END;
  v_film_arrival_date := CASE
    WHEN p_patch ? 'filmArrivalDate'
      THEN (p_patch->>'filmArrivalDate')::date
    ELSE v_order.film_arrival_date END;
  v_film_arrival_status := CASE
    WHEN p_patch ? 'filmArrivalStatus'
      THEN p_patch->>'filmArrivalStatus'
    ELSE v_order.film_arrival_status END;
  v_fixture_arrival_status := CASE
    WHEN p_patch ? 'fixtureArrivalStatus'
      THEN p_patch->>'fixtureArrivalStatus'
    ELSE v_order.fixture_arrival_status END;
  v_fixture_expected_date := CASE
    WHEN p_patch ? 'fixtureExpectedDate'
      THEN NULLIF(p_patch->>'fixtureExpectedDate', '')::date
    ELSE v_order.fixture_expected_date END;
  v_roller_required := CASE
    WHEN p_patch ? 'rollerRequired'
      THEN (p_patch->>'rollerRequired')::boolean
    ELSE v_order.roller_required END;
  v_roller_arrival_status := CASE
    WHEN p_patch ? 'rollerRequired'
      AND NOT (p_patch->>'rollerRequired')::boolean
      THEN NULL
    WHEN p_patch ? 'rollerArrivalStatus'
      THEN NULLIF(p_patch->>'rollerArrivalStatus', '')
    ELSE v_order.roller_arrival_status END;
  v_roller_expected_date := CASE
    WHEN p_patch ? 'rollerRequired'
      AND NOT (p_patch->>'rollerRequired')::boolean
      THEN NULL
    WHEN p_patch ? 'rollerExpectedDate'
      THEN NULLIF(p_patch->>'rollerExpectedDate', '')::date
    ELSE v_order.roller_expected_date END;
  v_priority := CASE WHEN p_patch ? 'priority'
    THEN p_patch->>'priority' ELSE v_order.priority END;
  v_is_urgent := CASE WHEN p_patch ? 'isUrgent'
    THEN (p_patch->>'isUrgent')::boolean ELSE v_order.is_urgent END;
  v_planned_ship_date := CASE WHEN p_patch ? 'plannedShipDate'
    THEN NULLIF(btrim(p_patch->>'plannedShipDate'), '')::date
    ELSE v_order.planned_ship_date END;
  v_split_delivery := CASE WHEN p_patch ? 'splitDelivery'
    THEN (p_patch->>'splitDelivery')::boolean
    ELSE v_order.split_delivery END;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'quantity', batch.batch_quantity,
    'plannedShipDate', batch.planned_ship_date
  ) ORDER BY batch.batch_number), '[]'::jsonb)
  INTO v_existing_follow_up_batches
  FROM public.wos_production_order_batches batch
  WHERE batch.organization_id = v_actor.org_id
    AND batch.order_id = p_order_id
    AND batch.version_label = v_order.version_label
    AND batch.batch_number > 1;
  v_delivery_batches := public.wos_v1_normalize_delivery_batches(
    v_requested_quantity,
    v_split_delivery,
    v_planned_ship_date,
    CASE WHEN p_patch ? 'followUpBatches'
      THEN p_patch->'followUpBatches'
      ELSE v_existing_follow_up_batches END
  );
  v_batch_quantity := (v_delivery_batches->0->>'quantity')::integer;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'batchNumber', batch.batch_number,
    'quantity', batch.batch_quantity,
    'plannedShipDate', batch.planned_ship_date,
    'firstBatch', batch.batch_number = 1
  ) ORDER BY batch.batch_number), '[]'::jsonb)
  INTO v_current_delivery_batches
  FROM public.wos_production_order_batches batch
  WHERE batch.organization_id = v_actor.org_id
    AND batch.order_id = p_order_id
    AND batch.version_label = v_order.version_label;
  v_delivery_batches_changed :=
    v_current_delivery_batches IS DISTINCT FROM v_delivery_batches;
  v_surface_treatment := CASE WHEN p_patch ? 'surfaceTreatment'
    THEN NULLIF(btrim(p_patch->>'surfaceTreatment'), '')
    ELSE v_order.surface_treatment END;
  v_pattern_scope := CASE WHEN p_patch ? 'patternScope'
    THEN NULLIF(btrim(p_patch->>'patternScope'), '')
    ELSE v_order.pattern_scope END;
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
    OR (v_incoming_material_quantity IS NOT NULL
      AND v_incoming_material_quantity < 0)
    OR v_batch_quantity IS NULL OR v_batch_quantity < 1
    OR v_batch_quantity > v_requested_quantity
    OR (v_incoming_material_arrival_status IS NOT NULL
      AND (v_incoming_material_arrival_status NOT IN ('EXPECTED', 'ARRIVED')
        OR v_incoming_material_arrival_date IS NULL))
    OR (v_film_quantity IS NOT NULL
      AND (v_film_quantity <= 0
        OR v_film_quantity_unit NOT IN ('METER', 'SQUARE_METER', 'SHEET', 'ROLL')
        OR v_film_arrival_date IS NULL
        OR v_film_arrival_status NOT IN ('EXPECTED', 'ARRIVED')))
    OR (v_fixture_arrival_status IS NOT NULL
      AND (
        v_fixture_arrival_status NOT IN ('EXPECTED', 'ARRIVED')
        OR (v_fixture_arrival_status = 'EXPECTED'
          AND v_fixture_expected_date IS NULL)
        OR (v_fixture_arrival_status = 'ARRIVED'
          AND v_fixture_expected_date IS NOT NULL)
      ))
    OR (v_roller_required = false
      AND (v_roller_arrival_status IS NOT NULL
        OR v_roller_expected_date IS NOT NULL))
    OR (v_roller_required = true
      AND v_roller_arrival_status NOT IN ('EXPECTED', 'ARRIVED'))
    OR (v_roller_required = true
      AND v_roller_arrival_status = 'EXPECTED'
      AND v_roller_expected_date IS NULL)
    OR (v_roller_required = true
      AND v_roller_arrival_status = 'ARRIVED'
      AND v_roller_expected_date IS NOT NULL)
    OR v_priority NOT IN ('LOW', 'MEDIUM', 'HIGH', 'CRITICAL')
    OR (v_carton_quantity IS NOT NULL AND v_carton_quantity < 1)
  THEN
    RAISE EXCEPTION 'INVALID_CORRECTION' USING ERRCODE = '22023';
  END IF;

  v_changed := p_image_change IS TRUE
    OR v_product_name IS DISTINCT FROM v_order.product_name
    OR v_product_material IS DISTINCT FROM v_order.product_material
    OR v_requested_quantity IS DISTINCT FROM v_order.requested_quantity
    OR v_incoming_material_quantity
      IS DISTINCT FROM v_order.incoming_material_quantity
    OR v_incoming_material_arrival_date
      IS DISTINCT FROM v_order.incoming_material_arrival_date
    OR v_incoming_material_arrival_status
      IS DISTINCT FROM v_order.incoming_material_arrival_status
    OR v_film_quantity IS DISTINCT FROM v_order.film_quantity
    OR v_film_quantity_unit IS DISTINCT FROM v_order.film_quantity_unit
    OR v_film_arrival_date IS DISTINCT FROM v_order.film_arrival_date
    OR v_film_arrival_status IS DISTINCT FROM v_order.film_arrival_status
    OR v_fixture_arrival_status
      IS DISTINCT FROM v_order.fixture_arrival_status
    OR v_fixture_expected_date
      IS DISTINCT FROM v_order.fixture_expected_date
    OR v_roller_required IS DISTINCT FROM v_order.roller_required
    OR v_roller_arrival_status
      IS DISTINCT FROM v_order.roller_arrival_status
    OR v_roller_expected_date
      IS DISTINCT FROM v_order.roller_expected_date
    OR v_split_delivery IS DISTINCT FROM v_order.split_delivery
    OR v_batch_quantity IS DISTINCT FROM v_order.current_batch_quantity
    OR v_delivery_batches_changed
    OR v_priority IS DISTINCT FROM v_order.priority
    OR v_is_urgent IS DISTINCT FROM v_order.is_urgent
    OR v_planned_ship_date IS DISTINCT FROM v_order.planned_ship_date
    OR v_surface_treatment IS DISTINCT FROM v_order.surface_treatment
    OR v_pattern_scope IS DISTINCT FROM v_order.pattern_scope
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
    v_response := jsonb_build_object(
      'status', 'NO_CHANGE',
      'orderId', p_order_id,
      'requestId', p_request_id,
      'version', v_order.version,
      'versionLabel', v_order.version_label,
      'workflowStatus', v_order.workflow_status,
      'incomingMaterialQuantity', v_order.incoming_material_quantity,
      'splitDelivery', v_order.split_delivery,
      'deliveryBatches', v_current_delivery_batches,
      'fieldsChanged', false,
      'imageChanged', false,
      'canStart', false
    );
    INSERT INTO public.wos_office_no_change_receipts (
      request_id, organization_id, order_id, actor_profile_id,
      expected_version, payload_fingerprint, reason, patch, response_json
    ) VALUES (
      p_request_id, v_actor.org_id, p_order_id, v_actor.id,
      p_expected_version, v_fingerprint, btrim(p_reason), p_patch, v_response
    );
    RETURN v_response;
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
      incoming_material_quantity = v_incoming_material_quantity,
      incoming_material_arrival_date = v_incoming_material_arrival_date,
      incoming_material_arrival_status = v_incoming_material_arrival_status,
      film_quantity = v_film_quantity,
      film_quantity_unit = v_film_quantity_unit,
      film_arrival_date = v_film_arrival_date,
      film_arrival_status = v_film_arrival_status,
      fixture_arrival_status = v_fixture_arrival_status,
      fixture_expected_date = v_fixture_expected_date,
      roller_required = v_roller_required,
      roller_arrival_status = v_roller_arrival_status,
      roller_expected_date = v_roller_expected_date,
      split_delivery = v_split_delivery,
      current_batch_quantity = v_batch_quantity,
      priority = v_priority,
      is_urgent = v_is_urgent,
      planned_ship_date = v_planned_ship_date,
      surface_treatment = v_surface_treatment,
      pattern_scope = v_pattern_scope,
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

  PERFORM public.wos_v1_write_delivery_batches(
    v_actor.org_id,
    p_order_id,
    v_after.version_label,
    p_request_id,
    v_actor.id,
    v_delivery_batches
  );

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
    'incomingMaterialQuantity', v_after.incoming_material_quantity,
    'incomingMaterialArrivalDate', v_after.incoming_material_arrival_date,
    'incomingMaterialArrivalStatus', v_after.incoming_material_arrival_status,
    'filmQuantity', v_after.film_quantity,
    'filmQuantityUnit', v_after.film_quantity_unit,
    'filmArrivalDate', v_after.film_arrival_date,
    'filmArrivalStatus', v_after.film_arrival_status,
    'fixtureArrivalStatus', v_after.fixture_arrival_status,
    'fixtureExpectedDate', v_after.fixture_expected_date,
    'rollerRequired', v_after.roller_required,
    'rollerArrivalStatus', v_after.roller_arrival_status,
    'rollerExpectedDate', v_after.roller_expected_date,
    'splitDelivery', v_after.split_delivery,
    'deliveryBatches', v_delivery_batches,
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
      'imageChanged', COALESCE(p_image_change, false),
      'orderQuantityBefore', v_order.requested_quantity,
      'orderQuantityAfter', v_after.requested_quantity,
      'incomingMaterialQuantityBefore',
        v_order.incoming_material_quantity,
      'incomingMaterialQuantityAfter',
        v_after.incoming_material_quantity,
      'deliveryBatchesBefore', v_current_delivery_batches,
      'deliveryBatchesAfter', v_delivery_batches,
      'incomingMaterialArrivalStatusBefore',
        v_order.incoming_material_arrival_status,
      'incomingMaterialArrivalStatusAfter',
        v_after.incoming_material_arrival_status,
      'filmArrivalStatusBefore', v_order.film_arrival_status,
      'filmArrivalStatusAfter', v_after.film_arrival_status,
      'fixtureArrivalStatusBefore', v_order.fixture_arrival_status,
      'fixtureArrivalStatusAfter', v_after.fixture_arrival_status,
      'rollerRequiredBefore', v_order.roller_required,
      'rollerRequiredAfter', v_after.roller_required
    )
  );
  RETURN v_response;
END;
$save_correction_incoming$;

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
AS $compat_incoming$
  SELECT public.wos_office_save_correction(
    p_order_id, p_expected_version, p_request_id, p_patch, p_reason, false
  );
$compat_incoming$;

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

CREATE OR REPLACE FUNCTION public.wos_v1_m2_spec_digest(p_order_id uuid)
RETURNS text
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
STABLE
AS $digest_incoming$
  SELECT pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
    (pg_catalog.jsonb_build_object(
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
    ) || CASE
      WHEN o.incoming_material_quantity IS NULL THEN '{}'::jsonb
      ELSE jsonb_build_object(
        'incomingMaterialQuantity', o.incoming_material_quantity
      )
    END || CASE
      WHEN o.incoming_material_arrival_status IS NULL
        AND o.film_quantity IS NULL
        AND o.fixture_arrival_status IS NULL
        AND o.roller_required = false
        AND COALESCE(d.delivery_batches, '[]'::jsonb) = '[]'::jsonb
      THEN '{}'::jsonb
      ELSE jsonb_build_object(
        'incomingMaterialArrivalDate', o.incoming_material_arrival_date,
        'incomingMaterialArrivalStatus', o.incoming_material_arrival_status,
        'filmQuantity', o.film_quantity,
        'filmQuantityUnit', o.film_quantity_unit,
        'filmArrivalDate', o.film_arrival_date,
        'filmArrivalStatus', o.film_arrival_status,
        'fixtureArrivalStatus', o.fixture_arrival_status,
        'fixtureExpectedDate', o.fixture_expected_date,
        'rollerRequired', o.roller_required,
        'rollerArrivalStatus', o.roller_arrival_status,
        'rollerExpectedDate', o.roller_expected_date,
        'splitDelivery', o.split_delivery,
        'deliveryBatches', COALESCE(d.delivery_batches, '[]'::jsonb)
      )
    END)::text,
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
  LEFT JOIN LATERAL (
    SELECT pg_catalog.jsonb_agg(
      pg_catalog.jsonb_build_object(
        'batchNumber', batch.batch_number,
        'quantity', batch.batch_quantity,
        'plannedShipDate', batch.planned_ship_date
      )
      ORDER BY batch.batch_number
    ) AS delivery_batches
    FROM public.wos_production_order_batches batch
    WHERE batch.organization_id = o.organization_id
      AND batch.order_id = o.id
      AND batch.version_label = o.version_label
  ) d ON true
  WHERE o.id = p_order_id;
$digest_incoming$;

REVOKE ALL ON FUNCTION public.wos_v1_m2_spec_digest(uuid)
  FROM PUBLIC, anon, authenticated;

ALTER FUNCTION public.wos_v1_manufacturing_spec_save(
  uuid, integer, boolean, text, text, text, text, text, text, text,
  integer, text, text, text, text, text, uuid
) RENAME TO wos_v1_manufacturing_spec_save_pre_no_change;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_spec_save_pre_no_change(
  uuid, integer, boolean, text, text, text, text, text, text, text,
  integer, text, text, text, text, text, uuid
) FROM PUBLIC, anon, authenticated;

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
AS $save_spec_no_change$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_project public.wos_manufacturing_projects%ROWTYPE;
  v_variant public.wos_manufacturing_product_variants%ROWTYPE;
  v_compare public.wos_manufacturing_spec_revisions%ROWTYPE;
  v_fingerprint text;
  v_result jsonb;
  v_next_revision integer;
  v_material text := btrim(COALESCE(p_product_material, ''));
  v_reason text := btrim(COALESCE(p_change_reason, ''));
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

  IF EXISTS (
    SELECT 1
    FROM public.wos_manufacturing_project_events event
    WHERE event.organization_id = v_actor.org_id
      AND event.request_id = p_request_id
  ) THEN
    RETURN public.wos_v1_manufacturing_spec_save_pre_no_change(
      p_variant_id, p_expected_revision, p_confirm, p_product_material,
      p_surface_treatment, p_pattern_scope, p_seam_tolerance,
      p_position_reference, p_customer_acceptance_standard,
      p_packaging_method, p_carton_quantity, p_label_marking_rule,
      p_material_notes, p_film_spec_notes, p_fixture_notes,
      p_change_reason, p_request_id
    );
  END IF;

  SELECT COALESCE(max(spec.revision_number), 0)
  INTO v_next_revision
  FROM public.wos_manufacturing_spec_revisions spec
  WHERE spec.variant_id = v_variant.id;
  IF v_next_revision <> p_expected_revision THEN
    RAISE EXCEPTION 'MANUFACTURING_SPEC_REVISION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;

  IF p_confirm THEN
    SELECT * INTO v_compare
    FROM public.wos_manufacturing_spec_revisions spec
    WHERE spec.id = v_variant.current_spec_revision_id
      AND spec.variant_id = v_variant.id
      AND spec.status = 'CONFIRMED';
  ELSE
    SELECT * INTO v_compare
    FROM public.wos_manufacturing_spec_revisions spec
    WHERE spec.variant_id = v_variant.id
      AND spec.status = 'DRAFT'
    ORDER BY spec.revision_number DESC
    LIMIT 1;
    IF NOT FOUND THEN
      SELECT * INTO v_compare
      FROM public.wos_manufacturing_spec_revisions spec
      WHERE spec.id = v_variant.current_spec_revision_id
        AND spec.variant_id = v_variant.id
        AND spec.status = 'CONFIRMED';
    END IF;
  END IF;

  IF FOUND
    AND jsonb_build_object(
      'productMaterial', v_compare.product_material,
      'surfaceTreatment', v_compare.surface_treatment,
      'patternScope', v_compare.pattern_scope,
      'seamTolerance', v_compare.seam_tolerance,
      'positionReference', v_compare.position_reference,
      'customerAcceptanceStandard', v_compare.customer_acceptance_standard,
      'packagingMethod', v_compare.packaging_method,
      'cartonQuantity', v_compare.carton_quantity,
      'labelMarkingRule', v_compare.label_marking_rule,
      'materialNotes', v_compare.material_notes,
      'filmSpecNotes', v_compare.film_spec_notes,
      'fixtureNotes', v_compare.fixture_notes
    ) = jsonb_build_object(
      'productMaterial', v_material,
      'surfaceTreatment', NULLIF(btrim(COALESCE(p_surface_treatment, '')), ''),
      'patternScope', NULLIF(btrim(COALESCE(p_pattern_scope, '')), ''),
      'seamTolerance', NULLIF(btrim(COALESCE(p_seam_tolerance, '')), ''),
      'positionReference', NULLIF(btrim(COALESCE(p_position_reference, '')), ''),
      'customerAcceptanceStandard',
        NULLIF(btrim(COALESCE(p_customer_acceptance_standard, '')), ''),
      'packagingMethod',
        NULLIF(btrim(COALESCE(p_packaging_method, '')), ''),
      'cartonQuantity', p_carton_quantity,
      'labelMarkingRule',
        NULLIF(btrim(COALESCE(p_label_marking_rule, '')), ''),
      'materialNotes', NULLIF(btrim(COALESCE(p_material_notes, '')), ''),
      'filmSpecNotes', NULLIF(btrim(COALESCE(p_film_spec_notes, '')), ''),
      'fixtureNotes', NULLIF(btrim(COALESCE(p_fixture_notes, '')), '')
    )
  THEN
    v_result := jsonb_build_object(
      'status', 'NO_CHANGE',
      'entityType', 'SPEC',
      'spec', public.wos_v1_manufacturing_spec_json(v_compare.id),
      'variant', public.wos_v1_manufacturing_variant_json(v_variant.id),
      'canStart', false
    );
    INSERT INTO public.wos_manufacturing_project_events (
      organization_id, entity_type, entity_id, actor_profile_id,
      action, old_values, new_values, change_reason, request_id
    ) VALUES (
      v_actor.org_id, 'SPEC', v_compare.id, v_actor.id,
      'NO_CHANGE', NULL,
      jsonb_build_object('fingerprint', v_fingerprint, 'result', v_result),
      v_reason, p_request_id
    );
    RETURN v_result;
  END IF;

  RETURN public.wos_v1_manufacturing_spec_save_pre_no_change(
    p_variant_id, p_expected_revision, p_confirm, p_product_material,
    p_surface_treatment, p_pattern_scope, p_seam_tolerance,
    p_position_reference, p_customer_acceptance_standard,
    p_packaging_method, p_carton_quantity, p_label_marking_rule,
    p_material_notes, p_film_spec_notes, p_fixture_notes,
    p_change_reason, p_request_id
  );
END;
$save_spec_no_change$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_spec_save(
  uuid, integer, boolean, text, text, text, text, text, text, text,
  integer, text, text, text, text, text, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_spec_save(
  uuid, integer, boolean, text, text, text, text, text, text, text,
  integer, text, text, text, text, text, uuid
) TO authenticated;

ALTER FUNCTION public.wos_v1_manufacturing_order_list(
  uuid, uuid, text, text, date, date, text, integer, integer
) RENAME TO wos_v1_manufacturing_order_list_pre_incoming;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_order_list_pre_incoming(
  uuid, uuid, text, text, date, date, text, integer, integer
) FROM PUBLIC, anon, authenticated;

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
AS $order_list_incoming$
DECLARE
  v_result jsonb;
  v_orders jsonb;
  v_org uuid;
BEGIN
  SELECT profile.org_id INTO v_org
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  LIMIT 1;
  IF v_org IS NULL THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  v_result := public.wos_v1_manufacturing_order_list_pre_incoming(
    p_customer_id, p_project_id, p_query, p_status, p_date_from, p_date_to,
    p_owner_query, p_limit, p_offset
  );
  SELECT COALESCE(jsonb_agg(
    item || jsonb_build_object(
      'incomingMaterialQuantity', production_order.incoming_material_quantity,
      'incomingMaterialArrivalDate',
        production_order.incoming_material_arrival_date,
      'incomingMaterialArrivalStatus',
        production_order.incoming_material_arrival_status,
      'filmQuantity', production_order.film_quantity,
      'filmQuantityUnit', production_order.film_quantity_unit,
      'filmArrivalDate', production_order.film_arrival_date,
      'filmArrivalStatus', production_order.film_arrival_status,
      'fixtureArrivalStatus', production_order.fixture_arrival_status,
      'fixtureExpectedDate', production_order.fixture_expected_date,
      'rollerRequired', production_order.roller_required,
      'rollerArrivalStatus', production_order.roller_arrival_status,
      'rollerExpectedDate', production_order.roller_expected_date,
      'splitDelivery', production_order.split_delivery,
      'deliveryBatches', public.wos_v1_delivery_batches_json(
        production_order.organization_id,
        production_order.id,
        production_order.version_label
      )
    )
    ORDER BY ordinal
  ), '[]'::jsonb)
  INTO v_orders
  FROM jsonb_array_elements(v_result->'orders')
    WITH ORDINALITY AS rows(item, ordinal)
  JOIN public.wos_production_orders production_order
    ON production_order.id = (item->>'id')::uuid
    AND production_order.organization_id = v_org;

  RETURN jsonb_set(v_result, '{orders}', v_orders, true);
END;
$order_list_incoming$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_order_list(
  uuid, uuid, text, text, date, date, text, integer, integer
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_order_list(
  uuid, uuid, text, text, date, date, text, integer, integer
) TO authenticated;

ALTER FUNCTION public.wos_v1_manufacturing_order_get(uuid)
  RENAME TO wos_v1_manufacturing_order_get_pre_incoming;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_order_get_pre_incoming(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_order_get(p_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $order_get_incoming$
DECLARE
  v_result jsonb;
  v_org uuid;
  v_order public.wos_production_orders%ROWTYPE;
  v_delivery_batches jsonb;
BEGIN
  SELECT profile.org_id INTO v_org
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  LIMIT 1;
  IF v_org IS NULL THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  v_result := public.wos_v1_manufacturing_order_get_pre_incoming(p_order_id);
  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_org;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  v_delivery_batches := public.wos_v1_delivery_batches_json(
    v_org, p_order_id, v_order.version_label
  );
  RETURN jsonb_set(
    v_result,
    '{order}',
    (v_result->'order') || jsonb_build_object(
      'incomingMaterialQuantity', v_order.incoming_material_quantity,
      'incomingMaterialArrivalDate', v_order.incoming_material_arrival_date,
      'incomingMaterialArrivalStatus', v_order.incoming_material_arrival_status,
      'filmQuantity', v_order.film_quantity,
      'filmQuantityUnit', v_order.film_quantity_unit,
      'filmArrivalDate', v_order.film_arrival_date,
      'filmArrivalStatus', v_order.film_arrival_status,
      'fixtureArrivalStatus', v_order.fixture_arrival_status,
      'fixtureExpectedDate', v_order.fixture_expected_date,
      'rollerRequired', v_order.roller_required,
      'rollerArrivalStatus', v_order.roller_arrival_status,
      'rollerExpectedDate', v_order.roller_expected_date,
      'splitDelivery', v_order.split_delivery,
      'deliveryBatches', v_delivery_batches
    ),
    true
  );
END;
$order_get_incoming$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_order_get(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_order_get(uuid)
  TO authenticated;

ALTER FUNCTION public.wos_v1_manufacturing_project_get(uuid)
  RENAME TO wos_v1_manufacturing_project_get_pre_incoming;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_project_get_pre_incoming(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_manufacturing_project_get(p_project_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $project_get_incoming$
DECLARE
  v_result jsonb;
  v_orders jsonb;
  v_org uuid;
BEGIN
  SELECT profile.org_id INTO v_org
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  LIMIT 1;
  IF v_org IS NULL THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  v_result := public.wos_v1_manufacturing_project_get_pre_incoming(p_project_id);
  SELECT COALESCE(jsonb_agg(
    item || jsonb_build_object(
      'incomingMaterialQuantity', production_order.incoming_material_quantity,
      'incomingMaterialArrivalDate',
        production_order.incoming_material_arrival_date,
      'incomingMaterialArrivalStatus',
        production_order.incoming_material_arrival_status,
      'filmQuantity', production_order.film_quantity,
      'filmQuantityUnit', production_order.film_quantity_unit,
      'filmArrivalDate', production_order.film_arrival_date,
      'filmArrivalStatus', production_order.film_arrival_status,
      'fixtureArrivalStatus', production_order.fixture_arrival_status,
      'fixtureExpectedDate', production_order.fixture_expected_date,
      'rollerRequired', production_order.roller_required,
      'rollerArrivalStatus', production_order.roller_arrival_status,
      'rollerExpectedDate', production_order.roller_expected_date,
      'splitDelivery', production_order.split_delivery,
      'deliveryBatches', public.wos_v1_delivery_batches_json(
        production_order.organization_id,
        production_order.id,
        production_order.version_label
      )
    )
    ORDER BY ordinal
  ), '[]'::jsonb)
  INTO v_orders
  FROM jsonb_array_elements(v_result->'recentOrders')
    WITH ORDINALITY AS rows(item, ordinal)
  JOIN public.wos_production_orders production_order
    ON production_order.id = (item->>'id')::uuid
    AND production_order.organization_id = v_org;
  RETURN jsonb_set(v_result, '{recentOrders}', v_orders, true);
END;
$project_get_incoming$;

REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_project_get(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_project_get(uuid)
  TO authenticated;

DROP POLICY IF EXISTS wos_v1_additional_image_insert
  ON storage.objects;
CREATE POLICY wos_v1_additional_image_insert
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'wos-private'
    AND (storage.foldername(name))[1] = 'organizations'
    AND (storage.foldername(name))[3] = 'wos'
    AND (storage.foldername(name))[4] = 'production-order'
    AND (storage.foldername(name))[6] = 'images'
    AND (storage.foldername(name))[7] = 'other'
    AND (storage.foldername(name))[8] = 'versions'
    AND (storage.foldername(name))[9] ~ '^V[1-9][0-9]{0,20}$'
    AND (storage.foldername(name))[10] ~*
      '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND storage.filename(name) ~*
      '^[a-z0-9][a-z0-9._-]{0,199}[.](png|jpg|jpeg|webp)$'
    AND EXISTS (
      SELECT 1
      FROM public.profiles profile
      JOIN public.wos_production_orders production_order
        ON production_order.organization_id = profile.org_id
      WHERE profile.user_id = auth.uid()
        AND profile.is_active = true
        AND profile.role IN ('admin', 'manager', 'sales')
        AND profile.org_id::text = (storage.foldername(name))[2]
        AND production_order.id::text = (storage.foldername(name))[5]
        AND production_order.version_label = (storage.foldername(name))[9]
        AND production_order.workflow_status IN ('DRAFT', 'NEEDS_INFORMATION')
        AND (
          profile.role <> 'sales'
          OR profile.id IN (
            production_order.created_by_profile_id,
            production_order.sales_owner_profile_id
          )
        )
        AND NOT EXISTS (
          SELECT 1
          FROM public.wos_submission_receipts receipt
          WHERE receipt.order_id = production_order.id
            AND receipt.organization_id = production_order.organization_id
            AND receipt.source_version_label = production_order.version_label
        )
    )
  );

DROP POLICY IF EXISTS wos_v1_draft_image_delete
  ON storage.objects;
CREATE POLICY wos_v1_draft_image_delete
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'wos-private'
    AND (storage.foldername(name))[1] = 'organizations'
    AND (storage.foldername(name))[3] = 'wos'
    AND (storage.foldername(name))[4] = 'production-order'
    AND (storage.foldername(name))[6] = 'images'
    AND (storage.foldername(name))[7] = ANY (ARRAY[
      'product', 'film-pattern', 'customer-approved-sample',
      'signed-sample', 'other'
    ])
    AND (storage.foldername(name))[8] = 'versions'
    AND EXISTS (
      SELECT 1
      FROM public.profiles profile
      JOIN public.wos_production_orders production_order
        ON production_order.organization_id = profile.org_id
      WHERE profile.user_id = auth.uid()
        AND profile.is_active = true
        AND profile.role IN ('admin', 'manager', 'sales')
        AND profile.org_id::text = (storage.foldername(name))[2]
        AND production_order.id::text = (storage.foldername(name))[5]
        AND production_order.version_label = (storage.foldername(name))[9]
        AND production_order.workflow_status IN ('DRAFT', 'NEEDS_INFORMATION')
        AND (
          profile.role <> 'sales'
          OR profile.id IN (
            production_order.created_by_profile_id,
            production_order.sales_owner_profile_id
          )
        )
        AND NOT EXISTS (
          SELECT 1
          FROM public.wos_submission_receipts receipt
          WHERE receipt.order_id = production_order.id
            AND receipt.organization_id = production_order.organization_id
            AND receipt.source_version_label = production_order.version_label
        )
    )
  );

CREATE TABLE public.wos_additional_image_receipts (
  request_id uuid PRIMARY KEY,
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  image_id uuid NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  operation text NOT NULL CHECK (
    operation IN ('REGISTER_ADDITIONAL_IMAGE', 'REMOVE_DRAFT_IMAGE')
  ),
  payload_fingerprint text NOT NULL
    CHECK (payload_fingerprint ~ '^[a-f0-9]{64}$'),
  response_json jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE public.wos_additional_image_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.wos_additional_image_receipts
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_register_additional_image(
  p_order_id uuid,
  p_image_id uuid,
  p_request_id uuid,
  p_storage_path text,
  p_file_name text,
  p_mime_type text,
  p_file_size bigint,
  p_caption text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $register_additional_image$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_object storage.objects%ROWTYPE;
  v_existing public.wos_reference_images%ROWTYPE;
  v_prior public.wos_additional_image_receipts%ROWTYPE;
  v_expected_prefix text;
  v_fingerprint text;
  v_current_count integer;
BEGIN
  IF auth.uid() IS NULL OR p_order_id IS NULL OR p_image_id IS NULL
    OR p_request_id IS NULL OR p_storage_path IS NULL
    OR p_file_name IS NULL OR p_mime_type NOT IN (
      'image/png', 'image/jpeg', 'image/webp'
    )
    OR p_file_size < 1 OR p_file_size > 10485760
    OR p_file_name !~* '^[a-z0-9][a-z0-9._-]{0,199}[.](png|jpg|jpeg|webp)$'
    OR p_storage_path LIKE '%..%'
    OR (p_caption IS NOT NULL AND length(p_caption) > 500)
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
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-v1-additional-image:' || p_request_id::text, 0)
  );
  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'operation', 'REGISTER_ADDITIONAL_IMAGE',
    'orderId', p_order_id,
    'imageId', p_image_id,
    'storagePath', p_storage_path,
    'fileName', p_file_name,
    'mimeType', p_mime_type,
    'fileSize', p_file_size,
    'caption', COALESCE(btrim(COALESCE(p_caption, '')), '')
  )::text, 'UTF8')), 'hex');
  SELECT * INTO v_prior
  FROM public.wos_additional_image_receipts receipt
  WHERE receipt.request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.order_id <> p_order_id
      OR v_prior.image_id <> p_image_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.operation <> 'REGISTER_ADDITIONAL_IMAGE'
      OR v_prior.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json || jsonb_build_object('status', 'REPLAYED');
  END IF;
  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (v_actor.role = 'sales' AND v_actor.id NOT IN (
      v_order.created_by_profile_id,
      v_order.sales_owner_profile_id
    ))
    OR v_order.workflow_status NOT IN ('DRAFT', 'NEEDS_INFORMATION')
    OR EXISTS (
      SELECT 1 FROM public.wos_submission_receipts receipt
      WHERE receipt.order_id = v_order.id
        AND receipt.organization_id = v_order.organization_id
        AND receipt.source_version_label = v_order.version_label
    )
  THEN
    RAISE EXCEPTION 'ORDER_NOT_EDITABLE' USING ERRCODE = '42501';
  END IF;
  v_expected_prefix := format(
    'organizations/%s/wos/production-order/%s/images/other/versions/%s/%s/',
    v_actor.org_id, p_order_id, v_order.version_label, p_image_id
  );
  IF p_storage_path <> v_expected_prefix || p_file_name THEN
    RAISE EXCEPTION 'STORAGE_PATH_INVALID' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_object
  FROM storage.objects object
  WHERE object.bucket_id = 'wos-private'
    AND object.name = p_storage_path;
  IF NOT FOUND
    OR v_object.metadata->>'mimetype' IS DISTINCT FROM p_mime_type
    OR COALESCE((v_object.metadata->>'size')::bigint, -1) <> p_file_size
  THEN
    RAISE EXCEPTION 'STORAGE_OBJECT_UNVERIFIED' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_existing
  FROM public.wos_reference_images image
  WHERE image.id = p_image_id;
  IF FOUND THEN
    IF v_existing.organization_id <> v_actor.org_id
      OR v_existing.entity_type <> 'PRODUCTION_ORDER'
      OR v_existing.entity_id <> p_order_id
      OR v_existing.category <> 'OTHER'
      OR v_existing.storage_path <> p_storage_path
      OR v_existing.image_status <> 'READY'
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    v_prior.response_json := jsonb_build_object(
      'status', 'REPLAYED',
      'orderId', p_order_id,
      'imageId', p_image_id,
      'category', 'OTHER',
      'bucket', 'wos-private'
    );
    INSERT INTO public.wos_additional_image_receipts (
      request_id, organization_id, order_id, image_id, actor_profile_id,
      operation, payload_fingerprint, response_json
    ) VALUES (
      p_request_id, v_actor.org_id, p_order_id, p_image_id, v_actor.id,
      'REGISTER_ADDITIONAL_IMAGE', v_fingerprint, v_prior.response_json
    );
    RETURN v_prior.response_json;
  END IF;
  SELECT count(*) INTO v_current_count
  FROM public.wos_reference_images image
  WHERE image.organization_id = v_actor.org_id
    AND image.entity_type = 'PRODUCTION_ORDER'
    AND image.entity_id = p_order_id
    AND image.category = 'OTHER'
    AND image.version_label = v_order.version_label
    AND image.image_status = 'READY'
    AND image.superseded_at IS NULL;
  IF v_current_count >= 12 THEN
    RAISE EXCEPTION 'ADDITIONAL_IMAGE_LIMIT_REACHED' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.wos_reference_images (
    id, organization_id, entity_type, entity_id, category,
    storage_bucket, storage_path, file_name, mime_type, file_size,
    caption, version_label, image_status, uploaded_by_profile_id
  ) VALUES (
    p_image_id, v_actor.org_id, 'PRODUCTION_ORDER', p_order_id, 'OTHER',
    'wos-private', p_storage_path, p_file_name, p_mime_type, p_file_size,
    NULLIF(btrim(COALESCE(p_caption, '')), ''), v_order.version_label,
    'READY', v_actor.id
  );
  v_prior.response_json := jsonb_build_object(
    'status', 'CREATED',
    'orderId', p_order_id,
    'imageId', p_image_id,
    'category', 'OTHER',
    'bucket', 'wos-private'
  );
  INSERT INTO public.wos_additional_image_receipts (
    request_id, organization_id, order_id, image_id, actor_profile_id,
    operation, payload_fingerprint, response_json
  ) VALUES (
    p_request_id, v_actor.org_id, p_order_id, p_image_id, v_actor.id,
    'REGISTER_ADDITIONAL_IMAGE', v_fingerprint, v_prior.response_json
  );
  RETURN v_prior.response_json;
END;
$register_additional_image$;

REVOKE ALL ON FUNCTION public.wos_v1_register_additional_image(
  uuid, uuid, uuid, text, text, text, bigint, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_register_additional_image(
  uuid, uuid, uuid, text, text, text, bigint, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_remove_draft_image(
  p_order_id uuid,
  p_image_id uuid,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $remove_draft_image$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_image public.wos_reference_images%ROWTYPE;
  v_prior public.wos_additional_image_receipts%ROWTYPE;
  v_fingerprint text;
  v_response jsonb;
BEGIN
  IF auth.uid() IS NULL OR p_order_id IS NULL OR p_image_id IS NULL
    OR p_request_id IS NULL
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
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-v1-additional-image:' || p_request_id::text, 0)
  );
  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'operation', 'REMOVE_DRAFT_IMAGE',
    'orderId', p_order_id,
    'imageId', p_image_id
  )::text, 'UTF8')), 'hex');
  SELECT * INTO v_prior
  FROM public.wos_additional_image_receipts receipt
  WHERE receipt.request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.order_id <> p_order_id
      OR v_prior.image_id <> p_image_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.operation <> 'REMOVE_DRAFT_IMAGE'
      OR v_prior.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json || jsonb_build_object('status', 'REPLAYED');
  END IF;
  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (v_actor.role = 'sales' AND v_actor.id NOT IN (
      v_order.created_by_profile_id,
      v_order.sales_owner_profile_id
    ))
    OR v_order.workflow_status NOT IN ('DRAFT', 'NEEDS_INFORMATION')
    OR EXISTS (
      SELECT 1 FROM public.wos_submission_receipts receipt
      WHERE receipt.order_id = v_order.id
        AND receipt.organization_id = v_order.organization_id
        AND receipt.source_version_label = v_order.version_label
    )
  THEN
    RAISE EXCEPTION 'ORDER_NOT_EDITABLE' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_image
  FROM public.wos_reference_images image
  WHERE image.id = p_image_id
    AND image.organization_id = v_actor.org_id
    AND image.entity_type = 'PRODUCTION_ORDER'
    AND image.entity_id = p_order_id
    AND image.version_label = v_order.version_label
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'IMAGE_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  IF v_image.image_status = 'ARCHIVED' THEN
    v_response := jsonb_build_object(
      'status', 'REPLAYED',
      'orderId', p_order_id,
      'imageId', p_image_id,
      'bucket', v_image.storage_bucket,
      'storagePath', v_image.storage_path
    );
    INSERT INTO public.wos_additional_image_receipts (
      request_id, organization_id, order_id, image_id, actor_profile_id,
      operation, payload_fingerprint, response_json
    ) VALUES (
      p_request_id, v_actor.org_id, p_order_id, p_image_id, v_actor.id,
      'REMOVE_DRAFT_IMAGE', v_fingerprint, v_response
    );
    RETURN v_response;
  END IF;
  IF v_image.image_status <> 'READY' OR v_image.superseded_at IS NOT NULL THEN
    RAISE EXCEPTION 'IMAGE_NOT_EDITABLE' USING ERRCODE = '42501';
  END IF;
  UPDATE public.wos_reference_images
  SET image_status = 'ARCHIVED',
      superseded_at = clock_timestamp()
  WHERE id = p_image_id;
  DELETE FROM public.wos_verified_image_proofs
  WHERE image_id = p_image_id
    AND order_id = p_order_id
    AND organization_id = v_actor.org_id;
  v_response := jsonb_build_object(
    'status', 'REMOVED',
    'orderId', p_order_id,
    'imageId', p_image_id,
    'bucket', v_image.storage_bucket,
    'storagePath', v_image.storage_path
  );
  INSERT INTO public.wos_additional_image_receipts (
    request_id, organization_id, order_id, image_id, actor_profile_id,
    operation, payload_fingerprint, response_json
  ) VALUES (
    p_request_id, v_actor.org_id, p_order_id, p_image_id, v_actor.id,
    'REMOVE_DRAFT_IMAGE', v_fingerprint, v_response
  );
  RETURN v_response;
END;
$remove_draft_image$;

REVOKE ALL ON FUNCTION public.wos_v1_remove_draft_image(
  uuid, uuid, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_remove_draft_image(
  uuid, uuid, uuid
) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
