-- WOS V1 batch-delivery handoff and production execution.
--
-- This migration adds task-scoped material, scheduling, execution and shipment
-- facts. It does not reinterpret existing order-level schedules, production
-- records or commercial delivery documents, and it never auto-starts work.

BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN (
    'wos_v1_batch_delivery_production_ci',
    'wos_v1_batch_delivery_upgrade_ci'
  )
    AND current_setting(
      'wos_v1.batch_delivery_production_authorized',
      true
    ) IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_PRODUCTION_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass('public.wos_production_orders') IS NULL
    OR to_regclass('public.wos_production_order_batches') IS NULL
    OR to_regclass('public.wos_production_machines') IS NULL
    OR to_regclass('public.wos_production_machine_windows') IS NULL
    OR to_regclass('public.wos_workshop_workers') IS NULL
    OR to_regclass('public.profiles') IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

CREATE TABLE public.wos_production_tasks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  task_number text NOT NULL CHECK (task_number ~ '^T[1-9][0-9]{0,8}$'),
  version_label text NOT NULL,
  manufacturing_spec_revision_id uuid,
  target_quantity integer NOT NULL CHECK (target_quantity > 0),
  unit text NOT NULL DEFAULT 'PIECE'
    CHECK (unit IN ('PIECE', 'SHEET')),
  status text NOT NULL DEFAULT 'WAITING_MATERIAL'
    CHECK (status IN (
      'DRAFT',
      'WAITING_MATERIAL',
      'MATERIAL_READY',
      'READY_TO_SCHEDULE',
      'SCHEDULED',
      'RELEASED',
      'IN_PRODUCTION',
      'PAUSED',
      'PRODUCTION_COMPLETE',
      'COMPLETED',
      'SHORT_CLOSED',
      'CANCELLED'
    )),
  material_revision integer NOT NULL DEFAULT 0
    CHECK (material_revision >= 0),
  schedule_revision integer NOT NULL DEFAULT 0
    CHECK (schedule_revision >= 0),
  material_ready boolean NOT NULL DEFAULT false,
  spec_digest text CHECK (spec_digest IS NULL OR spec_digest ~ '^[a-f0-9]{64}$'),
  material_digest text CHECK (
    material_digest IS NULL OR material_digest ~ '^[a-f0-9]{64}$'
  ),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  row_version integer NOT NULL DEFAULT 1 CHECK (row_version > 0),
  UNIQUE (order_id, task_number)
);

CREATE INDEX wos_production_tasks_order_status_idx
  ON public.wos_production_tasks (
    organization_id, order_id, status, created_at
  );

CREATE TABLE public.wos_task_delivery_links (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  delivery_batch_id uuid NOT NULL REFERENCES public.wos_production_order_batches(id),
  planned_quantity integer NOT NULL CHECK (planned_quantity > 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (task_id, delivery_batch_id)
);

CREATE TABLE public.wos_task_material_requirements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  resource_type text NOT NULL
    CHECK (resource_type IN (
      'INCOMING_MATERIAL',
      'FILM',
      'FIXTURE',
      'SIGNED_SAMPLE'
    )),
  unit text NOT NULL CHECK (length(unit) BETWEEN 1 AND 24),
  required_quantity numeric(18, 3) NOT NULL CHECK (required_quantity > 0),
  requires_physical_check boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (task_id, resource_type)
);

CREATE TABLE public.wos_task_material_arrivals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  resource_type text NOT NULL
    CHECK (resource_type IN (
      'INCOMING_MATERIAL',
      'FILM',
      'FIXTURE',
      'SIGNED_SAMPLE'
    )),
  unit text NOT NULL CHECK (length(unit) BETWEEN 1 AND 24),
  quantity numeric(18, 3) NOT NULL CHECK (quantity > 0),
  arrived_at timestamptz NOT NULL,
  note text CHECK (note IS NULL OR length(note) <= 500),
  received_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX wos_task_material_arrivals_order_idx
  ON public.wos_task_material_arrivals (
    organization_id, order_id, resource_type, arrived_at
  );

CREATE TABLE public.wos_task_material_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  arrival_id uuid NOT NULL REFERENCES public.wos_task_material_arrivals(id),
  resource_type text NOT NULL,
  unit text NOT NULL,
  allocated_quantity numeric(18, 3) NOT NULL CHECK (allocated_quantity > 0),
  consumed_quantity numeric(18, 3) NOT NULL DEFAULT 0
    CHECK (consumed_quantity >= 0),
  returned_quantity numeric(18, 3) NOT NULL DEFAULT 0
    CHECK (returned_quantity >= 0),
  allocated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (consumed_quantity + returned_quantity <= allocated_quantity)
);

CREATE INDEX wos_task_material_allocations_task_idx
  ON public.wos_task_material_allocations (
    organization_id, task_id, resource_type, created_at
  );

CREATE TABLE public.wos_task_material_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  allocation_id uuid NOT NULL REFERENCES public.wos_task_material_allocations(id),
  event_type text NOT NULL CHECK (event_type IN ('CONSUME', 'RETURN')),
  quantity numeric(18, 3) NOT NULL CHECK (quantity > 0),
  reason text NOT NULL CHECK (length(reason) BETWEEN 5 AND 500),
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.wos_task_schedule_revisions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  revision integer NOT NULL CHECK (revision > 0),
  status text NOT NULL CHECK (
    status IN ('CURRENT', 'SUPERSEDED', 'CANCELLED')
  ),
  machine_id uuid NOT NULL REFERENCES public.wos_production_machines(id),
  machine_configuration_revision integer NOT NULL,
  requested_start timestamptz NOT NULL,
  scheduled_start timestamptz NOT NULL,
  scheduled_end timestamptz NOT NULL,
  planned_quantity integer NOT NULL CHECK (planned_quantity > 0),
  effective_minutes integer NOT NULL CHECK (effective_minutes > 0),
  working_day_count integer NOT NULL CHECK (working_day_count > 0),
  segment_count integer NOT NULL CHECK (segment_count > 0),
  primary_worker_id uuid NOT NULL REFERENCES public.wos_workshop_workers(id),
  assistant_worker_ids uuid[] NOT NULL DEFAULT ARRAY[]::uuid[],
  material_revision integer NOT NULL,
  spec_digest text NOT NULL,
  plan_snapshot jsonb NOT NULL,
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  superseded_at timestamptz,
  cancelled_at timestamptz,
  cancel_reason text,
  CHECK (scheduled_start < scheduled_end),
  CHECK (cardinality(assistant_worker_ids) <= 20),
  CHECK (NOT (primary_worker_id = ANY(assistant_worker_ids))),
  UNIQUE (task_id, revision)
);

CREATE UNIQUE INDEX wos_task_schedule_revisions_one_current_idx
  ON public.wos_task_schedule_revisions (task_id)
  WHERE status = 'CURRENT';

CREATE TABLE public.wos_task_schedule_segments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  schedule_revision_id uuid NOT NULL
    REFERENCES public.wos_task_schedule_revisions(id),
  sequence_no integer NOT NULL CHECK (sequence_no > 0),
  work_date date NOT NULL,
  weekday smallint NOT NULL CHECK (weekday BETWEEN 1 AND 7),
  source_window_id uuid,
  window_local_start_time time NOT NULL,
  window_local_end_time time NOT NULL,
  scheduled_start timestamptz NOT NULL,
  scheduled_end timestamptz NOT NULL,
  effective_minutes integer NOT NULL CHECK (effective_minutes > 0),
  capacity_per_hour_snapshot integer NOT NULL CHECK (
    capacity_per_hour_snapshot > 0
  ),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (scheduled_start < scheduled_end),
  CHECK (window_local_start_time < window_local_end_time),
  UNIQUE (schedule_revision_id, sequence_no)
);

CREATE TABLE public.wos_task_schedule_resources (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  schedule_revision_id uuid NOT NULL
    REFERENCES public.wos_task_schedule_revisions(id),
  segment_id uuid NOT NULL REFERENCES public.wos_task_schedule_segments(id),
  resource_type text NOT NULL CHECK (
    resource_type IN ('MACHINE', 'WORKER')
  ),
  resource_id uuid NOT NULL,
  active_from timestamptz NOT NULL,
  active_to timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'ACTIVE' CHECK (
    status IN ('ACTIVE', 'RELEASED')
  ),
  released_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (active_from < active_to),
  UNIQUE (segment_id, resource_type, resource_id)
);

CREATE INDEX wos_task_schedule_resources_active_idx
  ON public.wos_task_schedule_resources (
    organization_id, resource_type, resource_id, active_from, active_to
  ) WHERE status = 'ACTIVE';

CREATE TABLE public.wos_task_schedule_bindings (
  request_id uuid PRIMARY KEY,
  organization_id uuid NOT NULL,
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  machine_id uuid NOT NULL REFERENCES public.wos_production_machines(id),
  expected_machine_configuration_revision integer NOT NULL,
  requested_start timestamptz NOT NULL,
  planned_quantity integer NOT NULL,
  primary_worker_id uuid NOT NULL,
  assistant_worker_ids uuid[] NOT NULL,
  material_revision integer NOT NULL,
  spec_digest text NOT NULL,
  payload_fingerprint text NOT NULL,
  created_by_profile_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.wos_task_releases (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  schedule_revision_id uuid NOT NULL
    REFERENCES public.wos_task_schedule_revisions(id),
  machine_id uuid NOT NULL REFERENCES public.wos_production_machines(id),
  primary_worker_id uuid NOT NULL REFERENCES public.wos_workshop_workers(id),
  assistant_worker_ids uuid[] NOT NULL DEFAULT ARRAY[]::uuid[],
  material_revision integer NOT NULL,
  spec_digest text NOT NULL,
  status text NOT NULL DEFAULT 'ACTIVE' CHECK (
    status IN ('ACTIVE', 'REVOKED')
  ),
  released_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  note text CHECK (note IS NULL OR length(note) <= 500),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  revoked_at timestamptz
);

CREATE UNIQUE INDEX wos_task_releases_one_active_idx
  ON public.wos_task_releases (task_id)
  WHERE status = 'ACTIVE';

CREATE TABLE public.wos_task_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  run_number integer NOT NULL CHECK (run_number > 0),
  release_id uuid NOT NULL REFERENCES public.wos_task_releases(id),
  schedule_revision_id uuid NOT NULL
    REFERENCES public.wos_task_schedule_revisions(id),
  machine_id uuid NOT NULL REFERENCES public.wos_production_machines(id),
  primary_worker_id uuid NOT NULL REFERENCES public.wos_workshop_workers(id),
  assistant_worker_ids uuid[] NOT NULL DEFAULT ARRAY[]::uuid[],
  status text NOT NULL CHECK (
    status IN ('PREPARED', 'RUNNING', 'PAUSED', 'ENDED')
  ),
  machine_held boolean NOT NULL DEFAULT false,
  started_at timestamptz,
  paused_at timestamptz,
  resumed_at timestamptz,
  ended_at timestamptz,
  started_by_profile_id uuid REFERENCES public.profiles(id),
  paused_by_profile_id uuid REFERENCES public.profiles(id),
  resumed_by_profile_id uuid REFERENCES public.profiles(id),
  ended_by_profile_id uuid REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (task_id, run_number)
);

CREATE UNIQUE INDEX wos_task_runs_one_unended_per_task_idx
  ON public.wos_task_runs (task_id)
  WHERE ended_at IS NULL;

CREATE TABLE public.wos_task_production_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  run_id uuid NOT NULL REFERENCES public.wos_task_runs(id),
  report_kind text NOT NULL CHECK (
    report_kind IN ('REPORT', 'CORRECTION')
  ),
  good_delta integer NOT NULL,
  defect_delta integer NOT NULL DEFAULT 0,
  corrects_report_id uuid REFERENCES public.wos_task_production_reports(id),
  reason text CHECK (reason IS NULL OR length(reason) BETWEEN 5 AND 500),
  note text CHECK (note IS NULL OR length(note) <= 500),
  actual_worker_id uuid REFERENCES public.wos_workshop_workers(id),
  reporter_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  registrar_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (good_delta <> 0 OR defect_delta <> 0),
  CHECK (report_kind = 'REPORT' OR corrects_report_id IS NOT NULL)
);

CREATE INDEX wos_task_production_reports_task_idx
  ON public.wos_task_production_reports (
    organization_id, task_id, created_at, id
  );

CREATE TABLE public.wos_task_short_closures (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  run_id uuid NOT NULL REFERENCES public.wos_task_runs(id),
  target_quantity integer NOT NULL,
  good_quantity integer NOT NULL,
  defect_quantity integer NOT NULL,
  shortage_quantity integer NOT NULL CHECK (shortage_quantity > 0),
  reason text NOT NULL CHECK (length(reason) BETWEEN 5 AND 500),
  confirmed_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.wos_task_good_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  delivery_batch_id uuid NOT NULL REFERENCES public.wos_production_order_batches(id),
  quantity integer NOT NULL CHECK (quantity > 0),
  allocated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  note text CHECK (note IS NULL OR length(note) <= 500),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX wos_task_good_allocations_task_batch_idx
  ON public.wos_task_good_allocations (
    organization_id, task_id, delivery_batch_id, created_at
  );

CREATE TABLE public.wos_task_shipments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  shipped_at timestamptz NOT NULL,
  handled_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  delivery_document_id uuid,
  note text CHECK (note IS NULL OR length(note) <= 500),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.wos_task_shipment_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  shipment_id uuid NOT NULL REFERENCES public.wos_task_shipments(id),
  allocation_id uuid NOT NULL REFERENCES public.wos_task_good_allocations(id),
  delivery_batch_id uuid NOT NULL REFERENCES public.wos_production_order_batches(id),
  quantity integer NOT NULL CHECK (quantity > 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.wos_task_shipment_corrections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  shipment_item_id uuid NOT NULL REFERENCES public.wos_task_shipment_items(id),
  quantity integer NOT NULL CHECK (quantity > 0),
  reason text NOT NULL CHECK (length(reason) BETWEEN 5 AND 500),
  corrected_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.wos_task_insertions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  root_task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  root_run_id uuid NOT NULL REFERENCES public.wos_task_runs(id),
  inserted_task_id uuid NOT NULL REFERENCES public.wos_production_tasks(id),
  inserted_run_id uuid NOT NULL REFERENCES public.wos_task_runs(id),
  machine_id uuid NOT NULL REFERENCES public.wos_production_machines(id),
  status text NOT NULL CHECK (
    status IN ('SCHEDULED', 'ACTIVE', 'COMPLETED', 'CANCELLED')
  ),
  started_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  started_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  completed_at timestamptz,
  cancelled_at timestamptz,
  cancel_reason text,
  CHECK (root_task_id <> inserted_task_id),
  CHECK (root_run_id <> inserted_run_id)
);

CREATE UNIQUE INDEX wos_task_insertions_one_active_root_idx
  ON public.wos_task_insertions (root_run_id)
  WHERE status IN ('SCHEDULED', 'ACTIVE');

CREATE TABLE public.wos_task_order_closures (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  closing_snapshot jsonb NOT NULL,
  confirmed_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.wos_v1_batch_delivery_receipts (
  request_id uuid PRIMARY KEY,
  organization_id uuid NOT NULL,
  operation text NOT NULL,
  aggregate_id uuid NOT NULL,
  actor_profile_id uuid NOT NULL,
  payload_fingerprint text NOT NULL,
  response_json jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE public.wos_production_tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_delivery_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_material_requirements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_material_arrivals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_material_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_material_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_schedule_revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_schedule_segments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_schedule_resources ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_schedule_bindings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_releases ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_production_reports ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_short_closures ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_good_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_shipments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_shipment_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_shipment_corrections ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_insertions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_task_order_closures ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_v1_batch_delivery_receipts ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
  public.wos_production_tasks,
  public.wos_task_delivery_links,
  public.wos_task_material_requirements,
  public.wos_task_material_arrivals,
  public.wos_task_material_allocations,
  public.wos_task_material_events,
  public.wos_task_schedule_revisions,
  public.wos_task_schedule_segments,
  public.wos_task_schedule_resources,
  public.wos_task_schedule_bindings,
  public.wos_task_releases,
  public.wos_task_runs,
  public.wos_task_production_reports,
  public.wos_task_short_closures,
  public.wos_task_good_allocations,
  public.wos_task_shipments,
  public.wos_task_shipment_items,
  public.wos_task_shipment_corrections,
  public.wos_task_insertions,
  public.wos_task_order_closures,
  public.wos_v1_batch_delivery_receipts
FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_batch_actor(
  p_roles text[]
) RETURNS public.profiles
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $actor$
  SELECT profile
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role = ANY(p_roles)
  LIMIT 1
$actor$;

REVOKE ALL ON FUNCTION public.wos_v1_batch_actor(text[])
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_batch_fingerprint(
  p_operation text,
  p_aggregate_id uuid,
  p_payload jsonb
) RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $fingerprint$
  SELECT encode(
    sha256(convert_to(
      jsonb_build_object(
        'operation', p_operation,
        'aggregateId', p_aggregate_id,
        'payload', p_payload
      )::text,
      'UTF8'
    )),
    'hex'
  )
$fingerprint$;

REVOKE ALL ON FUNCTION public.wos_v1_batch_fingerprint(text, uuid, jsonb)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_spec_digest(
  p_task_id uuid
) RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $spec$
  SELECT encode(
    sha256(convert_to(
      jsonb_build_object(
        'taskId', task.id,
        'orderId', production_order.id,
        'versionLabel', task.version_label,
        'manufacturingSpecRevisionId',
          task.manufacturing_spec_revision_id,
        'productName', production_order.product_name,
        'productMaterial', production_order.product_material,
        'surfaceTreatment', production_order.surface_treatment,
        'patternScope', production_order.pattern_scope,
        'positionReference', production_order.position_reference,
        'customerAcceptanceStandard',
          production_order.customer_acceptance_standard,
        'baselineId', baseline.id,
        'baselineProofDigest', baseline.workshop_proof_set_digest
      )::text,
      'UTF8'
    )),
    'hex'
  )
  FROM public.wos_production_tasks task
  JOIN public.wos_production_orders production_order
    ON production_order.id = task.order_id
    AND production_order.organization_id = task.organization_id
  LEFT JOIN LATERAL (
    SELECT visual_baseline.*
    FROM public.wos_visual_baselines visual_baseline
    WHERE visual_baseline.organization_id = task.organization_id
      AND visual_baseline.entity_type = 'PRODUCTION_ORDER'
      AND visual_baseline.entity_id = task.order_id
      AND visual_baseline.version_label = task.version_label
      AND visual_baseline.status = 'CURRENT'
      AND visual_baseline.superseded_at IS NULL
    ORDER BY visual_baseline.created_at DESC
    LIMIT 1
  ) baseline ON true
  WHERE task.id = p_task_id
$spec$;

REVOKE ALL ON FUNCTION public.wos_v1_task_spec_digest(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_material_digest(
  p_task_id uuid
) RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $material_digest$
  SELECT encode(
    sha256(convert_to(
      jsonb_build_object(
        'taskId', task.id,
        'materialRevision', task.material_revision,
        'allocations', (
          SELECT COALESCE(jsonb_agg(jsonb_build_object(
            'id', allocation.id,
            'resourceType', allocation.resource_type,
            'unit', allocation.unit,
            'allocated', allocation.allocated_quantity,
            'consumed', allocation.consumed_quantity,
            'returned', allocation.returned_quantity
          ) ORDER BY allocation.id), '[]'::jsonb)
          FROM public.wos_task_material_allocations allocation
          WHERE allocation.task_id = task.id
        )
      )::text,
      'UTF8'
    )),
    'hex'
  )
  FROM public.wos_production_tasks task
  WHERE task.id = p_task_id
$material_digest$;

REVOKE ALL ON FUNCTION public.wos_v1_task_material_digest(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_seed_requirements(
  p_task_id uuid
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $seed_requirements$
DECLARE
  v_task public.wos_production_tasks%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
BEGIN
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;
  SELECT * INTO v_order
  FROM public.wos_production_orders
  WHERE id = v_task.order_id
    AND organization_id = v_task.organization_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_ORDER_MISSING' USING ERRCODE = 'P0002';
  END IF;

  INSERT INTO public.wos_task_material_requirements (
    organization_id,
    task_id,
    resource_type,
    unit,
    required_quantity,
    requires_physical_check
  ) VALUES
    (
      v_task.organization_id,
      v_task.id,
      'INCOMING_MATERIAL',
      CASE WHEN v_task.unit = 'SHEET' THEN 'SHEET' ELSE 'PIECE' END,
      v_task.target_quantity,
      true
    ),
    (
      v_task.organization_id,
      v_task.id,
      'FILM',
      COALESCE(NULLIF(v_order.film_quantity_unit, ''), 'SHEET'),
      GREATEST(
        0.001,
        ROUND(
          COALESCE(v_order.film_quantity, 1)
            * v_task.target_quantity::numeric
            / GREATEST(v_order.requested_quantity, 1),
          3
        )
      ),
      true
    ),
    (
      v_task.organization_id,
      v_task.id,
      'FIXTURE',
      'CHECK',
      1,
      true
    ),
    (
      v_task.organization_id,
      v_task.id,
      'SIGNED_SAMPLE',
      'CHECK',
      1,
      true
    )
  ON CONFLICT (task_id, resource_type) DO NOTHING;
END;
$seed_requirements$;

REVOKE ALL ON FUNCTION public.wos_v1_task_seed_requirements(uuid)
  FROM PUBLIC, anon, authenticated;

-- Existing orders receive one planning task only. This does not create M2,
-- material, schedule, release, run, production or shipment facts.
INSERT INTO public.wos_production_tasks (
  organization_id,
  order_id,
  task_number,
  version_label,
  manufacturing_spec_revision_id,
  target_quantity,
  unit,
  status,
  created_by_profile_id
)
SELECT
  production_order.organization_id,
  production_order.id,
  'T1',
  production_order.version_label,
  production_order.manufacturing_spec_revision_id,
  production_order.requested_quantity,
  'PIECE',
  'DRAFT',
  COALESCE(
    production_order.created_by_profile_id,
    production_order.sales_owner_profile_id,
    (
      SELECT profile.id
      FROM public.profiles profile
      WHERE profile.org_id = production_order.organization_id
        AND profile.is_active = true
        AND profile.role IN ('admin', 'manager')
      ORDER BY profile.id
      LIMIT 1
    )
  )
FROM public.wos_production_orders production_order
WHERE production_order.workflow_status <> 'DRAFT'
  AND production_order.workflow_status <> 'CANCELLED'
  AND NOT EXISTS (
    SELECT 1
    FROM public.wos_production_tasks existing_task
    WHERE existing_task.order_id = production_order.id
  )
  AND COALESCE(
    production_order.created_by_profile_id,
    production_order.sales_owner_profile_id,
    (
      SELECT profile.id
      FROM public.profiles profile
      WHERE profile.org_id = production_order.organization_id
        AND profile.is_active = true
        AND profile.role IN ('admin', 'manager')
      ORDER BY profile.id
      LIMIT 1
    )
  ) IS NOT NULL;

SELECT public.wos_v1_task_seed_requirements(task.id)
FROM public.wos_production_tasks task
WHERE NOT EXISTS (
  SELECT 1
  FROM public.wos_task_material_requirements requirement
  WHERE requirement.task_id = task.id
);

INSERT INTO public.wos_task_delivery_links (
  organization_id,
  task_id,
  order_id,
  delivery_batch_id,
  planned_quantity
)
SELECT
  task.organization_id,
  task.id,
  task.order_id,
  batch.id,
  batch.batch_quantity
FROM public.wos_production_tasks task
JOIN public.wos_production_orders production_order
  ON production_order.id = task.order_id
  AND production_order.organization_id = task.organization_id
JOIN public.wos_production_order_batches batch
  ON batch.order_id = task.order_id
  AND batch.organization_id = task.organization_id
  AND batch.version_label = task.version_label
WHERE task.task_number = 'T1'
ON CONFLICT (task_id, delivery_batch_id) DO NOTHING;

CREATE OR REPLACE FUNCTION public.wos_v1_task_next_number(
  p_order_id uuid
) RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $next_number$
  SELECT 'T' || (
    COALESCE(MAX(
      NULLIF(substring(task_number FROM 2), '')::integer
    ), 0) + 1
  )::text
  FROM public.wos_production_tasks
  WHERE order_id = p_order_id
$next_number$;

REVOKE ALL ON FUNCTION public.wos_v1_task_next_number(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_create(
  p_task_id uuid,
  p_request_id uuid,
  p_order_id uuid,
  p_target_quantity integer,
  p_delivery_batch_ids uuid[],
  p_requested_start timestamptz,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_create$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_task public.wos_production_tasks%ROWTYPE;
  v_link_ids uuid[];
  v_batch_total integer;
  v_good_total integer;
  v_open_commitment integer;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['admin', 'manager']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_task_id IS NULL
    OR p_request_id IS NULL
    OR p_order_id IS NULL
    OR p_target_quantity IS NULL
    OR p_target_quantity <= 0
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_INPUT_INVALID' USING ERRCODE = '22023';
  END IF;

  v_payload := jsonb_build_object(
    'orderId', p_order_id,
    'targetQuantity', p_target_quantity,
    'deliveryBatchIds', to_jsonb(
      COALESCE(p_delivery_batch_ids, ARRAY[]::uuid[])
    ),
    'requestedStart', p_requested_start,
    'note', NULLIF(btrim(COALESCE(p_note, '')), '')
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'CREATE_TASK',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'CREATE_TASK'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task-order:' || p_order_id::text, 0)
  );
  SELECT * INTO v_order
  FROM public.wos_production_orders
  WHERE id = p_order_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_order.workflow_status IN ('DRAFT', 'CANCELLED', 'CLOSED')
  THEN
    RAISE EXCEPTION 'WOS_TASK_ORDER_NOT_EDITABLE'
      USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.wos_production_tasks
    WHERE id = p_task_id
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_ID_ALREADY_USED' USING ERRCODE = '23505';
  END IF;

  SELECT COALESCE(sum(batch.batch_quantity), 0)::integer
  INTO v_batch_total
  FROM public.wos_production_order_batches batch
  WHERE batch.organization_id = v_actor.org_id
    AND batch.order_id = p_order_id
    AND batch.version_label = v_order.version_label;
  IF v_batch_total <> v_order.requested_quantity THEN
    RAISE EXCEPTION 'WOS_TASK_DELIVERY_PLAN_INVALID'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT COALESCE(sum(report.good_delta), 0)::integer
  INTO v_good_total
  FROM public.wos_task_production_reports report
  JOIN public.wos_production_tasks task ON task.id = report.task_id
  WHERE task.order_id = p_order_id;

  SELECT COALESCE(sum(
    GREATEST(
      task.target_quantity - (
        SELECT COALESCE(sum(report.good_delta), 0)
        FROM public.wos_task_production_reports report
        WHERE report.task_id = task.id
      ),
      0
    )
  ), 0)::integer
  INTO v_open_commitment
  FROM public.wos_production_tasks task
  WHERE task.order_id = p_order_id
    AND task.status NOT IN ('COMPLETED', 'SHORT_CLOSED', 'CANCELLED');

  IF v_good_total + v_open_commitment + p_target_quantity
    > v_order.requested_quantity
  THEN
    RAISE EXCEPTION 'WOS_TASK_PRODUCTION_OVERCOMMITTED'
      USING ERRCODE = 'PT409';
  END IF;

  IF p_delivery_batch_ids IS NOT NULL
    AND cardinality(p_delivery_batch_ids) > 0
  THEN
    SELECT array_agg(DISTINCT batch_id)
    INTO v_link_ids
    FROM unnest(p_delivery_batch_ids) batch_id;
    IF cardinality(v_link_ids) <> cardinality(p_delivery_batch_ids) THEN
      RAISE EXCEPTION 'WOS_TASK_DELIVERY_LINK_DUPLICATE'
        USING ERRCODE = '22023';
    END IF;
    IF EXISTS (
      SELECT 1
      FROM unnest(v_link_ids) requested(batch_id)
      LEFT JOIN public.wos_production_order_batches batch
        ON batch.id = requested.batch_id
        AND batch.organization_id = v_actor.org_id
        AND batch.order_id = p_order_id
        AND batch.version_label = v_order.version_label
      WHERE batch.id IS NULL
    ) THEN
      RAISE EXCEPTION 'WOS_TASK_DELIVERY_BATCH_INVALID'
        USING ERRCODE = 'PT409';
    END IF;
  ELSE
    SELECT array_agg(batch.id ORDER BY batch.batch_number)
    INTO v_link_ids
    FROM public.wos_production_order_batches batch
    WHERE batch.organization_id = v_actor.org_id
      AND batch.order_id = p_order_id
      AND batch.version_label = v_order.version_label;
  END IF;

  INSERT INTO public.wos_production_tasks (
    id,
    organization_id,
    order_id,
    task_number,
    version_label,
    manufacturing_spec_revision_id,
    target_quantity,
    unit,
    status,
    created_by_profile_id
  ) VALUES (
    p_task_id,
    v_actor.org_id,
    p_order_id,
    public.wos_v1_task_next_number(p_order_id),
    v_order.version_label,
    v_order.manufacturing_spec_revision_id,
    p_target_quantity,
    'PIECE',
    'WAITING_MATERIAL',
    v_actor.id
  ) RETURNING * INTO v_task;

  PERFORM public.wos_v1_task_seed_requirements(v_task.id);

  IF v_link_ids IS NOT NULL THEN
    INSERT INTO public.wos_task_delivery_links (
      organization_id,
      task_id,
      order_id,
      delivery_batch_id,
      planned_quantity
    )
    SELECT
      v_actor.org_id,
      v_task.id,
      p_order_id,
      batch.id,
      batch.batch_quantity
    FROM public.wos_production_order_batches batch
    WHERE batch.id = ANY(v_link_ids)
      AND batch.organization_id = v_actor.org_id
      AND batch.order_id = p_order_id
      AND batch.version_label = v_order.version_label;
  END IF;

  v_response := jsonb_build_object(
    'status', 'CREATED',
    'taskId', v_task.id,
    'taskNumber', v_task.task_number,
    'orderId', p_order_id,
    'targetQuantity', v_task.target_quantity,
    'deliveryBatchIds', to_jsonb(COALESCE(v_link_ids, ARRAY[]::uuid[])),
    'requestedStart', p_requested_start,
    'canStart', false
  );

  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'CREATE_TASK',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );

  RETURN v_response;
END;
$task_create$;

REVOKE ALL ON FUNCTION public.wos_v1_task_create(
  uuid, uuid, uuid, integer, uuid[], timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_create(
  uuid, uuid, uuid, integer, uuid[], timestamptz, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_material_receive(
  p_request_id uuid,
  p_task_id uuid,
  p_resource_type text,
  p_unit text,
  p_quantity numeric,
  p_arrived_at timestamptz,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $material_receive$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_arrival_id uuid := gen_random_uuid();
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_task_id IS NULL
    OR p_resource_type NOT IN (
      'INCOMING_MATERIAL',
      'FILM',
      'FIXTURE',
      'SIGNED_SAMPLE'
    )
    OR p_unit IS NULL
    OR length(p_unit) NOT BETWEEN 1 AND 24
    OR p_quantity IS NULL
    OR p_quantity <= 0
    OR p_arrived_at IS NULL
    OR p_arrived_at > clock_timestamp() + interval '5 minutes'
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'resourceType', p_resource_type,
    'unit', p_unit,
    'quantity', p_quantity,
    'arrivedAt', p_arrived_at,
    'note', NULLIF(btrim(COALESCE(p_note, '')), '')
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'RECEIVE_MATERIAL',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'RECEIVE_MATERIAL'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_task.status IN ('COMPLETED', 'SHORT_CLOSED', 'CANCELLED')
  THEN
    RAISE EXCEPTION 'WOS_TASK_NOT_MATERIAL_EDITABLE'
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_task_material_arrivals (
    id,
    organization_id,
    order_id,
    resource_type,
    unit,
    quantity,
    arrived_at,
    note,
    received_by_profile_id
  ) VALUES (
    v_arrival_id,
    v_actor.org_id,
    v_task.order_id,
    p_resource_type,
    p_unit,
    p_quantity,
    p_arrived_at,
    NULLIF(btrim(COALESCE(p_note, '')), ''),
    v_actor.id
  );

  v_response := jsonb_build_object(
    'status', 'RECEIVED',
    'arrivalId', v_arrival_id,
    'taskId', p_task_id,
    'resourceType', p_resource_type,
    'unit', p_unit,
    'quantity', p_quantity,
    'arrivedAt', p_arrived_at
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'RECEIVE_MATERIAL',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$material_receive$;

REVOKE ALL ON FUNCTION public.wos_v1_task_material_receive(
  uuid, uuid, text, text, numeric, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_material_receive(
  uuid, uuid, text, text, numeric, timestamptz, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_material_allocate(
  p_request_id uuid,
  p_task_id uuid,
  p_arrival_id uuid,
  p_quantity numeric,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $material_allocate$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_arrival public.wos_task_material_arrivals%ROWTYPE;
  v_requirement public.wos_task_material_requirements%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_committed numeric;
  v_reserved numeric;
  v_allocation_id uuid := gen_random_uuid();
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_task_id IS NULL
    OR p_arrival_id IS NULL
    OR p_quantity IS NULL
    OR p_quantity <= 0
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'arrivalId', p_arrival_id,
    'quantity', p_quantity,
    'note', NULLIF(btrim(COALESCE(p_note, '')), '')
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'ALLOCATE_MATERIAL',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'ALLOCATE_MATERIAL'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_task.status IN ('COMPLETED', 'SHORT_CLOSED', 'CANCELLED')
  THEN
    RAISE EXCEPTION 'WOS_TASK_NOT_MATERIAL_EDITABLE'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT * INTO v_arrival
  FROM public.wos_task_material_arrivals
  WHERE id = p_arrival_id
    AND organization_id = v_actor.org_id
    AND order_id = v_task.order_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_ARRIVAL_NOT_FOUND'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_requirement
  FROM public.wos_task_material_requirements
  WHERE task_id = p_task_id
    AND resource_type = v_arrival.resource_type
  FOR UPDATE;
  IF NOT FOUND
    OR v_requirement.unit <> v_arrival.unit
  THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_UNIT_OR_TYPE_MISMATCH'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT COALESCE(sum(
    allocation.allocated_quantity - allocation.returned_quantity
  ), 0)
  INTO v_committed
  FROM public.wos_task_material_allocations allocation
  WHERE allocation.arrival_id = p_arrival_id;
  IF v_committed + p_quantity > v_arrival.quantity THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_ARRIVAL_EXHAUSTED'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT COALESCE(sum(
    allocation.allocated_quantity
      - allocation.consumed_quantity
      - allocation.returned_quantity
  ), 0)
  INTO v_reserved
  FROM public.wos_task_material_allocations allocation
  WHERE allocation.task_id = p_task_id
    AND allocation.resource_type = v_arrival.resource_type;
  IF v_reserved + p_quantity > v_requirement.required_quantity THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_QUOTA_EXCEEDED'
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_task_material_allocations (
    id,
    organization_id,
    task_id,
    arrival_id,
    resource_type,
    unit,
    allocated_quantity,
    allocated_by_profile_id
  ) VALUES (
    v_allocation_id,
    v_actor.org_id,
    p_task_id,
    p_arrival_id,
    v_arrival.resource_type,
    v_arrival.unit,
    p_quantity,
    v_actor.id
  );

  UPDATE public.wos_production_tasks
  SET material_revision = material_revision + 1,
      material_ready = false,
      material_digest = NULL,
      status = CASE
        WHEN status IN (
          'MATERIAL_READY',
          'READY_TO_SCHEDULE',
          'SCHEDULED',
          'RELEASED'
        ) THEN 'WAITING_MATERIAL'
        ELSE status
      END,
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_task_id;

  UPDATE public.wos_task_releases
  SET status = 'REVOKED',
      revoked_at = clock_timestamp()
  WHERE task_id = p_task_id
    AND status = 'ACTIVE';

  v_response := jsonb_build_object(
    'status', 'ALLOCATED',
    'allocationId', v_allocation_id,
    'taskId', p_task_id,
    'arrivalId', p_arrival_id,
    'resourceType', v_arrival.resource_type,
    'unit', v_arrival.unit,
    'quantity', p_quantity
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'ALLOCATE_MATERIAL',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$material_allocate$;

REVOKE ALL ON FUNCTION public.wos_v1_task_material_allocate(
  uuid, uuid, uuid, numeric, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_material_allocate(
  uuid, uuid, uuid, numeric, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_material_event(
  p_request_id uuid,
  p_allocation_id uuid,
  p_event_type text,
  p_quantity numeric,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $material_event$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_allocation public.wos_task_material_allocations%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_available numeric;
  v_event_id uuid := gen_random_uuid();
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_allocation_id IS NULL
    OR p_event_type NOT IN ('CONSUME', 'RETURN')
    OR p_quantity IS NULL
    OR p_quantity <= 0
    OR p_reason IS NULL
    OR length(btrim(p_reason)) NOT BETWEEN 5 AND 500
  THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_EVENT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  SELECT allocation.* INTO v_allocation
  FROM public.wos_task_material_allocations allocation
  WHERE allocation.id = p_allocation_id
    AND allocation.organization_id = v_actor.org_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_ALLOCATION_NOT_FOUND'
      USING ERRCODE = 'PT409';
  END IF;

  v_payload := jsonb_build_object(
    'allocationId', p_allocation_id,
    'eventType', p_event_type,
    'quantity', p_quantity,
    'reason', btrim(p_reason)
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'MATERIAL_EVENT',
    v_allocation.task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'MATERIAL_EVENT'
      OR v_prior.aggregate_id <> v_allocation.task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || v_allocation.task_id::text, 0)
  );
  SELECT * INTO v_allocation
  FROM public.wos_task_material_allocations
  WHERE id = p_allocation_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = v_allocation.task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_task.status IN ('COMPLETED', 'SHORT_CLOSED', 'CANCELLED')
  THEN
    RAISE EXCEPTION 'WOS_TASK_NOT_MATERIAL_EDITABLE'
      USING ERRCODE = 'PT409';
  END IF;

  v_available := v_allocation.allocated_quantity
    - v_allocation.consumed_quantity
    - v_allocation.returned_quantity;
  IF p_quantity > v_available THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_RESERVED_QUANTITY_EXCEEDED'
      USING ERRCODE = 'PT409';
  END IF;

  UPDATE public.wos_task_material_allocations
  SET consumed_quantity = consumed_quantity
        + CASE WHEN p_event_type = 'CONSUME' THEN p_quantity ELSE 0 END,
      returned_quantity = returned_quantity
        + CASE WHEN p_event_type = 'RETURN' THEN p_quantity ELSE 0 END,
      updated_at = clock_timestamp()
  WHERE id = p_allocation_id;

  INSERT INTO public.wos_task_material_events (
    id,
    organization_id,
    task_id,
    allocation_id,
    event_type,
    quantity,
    reason,
    actor_profile_id
  ) VALUES (
    v_event_id,
    v_actor.org_id,
    v_allocation.task_id,
    p_allocation_id,
    p_event_type,
    p_quantity,
    btrim(p_reason),
    v_actor.id
  );

  UPDATE public.wos_production_tasks
  SET material_revision = material_revision + 1,
      material_ready = CASE
        WHEN status IN ('IN_PRODUCTION', 'PAUSED') THEN material_ready
        ELSE false
      END,
      material_digest = CASE
        WHEN status IN ('IN_PRODUCTION', 'PAUSED') THEN material_digest
        ELSE NULL
      END,
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = v_allocation.task_id;

  v_response := jsonb_build_object(
    'status', p_event_type || '_RECORDED',
    'eventId', v_event_id,
    'allocationId', p_allocation_id,
    'taskId', v_allocation.task_id,
    'eventType', p_event_type,
    'quantity', p_quantity
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'MATERIAL_EVENT',
    v_allocation.task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$material_event$;

REVOKE ALL ON FUNCTION public.wos_v1_task_material_event(
  uuid, uuid, text, numeric, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_material_event(
  uuid, uuid, text, numeric, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_material_ready(
  p_request_id uuid,
  p_task_id uuid,
  p_physical_check_attested boolean,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $material_ready$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_requirement public.wos_task_material_requirements%ROWTYPE;
  v_reserved numeric;
  v_spec_digest text;
  v_material_digest text;
  v_baseline_count integer;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_task_id IS NULL
    OR p_physical_check_attested IS DISTINCT FROM true
    OR p_note IS NULL
    OR length(btrim(p_note)) NOT BETWEEN 5 AND 500
  THEN
    RAISE EXCEPTION 'WOS_TASK_READY_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'physicalCheckAttested', p_physical_check_attested,
    'note', btrim(p_note)
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'MATERIAL_READY',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'MATERIAL_READY'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_task.status IN (
      'COMPLETED',
      'SHORT_CLOSED',
      'CANCELLED',
      'IN_PRODUCTION',
      'PAUSED'
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_NOT_READYABLE'
      USING ERRCODE = 'PT409';
  END IF;

  FOR v_requirement IN
    SELECT *
    FROM public.wos_task_material_requirements
    WHERE task_id = p_task_id
    ORDER BY resource_type
  LOOP
    SELECT COALESCE(sum(
      allocation.allocated_quantity
        - allocation.consumed_quantity
        - allocation.returned_quantity
    ), 0)
    INTO v_reserved
    FROM public.wos_task_material_allocations allocation
    WHERE allocation.task_id = p_task_id
      AND allocation.resource_type = v_requirement.resource_type
      AND allocation.unit = v_requirement.unit;
    IF v_reserved < v_requirement.required_quantity THEN
      RAISE EXCEPTION 'WOS_TASK_MATERIAL_QUOTA_INCOMPLETE:%',
        v_requirement.resource_type
        USING ERRCODE = 'PT409';
    END IF;
  END LOOP;

  SELECT count(*) INTO v_baseline_count
  FROM public.wos_visual_baselines baseline
  WHERE baseline.organization_id = v_actor.org_id
    AND baseline.entity_type = 'PRODUCTION_ORDER'
    AND baseline.entity_id = v_task.order_id
    AND baseline.version_label = v_task.version_label
    AND baseline.status = 'CURRENT'
    AND baseline.superseded_at IS NULL
    AND baseline.confirmed_by_office_profile_id IS NOT NULL
    AND baseline.confirmed_by_workshop_profile_id IS NOT NULL
    AND baseline.office_proof_set_digest IS NOT NULL
    AND baseline.office_proof_set_digest =
      baseline.workshop_proof_set_digest;
  IF v_baseline_count <> 1 THEN
    RAISE EXCEPTION 'WOS_TASK_CURRENT_BASELINE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  v_spec_digest := public.wos_v1_task_spec_digest(p_task_id);
  UPDATE public.wos_production_tasks
  SET material_revision = material_revision + 1,
      material_ready = true,
      material_digest = public.wos_v1_task_material_digest(p_task_id),
      spec_digest = v_spec_digest,
      status = CASE
        WHEN status IN ('DRAFT', 'WAITING_MATERIAL', 'MATERIAL_READY')
          THEN 'MATERIAL_READY'
        ELSE status
      END,
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_task_id
  RETURNING * INTO v_task;
  v_material_digest := v_task.material_digest;

  v_response := jsonb_build_object(
    'status', 'MATERIAL_READY',
    'taskId', p_task_id,
    'materialRevision', v_task.material_revision,
    'materialDigest', v_material_digest,
    'specDigest', v_task.spec_digest,
    'physicalCheckAttested', true,
    'canStart', false
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'MATERIAL_READY',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$material_ready$;

REVOKE ALL ON FUNCTION public.wos_v1_task_material_ready(
  uuid, uuid, boolean, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_material_ready(
  uuid, uuid, boolean, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_schedule_conflicts(
  p_organization_id uuid,
  p_task_id uuid,
  p_machine_id uuid,
  p_worker_ids uuid[],
  p_plan jsonb,
  p_exclude_task_schedule_revision uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $schedule_conflicts$
  WITH candidate AS (
    SELECT
      (segment.value ->> 'sequence')::integer AS sequence_no,
      (segment.value ->> 'scheduledStart')::timestamptz AS scheduled_start,
      (segment.value ->> 'scheduledEnd')::timestamptz AS scheduled_end
    FROM jsonb_array_elements(p_plan -> 'segments') segment
  ),
  machine_conflicts AS (
    SELECT
      candidate.sequence_no,
      'MACHINE'::text AS resource_type,
      p_machine_id AS resource_id,
      candidate.scheduled_start,
      candidate.scheduled_end,
      resource.task_id AS conflicting_task_id,
      resource.schedule_revision_id
    FROM candidate
    JOIN public.wos_task_schedule_resources resource
      ON resource.organization_id = p_organization_id
      AND resource.resource_type = 'MACHINE'
      AND resource.resource_id = p_machine_id
      AND resource.status = 'ACTIVE'
      AND resource.task_id <> p_task_id
      AND (
        p_exclude_task_schedule_revision IS NULL
        OR resource.schedule_revision_id <> p_exclude_task_schedule_revision
      )
      AND tstzrange(
        resource.active_from,
        resource.active_to,
        '[)'
      ) && tstzrange(
        candidate.scheduled_start,
        candidate.scheduled_end,
        '[)'
      )
    UNION ALL
    SELECT
      candidate.sequence_no,
      'MACHINE',
      p_machine_id,
      candidate.scheduled_start,
      candidate.scheduled_end,
      revision.order_id AS conflicting_task_id,
      resource.schedule_revision_id
    FROM candidate
    JOIN public.wos_production_schedule_resources resource
      ON resource.organization_id = p_organization_id
      AND resource.resource_type = 'MACHINE'
      AND resource.resource_id = p_machine_id
      AND resource.status = 'ACTIVE'
      AND tstzrange(
        resource.active_from,
        resource.active_to,
        '[)'
      ) && tstzrange(
        candidate.scheduled_start,
        candidate.scheduled_end,
        '[)'
      )
    JOIN public.wos_production_schedule_revisions revision
      ON revision.id = resource.schedule_revision_id
  ),
  worker_conflicts AS (
    SELECT
      candidate.sequence_no,
      'WORKER'::text AS resource_type,
      resource.resource_id,
      candidate.scheduled_start,
      candidate.scheduled_end,
      resource.task_id AS conflicting_task_id,
      resource.schedule_revision_id
    FROM candidate
    JOIN public.wos_task_schedule_resources resource
      ON resource.organization_id = p_organization_id
      AND resource.resource_type = 'WORKER'
      AND resource.resource_id = ANY(p_worker_ids)
      AND resource.status = 'ACTIVE'
      AND resource.task_id <> p_task_id
      AND (
        p_exclude_task_schedule_revision IS NULL
        OR resource.schedule_revision_id <> p_exclude_task_schedule_revision
      )
      AND tstzrange(
        resource.active_from,
        resource.active_to,
        '[)'
      ) && tstzrange(
        candidate.scheduled_start,
        candidate.scheduled_end,
        '[)'
      )
    UNION ALL
    SELECT
      candidate.sequence_no,
      'WORKER',
      resource.resource_id,
      candidate.scheduled_start,
      candidate.scheduled_end,
      revision.order_id,
      resource.schedule_revision_id
    FROM candidate
    JOIN public.wos_production_schedule_resources resource
      ON resource.organization_id = p_organization_id
      AND resource.resource_type = 'WORKER'
      AND resource.resource_id = ANY(p_worker_ids)
      AND resource.status = 'ACTIVE'
      AND tstzrange(
        resource.active_from,
        resource.active_to,
        '[)'
      ) && tstzrange(
        candidate.scheduled_start,
        candidate.scheduled_end,
        '[)'
      )
    JOIN public.wos_production_schedule_revisions revision
      ON revision.id = resource.schedule_revision_id
  )
  SELECT COALESCE(jsonb_agg(to_jsonb(conflict) ORDER BY
    conflict.scheduled_start,
    conflict.resource_type,
    conflict.resource_id
  ), '[]'::jsonb)
  FROM (
    SELECT * FROM machine_conflicts
    UNION ALL
    SELECT * FROM worker_conflicts
  ) conflict
$schedule_conflicts$;

REVOKE ALL ON FUNCTION public.wos_v1_task_schedule_conflicts(
  uuid, uuid, uuid, uuid[], jsonb, uuid
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_schedule_preview(
  p_request_id uuid,
  p_task_id uuid,
  p_machine_id uuid,
  p_expected_machine_configuration_revision integer,
  p_requested_start timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $schedule_preview$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_machine public.wos_production_machines%ROWTYPE;
  v_assistants uuid[];
  v_workers uuid[];
  v_good integer;
  v_remaining integer;
  v_plan jsonb;
  v_conflicts jsonb;
  v_payload jsonb;
  v_hash text;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_task_id IS NULL
    OR p_machine_id IS NULL
    OR p_expected_machine_configuration_revision IS NULL
    OR p_requested_start IS NULL
    OR p_primary_worker_id IS NULL
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  SELECT ARRAY(
    SELECT DISTINCT unnest(
      COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[])
    )
    ORDER BY 1
  ) INTO v_assistants;
  IF cardinality(v_assistants) <> cardinality(
      COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[])
    )
    OR cardinality(v_assistants) > 20
    OR p_primary_worker_id = ANY(v_assistants)
  THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
    AND organization_id = v_actor.org_id;
  IF NOT FOUND
    OR v_task.material_ready IS DISTINCT FROM true
    OR v_task.status NOT IN ('MATERIAL_READY', 'READY_TO_SCHEDULE', 'SCHEDULED')
  THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_READY_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_machine
  FROM public.wos_production_machines
  WHERE id = p_machine_id
    AND organization_id = v_actor.org_id
    AND is_active = true;
  IF NOT FOUND
    OR v_machine.configuration_revision
      <> p_expected_machine_configuration_revision
  THEN
    RAISE EXCEPTION 'WOS_TASK_MACHINE_CONFIGURATION_CONFLICT'
      USING ERRCODE = 'PT409';
  END IF;
  v_workers := ARRAY[p_primary_worker_id] || v_assistants;
  IF EXISTS (
    SELECT 1
    FROM unnest(v_workers) requested(worker_id)
    LEFT JOIN public.wos_workshop_workers worker
      ON worker.id = requested.worker_id
      AND worker.organization_id = v_actor.org_id
      AND worker.is_active = true
    WHERE worker.id IS NULL
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_WORKER_NOT_ACTIVE_OR_CROSS_ORG'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT COALESCE(sum(good_delta), 0)::integer
  INTO v_good
  FROM public.wos_task_production_reports
  WHERE task_id = p_task_id;
  v_remaining := v_task.target_quantity - v_good;
  IF v_remaining <= 0 THEN
    RAISE EXCEPTION 'WOS_TASK_REMAINING_QUANTITY_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'machineId', p_machine_id,
    'expectedMachineConfigurationRevision',
      p_expected_machine_configuration_revision,
    'requestedStart', p_requested_start,
    'primaryWorkerId', p_primary_worker_id,
    'assistantWorkerIds', to_jsonb(v_assistants),
    'plannedQuantity', v_remaining,
    'materialRevision', v_task.material_revision,
    'specDigest', v_task.spec_digest,
    'note', NULLIF(btrim(COALESCE(p_note, '')), '')
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'PREVIEW_TASK_SCHEDULE',
    p_task_id,
    v_payload
  );

  v_plan := public.wos_v1_schedule_plan(
    v_actor.org_id,
    p_machine_id,
    p_requested_start,
    v_remaining,
    370,
    1000
  );
  v_conflicts := public.wos_v1_task_schedule_conflicts(
    v_actor.org_id,
    p_task_id,
    p_machine_id,
    v_workers,
    v_plan,
    (
      SELECT schedule.id
      FROM public.wos_task_schedule_revisions schedule
      WHERE schedule.task_id = p_task_id
        AND schedule.status = 'CURRENT'
      LIMIT 1
    )
  );
  IF jsonb_array_length(v_conflicts) > 0 THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_CONFLICT:%',
      v_conflicts::text
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_task_schedule_bindings (
    request_id,
    organization_id,
    task_id,
    machine_id,
    expected_machine_configuration_revision,
    requested_start,
    planned_quantity,
    primary_worker_id,
    assistant_worker_ids,
    material_revision,
    spec_digest,
    payload_fingerprint,
    created_by_profile_id
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    p_task_id,
    p_machine_id,
    p_expected_machine_configuration_revision,
    p_requested_start,
    v_remaining,
    p_primary_worker_id,
    v_assistants,
    v_task.material_revision,
    v_task.spec_digest,
    v_hash,
    v_actor.id
  )
  ON CONFLICT (request_id) DO UPDATE SET
    request_id = EXCLUDED.request_id
  WHERE public.wos_task_schedule_bindings.organization_id =
      EXCLUDED.organization_id
    AND public.wos_task_schedule_bindings.task_id = EXCLUDED.task_id
    AND public.wos_task_schedule_bindings.payload_fingerprint =
      EXCLUDED.payload_fingerprint;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_PREVIEW_STALE'
      USING ERRCODE = 'PT409';
  END IF;

  RETURN jsonb_build_object(
    'status', 'PREVIEWED',
    'previewRequestId', p_request_id,
    'taskId', p_task_id,
    'machine', jsonb_build_object(
      'id', v_machine.id,
      'code', v_machine.machine_code,
      'name', v_machine.machine_name,
      'configurationRevision', v_machine.configuration_revision
    ),
    'plannedQuantity', v_remaining,
    'primaryWorkerId', p_primary_worker_id,
    'assistantWorkerIds', to_jsonb(v_assistants),
    'plan', v_plan,
    'conflicts', v_conflicts,
    'canStart', false
  );
END;
$schedule_preview$;

REVOKE ALL ON FUNCTION public.wos_v1_task_schedule_preview(
  uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_schedule_preview(
  uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_schedule_publish(
  p_request_id uuid,
  p_preview_request_id uuid,
  p_task_id uuid,
  p_machine_id uuid,
  p_expected_machine_configuration_revision integer,
  p_requested_start timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $schedule_publish$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_machine public.wos_production_machines%ROWTYPE;
  v_binding public.wos_task_schedule_bindings%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_assistants uuid[];
  v_workers uuid[];
  v_good integer;
  v_remaining integer;
  v_plan jsonb;
  v_conflicts jsonb;
  v_current public.wos_task_schedule_revisions%ROWTYPE;
  v_revision_id uuid;
  v_revision integer;
  v_response jsonb;
  v_payload jsonb;
  v_hash text;
  v_segment jsonb;
  v_segment_id uuid;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_preview_request_id IS NULL
    OR p_task_id IS NULL
    OR p_machine_id IS NULL
    OR p_expected_machine_configuration_revision IS NULL
    OR p_requested_start IS NULL
    OR p_primary_worker_id IS NULL
  THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  SELECT ARRAY(
    SELECT DISTINCT unnest(
      COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[])
    )
    ORDER BY 1
  ) INTO v_assistants;
  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'previewRequestId', p_preview_request_id,
    'machineId', p_machine_id,
    'expectedMachineConfigurationRevision',
      p_expected_machine_configuration_revision,
    'requestedStart', p_requested_start,
    'primaryWorkerId', p_primary_worker_id,
    'assistantWorkerIds', to_jsonb(v_assistants),
    'note', NULLIF(btrim(COALESCE(p_note, '')), '')
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'PUBLISH_TASK_SCHEDULE',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'PUBLISH_TASK_SCHEDULE'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-machine:' || p_machine_id::text, 0)
  );
  PERFORM pg_advisory_xact_lock(
    hashtextextended(
      'wos-workers:' || (
        SELECT string_agg(worker_id::text, ',' ORDER BY worker_id)
        FROM unnest(ARRAY[p_primary_worker_id] || v_assistants)
          worker(worker_id)
      ),
      0
    )
  );
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_task.material_ready IS DISTINCT FROM true
    OR v_task.status IN (
      'COMPLETED',
      'SHORT_CLOSED',
      'CANCELLED',
      'IN_PRODUCTION',
      'PAUSED'
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_NOT_EDITABLE'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_machine
  FROM public.wos_production_machines
  WHERE id = p_machine_id
    AND organization_id = v_actor.org_id
    AND is_active = true;
  IF NOT FOUND
    OR v_machine.configuration_revision
      <> p_expected_machine_configuration_revision
  THEN
    RAISE EXCEPTION 'WOS_TASK_MACHINE_CONFIGURATION_CONFLICT'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_binding
  FROM public.wos_task_schedule_bindings
  WHERE request_id = p_preview_request_id
    AND organization_id = v_actor.org_id
    AND task_id = p_task_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_binding.machine_id <> p_machine_id
    OR v_binding.expected_machine_configuration_revision
      <> p_expected_machine_configuration_revision
    OR v_binding.requested_start <> p_requested_start
    OR v_binding.primary_worker_id <> p_primary_worker_id
    OR v_binding.assistant_worker_ids <> v_assistants
    OR v_binding.material_revision <> v_task.material_revision
    OR v_binding.spec_digest IS DISTINCT FROM v_task.spec_digest
  THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_PREVIEW_STALE'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT COALESCE(sum(good_delta), 0)::integer
  INTO v_good
  FROM public.wos_task_production_reports
  WHERE task_id = p_task_id;
  v_remaining := v_task.target_quantity - v_good;
  IF v_remaining <= 0 OR v_remaining <> v_binding.planned_quantity THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_PREVIEW_STALE'
      USING ERRCODE = 'PT409';
  END IF;
  v_workers := ARRAY[p_primary_worker_id] || v_assistants;
  v_plan := public.wos_v1_schedule_plan(
    v_actor.org_id,
    p_machine_id,
    p_requested_start,
    v_remaining,
    370,
    1000
  );

  SELECT * INTO v_current
  FROM public.wos_task_schedule_revisions
  WHERE task_id = p_task_id
    AND status = 'CURRENT'
  FOR UPDATE;
  v_conflicts := public.wos_v1_task_schedule_conflicts(
    v_actor.org_id,
    p_task_id,
    p_machine_id,
    v_workers,
    v_plan,
    v_current.id
  );
  IF jsonb_array_length(v_conflicts) > 0 THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_CONFLICT:%',
      v_conflicts::text
      USING ERRCODE = 'PT409';
  END IF;

  IF v_current.id IS NOT NULL THEN
    UPDATE public.wos_task_schedule_revisions
    SET status = 'SUPERSEDED',
        superseded_at = clock_timestamp()
    WHERE id = v_current.id;
    UPDATE public.wos_task_schedule_resources
    SET status = 'RELEASED',
        released_at = clock_timestamp()
    WHERE schedule_revision_id = v_current.id
      AND status = 'ACTIVE';
  END IF;
  UPDATE public.wos_task_releases
  SET status = 'REVOKED',
      revoked_at = clock_timestamp()
  WHERE task_id = p_task_id
    AND status = 'ACTIVE';

  v_revision := v_task.schedule_revision + 1;
  v_revision_id := gen_random_uuid();
  INSERT INTO public.wos_task_schedule_revisions (
    id,
    organization_id,
    order_id,
    task_id,
    revision,
    status,
    machine_id,
    machine_configuration_revision,
    requested_start,
    scheduled_start,
    scheduled_end,
    planned_quantity,
    effective_minutes,
    working_day_count,
    segment_count,
    primary_worker_id,
    assistant_worker_ids,
    material_revision,
    spec_digest,
    plan_snapshot,
    created_by_profile_id
  ) VALUES (
    v_revision_id,
    v_actor.org_id,
    v_task.order_id,
    p_task_id,
    v_revision,
    'CURRENT',
    p_machine_id,
    v_machine.configuration_revision,
    p_requested_start,
    (v_plan ->> 'scheduledStart')::timestamptz,
    (v_plan ->> 'scheduledEnd')::timestamptz,
    v_remaining,
    (v_plan ->> 'effectiveMinutes')::integer,
    (v_plan ->> 'workingDayCount')::integer,
    (v_plan ->> 'segmentCount')::integer,
    p_primary_worker_id,
    v_assistants,
    v_task.material_revision,
    v_task.spec_digest,
    v_plan,
    v_actor.id
  );

  FOR v_segment IN
    SELECT value FROM jsonb_array_elements(v_plan -> 'segments')
  LOOP
    v_segment_id := gen_random_uuid();
    INSERT INTO public.wos_task_schedule_segments (
      id,
      organization_id,
      schedule_revision_id,
      sequence_no,
      work_date,
      weekday,
      source_window_id,
      window_local_start_time,
      window_local_end_time,
      scheduled_start,
      scheduled_end,
      effective_minutes,
      capacity_per_hour_snapshot
    ) VALUES (
      v_segment_id,
      v_actor.org_id,
      v_revision_id,
      (v_segment ->> 'sequence')::integer,
      (v_segment ->> 'workDate')::date,
      (v_segment ->> 'weekday')::smallint,
      NULLIF(v_segment ->> 'sourceWindowId', '')::uuid,
      (v_segment ->> 'windowLocalStartTime')::time,
      (v_segment ->> 'windowLocalEndTime')::time,
      (v_segment ->> 'scheduledStart')::timestamptz,
      (v_segment ->> 'scheduledEnd')::timestamptz,
      (v_segment ->> 'effectiveMinutes')::integer,
      (v_segment ->> 'capacityPerHour')::integer
    );
    INSERT INTO public.wos_task_schedule_resources (
      organization_id,
      task_id,
      schedule_revision_id,
      segment_id,
      resource_type,
      resource_id,
      active_from,
      active_to
    ) VALUES
      (
        v_actor.org_id,
        p_task_id,
        v_revision_id,
        v_segment_id,
        'MACHINE',
        p_machine_id,
        (v_segment ->> 'scheduledStart')::timestamptz,
        (v_segment ->> 'scheduledEnd')::timestamptz
      ),
      (
        v_actor.org_id,
        p_task_id,
        v_revision_id,
        v_segment_id,
        'WORKER',
        p_primary_worker_id,
        (v_segment ->> 'scheduledStart')::timestamptz,
        (v_segment ->> 'scheduledEnd')::timestamptz
      );
    INSERT INTO public.wos_task_schedule_resources (
      organization_id,
      task_id,
      schedule_revision_id,
      segment_id,
      resource_type,
      resource_id,
      active_from,
      active_to
    )
    SELECT
      v_actor.org_id,
      p_task_id,
      v_revision_id,
      v_segment_id,
      'WORKER',
      assistant.worker_id,
      (v_segment ->> 'scheduledStart')::timestamptz,
      (v_segment ->> 'scheduledEnd')::timestamptz
    FROM unnest(v_assistants) assistant(worker_id);
  END LOOP;

  UPDATE public.wos_production_tasks
  SET schedule_revision = v_revision,
      status = 'SCHEDULED',
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_task_id;

  v_response := jsonb_build_object(
    'status', 'SCHEDULED',
    'taskId', p_task_id,
    'scheduleRevisionId', v_revision_id,
    'scheduleRevision', v_revision,
    'plannedQuantity', v_remaining,
    'machineId', p_machine_id,
    'primaryWorkerId', p_primary_worker_id,
    'assistantWorkerIds', to_jsonb(v_assistants),
    'plan', v_plan,
    'canStart', false
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'PUBLISH_TASK_SCHEDULE',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$schedule_publish$;

REVOKE ALL ON FUNCTION public.wos_v1_task_schedule_publish(
  uuid, uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_schedule_publish(
  uuid, uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_release(
  p_request_id uuid,
  p_task_id uuid,
  p_schedule_revision_id uuid,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_release$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_release_id uuid := gen_random_uuid();
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(ARRAY['admin', 'manager']);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_task_id IS NULL
    OR p_schedule_revision_id IS NULL
    OR p_note IS NULL
    OR length(btrim(p_note)) NOT BETWEEN 5 AND 500
  THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'scheduleRevisionId', p_schedule_revision_id,
    'note', btrim(p_note)
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'RELEASE_TASK',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'RELEASE_TASK'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_task.material_ready IS DISTINCT FROM true
    OR v_task.status NOT IN ('SCHEDULED', 'MATERIAL_READY')
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_runs run
      WHERE run.task_id = v_task.id
        AND run.ended_at IS NULL
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_PRECONDITION_FAILED'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_schedule
  FROM public.wos_task_schedule_revisions
  WHERE id = p_schedule_revision_id
    AND task_id = p_task_id
    AND organization_id = v_actor.org_id
    AND status = 'CURRENT'
  FOR UPDATE;
  IF NOT FOUND
    OR v_schedule.material_revision <> v_task.material_revision
    OR v_schedule.spec_digest IS DISTINCT FROM v_task.spec_digest
  THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_SCHEDULE_STALE'
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_task_releases (
    id,
    organization_id,
    order_id,
    task_id,
    schedule_revision_id,
    machine_id,
    primary_worker_id,
    assistant_worker_ids,
    material_revision,
    spec_digest,
    status,
    released_by_profile_id,
    note
  ) VALUES (
    v_release_id,
    v_actor.org_id,
    v_task.order_id,
    p_task_id,
    v_schedule.id,
    v_schedule.machine_id,
    v_schedule.primary_worker_id,
    v_schedule.assistant_worker_ids,
    v_task.material_revision,
    v_task.spec_digest,
    'ACTIVE',
    v_actor.id,
    btrim(p_note)
  );
  UPDATE public.wos_production_tasks
  SET status = 'RELEASED',
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_task_id;

  v_response := jsonb_build_object(
    'status', 'RELEASED',
    'releaseId', v_release_id,
    'taskId', p_task_id,
    'scheduleRevisionId', v_schedule.id,
    'machineId', v_schedule.machine_id,
    'primaryWorkerId', v_schedule.primary_worker_id,
    'canStart', true,
    'productionStarted', false
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'RELEASE_TASK',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$task_release$;

REVOKE ALL ON FUNCTION public.wos_v1_task_release(
  uuid, uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_release(
  uuid, uuid, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_start(
  p_request_id uuid,
  p_task_id uuid,
  p_release_id uuid,
  p_started_at timestamptz,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_start$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_release public.wos_task_releases%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_run public.wos_task_runs%ROWTYPE;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_START_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_task_id IS NULL
    OR p_release_id IS NULL
    OR p_started_at IS NULL
    OR p_started_at > clock_timestamp() + interval '5 minutes'
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_START_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'releaseId', p_release_id,
    'startedAt', p_started_at,
    'note', NULLIF(btrim(COALESCE(p_note, '')), '')
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'START_TASK',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'START_TASK'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_task.status <> 'RELEASED'
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_runs run
      WHERE run.task_id = p_task_id
        AND run.ended_at IS NULL
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_START_PRECONDITION_FAILED'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_release
  FROM public.wos_task_releases
  WHERE id = p_release_id
    AND task_id = p_task_id
    AND organization_id = v_actor.org_id
    AND status = 'ACTIVE'
  FOR UPDATE;
  IF NOT FOUND
    OR v_release.material_revision <> v_task.material_revision
    OR v_release.spec_digest IS DISTINCT FROM v_task.spec_digest
  THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_STALE'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_schedule
  FROM public.wos_task_schedule_revisions
  WHERE id = v_release.schedule_revision_id
    AND status = 'CURRENT';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_STALE'
      USING ERRCODE = 'PT409';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-machine:' || v_release.machine_id::text, 0)
  );
  IF EXISTS (
    SELECT 1
    FROM public.wos_task_runs run
    WHERE run.organization_id = v_actor.org_id
      AND run.machine_id = v_release.machine_id
      AND run.ended_at IS NULL
      AND run.machine_held = true
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_MACHINE_STILL_HELD'
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_task_runs (
    organization_id,
    order_id,
    task_id,
    run_number,
    release_id,
    schedule_revision_id,
    machine_id,
    primary_worker_id,
    assistant_worker_ids,
    status,
    machine_held,
    started_at,
    started_by_profile_id
  ) VALUES (
    v_actor.org_id,
    v_task.order_id,
    p_task_id,
    1,
    v_release.id,
    v_schedule.id,
    v_release.machine_id,
    v_release.primary_worker_id,
    v_release.assistant_worker_ids,
    'RUNNING',
    true,
    p_started_at,
    v_actor.id
  ) RETURNING * INTO v_run;
  UPDATE public.wos_production_tasks
  SET status = 'IN_PRODUCTION',
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_task_id;

  v_response := jsonb_build_object(
    'status', 'STARTED',
    'runId', v_run.id,
    'taskId', p_task_id,
    'machineId', v_run.machine_id,
    'startedAt', v_run.started_at,
    'canStart', false,
    'canResume', false,
    'productionStarted', true
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'START_TASK',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$task_start$;

REVOKE ALL ON FUNCTION public.wos_v1_task_start(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_start(
  uuid, uuid, uuid, timestamptz, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_pause(
  p_request_id uuid,
  p_task_id uuid,
  p_run_id uuid,
  p_paused_at timestamptz,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_pause$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_run public.wos_task_runs%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_PAUSE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_task_id IS NULL
    OR p_run_id IS NULL
    OR p_paused_at IS NULL
    OR p_reason IS NULL
    OR length(btrim(p_reason)) NOT BETWEEN 5 AND 500
  THEN
    RAISE EXCEPTION 'WOS_TASK_PAUSE_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'runId', p_run_id,
    'pausedAt', p_paused_at,
    'reason', btrim(p_reason)
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'PAUSE_TASK',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'PAUSE_TASK'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  SELECT * INTO v_run
  FROM public.wos_task_runs
  WHERE id = p_run_id
    AND task_id = p_task_id
    AND organization_id = v_actor.org_id
    AND ended_at IS NULL
  FOR UPDATE;
  IF NOT FOUND OR v_run.status <> 'RUNNING' THEN
    RAISE EXCEPTION 'WOS_TASK_RUN_NOT_RUNNING'
      USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.wos_task_insertions insertion
    WHERE insertion.root_run_id = p_run_id
      AND insertion.status IN ('SCHEDULED', 'ACTIVE')
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_ALREADY_ACTIVE'
      USING ERRCODE = 'PT409';
  END IF;

  UPDATE public.wos_task_runs
  SET status = 'PAUSED',
      machine_held = true,
      paused_at = p_paused_at,
      paused_by_profile_id = v_actor.id,
      updated_at = clock_timestamp()
  WHERE id = p_run_id;
  UPDATE public.wos_production_tasks
  SET status = 'PAUSED',
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_task_id;
  v_response := jsonb_build_object(
    'status', 'PAUSED',
    'taskId', p_task_id,
    'runId', p_run_id,
    'machineHeld', true,
    'actualWorkersReleased', true,
    'canResume', true,
    'productionStarted', true
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'PAUSE_TASK',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$task_pause$;

REVOKE ALL ON FUNCTION public.wos_v1_task_pause(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_pause(
  uuid, uuid, uuid, timestamptz, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_resume(
  p_request_id uuid,
  p_task_id uuid,
  p_run_id uuid,
  p_resumed_at timestamptz,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_resume$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_run public.wos_task_runs%ROWTYPE;
  v_release public.wos_task_releases%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_RESUME_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_task_id IS NULL
    OR p_run_id IS NULL
    OR p_resumed_at IS NULL
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_RESUME_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'runId', p_run_id,
    'resumedAt', p_resumed_at,
    'note', NULLIF(btrim(COALESCE(p_note, '')), '')
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'RESUME_TASK',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'RESUME_TASK'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  SELECT * INTO v_run
  FROM public.wos_task_runs
  WHERE id = p_run_id
    AND task_id = p_task_id
    AND organization_id = v_actor.org_id
    AND ended_at IS NULL
  FOR UPDATE;
  IF NOT FOUND OR v_run.status <> 'PAUSED' THEN
    RAISE EXCEPTION 'WOS_TASK_RUN_NOT_PAUSED'
      USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.wos_task_insertions insertion
    WHERE insertion.root_run_id = p_run_id
      AND insertion.status IN ('SCHEDULED', 'ACTIVE')
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_STILL_ACTIVE'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
  FOR UPDATE;
  SELECT * INTO v_release
  FROM public.wos_task_releases
  WHERE id = v_run.release_id
    AND task_id = p_task_id
    AND status = 'ACTIVE';
  IF NOT FOUND
    OR v_release.material_revision <> v_task.material_revision
    OR v_release.spec_digest IS DISTINCT FROM v_task.spec_digest
  THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_STALE'
      USING ERRCODE = 'PT409';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-machine:' || v_run.machine_id::text, 0)
  );
  IF EXISTS (
    SELECT 1
    FROM public.wos_task_runs other_run
    WHERE other_run.organization_id = v_actor.org_id
      AND other_run.machine_id = v_run.machine_id
      AND other_run.id <> v_run.id
      AND other_run.ended_at IS NULL
      AND other_run.machine_held = true
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_MACHINE_REOCCUPIED'
      USING ERRCODE = 'PT409';
  END IF;

  UPDATE public.wos_task_runs
  SET status = 'RUNNING',
      resumed_at = p_resumed_at,
      resumed_by_profile_id = v_actor.id,
      updated_at = clock_timestamp()
  WHERE id = p_run_id;
  UPDATE public.wos_production_tasks
  SET status = 'IN_PRODUCTION',
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_task_id;
  v_response := jsonb_build_object(
    'status', 'RESUMED',
    'taskId', p_task_id,
    'runId', p_run_id,
    'machineHeld', true,
    'productionStarted', true,
    'canResume', false
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'RESUME_TASK',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$task_resume$;

REVOKE ALL ON FUNCTION public.wos_v1_task_resume(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_resume(
  uuid, uuid, uuid, timestamptz, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_report(
  p_request_id uuid,
  p_task_id uuid,
  p_run_id uuid,
  p_report_kind text,
  p_good_delta integer,
  p_defect_delta integer,
  p_actual_worker_id uuid,
  p_corrects_report_id uuid,
  p_reason text,
  p_note text,
  p_recorded_at timestamptz
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_report$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_run public.wos_task_runs%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_good integer;
  v_defect integer;
  v_allocated integer;
  v_shipped integer;
  v_report_id uuid := gen_random_uuid();
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_REPORT_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_task_id IS NULL
    OR p_run_id IS NULL
    OR p_report_kind NOT IN ('REPORT', 'CORRECTION')
    OR p_good_delta IS NULL
    OR p_defect_delta IS NULL
    OR p_good_delta = 0 AND p_defect_delta = 0
    OR p_recorded_at IS NULL
    OR p_recorded_at > clock_timestamp() + interval '5 minutes'
    OR (
      p_report_kind = 'REPORT'
      AND (p_good_delta < 0 OR p_defect_delta < 0)
    )
    OR (
      p_report_kind = 'CORRECTION'
      AND (
        p_corrects_report_id IS NULL
        OR p_reason IS NULL
        OR length(btrim(p_reason)) NOT BETWEEN 5 AND 500
      )
    )
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_REPORT_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  IF p_actual_worker_id IS NOT NULL
    AND NOT EXISTS (
      SELECT 1
      FROM public.wos_workshop_workers worker
      WHERE worker.id = p_actual_worker_id
        AND worker.organization_id = v_actor.org_id
        AND worker.is_active = true
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_ACTUAL_WORKER_INVALID'
      USING ERRCODE = 'PT409';
  END IF;
  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'runId', p_run_id,
    'reportKind', p_report_kind,
    'goodDelta', p_good_delta,
    'defectDelta', p_defect_delta,
    'actualWorkerId', p_actual_worker_id,
    'correctsReportId', p_corrects_report_id,
    'reason', NULLIF(btrim(COALESCE(p_reason, '')), ''),
    'note', NULLIF(btrim(COALESCE(p_note, '')), ''),
    'recordedAt', p_recorded_at
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'REPORT_PRODUCTION',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'REPORT_PRODUCTION'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  SELECT * INTO v_run
  FROM public.wos_task_runs
  WHERE id = p_run_id
    AND task_id = p_task_id
    AND organization_id = v_actor.org_id
    AND ended_at IS NULL
  FOR UPDATE;
  IF NOT FOUND
    OR v_run.status NOT IN ('RUNNING', 'PAUSED')
    OR v_task.status NOT IN ('IN_PRODUCTION', 'PAUSED')
  THEN
    RAISE EXCEPTION 'WOS_TASK_REPORT_PRECONDITION_FAILED'
      USING ERRCODE = 'PT409';
  END IF;
  IF p_report_kind = 'CORRECTION' THEN
    PERFORM 1
    FROM public.wos_task_production_reports original
    WHERE original.id = p_corrects_report_id
      AND original.task_id = p_task_id
      AND original.organization_id = v_actor.org_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'WOS_TASK_CORRECTION_TARGET_INVALID'
        USING ERRCODE = 'PT409';
    END IF;
  END IF;

  SELECT COALESCE(sum(good_delta), 0)::integer
  INTO v_good
  FROM public.wos_task_production_reports
  WHERE task_id = p_task_id;
  SELECT COALESCE(sum(defect_delta), 0)::integer
  INTO v_defect
  FROM public.wos_task_production_reports
  WHERE task_id = p_task_id;
  IF v_good + p_good_delta < 0 OR v_defect + p_defect_delta < 0 THEN
    RAISE EXCEPTION 'WOS_TASK_REPORTED_QUANTITY_NEGATIVE'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT COALESCE(sum(quantity), 0)::integer
  INTO v_allocated
  FROM public.wos_task_good_allocations
  WHERE task_id = p_task_id;
  SELECT COALESCE(sum(item.quantity), 0)::integer
  INTO v_shipped
  FROM public.wos_task_shipment_items item
  JOIN public.wos_task_good_allocations allocation
    ON allocation.id = item.allocation_id
  WHERE allocation.task_id = p_task_id;
  IF p_report_kind = 'CORRECTION'
    AND v_good + p_good_delta < v_allocated
  THEN
    RAISE EXCEPTION 'WOS_TASK_GOOD_BELOW_ALLOCATED'
      USING ERRCODE = 'PT409';
  END IF;
  IF p_report_kind = 'CORRECTION'
    AND v_good + p_good_delta < v_shipped
  THEN
    RAISE EXCEPTION 'WOS_TASK_GOOD_BELOW_SHIPPED'
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_task_production_reports (
    id,
    organization_id,
    order_id,
    task_id,
    run_id,
    report_kind,
    good_delta,
    defect_delta,
    corrects_report_id,
    reason,
    note,
    actual_worker_id,
    reporter_profile_id,
    registrar_profile_id,
    created_at
  ) VALUES (
    v_report_id,
    v_actor.org_id,
    v_task.order_id,
    p_task_id,
    p_run_id,
    p_report_kind,
    p_good_delta,
    p_defect_delta,
    p_corrects_report_id,
    NULLIF(btrim(COALESCE(p_reason, '')), ''),
    NULLIF(btrim(COALESCE(p_note, '')), ''),
    p_actual_worker_id,
    v_actor.id,
    v_actor.id,
    p_recorded_at
  );
  v_good := v_good + p_good_delta;
  v_defect := v_defect + p_defect_delta;

  v_response := jsonb_build_object(
    'status', 'RECORDED',
    'reportId', v_report_id,
    'taskId', p_task_id,
    'runId', p_run_id,
    'goodTotal', v_good,
    'defectTotal', v_defect,
    'targetQuantity', v_task.target_quantity,
    'normalCompletionReady', v_good >= v_task.target_quantity,
    'canStart', false,
    'productionStarted', true
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'REPORT_PRODUCTION',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$task_report$;

REVOKE ALL ON FUNCTION public.wos_v1_task_report(
  uuid, uuid, uuid, text, integer, integer, uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_report(
  uuid, uuid, uuid, text, integer, integer, uuid, uuid, text, text, timestamptz
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_finish(
  p_request_id uuid,
  p_task_id uuid,
  p_run_id uuid,
  p_finish_mode text,
  p_reason text,
  p_finished_at timestamptz
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_finish$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_run public.wos_task_runs%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_good integer;
  v_defect integer;
  v_shortage integer;
  v_closure_id uuid;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_FINISH_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_task_id IS NULL
    OR p_run_id IS NULL
    OR p_finish_mode NOT IN ('NORMAL', 'SHORT')
    OR p_finished_at IS NULL
    OR p_finished_at > clock_timestamp() + interval '5 minutes'
    OR (
      p_finish_mode = 'SHORT'
      AND (
        p_reason IS NULL
        OR length(btrim(p_reason)) NOT BETWEEN 5 AND 500
      )
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_FINISH_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  IF p_finish_mode = 'SHORT'
    AND v_actor.role NOT IN ('manager', 'admin')
  THEN
    RAISE EXCEPTION 'WOS_TASK_SHORT_CLOSE_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;
  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'runId', p_run_id,
    'finishMode', p_finish_mode,
    'reason', NULLIF(btrim(COALESCE(p_reason, '')), ''),
    'finishedAt', p_finished_at
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'FINISH_TASK',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'FINISH_TASK'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  SELECT * INTO v_run
  FROM public.wos_task_runs
  WHERE id = p_run_id
    AND task_id = p_task_id
    AND organization_id = v_actor.org_id
    AND ended_at IS NULL
  FOR UPDATE;
  IF NOT FOUND
    OR v_run.status NOT IN ('RUNNING', 'PAUSED')
    OR v_task.status NOT IN ('IN_PRODUCTION', 'PAUSED')
  THEN
    RAISE EXCEPTION 'WOS_TASK_FINISH_PRECONDITION_FAILED'
      USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.wos_task_insertions insertion
    WHERE insertion.root_run_id = p_run_id
      AND insertion.status IN ('SCHEDULED', 'ACTIVE')
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_ROOT_STILL_HAS_ACTIVE_INSERTION'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT COALESCE(sum(good_delta), 0)::integer
  INTO v_good
  FROM public.wos_task_production_reports
  WHERE task_id = p_task_id;
  SELECT COALESCE(sum(defect_delta), 0)::integer
  INTO v_defect
  FROM public.wos_task_production_reports
  WHERE task_id = p_task_id;
  v_shortage := GREATEST(v_task.target_quantity - v_good, 0);
  IF p_finish_mode = 'NORMAL' AND v_shortage > 0 THEN
    RAISE EXCEPTION 'WOS_TASK_NORMAL_COMPLETION_TARGET_NOT_MET'
      USING ERRCODE = 'PT409';
  END IF;
  IF p_finish_mode = 'SHORT' AND v_shortage = 0 THEN
    RAISE EXCEPTION 'WOS_TASK_SHORT_CLOSE_NOT_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  IF p_finish_mode = 'SHORT' THEN
    v_closure_id := gen_random_uuid();
    INSERT INTO public.wos_task_short_closures (
      id,
      organization_id,
      order_id,
      task_id,
      run_id,
      target_quantity,
      good_quantity,
      defect_quantity,
      shortage_quantity,
      reason,
      confirmed_by_profile_id
    ) VALUES (
      v_closure_id,
      v_actor.org_id,
      v_task.order_id,
      p_task_id,
      p_run_id,
      v_task.target_quantity,
      v_good,
      v_defect,
      v_shortage,
      btrim(p_reason),
      v_actor.id
    );
  END IF;

  UPDATE public.wos_task_runs
  SET status = 'ENDED',
      machine_held = false,
      ended_at = p_finished_at,
      ended_by_profile_id = v_actor.id,
      updated_at = clock_timestamp()
  WHERE id = p_run_id;
  UPDATE public.wos_production_tasks
  SET status = CASE
        WHEN p_finish_mode = 'SHORT' THEN 'SHORT_CLOSED'
        ELSE 'COMPLETED'
      END,
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_task_id;
  UPDATE public.wos_task_schedule_resources
  SET status = 'RELEASED',
      released_at = clock_timestamp()
  WHERE task_id = p_task_id
    AND status = 'ACTIVE'
    AND active_to >= p_finished_at;
  UPDATE public.wos_task_insertions
  SET status = 'COMPLETED',
      completed_at = p_finished_at
  WHERE inserted_run_id = p_run_id
    AND status = 'ACTIVE';

  v_response := jsonb_build_object(
    'status', CASE
      WHEN p_finish_mode = 'SHORT' THEN 'SHORT_CLOSED'
      ELSE 'COMPLETED'
    END,
    'taskId', p_task_id,
    'runId', p_run_id,
    'targetQuantity', v_task.target_quantity,
    'goodQuantity', v_good,
    'defectQuantity', v_defect,
    'shortageQuantity', CASE
      WHEN p_finish_mode = 'SHORT' THEN v_shortage
      ELSE 0
    END,
    'shortClosureId', v_closure_id,
    'machineHeld', false,
    'parentOrderAutoClosed', false
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'FINISH_TASK',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$task_finish$;

REVOKE ALL ON FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_goods_allocate(
  p_request_id uuid,
  p_task_id uuid,
  p_delivery_batch_id uuid,
  p_quantity integer,
  p_note text,
  p_allocated_at timestamptz
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $goods_allocate$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_batch public.wos_production_order_batches%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_good integer;
  v_allocated integer;
  v_batch_allocated integer;
  v_allocation_id uuid := gen_random_uuid();
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_GOODS_ALLOCATION_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_task_id IS NULL
    OR p_delivery_batch_id IS NULL
    OR p_quantity IS NULL
    OR p_quantity <= 0
    OR p_allocated_at IS NULL
    OR p_allocated_at > clock_timestamp() + interval '5 minutes'
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_GOODS_ALLOCATION_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'deliveryBatchId', p_delivery_batch_id,
    'quantity', p_quantity,
    'note', NULLIF(btrim(COALESCE(p_note, '')), ''),
    'allocatedAt', p_allocated_at
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'ALLOCATE_GOODS',
    p_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'ALLOCATE_GOODS'
      OR v_prior.aggregate_id <> p_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_task.status NOT IN (
      'IN_PRODUCTION',
      'PAUSED',
      'PRODUCTION_COMPLETE',
      'COMPLETED',
      'SHORT_CLOSED'
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_GOODS_ALLOCATION_NOT_AVAILABLE'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_batch
  FROM public.wos_production_order_batches
  WHERE id = p_delivery_batch_id
    AND organization_id = v_actor.org_id
    AND order_id = v_task.order_id
    AND version_label = v_task.version_label
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_DELIVERY_BATCH_INVALID'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT COALESCE(sum(good_delta), 0)::integer
  INTO v_good
  FROM public.wos_task_production_reports
  WHERE task_id = p_task_id;
  SELECT COALESCE(sum(quantity), 0)::integer
  INTO v_allocated
  FROM public.wos_task_good_allocations
  WHERE task_id = p_task_id;
  SELECT COALESCE(sum(quantity), 0)::integer
  INTO v_batch_allocated
  FROM public.wos_task_good_allocations
  WHERE delivery_batch_id = p_delivery_batch_id;
  IF v_allocated + p_quantity > v_good THEN
    RAISE EXCEPTION 'WOS_TASK_AVAILABLE_GOOD_EXCEEDED'
      USING ERRCODE = 'PT409';
  END IF;
  IF v_batch_allocated + p_quantity > v_batch.batch_quantity THEN
    RAISE EXCEPTION 'WOS_TASK_DELIVERY_BATCH_OVERALLOCATED'
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_task_good_allocations (
    id,
    organization_id,
    order_id,
    task_id,
    delivery_batch_id,
    quantity,
    allocated_by_profile_id,
    note,
    created_at
  ) VALUES (
    v_allocation_id,
    v_actor.org_id,
    v_task.order_id,
    p_task_id,
    p_delivery_batch_id,
    p_quantity,
    v_actor.id,
    NULLIF(btrim(COALESCE(p_note, '')), ''),
    p_allocated_at
  );
  v_response := jsonb_build_object(
    'status', 'ALLOCATED',
    'allocationId', v_allocation_id,
    'taskId', p_task_id,
    'deliveryBatchId', p_delivery_batch_id,
    'quantity', p_quantity,
    'taskGoodTotal', v_good,
    'taskAllocatedTotal', v_allocated + p_quantity,
    'taskUnallocatedGood', v_good - v_allocated - p_quantity
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'ALLOCATE_GOODS',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$goods_allocate$;

REVOKE ALL ON FUNCTION public.wos_v1_task_goods_allocate(
  uuid, uuid, uuid, integer, text, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_goods_allocate(
  uuid, uuid, uuid, integer, text, timestamptz
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_ship(
  p_request_id uuid,
  p_order_id uuid,
  p_items jsonb,
  p_shipped_at timestamptz,
  p_delivery_document_id uuid,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_ship$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_shipment_id uuid := gen_random_uuid();
  v_item jsonb;
  v_allocation public.wos_task_good_allocations%ROWTYPE;
  v_batch public.wos_production_order_batches%ROWTYPE;
  v_quantity integer;
  v_shipped_for_allocation integer;
  v_net_shipped_for_batch integer;
  v_batch_shipped_total integer := 0;
  v_item_count integer;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_SHIPMENT_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_order_id IS NULL
    OR p_shipped_at IS NULL
    OR p_shipped_at > clock_timestamp() + interval '5 minutes'
    OR jsonb_typeof(p_items) <> 'array'
    OR jsonb_array_length(p_items) = 0
    OR jsonb_array_length(p_items) > 100
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_SHIPMENT_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'orderId', p_order_id,
    'items', p_items,
    'shippedAt', p_shipped_at,
    'deliveryDocumentId', p_delivery_document_id,
    'note', NULLIF(btrim(COALESCE(p_note, '')), '')
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'SHIP_GOODS',
    p_order_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'SHIP_GOODS'
      OR v_prior.aggregate_id <> p_order_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-shipment-order:' || p_order_id::text, 0)
  );
  SELECT * INTO v_order
  FROM public.wos_production_orders
  WHERE id = p_order_id
    AND organization_id = v_actor.org_id
    AND workflow_status NOT IN ('DRAFT', 'CANCELLED', 'CLOSED')
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_SHIPMENT_ORDER_INVALID'
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_task_shipments (
    id,
    organization_id,
    order_id,
    shipped_at,
    handled_by_profile_id,
    delivery_document_id,
    note
  ) VALUES (
    v_shipment_id,
    v_actor.org_id,
    p_order_id,
    p_shipped_at,
    v_actor.id,
    p_delivery_document_id,
    NULLIF(btrim(COALESCE(p_note, '')), '')
  );

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    IF jsonb_typeof(v_item) <> 'object'
      OR jsonb_typeof(v_item -> 'allocationId') <> 'string'
      OR jsonb_typeof(v_item -> 'quantity') <> 'number'
    THEN
      RAISE EXCEPTION 'WOS_TASK_SHIPMENT_ITEM_INVALID'
        USING ERRCODE = '22023';
    END IF;
    v_quantity := (v_item ->> 'quantity')::integer;
    IF v_quantity <= 0 THEN
      RAISE EXCEPTION 'WOS_TASK_SHIPMENT_ITEM_INVALID'
        USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_allocation
    FROM public.wos_task_good_allocations
    WHERE id = (v_item ->> 'allocationId')::uuid
      AND organization_id = v_actor.org_id
      AND order_id = p_order_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'WOS_TASK_SHIPMENT_ALLOCATION_INVALID'
        USING ERRCODE = 'PT409';
    END IF;
    SELECT * INTO v_batch
    FROM public.wos_production_order_batches
    WHERE id = v_allocation.delivery_batch_id
      AND organization_id = v_actor.org_id
    FOR UPDATE;
    SELECT COALESCE(sum(
      item.quantity - COALESCE((
        SELECT sum(correction.quantity)
        FROM public.wos_task_shipment_corrections correction
        WHERE correction.shipment_item_id = item.id
      ), 0)
    ), 0)::integer
    INTO v_shipped_for_allocation
    FROM public.wos_task_shipment_items item
    WHERE item.allocation_id = v_allocation.id;
    SELECT COALESCE(sum(
      item.quantity - COALESCE((
        SELECT sum(correction.quantity)
        FROM public.wos_task_shipment_corrections correction
        WHERE correction.shipment_item_id = item.id
      ), 0)
    ), 0)::integer
    INTO v_net_shipped_for_batch
    FROM public.wos_task_shipment_items item
    WHERE item.delivery_batch_id = v_batch.id;
    IF v_shipped_for_allocation + v_quantity > v_allocation.quantity THEN
      RAISE EXCEPTION 'WOS_TASK_SHIPMENT_EXCEEDS_ALLOCATION'
        USING ERRCODE = 'PT409';
    END IF;
    IF v_net_shipped_for_batch + v_quantity > v_batch.batch_quantity THEN
      RAISE EXCEPTION 'WOS_TASK_SHIPMENT_EXCEEDS_BATCH_DEMAND'
        USING ERRCODE = 'PT409';
    END IF;
    INSERT INTO public.wos_task_shipment_items (
      organization_id,
      shipment_id,
      allocation_id,
      delivery_batch_id,
      quantity
    ) VALUES (
      v_actor.org_id,
      v_shipment_id,
      v_allocation.id,
      v_batch.id,
      v_quantity
    );
    v_batch_shipped_total := v_batch_shipped_total + v_quantity;
  END LOOP;

  SELECT count(*) INTO v_item_count
  FROM public.wos_task_shipment_items
  WHERE shipment_id = v_shipment_id;
  v_response := jsonb_build_object(
    'status', 'SHIPPED',
    'shipmentId', v_shipment_id,
    'orderId', p_order_id,
    'itemCount', v_item_count,
    'shippedQuantity', v_batch_shipped_total,
    'deliveryDocumentId', p_delivery_document_id,
    'productionQuantityChanged', false
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'SHIP_GOODS',
    p_order_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$task_ship$;

REVOKE ALL ON FUNCTION public.wos_v1_task_ship(
  uuid, uuid, jsonb, timestamptz, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_ship(
  uuid, uuid, jsonb, timestamptz, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_shipment_correct(
  p_request_id uuid,
  p_shipment_item_id uuid,
  p_quantity integer,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $shipment_correct$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_item public.wos_task_shipment_items%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_existing_correction integer;
  v_correction_id uuid := gen_random_uuid();
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(ARRAY['admin', 'manager']);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_SHIPMENT_CORRECTION_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_shipment_item_id IS NULL
    OR p_quantity IS NULL
    OR p_quantity <= 0
    OR p_reason IS NULL
    OR length(btrim(p_reason)) NOT BETWEEN 5 AND 500
  THEN
    RAISE EXCEPTION 'WOS_TASK_SHIPMENT_CORRECTION_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'shipmentItemId', p_shipment_item_id,
    'quantity', p_quantity,
    'reason', btrim(p_reason)
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'CORRECT_SHIPMENT',
    p_shipment_item_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'CORRECT_SHIPMENT'
      OR v_prior.aggregate_id <> p_shipment_item_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;
  SELECT * INTO v_item
  FROM public.wos_task_shipment_items
  WHERE id = p_shipment_item_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_SHIPMENT_ITEM_NOT_FOUND'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT COALESCE(sum(quantity), 0)::integer
  INTO v_existing_correction
  FROM public.wos_task_shipment_corrections
  WHERE shipment_item_id = p_shipment_item_id;
  IF v_existing_correction + p_quantity > v_item.quantity THEN
    RAISE EXCEPTION 'WOS_TASK_SHIPMENT_CORRECTION_EXCEEDED'
      USING ERRCODE = 'PT409';
  END IF;
  INSERT INTO public.wos_task_shipment_corrections (
    id,
    organization_id,
    shipment_item_id,
    quantity,
    reason,
    corrected_by_profile_id
  ) VALUES (
    v_correction_id,
    v_actor.org_id,
    p_shipment_item_id,
    p_quantity,
    btrim(p_reason),
    v_actor.id
  );
  v_response := jsonb_build_object(
    'status', 'CORRECTED',
    'correctionId', v_correction_id,
    'shipmentItemId', p_shipment_item_id,
    'quantity', p_quantity,
    'netShippedQuantity', v_item.quantity
      - v_existing_correction - p_quantity,
    'returnStockCreated', false
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'CORRECT_SHIPMENT',
    p_shipment_item_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$shipment_correct$;

REVOKE ALL ON FUNCTION public.wos_v1_task_shipment_correct(
  uuid, uuid, integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_shipment_correct(
  uuid, uuid, integer, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_insertion_prepare(
  p_request_id uuid,
  p_root_task_id uuid,
  p_root_run_id uuid,
  p_inserted_task_id uuid,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $insertion_prepare$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_root_task public.wos_production_tasks%ROWTYPE;
  v_root_run public.wos_task_runs%ROWTYPE;
  v_inserted_task public.wos_production_tasks%ROWTYPE;
  v_release public.wos_task_releases%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_inserted_run public.wos_task_runs%ROWTYPE;
  v_insertion_id uuid;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_root_task_id IS NULL
    OR p_root_run_id IS NULL
    OR p_inserted_task_id IS NULL
    OR p_root_task_id = p_inserted_task_id
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'rootTaskId', p_root_task_id,
    'rootRunId', p_root_run_id,
    'insertedTaskId', p_inserted_task_id,
    'note', NULLIF(btrim(COALESCE(p_note, '')), '')
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'PREPARE_INSERTION',
    p_root_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'PREPARE_INSERTION'
      OR v_prior.aggregate_id <> p_root_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_root_task_id::text, 0)
  );
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_inserted_task_id::text, 0)
  );
  SELECT * INTO v_root_task
  FROM public.wos_production_tasks
  WHERE id = p_root_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  SELECT * INTO v_root_run
  FROM public.wos_task_runs
  WHERE id = p_root_run_id
    AND task_id = p_root_task_id
    AND organization_id = v_actor.org_id
    AND ended_at IS NULL
  FOR UPDATE;
  IF NOT FOUND
    OR v_root_run.status <> 'PAUSED'
    OR v_root_run.machine_held IS DISTINCT FROM true
  THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_ROOT_NOT_PAUSED'
      USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.wos_task_insertions insertion
    WHERE insertion.root_run_id = p_root_run_id
      AND insertion.status IN ('SCHEDULED', 'ACTIVE')
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_ALREADY_EXISTS'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_inserted_task
  FROM public.wos_production_tasks
  WHERE id = p_inserted_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_inserted_task.status NOT IN ('RELEASED', 'SCHEDULED')
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_runs run
      WHERE run.task_id = p_inserted_task_id
        AND run.ended_at IS NULL
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_TASK_NOT_READY'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_release
  FROM public.wos_task_releases
  WHERE task_id = p_inserted_task_id
    AND organization_id = v_actor.org_id
    AND status = 'ACTIVE'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_RELEASE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;
  IF v_release.machine_id <> v_root_run.machine_id THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_MACHINE_MISMATCH'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_schedule
  FROM public.wos_task_schedule_revisions
  WHERE id = v_release.schedule_revision_id
    AND status = 'CURRENT';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_SCHEDULE_STALE'
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_task_runs (
    organization_id,
    order_id,
    task_id,
    run_number,
    release_id,
    schedule_revision_id,
    machine_id,
    primary_worker_id,
    assistant_worker_ids,
    status,
    machine_held
  ) VALUES (
    v_actor.org_id,
    v_inserted_task.order_id,
    p_inserted_task_id,
    1,
    v_release.id,
    v_schedule.id,
    v_release.machine_id,
    v_release.primary_worker_id,
    v_release.assistant_worker_ids,
    'PREPARED',
    false
  ) RETURNING * INTO v_inserted_run;

  INSERT INTO public.wos_task_insertions (
    organization_id,
    order_id,
    root_task_id,
    root_run_id,
    inserted_task_id,
    inserted_run_id,
    machine_id,
    status,
    started_by_profile_id
  ) VALUES (
    v_actor.org_id,
    v_root_task.order_id,
    p_root_task_id,
    p_root_run_id,
    p_inserted_task_id,
    v_inserted_run.id,
    v_root_run.machine_id,
    'SCHEDULED',
    v_actor.id
  ) RETURNING id INTO v_insertion_id;

  v_response := jsonb_build_object(
    'status', 'INSERTION_SCHEDULED',
    'insertionId', v_insertion_id,
    'rootTaskId', p_root_task_id,
    'rootRunId', p_root_run_id,
    'insertedTaskId', p_inserted_task_id,
    'insertedRunId', v_inserted_run.id,
    'machineId', v_root_run.machine_id,
    'machineHeldByRoot', true,
    'insertedStarted', false
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'PREPARE_INSERTION',
    p_root_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$insertion_prepare$;

REVOKE ALL ON FUNCTION public.wos_v1_task_insertion_prepare(
  uuid, uuid, uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_insertion_prepare(
  uuid, uuid, uuid, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_insertion_start(
  p_request_id uuid,
  p_insertion_id uuid,
  p_started_at timestamptz
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $insertion_start$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_insertion public.wos_task_insertions%ROWTYPE;
  v_root_run public.wos_task_runs%ROWTYPE;
  v_inserted_run public.wos_task_runs%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_insertion_id IS NULL
    OR p_started_at IS NULL
    OR p_started_at > clock_timestamp() + interval '5 minutes'
  THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_START_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'insertionId', p_insertion_id,
    'startedAt', p_started_at
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'START_INSERTION',
    p_insertion_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'START_INSERTION'
      OR v_prior.aggregate_id <> p_insertion_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  SELECT * INTO v_insertion
  FROM public.wos_task_insertions
  WHERE id = p_insertion_id
    AND organization_id = v_actor.org_id
    AND status = 'SCHEDULED'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_NOT_SCHEDULED'
      USING ERRCODE = 'PT409';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-machine:' || v_insertion.machine_id::text, 0)
  );
  SELECT * INTO v_root_run
  FROM public.wos_task_runs
  WHERE id = v_insertion.root_run_id
    AND status = 'PAUSED'
    AND machine_held = true
    AND ended_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_ROOT_NOT_HELD'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_inserted_run
  FROM public.wos_task_runs
  WHERE id = v_insertion.inserted_run_id
    AND status = 'PREPARED'
    AND ended_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_RUN_NOT_PREPARED'
      USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.wos_task_runs other_run
    WHERE other_run.organization_id = v_actor.org_id
      AND other_run.machine_id = v_insertion.machine_id
      AND other_run.id NOT IN (v_root_run.id, v_inserted_run.id)
      AND other_run.ended_at IS NULL
      AND other_run.machine_held = true
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_MACHINE_REOCCUPIED'
      USING ERRCODE = 'PT409';
  END IF;

  UPDATE public.wos_task_runs
  SET status = 'RUNNING',
      machine_held = true,
      started_at = p_started_at,
      started_by_profile_id = v_actor.id,
      updated_at = clock_timestamp()
  WHERE id = v_inserted_run.id;
  UPDATE public.wos_production_tasks
  SET status = 'IN_PRODUCTION',
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = v_insertion.inserted_task_id;
  UPDATE public.wos_task_insertions
  SET status = 'ACTIVE',
      started_at = p_started_at,
      started_by_profile_id = v_actor.id
  WHERE id = p_insertion_id;

  v_response := jsonb_build_object(
    'status', 'INSERTION_STARTED',
    'insertionId', p_insertion_id,
    'rootTaskId', v_insertion.root_task_id,
    'insertedTaskId', v_insertion.inserted_task_id,
    'machineId', v_insertion.machine_id,
    'rootMachineHeld', true,
    'insertedProductionStarted', true,
    'rootAutoResumed', false
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'START_INSERTION',
    p_insertion_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$insertion_start$;

REVOKE ALL ON FUNCTION public.wos_v1_task_insertion_start(
  uuid, uuid, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_insertion_start(
  uuid, uuid, timestamptz
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_insertion_cancel(
  p_request_id uuid,
  p_insertion_id uuid,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $insertion_cancel$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_insertion public.wos_task_insertions%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['operator', 'manager', 'admin']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_insertion_id IS NULL
    OR p_reason IS NULL
    OR length(btrim(p_reason)) NOT BETWEEN 5 AND 500
  THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_CANCEL_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'insertionId', p_insertion_id,
    'reason', btrim(p_reason)
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'CANCEL_INSERTION',
    p_insertion_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'CANCEL_INSERTION'
      OR v_prior.aggregate_id <> p_insertion_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;
  SELECT * INTO v_insertion
  FROM public.wos_task_insertions
  WHERE id = p_insertion_id
    AND organization_id = v_actor.org_id
    AND status = 'SCHEDULED'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_CANNOT_CANCEL_AFTER_START'
      USING ERRCODE = 'PT409';
  END IF;
  UPDATE public.wos_task_insertions
  SET status = 'CANCELLED',
      cancelled_at = clock_timestamp(),
      cancel_reason = btrim(p_reason)
  WHERE id = p_insertion_id;
  UPDATE public.wos_task_runs
  SET status = 'ENDED',
      machine_held = false,
      ended_at = clock_timestamp(),
      ended_by_profile_id = v_actor.id,
      updated_at = clock_timestamp()
  WHERE id = v_insertion.inserted_run_id
    AND status = 'PREPARED';
  UPDATE public.wos_task_schedule_resources
  SET status = 'RELEASED',
      released_at = clock_timestamp()
  WHERE task_id = v_insertion.inserted_task_id
    AND status = 'ACTIVE';

  v_response := jsonb_build_object(
    'status', 'INSERTION_CANCELLED',
    'insertionId', p_insertion_id,
    'rootTaskId', v_insertion.root_task_id,
    'rootRunId', v_insertion.root_run_id,
    'rootMachineStillHeld', true,
    'rootResumeRequiresRecalculation', true
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'CANCEL_INSERTION',
    p_insertion_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$insertion_cancel$;

REVOKE ALL ON FUNCTION public.wos_v1_task_insertion_cancel(
  uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_insertion_cancel(
  uuid, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_order_read(
  p_order_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $order_read$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_batches jsonb;
  v_tasks jsonb;
  v_requested integer;
  v_good integer;
  v_defect integer;
  v_allocated integer;
  v_shipped integer;
  v_open_commitment integer;
  v_planned integer;
  v_close_ready boolean;
  v_stage text;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['admin', 'manager', 'sales', 'operator']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_READ_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_order
  FROM public.wos_production_orders
  WHERE id = p_order_id
    AND organization_id = v_actor.org_id;
  IF NOT FOUND
    OR (
      v_actor.role = 'sales'
      AND v_actor.id NOT IN (
        v_order.created_by_profile_id,
        v_order.sales_owner_profile_id
      )
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_READ_FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', batch.id,
    'batchNumber', batch.batch_number,
    'quantity', batch.batch_quantity,
    'plannedShipDate', batch.planned_ship_date,
    'versionLabel', batch.version_label,
    'allocatedQuantity', COALESCE((
      SELECT sum(allocation.quantity)
      FROM public.wos_task_good_allocations allocation
      WHERE allocation.delivery_batch_id = batch.id
    ), 0),
    'netShippedQuantity', COALESCE((
      SELECT sum(
        item.quantity - COALESCE((
          SELECT sum(correction.quantity)
          FROM public.wos_task_shipment_corrections correction
          WHERE correction.shipment_item_id = item.id
        ), 0)
      )
      FROM public.wos_task_shipment_items item
      WHERE item.delivery_batch_id = batch.id
    ), 0),
    'outstandingQuantity', GREATEST(
      batch.batch_quantity - COALESCE((
        SELECT sum(
          item.quantity - COALESCE((
            SELECT sum(correction.quantity)
            FROM public.wos_task_shipment_corrections correction
            WHERE correction.shipment_item_id = item.id
          ), 0)
        )
        FROM public.wos_task_shipment_items item
        WHERE item.delivery_batch_id = batch.id
      ), 0),
      0
    )
  ) ORDER BY batch.batch_number), '[]'::jsonb)
  INTO v_batches
  FROM public.wos_production_order_batches batch
  WHERE batch.organization_id = v_actor.org_id
    AND batch.order_id = p_order_id
    AND batch.version_label = v_order.version_label;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', task.id,
    'taskNumber', task.task_number,
    'versionLabel', task.version_label,
    'targetQuantity', task.target_quantity,
    'status', task.status,
    'materialReady', task.material_ready,
    'materialRevision', task.material_revision,
    'scheduleRevision', task.schedule_revision,
    'goodQuantity', COALESCE((
      SELECT sum(report.good_delta)
      FROM public.wos_task_production_reports report
      WHERE report.task_id = task.id
    ), 0),
    'defectQuantity', COALESCE((
      SELECT sum(report.defect_delta)
      FROM public.wos_task_production_reports report
      WHERE report.task_id = task.id
    ), 0),
    'allocatedGoodQuantity', COALESCE((
      SELECT sum(allocation.quantity)
      FROM public.wos_task_good_allocations allocation
      WHERE allocation.task_id = task.id
    ), 0),
    'unallocatedGoodQuantity', GREATEST(
      COALESCE((
        SELECT sum(report.good_delta)
        FROM public.wos_task_production_reports report
        WHERE report.task_id = task.id
      ), 0) - COALESCE((
        SELECT sum(allocation.quantity)
        FROM public.wos_task_good_allocations allocation
        WHERE allocation.task_id = task.id
      ), 0),
      0
    ),
    'netShippedQuantity', COALESCE((
      SELECT sum(
        item.quantity - COALESCE((
          SELECT sum(correction.quantity)
          FROM public.wos_task_shipment_corrections correction
          WHERE correction.shipment_item_id = item.id
        ), 0)
      )
      FROM public.wos_task_shipment_items item
      JOIN public.wos_task_good_allocations allocation
        ON allocation.id = item.allocation_id
      WHERE allocation.task_id = task.id
    ), 0),
    'remainingTargetQuantity', GREATEST(
      task.target_quantity - COALESCE((
        SELECT sum(report.good_delta)
        FROM public.wos_task_production_reports report
        WHERE report.task_id = task.id
      ), 0),
      0
    ),
    'materialRequirements', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'resourceType', requirement.resource_type,
        'unit', requirement.unit,
        'requiredQuantity', requirement.required_quantity,
        'reservedQuantity', COALESCE((
          SELECT sum(
            allocation.allocated_quantity
              - allocation.consumed_quantity
              - allocation.returned_quantity
          )
          FROM public.wos_task_material_allocations allocation
          WHERE allocation.task_id = task.id
            AND allocation.resource_type = requirement.resource_type
        ), 0)
      ) ORDER BY requirement.resource_type)
      FROM public.wos_task_material_requirements requirement
      WHERE requirement.task_id = task.id
    ), '[]'::jsonb),
    'productionReports', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', report.id,
        'reportKind', report.report_kind,
        'goodDelta', report.good_delta,
        'defectDelta', report.defect_delta,
        'reason', report.reason,
        'note', report.note,
        'actualWorkerId', report.actual_worker_id,
        'createdAt', report.created_at
      ) ORDER BY report.created_at, report.id)
      FROM public.wos_task_production_reports report
      WHERE report.task_id = task.id
    ), '[]'::jsonb),
    'goodAllocations', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', allocation.id,
        'deliveryBatchId', allocation.delivery_batch_id,
        'quantity', allocation.quantity,
        'netShippedQuantity', COALESCE((
          SELECT sum(
            item.quantity - COALESCE((
              SELECT sum(correction.quantity)
              FROM public.wos_task_shipment_corrections correction
              WHERE correction.shipment_item_id = item.id
            ), 0)
          )
          FROM public.wos_task_shipment_items item
          WHERE item.allocation_id = allocation.id
        ), 0),
        'createdAt', allocation.created_at
      ) ORDER BY allocation.created_at, allocation.id)
      FROM public.wos_task_good_allocations allocation
      WHERE allocation.task_id = task.id
    ), '[]'::jsonb),
    'shipmentItems', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', item.id,
        'allocationId', item.allocation_id,
        'quantity', item.quantity,
        'correctedQuantity', COALESCE((
          SELECT sum(correction.quantity)
          FROM public.wos_task_shipment_corrections correction
          WHERE correction.shipment_item_id = item.id
        ), 0),
        'createdAt', item.created_at
      ) ORDER BY item.created_at, item.id)
      FROM public.wos_task_shipment_items item
      JOIN public.wos_task_good_allocations allocation
        ON allocation.id = item.allocation_id
      WHERE allocation.task_id = task.id
    ), '[]'::jsonb),
    'currentSchedule', (
      SELECT jsonb_build_object(
        'id', schedule.id,
        'revision', schedule.revision,
        'machineId', schedule.machine_id,
        'machineName', machine.machine_name,
        'machineCode', machine.machine_code,
        'configurationRevision', schedule.machine_configuration_revision,
        'scheduledStart', schedule.scheduled_start,
        'scheduledEnd', schedule.scheduled_end,
        'plannedQuantity', schedule.planned_quantity,
        'effectiveMinutes', schedule.effective_minutes,
        'workingDayCount', schedule.working_day_count,
        'segmentCount', schedule.segment_count,
        'primaryWorkerId', schedule.primary_worker_id,
        'assistantWorkerIds', schedule.assistant_worker_ids
      )
      FROM public.wos_task_schedule_revisions schedule
      JOIN public.wos_production_machines machine
        ON machine.id = schedule.machine_id
      WHERE schedule.task_id = task.id
        AND schedule.status = 'CURRENT'
      LIMIT 1
    ),
    'activeRelease', (
      SELECT jsonb_build_object(
        'id', release.id,
        'scheduleRevisionId', release.schedule_revision_id,
        'machineId', release.machine_id,
        'releasedAt', release.created_at,
        'releasedByProfileId', release.released_by_profile_id
      )
      FROM public.wos_task_releases release
      WHERE release.task_id = task.id
        AND release.status = 'ACTIVE'
      LIMIT 1
    ),
    'openRun', (
      SELECT jsonb_build_object(
        'id', run.id,
        'status', run.status,
        'machineId', run.machine_id,
        'machineHeld', run.machine_held,
        'startedAt', run.started_at,
        'pausedAt', run.paused_at,
        'resumedAt', run.resumed_at
      )
      FROM public.wos_task_runs run
      WHERE run.task_id = task.id
        AND run.ended_at IS NULL
      LIMIT 1
    ),
    'activeInsertion', (
      SELECT jsonb_build_object(
        'id', insertion.id,
        'status', insertion.status,
        'rootTaskId', insertion.root_task_id,
        'rootRunId', insertion.root_run_id,
        'insertedTaskId', insertion.inserted_task_id,
        'insertedRunId', insertion.inserted_run_id,
        'machineId', insertion.machine_id
      )
      FROM public.wos_task_insertions insertion
      WHERE insertion.root_task_id = task.id
        AND insertion.status IN ('SCHEDULED', 'ACTIVE')
      LIMIT 1
    ),
    'canStart', (
      task.status = 'RELEASED'
      AND task.material_ready = true
      AND EXISTS (
        SELECT 1
        FROM public.wos_task_releases release
        WHERE release.task_id = task.id
          AND release.status = 'ACTIVE'
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.wos_task_runs run
        WHERE run.task_id = task.id
          AND run.ended_at IS NULL
      )
    ),
    'canResume', (
      EXISTS (
        SELECT 1
        FROM public.wos_task_runs run
        WHERE run.task_id = task.id
          AND run.status = 'PAUSED'
          AND run.ended_at IS NULL
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.wos_task_insertions insertion
        WHERE insertion.root_task_id = task.id
          AND insertion.status IN ('SCHEDULED', 'ACTIVE')
      )
    )
  ) ORDER BY task.created_at, task.id), '[]'::jsonb)
  INTO v_tasks
  FROM public.wos_production_tasks task
  WHERE task.organization_id = v_actor.org_id
    AND task.order_id = p_order_id;

  SELECT COALESCE(sum(batch.batch_quantity), 0)::integer
  INTO v_requested
  FROM public.wos_production_order_batches batch
  WHERE batch.organization_id = v_actor.org_id
    AND batch.order_id = p_order_id
    AND batch.version_label = v_order.version_label;
  IF v_requested = 0 THEN
    v_requested := v_order.requested_quantity;
  END IF;
  SELECT COALESCE(sum(report.good_delta), 0)::integer
  INTO v_good
  FROM public.wos_task_production_reports report
  JOIN public.wos_production_tasks task ON task.id = report.task_id
  WHERE task.order_id = p_order_id;
  SELECT COALESCE(sum(report.defect_delta), 0)::integer
  INTO v_defect
  FROM public.wos_task_production_reports report
  JOIN public.wos_production_tasks task ON task.id = report.task_id
  WHERE task.order_id = p_order_id;
  SELECT COALESCE(sum(allocation.quantity), 0)::integer
  INTO v_allocated
  FROM public.wos_task_good_allocations allocation
  WHERE allocation.order_id = p_order_id;
  SELECT COALESCE(sum(
    item.quantity - COALESCE((
      SELECT sum(correction.quantity)
      FROM public.wos_task_shipment_corrections correction
      WHERE correction.shipment_item_id = item.id
    ), 0)
  ), 0)::integer
  INTO v_shipped
  FROM public.wos_task_shipment_items item
  WHERE item.organization_id = v_actor.org_id
    AND item.shipment_id IN (
      SELECT shipment.id
      FROM public.wos_task_shipments shipment
      WHERE shipment.order_id = p_order_id
    );
  SELECT COALESCE(sum(
    GREATEST(
      task.target_quantity - COALESCE((
        SELECT sum(report.good_delta)
        FROM public.wos_task_production_reports report
        WHERE report.task_id = task.id
      ), 0),
      0
    )
  ), 0)::integer
  INTO v_open_commitment
  FROM public.wos_production_tasks task
  WHERE task.order_id = p_order_id
    AND task.status NOT IN ('COMPLETED', 'SHORT_CLOSED', 'CANCELLED');
  SELECT COALESCE(sum(task.target_quantity), 0)::integer
  INTO v_planned
  FROM public.wos_production_tasks task
  WHERE task.order_id = p_order_id
    AND task.status NOT IN ('CANCELLED');

  SELECT NOT EXISTS (
    SELECT 1
    FROM public.wos_production_order_batches batch
    WHERE batch.order_id = p_order_id
      AND batch.version_label = v_order.version_label
      AND batch.batch_quantity > COALESCE((
        SELECT sum(
          item.quantity - COALESCE((
            SELECT sum(correction.quantity)
            FROM public.wos_task_shipment_corrections correction
            WHERE correction.shipment_item_id = item.id
          ), 0)
        )
        FROM public.wos_task_shipment_items item
        WHERE item.delivery_batch_id = batch.id
      ), 0)
  )
  AND NOT EXISTS (
    SELECT 1
    FROM public.wos_production_tasks task
    WHERE task.order_id = p_order_id
      AND task.status NOT IN ('COMPLETED', 'SHORT_CLOSED', 'CANCELLED')
  )
  AND NOT EXISTS (
    SELECT 1
    FROM public.wos_task_runs run
    WHERE run.order_id = p_order_id
      AND run.ended_at IS NULL
  )
  AND NOT EXISTS (
    SELECT 1
    FROM public.wos_task_insertions insertion
    WHERE insertion.order_id = p_order_id
      AND insertion.status IN ('SCHEDULED', 'ACTIVE')
  )
  INTO v_close_ready;

  v_stage := CASE
    WHEN v_order.workflow_status = 'CLOSED' THEN 'CLOSED'
    WHEN v_close_ready THEN 'DELIVERY_COMPLETE'
    WHEN v_shipped > 0 THEN 'PENDING_SHIPMENT'
    WHEN EXISTS (
      SELECT 1
      FROM public.wos_production_tasks task
      WHERE task.order_id = p_order_id
        AND task.status = 'PAUSED'
    ) THEN 'PAUSED'
    WHEN EXISTS (
      SELECT 1
      FROM public.wos_production_tasks task
      WHERE task.order_id = p_order_id
        AND task.status = 'IN_PRODUCTION'
    ) THEN 'IN_PRODUCTION'
    WHEN EXISTS (
      SELECT 1
      FROM public.wos_production_tasks task
      WHERE task.order_id = p_order_id
        AND task.status = 'RELEASED'
    ) THEN 'RELEASED'
    WHEN EXISTS (
      SELECT 1
      FROM public.wos_production_tasks task
      WHERE task.order_id = p_order_id
        AND task.status = 'SCHEDULED'
    ) THEN 'SCHEDULED'
    WHEN EXISTS (
      SELECT 1
      FROM public.wos_production_tasks task
      WHERE task.order_id = p_order_id
        AND task.status = 'MATERIAL_READY'
    ) THEN 'MATERIAL_READY'
    ELSE 'WAITING_MATERIAL'
  END;

  RETURN jsonb_build_object(
    'status', 'OK',
    'stage', v_stage,
    'order', jsonb_build_object(
      'id', v_order.id,
      'orderNumber', v_order.order_number,
      'customerName', v_order.customer_name_snapshot,
      'projectName', v_order.project_name_snapshot,
      'productName', v_order.product_name,
      'versionLabel', v_order.version_label,
      'version', v_order.version,
      'workflowStatus', v_order.workflow_status,
      'plannedShipDate', v_order.planned_ship_date,
      'splitDelivery', v_order.split_delivery
    ),
    'batches', v_batches,
    'materialArrivals', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', arrival.id,
        'resourceType', arrival.resource_type,
        'unit', arrival.unit,
        'quantity', arrival.quantity,
        'remainingQuantity', GREATEST(
          arrival.quantity - COALESCE((
            SELECT sum(
              allocation.allocated_quantity
                - allocation.returned_quantity
            )
            FROM public.wos_task_material_allocations allocation
            WHERE allocation.arrival_id = arrival.id
          ), 0),
          0
        ),
        'arrivedAt', arrival.arrived_at,
        'note', arrival.note
      ) ORDER BY arrival.created_at, arrival.id)
      FROM public.wos_task_material_arrivals arrival
      WHERE arrival.organization_id = v_actor.org_id
        AND arrival.order_id = p_order_id
    ), '[]'::jsonb),
    'tasks', v_tasks,
    'totals', jsonb_build_object(
      'customerDemand', v_requested,
      'plannedTaskTarget', v_planned,
      'goodQuantity', v_good,
      'defectQuantity', v_defect,
      'allocatedGoodQuantity', v_allocated,
      'unallocatedGoodQuantity', GREATEST(v_good - v_allocated, 0),
      'netShippedQuantity', v_shipped,
      'remainingProductionQuantity', GREATEST(v_requested - v_good, 0),
      'unarrangedProductionQuantity',
        GREATEST(v_requested - v_good - v_open_commitment, 0),
      'customerOutstandingQuantity', GREATEST(v_requested - v_shipped, 0),
      'overproducedQuantity', GREATEST(v_good - v_requested, 0)
    ),
    'capabilities', jsonb_build_object(
      'canManageTasks', v_actor.role IN ('admin', 'manager'),
      'canRelease', v_actor.role IN ('admin', 'manager'),
      'canExecute', v_actor.role IN ('operator', 'manager', 'admin'),
      'canShortClose', v_actor.role IN ('manager', 'admin'),
      'canShip', v_actor.role IN ('operator', 'manager', 'admin'),
      'canCloseOrder', v_actor.role IN ('manager', 'admin')
        AND v_close_ready,
      'closeReady', v_close_ready
    )
  );
END;
$order_read$;

REVOKE ALL ON FUNCTION public.wos_v1_task_order_read(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_order_read(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_workspace(
  p_stage text DEFAULT 'ALL',
  p_query text DEFAULT NULL,
  p_limit integer DEFAULT 50
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $workspace$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_query text := NULLIF(btrim(COALESCE(p_query, '')), '');
  v_items jsonb;
  v_counts jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['admin', 'manager', 'sales', 'operator']
  );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_READ_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_stage NOT IN (
    'ALL',
    'WAITING_MATERIAL',
    'MATERIAL_READY',
    'SCHEDULED',
    'RELEASED',
    'IN_PRODUCTION',
    'PAUSED',
    'PENDING_SHIPMENT',
    'DELIVERY_COMPLETE',
    'CLOSED'
  )
    OR p_limit IS NULL
    OR p_limit NOT BETWEEN 1 AND 100
  THEN
    RAISE EXCEPTION 'WOS_TASK_WORKSPACE_QUERY_INVALID'
      USING ERRCODE = '22023';
  END IF;

  WITH scoped AS (
    SELECT production_order.id
    FROM public.wos_production_orders production_order
    WHERE production_order.organization_id = v_actor.org_id
      AND production_order.workflow_status NOT IN ('DRAFT', 'CANCELLED')
      AND (
        v_actor.role <> 'sales'
        OR production_order.created_by_profile_id = v_actor.id
        OR production_order.sales_owner_profile_id = v_actor.id
      )
      AND (
        v_query IS NULL
        OR production_order.order_number ILIKE '%' || v_query || '%'
        OR production_order.customer_name_snapshot ILIKE '%' || v_query || '%'
        OR production_order.project_name_snapshot ILIKE '%' || v_query || '%'
        OR production_order.product_name ILIKE '%' || v_query || '%'
      )
  ),
  details AS (
    SELECT
      scoped.id,
      public.wos_v1_task_order_read(scoped.id) AS detail
    FROM scoped
  ),
  filtered AS (
    SELECT *
    FROM details
    WHERE p_stage = 'ALL'
      OR detail ->> 'stage' = p_stage
    ORDER BY id
    LIMIT p_limit
  ),
  counted AS (
    SELECT
      count(*) AS all_count,
      count(*) FILTER (WHERE detail ->> 'stage' = 'WAITING_MATERIAL')
        AS waiting_material,
      count(*) FILTER (WHERE detail ->> 'stage' = 'MATERIAL_READY')
        AS material_ready,
      count(*) FILTER (WHERE detail ->> 'stage' = 'SCHEDULED')
        AS scheduled,
      count(*) FILTER (WHERE detail ->> 'stage' = 'RELEASED')
        AS released,
      count(*) FILTER (WHERE detail ->> 'stage' = 'IN_PRODUCTION')
        AS in_production,
      count(*) FILTER (WHERE detail ->> 'stage' = 'PAUSED')
        AS paused,
      count(*) FILTER (WHERE detail ->> 'stage' = 'PENDING_SHIPMENT')
        AS pending_shipment,
      count(*) FILTER (WHERE detail ->> 'stage' = 'DELIVERY_COMPLETE')
        AS delivery_complete,
      count(*) FILTER (WHERE detail ->> 'stage' = 'CLOSED')
        AS closed
    FROM details
  )
  SELECT
    COALESCE(jsonb_agg(detail ORDER BY id), '[]'::jsonb),
    jsonb_build_object(
      'ALL', all_count,
      'WAITING_MATERIAL', waiting_material,
      'MATERIAL_READY', material_ready,
      'SCHEDULED', scheduled,
      'RELEASED', released,
      'IN_PRODUCTION', in_production,
      'PAUSED', paused,
      'PENDING_SHIPMENT', pending_shipment,
      'DELIVERY_COMPLETE', delivery_complete,
      'CLOSED', closed
    )
  INTO v_items, v_counts
  FROM filtered
  CROSS JOIN counted
  GROUP BY
    all_count,
    waiting_material,
    material_ready,
    scheduled,
    released,
    in_production,
    paused,
    pending_shipment,
    delivery_complete,
    closed;

  RETURN jsonb_build_object(
    'status', 'OK',
    'stage', p_stage,
    'items', COALESCE(v_items, '[]'::jsonb),
    'counts', v_counts,
    'timezone', 'Asia/Shanghai'
  );
END;
$workspace$;

REVOKE ALL ON FUNCTION public.wos_v1_task_workspace(text, text, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_workspace(text, text, integer)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_close_order(
  p_request_id uuid,
  p_order_id uuid,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $close_order$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_read jsonb;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_closure_id uuid;
  v_unfinished integer;
  v_unshipped integer;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(ARRAY['admin', 'manager']);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_CLOSE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_order_id IS NULL
    OR p_note IS NULL
    OR length(btrim(p_note)) NOT BETWEEN 5 AND 500
  THEN
    RAISE EXCEPTION 'WOS_TASK_CLOSE_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'orderId', p_order_id,
    'note', btrim(p_note)
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'CLOSE_ORDER',
    p_order_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'CLOSE_ORDER'
      OR v_prior.aggregate_id <> p_order_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-shipment-order:' || p_order_id::text, 0)
  );
  SELECT * INTO v_order
  FROM public.wos_production_orders
  WHERE id = p_order_id
    AND organization_id = v_actor.org_id
    AND workflow_status NOT IN ('DRAFT', 'CANCELLED')
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_CLOSE_ORDER_INVALID'
      USING ERRCODE = 'PT409';
  END IF;
  IF v_order.workflow_status = 'CLOSED' THEN
    RAISE EXCEPTION 'WOS_TASK_ORDER_ALREADY_CLOSED'
      USING ERRCODE = 'PT409';
  END IF;

  v_read := public.wos_v1_task_order_read(p_order_id);
  IF COALESCE((v_read #>> '{capabilities,closeReady}')::boolean, false)
    IS DISTINCT FROM true
  THEN
    SELECT count(*) INTO v_unfinished
    FROM public.wos_production_tasks task
    WHERE task.order_id = p_order_id
      AND task.status NOT IN ('COMPLETED', 'SHORT_CLOSED', 'CANCELLED');
    SELECT COALESCE(sum(
      GREATEST(batch.batch_quantity - COALESCE((
        SELECT sum(
          item.quantity - COALESCE((
            SELECT sum(correction.quantity)
            FROM public.wos_task_shipment_corrections correction
            WHERE correction.shipment_item_id = item.id
          ), 0)
        )
        FROM public.wos_task_shipment_items item
        WHERE item.delivery_batch_id = batch.id
      ), 0), 0)
    ), 0)::integer
    INTO v_unshipped
    FROM public.wos_production_order_batches batch
    WHERE batch.order_id = p_order_id
      AND batch.version_label = v_order.version_label;
    RAISE EXCEPTION 'WOS_TASK_ORDER_CLOSE_BLOCKED:unfinished=%:unshipped=%',
      v_unfinished,
      v_unshipped
      USING ERRCODE = 'PT409';
  END IF;

  v_closure_id := gen_random_uuid();
  INSERT INTO public.wos_task_order_closures (
    id,
    organization_id,
    order_id,
    closing_snapshot,
    confirmed_by_profile_id
  ) VALUES (
    v_closure_id,
    v_actor.org_id,
    p_order_id,
    v_read,
    v_actor.id
  );
  UPDATE public.wos_production_orders
  SET workflow_status = 'CLOSED',
      closed_at = clock_timestamp(),
      version = version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_order_id
    AND organization_id = v_actor.org_id
    AND version = v_order.version;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_ORDER_CLOSE_VERSION_CONFLICT'
      USING ERRCODE = 'PT409';
  END IF;
  INSERT INTO public.wos_status_history (
    organization_id,
    entity_type,
    entity_id,
    previous_status,
    next_status,
    actor_profile_id,
    actor_role,
    reason_code,
    note,
    metadata
  ) VALUES (
    v_actor.org_id,
    'PRODUCTION_ORDER',
    p_order_id,
    v_order.workflow_status,
    'CLOSED',
    v_actor.id,
    v_actor.role,
    'WOS_V1_BATCH_DELIVERY_CLOSE',
    btrim(p_note),
    jsonb_build_object(
      'requestId', p_request_id,
      'closureId', v_closure_id,
      'customerOutstandingQuantity', 0,
      'financialSettlement', false,
      'customerReceipt', false
    )
  );
  v_response := jsonb_build_object(
    'status', 'ORDER_CLOSED',
    'orderId', p_order_id,
    'closureId', v_closure_id,
    'version', v_order.version + 1,
    'customerOutstandingQuantity', 0,
    'financialSettlementCreated', false,
    'customerReceiptRecorded', false
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'CLOSE_ORDER',
    p_order_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$close_order$;

REVOKE ALL ON FUNCTION public.wos_v1_task_close_order(
  uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_close_order(
  uuid, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_split(
  p_request_id uuid,
  p_source_task_id uuid,
  p_target_quantities jsonb,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_split$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_source public.wos_production_tasks%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_sum integer;
  v_target integer;
  v_child public.wos_production_tasks%ROWTYPE;
  v_children jsonb := '[]'::jsonb;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(ARRAY['admin', 'manager']);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_SPLIT_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_source_task_id IS NULL
    OR jsonb_typeof(p_target_quantities) <> 'array'
    OR jsonb_array_length(p_target_quantities) < 2
    OR jsonb_array_length(p_target_quantities) > 20
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_SPLIT_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'sourceTaskId', p_source_task_id,
    'targetQuantities', p_target_quantities,
    'note', NULLIF(btrim(COALESCE(p_note, '')), '')
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'SPLIT_TASK',
    p_source_task_id,
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'SPLIT_TASK'
      OR v_prior.aggregate_id <> p_source_task_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task-order:' || (
      SELECT order_id::text
      FROM public.wos_production_tasks
      WHERE id = p_source_task_id
    ), 0)
  );
  SELECT * INTO v_source
  FROM public.wos_production_tasks
  WHERE id = p_source_task_id
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_source.status NOT IN ('DRAFT', 'WAITING_MATERIAL', 'MATERIAL_READY')
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_production_reports
      WHERE task_id = p_source_task_id
    )
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_good_allocations
      WHERE task_id = p_source_task_id
    )
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_runs
      WHERE task_id = p_source_task_id
    )
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_schedule_revisions
      WHERE task_id = p_source_task_id
        AND status = 'CURRENT'
    )
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_releases
      WHERE task_id = p_source_task_id
        AND status = 'ACTIVE'
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_SPLIT_PRECONDITION_FAILED'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT COALESCE(sum(value::integer), 0)::integer
  INTO v_sum
  FROM jsonb_array_elements_text(p_target_quantities) value;
  IF v_sum <> v_source.target_quantity
    OR EXISTS (
      SELECT 1
      FROM jsonb_array_elements_text(p_target_quantities) value
      WHERE value::integer <= 0
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_SPLIT_QUANTITY_MISMATCH'
      USING ERRCODE = 'PT409';
  END IF;

  FOR v_target IN
    SELECT value::integer
    FROM jsonb_array_elements_text(p_target_quantities)
      WITH ORDINALITY AS item(value, ordinality)
    ORDER BY ordinality
  LOOP
    INSERT INTO public.wos_production_tasks (
      organization_id,
      order_id,
      task_number,
      version_label,
      manufacturing_spec_revision_id,
      target_quantity,
      unit,
      status,
      created_by_profile_id
    ) VALUES (
      v_source.organization_id,
      v_source.order_id,
      public.wos_v1_task_next_number(v_source.order_id),
      v_source.version_label,
      v_source.manufacturing_spec_revision_id,
      v_target,
      v_source.unit,
      'WAITING_MATERIAL',
      v_actor.id
    ) RETURNING * INTO v_child;
    PERFORM public.wos_v1_task_seed_requirements(v_child.id);
    v_children := v_children || jsonb_build_array(jsonb_build_object(
      'taskId', v_child.id,
      'taskNumber', v_child.task_number,
      'targetQuantity', v_child.target_quantity
    ));
  END LOOP;
  UPDATE public.wos_production_tasks
  SET status = 'CANCELLED',
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_source_task_id;
  v_response := jsonb_build_object(
    'status', 'SPLIT',
    'sourceTaskId', p_source_task_id,
    'children', v_children,
    'sourceCancelled', true
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'SPLIT_TASK',
    p_source_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$task_split$;

REVOKE ALL ON FUNCTION public.wos_v1_task_split(
  uuid, uuid, jsonb, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_split(
  uuid, uuid, jsonb, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_merge(
  p_request_id uuid,
  p_source_task_ids uuid[],
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_merge$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order_id uuid;
  v_version_label text;
  v_spec_revision_id uuid;
  v_unit text;
  v_target integer;
  v_source_count integer;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_merged public.wos_production_tasks%ROWTYPE;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(ARRAY['admin', 'manager']);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_MERGE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR p_source_task_ids IS NULL
    OR cardinality(p_source_task_ids) < 2
    OR cardinality(p_source_task_ids) > 20
    OR (p_note IS NOT NULL AND length(p_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_TASK_MERGE_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  v_payload := jsonb_build_object(
    'sourceTaskIds', to_jsonb(p_source_task_ids),
    'note', NULLIF(btrim(COALESCE(p_note, '')), '')
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'MERGE_TASKS',
    p_source_task_ids[1],
    v_payload
  );
  SELECT * INTO v_prior
  FROM public.wos_v1_batch_delivery_receipts
  WHERE request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.operation <> 'MERGE_TASKS'
      OR v_prior.aggregate_id <> p_source_task_ids[1]
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.payload_fingerprint <> v_hash
    THEN
      RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json
      || jsonb_build_object('status', 'REPLAYED');
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task-order:' || (
      SELECT order_id::text
      FROM public.wos_production_tasks
      WHERE id = p_source_task_ids[1]
    ), 0)
  );
  PERFORM 1
  FROM public.wos_production_tasks
  WHERE id = ANY(p_source_task_ids)
    AND organization_id = v_actor.org_id
  FOR UPDATE;
  SELECT
    min(order_id),
    min(version_label),
    min(manufacturing_spec_revision_id::text)::uuid,
    min(unit),
    sum(target_quantity)::integer,
    count(*)
  INTO
    v_order_id,
    v_version_label,
    v_spec_revision_id,
    v_unit,
    v_target,
    v_source_count
  FROM public.wos_production_tasks
  WHERE id = ANY(p_source_task_ids)
    AND organization_id = v_actor.org_id
  ;
  IF v_source_count <> cardinality(p_source_task_ids)
    OR EXISTS (
      SELECT 1
      FROM public.wos_production_tasks task
      WHERE task.id = ANY(p_source_task_ids)
        AND (
          task.order_id <> v_order_id
          OR task.version_label <> v_version_label
          OR task.manufacturing_spec_revision_id
            IS DISTINCT FROM v_spec_revision_id
          OR task.status NOT IN ('DRAFT', 'WAITING_MATERIAL', 'MATERIAL_READY')
        )
    )
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_production_reports report
      WHERE report.task_id = ANY(p_source_task_ids)
    )
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_good_allocations allocation
      WHERE allocation.task_id = ANY(p_source_task_ids)
    )
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_runs run
      WHERE run.task_id = ANY(p_source_task_ids)
    )
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_schedule_revisions schedule
      WHERE schedule.task_id = ANY(p_source_task_ids)
        AND schedule.status = 'CURRENT'
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_MERGE_PRECONDITION_FAILED'
      USING ERRCODE = 'PT409';
  END IF;
  INSERT INTO public.wos_production_tasks (
    organization_id,
    order_id,
    task_number,
    version_label,
    manufacturing_spec_revision_id,
    target_quantity,
    unit,
    status,
    created_by_profile_id
  ) VALUES (
    v_actor.org_id,
    v_order_id,
    public.wos_v1_task_next_number(v_order_id),
    v_version_label,
    v_spec_revision_id,
    v_target,
    v_unit,
    'WAITING_MATERIAL',
    v_actor.id
  ) RETURNING * INTO v_merged;
  PERFORM public.wos_v1_task_seed_requirements(v_merged.id);
  UPDATE public.wos_production_tasks
  SET status = 'CANCELLED',
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = ANY(p_source_task_ids);
  v_response := jsonb_build_object(
    'status', 'MERGED',
    'mergedTaskId', v_merged.id,
    'mergedTaskNumber', v_merged.task_number,
    'targetQuantity', v_merged.target_quantity,
    'sourceTaskIds', to_jsonb(p_source_task_ids),
    'sourcesCancelled', true
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'MERGE_TASKS',
    p_source_task_ids[1],
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$task_merge$;

REVOKE ALL ON FUNCTION public.wos_v1_task_merge(
  uuid, uuid[], text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_merge(
  uuid, uuid[], text
) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';


