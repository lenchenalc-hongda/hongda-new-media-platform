-- WOS formal scheduling V1.
--
-- This migration adds persisted machine/work-window configuration, immutable
-- schedule revisions, database-enforced cross-order resource reservations,
-- Manager/Admin scheduling acceptance and Operator/Manager/Admin publication.
-- It stops at SCHEDULED. It does not authorize production start.

BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN (
    'wos_prod_bootstrap_ci',
    'wos_v1_formal_scheduling_fresh_ci',
    'wos_v1_formal_scheduling_upgrade_ci'
  )
    AND current_setting(
      'wos_v1.formal_scheduling_authorized',
      true
    ) IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass('public.wos_production_orders') IS NULL
    OR to_regclass('public.wos_workshop_workers') IS NULL
    OR to_regclass('public.wos_production_assignments') IS NULL
    OR to_regclass('public.wos_v1_m2_receipts') IS NULL
    OR to_regprocedure('auth.uid()') IS NULL
    OR to_regprocedure(
      'public.wos_v1_m2_checked_proof_set(uuid,uuid,uuid,text)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

CREATE TABLE IF NOT EXISTS public.wos_production_machines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  machine_name text NOT NULL
    CHECK (length(btrim(machine_name)) BETWEEN 1 AND 120),
  machine_code text
    CHECK (
      machine_code IS NULL
      OR length(btrim(machine_code)) BETWEEN 1 AND 60
    ),
  is_active boolean NOT NULL DEFAULT true,
  capacity_per_hour integer NOT NULL
    CHECK (capacity_per_hour BETWEEN 1 AND 1000000),
  capacity_source text NOT NULL DEFAULT 'MANUAL_ESTIMATE'
    CHECK (capacity_source = 'MANUAL_ESTIMATE'),
  capacity_entered_by_profile_id uuid NOT NULL
    REFERENCES public.profiles(id),
  capacity_entered_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  updated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE UNIQUE INDEX IF NOT EXISTS wos_production_machines_org_name_unique
  ON public.wos_production_machines (
    organization_id,
    lower(btrim(machine_name))
  );

CREATE UNIQUE INDEX IF NOT EXISTS wos_production_machines_org_code_unique
  ON public.wos_production_machines (
    organization_id,
    lower(btrim(machine_code))
  )
  WHERE machine_code IS NOT NULL
    AND length(btrim(machine_code)) > 0;

CREATE INDEX IF NOT EXISTS wos_production_machines_org_active
  ON public.wos_production_machines (
    organization_id,
    is_active DESC,
    machine_name,
    id
  );

CREATE TABLE IF NOT EXISTS public.wos_production_machine_windows (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  machine_id uuid NOT NULL
    REFERENCES public.wos_production_machines(id),
  weekday smallint NOT NULL CHECK (weekday BETWEEN 1 AND 7),
  local_start_time time NOT NULL,
  local_end_time time NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (local_start_time < local_end_time),
  UNIQUE (machine_id, weekday, local_start_time, local_end_time)
);

CREATE INDEX IF NOT EXISTS wos_production_machine_windows_org_machine
  ON public.wos_production_machine_windows (
    organization_id,
    machine_id,
    weekday,
    local_start_time
  );

CREATE TABLE IF NOT EXISTS public.wos_v1_scheduling_acceptances (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  request_id uuid NOT NULL UNIQUE,
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  accepted_order_version integer NOT NULL CHECK (accepted_order_version > 0),
  result_order_version integer NOT NULL CHECK (result_order_version > 0),
  production_version_label text NOT NULL
    CHECK (production_version_label ~ '^V[1-9][0-9]{0,20}$'),
  baseline_id uuid NOT NULL REFERENCES public.wos_visual_baselines(id),
  m2_request_id uuid NOT NULL REFERENCES public.wos_v1_m2_receipts(request_id),
  proof_set_digest text NOT NULL
    CHECK (proof_set_digest ~ '^[a-f0-9]{64}$'),
  status text NOT NULL CHECK (status IN ('CURRENT', 'SUPERSEDED', 'CANCELLED')),
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  note text CHECK (note IS NULL OR length(note) <= 500),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  superseded_at timestamptz,
  cancelled_at timestamptz
);

CREATE UNIQUE INDEX IF NOT EXISTS wos_v1_scheduling_acceptances_one_current
  ON public.wos_v1_scheduling_acceptances (order_id)
  WHERE status = 'CURRENT';

CREATE INDEX IF NOT EXISTS wos_v1_scheduling_acceptances_org_order
  ON public.wos_v1_scheduling_acceptances (
    organization_id,
    order_id,
    created_at DESC
  );

CREATE TABLE IF NOT EXISTS public.wos_production_schedule_revisions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  source_order_version integer NOT NULL CHECK (source_order_version > 0),
  order_version integer NOT NULL CHECK (order_version > 0),
  production_version_label text NOT NULL
    CHECK (production_version_label ~ '^V[1-9][0-9]{0,20}$'),
  revision integer NOT NULL CHECK (revision > 0),
  status text NOT NULL
    CHECK (status IN ('CURRENT', 'SUPERSEDED', 'CANCELLED')),
  machine_id uuid NOT NULL REFERENCES public.wos_production_machines(id),
  machine_name_snapshot text NOT NULL,
  machine_code_snapshot text,
  scheduled_start timestamptz NOT NULL,
  scheduled_end timestamptz NOT NULL,
  timezone text NOT NULL DEFAULT 'Asia/Shanghai'
    CHECK (timezone = 'Asia/Shanghai'),
  shift_code text NOT NULL,
  primary_worker_id uuid NOT NULL REFERENCES public.wos_workshop_workers(id),
  primary_worker_name_snapshot text NOT NULL,
  primary_worker_code_snapshot text,
  primary_worker_role_snapshot text NOT NULL,
  assistant_worker_ids uuid[] NOT NULL DEFAULT ARRAY[]::uuid[],
  planned_quantity integer NOT NULL CHECK (planned_quantity > 0),
  estimated_hours numeric(10,2) NOT NULL CHECK (estimated_hours > 0),
  capacity_per_hour_snapshot integer NOT NULL
    CHECK (capacity_per_hour_snapshot > 0),
  capacity_quantity integer NOT NULL CHECK (capacity_quantity > 0),
  capacity_source text NOT NULL CHECK (capacity_source = 'MANUAL_ESTIMATE'),
  proof_set_digest text NOT NULL
    CHECK (proof_set_digest ~ '^[a-f0-9]{64}$'),
  baseline_id uuid NOT NULL REFERENCES public.wos_visual_baselines(id),
  acceptance_request_id uuid NOT NULL
    REFERENCES public.wos_v1_scheduling_acceptances(request_id),
  request_id uuid NOT NULL UNIQUE,
  previous_revision_id uuid
    REFERENCES public.wos_production_schedule_revisions(id),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  note text CHECK (note IS NULL OR length(note) <= 500),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  superseded_at timestamptz,
  cancelled_at timestamptz,
  cancel_reason text CHECK (cancel_reason IS NULL OR length(cancel_reason) <= 500),
  CHECK (scheduled_start < scheduled_end),
  CHECK (NOT (primary_worker_id = ANY(assistant_worker_ids))),
  CHECK (capacity_quantity >= planned_quantity),
  UNIQUE (order_id, revision)
);

CREATE UNIQUE INDEX IF NOT EXISTS wos_production_schedule_revisions_one_current
  ON public.wos_production_schedule_revisions (order_id)
  WHERE status = 'CURRENT';

CREATE INDEX IF NOT EXISTS wos_production_schedule_revisions_org_window
  ON public.wos_production_schedule_revisions (
    organization_id,
    scheduled_start,
    scheduled_end,
    machine_id
  );

CREATE TABLE IF NOT EXISTS public.wos_production_schedule_workers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  schedule_revision_id uuid NOT NULL
    REFERENCES public.wos_production_schedule_revisions(id),
  worker_id uuid NOT NULL REFERENCES public.wos_workshop_workers(id),
  worker_name_snapshot text NOT NULL,
  worker_code_snapshot text,
  worker_role_snapshot text NOT NULL,
  assignment_role text NOT NULL CHECK (assignment_role IN ('PRIMARY', 'ASSISTANT')),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (schedule_revision_id, worker_id)
);

CREATE UNIQUE INDEX IF NOT EXISTS wos_production_schedule_workers_one_primary
  ON public.wos_production_schedule_workers (schedule_revision_id)
  WHERE assignment_role = 'PRIMARY';

CREATE INDEX IF NOT EXISTS wos_production_schedule_workers_org_worker
  ON public.wos_production_schedule_workers (
    organization_id,
    worker_id,
    schedule_revision_id
  );

CREATE TABLE IF NOT EXISTS public.wos_production_schedule_resources (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  schedule_revision_id uuid NOT NULL
    REFERENCES public.wos_production_schedule_revisions(id),
  resource_type text NOT NULL CHECK (resource_type IN ('MACHINE', 'WORKER')),
  resource_id uuid NOT NULL,
  active_from timestamptz NOT NULL,
  active_to timestamptz NOT NULL,
  status text NOT NULL CHECK (status IN ('ACTIVE', 'RELEASED')),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  released_at timestamptz,
  CHECK (active_from < active_to),
  UNIQUE (schedule_revision_id, resource_type, resource_id)
);

CREATE INDEX IF NOT EXISTS wos_production_schedule_resources_conflict_lookup
  ON public.wos_production_schedule_resources (
    organization_id,
    resource_type,
    resource_id,
    active_from,
    active_to
  )
  WHERE status = 'ACTIVE';

CREATE TABLE IF NOT EXISTS public.wos_v1_scheduling_receipts (
  request_id uuid PRIMARY KEY,
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  operation text NOT NULL CHECK (
    operation IN (
      'SAVE_MACHINE',
      'ACCEPT_FOR_SCHEDULING',
      'PUBLISH_SCHEDULE',
      'RESCHEDULE_SCHEDULE'
    )
  ),
  order_id uuid REFERENCES public.wos_production_orders(id),
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  payload_fingerprint text NOT NULL
    CHECK (payload_fingerprint ~ '^[a-f0-9]{64}$'),
  result_json jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX IF NOT EXISTS wos_v1_scheduling_receipts_org_created
  ON public.wos_v1_scheduling_receipts (
    organization_id,
    created_at DESC
  );

ALTER TABLE public.wos_production_machines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_production_machine_windows ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_v1_scheduling_acceptances ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_production_schedule_revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_production_schedule_workers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_production_schedule_resources ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_v1_scheduling_receipts ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.wos_production_machines
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_production_machine_windows
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_v1_scheduling_acceptances
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_production_schedule_revisions
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_production_schedule_workers
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_production_schedule_resources
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_v1_scheduling_receipts
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_machine_json(
  p_machine_id uuid
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $machine_json$
  SELECT jsonb_build_object(
    'id', machine.id,
    'organizationId', machine.organization_id,
    'machineName', machine.machine_name,
    'machineCode', machine.machine_code,
    'isActive', machine.is_active,
    'capacityPerHour', machine.capacity_per_hour,
    'capacitySource', machine.capacity_source,
    'capacityEnteredByProfileId', machine.capacity_entered_by_profile_id,
    'capacityEnteredAt', machine.capacity_entered_at,
    'windows', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'weekday', schedule_window.weekday,
          'localStartTime', schedule_window.local_start_time,
          'localEndTime', schedule_window.local_end_time
        )
        ORDER BY schedule_window.weekday, schedule_window.local_start_time
      )
      FROM public.wos_production_machine_windows schedule_window
      WHERE schedule_window.machine_id = machine.id
        AND schedule_window.organization_id = machine.organization_id
    ), '[]'::jsonb)
  )
  FROM public.wos_production_machines machine
  WHERE machine.id = p_machine_id;
$machine_json$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_machine_json(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_revision_json(
  p_schedule_revision_id uuid
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $schedule_json$
  SELECT jsonb_build_object(
    'id', revision.id,
    'orderId', revision.order_id,
    'sourceOrderVersion', revision.source_order_version,
    'orderVersion', revision.order_version,
    'productionVersionLabel', revision.production_version_label,
    'revision', revision.revision,
    'status', revision.status,
    'machine', jsonb_build_object(
      'id', revision.machine_id,
      'machineName', revision.machine_name_snapshot,
      'machineCode', revision.machine_code_snapshot
    ),
    'scheduledStart', revision.scheduled_start,
    'scheduledEnd', revision.scheduled_end,
    'timezone', revision.timezone,
    'shiftCode', revision.shift_code,
    'primaryWorker', jsonb_build_object(
      'id', revision.primary_worker_id,
      'employeeName', revision.primary_worker_name_snapshot,
      'employeeCode', revision.primary_worker_code_snapshot,
      'workerRole', revision.primary_worker_role_snapshot
    ),
    'assistantWorkers', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'id', worker.worker_id,
          'employeeName', worker.worker_name_snapshot,
          'employeeCode', worker.worker_code_snapshot,
          'workerRole', worker.worker_role_snapshot
        )
        ORDER BY worker.worker_name_snapshot, worker.worker_id
      )
      FROM public.wos_production_schedule_workers worker
      WHERE worker.schedule_revision_id = revision.id
        AND worker.assignment_role = 'ASSISTANT'
    ), '[]'::jsonb),
    'plannedQuantity', revision.planned_quantity,
    'estimatedHours', revision.estimated_hours,
    'capacityPerHour', revision.capacity_per_hour_snapshot,
    'capacityQuantity', revision.capacity_quantity,
    'capacitySource', revision.capacity_source,
    'proofSetDigest', revision.proof_set_digest,
    'baselineId', revision.baseline_id,
    'acceptanceRequestId', revision.acceptance_request_id,
    'requestId', revision.request_id,
    'previousRevisionId', revision.previous_revision_id,
    'createdByProfileId', revision.created_by_profile_id,
    'note', revision.note,
    'createdAt', revision.created_at,
    'supersededAt', revision.superseded_at,
    'cancelledAt', revision.cancelled_at,
    'cancelReason', revision.cancel_reason
  )
  FROM public.wos_production_schedule_revisions revision
  WHERE revision.id = p_schedule_revision_id;
$schedule_json$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_revision_json(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_machine_list()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $machine_list$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_machines jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_UNAUTHENTICATED'
      USING ERRCODE = '42501';
  END IF;

  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
  LIMIT 1;

  IF NOT FOUND
    OR v_profile.role NOT IN ('admin', 'manager', 'sales', 'operator')
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_READ_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(
    jsonb_agg(
      public.wos_v1_schedule_machine_json(machine.id)
      ORDER BY machine.is_active DESC, machine.machine_name, machine.id
    ),
    '[]'::jsonb
  )
  INTO v_machines
  FROM public.wos_production_machines machine
  WHERE machine.organization_id = v_profile.org_id;

  RETURN jsonb_build_object(
    'status', 'OK',
    'machines', v_machines,
    'canManage', v_profile.role IN ('admin', 'manager'),
    'capacitySource', 'MANUAL_ESTIMATE',
    'timezone', 'Asia/Shanghai'
  );
END;
$machine_list$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_machine_list()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_schedule_machine_list()
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_worker_list()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $worker_list$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_workers jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_UNAUTHENTICATED'
      USING ERRCODE = '42501';
  END IF;

  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
  LIMIT 1;

  IF NOT FOUND
    OR v_profile.role NOT IN ('admin', 'manager', 'operator')
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_READ_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(
    jsonb_agg(
      public.wos_v1_workshop_worker_json(worker.id)
      ORDER BY worker.employee_name, worker.employee_code NULLS LAST, worker.id
    ),
    '[]'::jsonb
  )
  INTO v_workers
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.is_active = true;

  RETURN jsonb_build_object(
    'status', 'OK',
    'workers', v_workers
  );
END;
$worker_list$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_worker_list()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_schedule_worker_list()
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_save_machine(
  p_machine_id uuid,
  p_machine_name text,
  p_machine_code text,
  p_is_active boolean,
  p_capacity_per_hour integer,
  p_weekdays smallint[],
  p_local_start_time time,
  p_local_end_time time,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $save_machine$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_machine public.wos_production_machines%ROWTYPE;
  v_receipt public.wos_v1_scheduling_receipts%ROWTYPE;
  v_name text := btrim(COALESCE(p_machine_name, ''));
  v_code text := NULLIF(btrim(COALESCE(p_machine_code, '')), '');
  v_weekdays smallint[];
  v_fingerprint text;
  v_result jsonb;
  v_day smallint;
BEGIN
  IF auth.uid() IS NULL OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_UNAUTHENTICATED'
      USING ERRCODE = '42501';
  END IF;

  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND OR v_profile.role NOT IN ('admin', 'manager') THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_CONFIG_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;

  SELECT ARRAY(
    SELECT DISTINCT unnest(COALESCE(p_weekdays, ARRAY[]::smallint[]))
    ORDER BY 1
  ) INTO v_weekdays;

  IF length(v_name) NOT BETWEEN 1 AND 120
    OR (v_code IS NOT NULL AND length(v_code) > 60)
    OR p_is_active IS NULL
    OR p_capacity_per_hour IS NULL
    OR p_capacity_per_hour NOT BETWEEN 1 AND 1000000
    OR cardinality(v_weekdays) = 0
    OR EXISTS (
      SELECT 1
      FROM unnest(v_weekdays) day
      WHERE day NOT BETWEEN 1 AND 7
    )
    OR p_local_start_time IS NULL
    OR p_local_end_time IS NULL
    OR p_local_start_time >= p_local_end_time
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'machineId', p_machine_id,
    'machineName', v_name,
    'machineCode', v_code,
    'isActive', p_is_active,
    'capacityPerHour', p_capacity_per_hour,
    'weekdays', to_jsonb(v_weekdays),
    'localStartTime', p_local_start_time,
    'localEndTime', p_local_end_time
  )::text, 'UTF8')), 'hex');

  PERFORM pg_advisory_xact_lock(
    hashtextextended(
      'wos-v1-schedule-request:' || p_request_id::text,
      0
    )
  );

  SELECT * INTO v_receipt
  FROM public.wos_v1_scheduling_receipts receipt
  WHERE receipt.request_id = p_request_id;
  IF FOUND THEN
    IF v_receipt.organization_id <> v_profile.org_id
      OR v_receipt.operation <> 'SAVE_MACHINE'
      OR v_receipt.actor_profile_id <> v_profile.id
      OR v_receipt.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULING_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = 'PT409';
    END IF;
    RETURN jsonb_set(v_receipt.result_json, '{status}', '"REPLAYED"', true);
  END IF;

  IF p_machine_id IS NULL THEN
    INSERT INTO public.wos_production_machines (
      organization_id,
      machine_name,
      machine_code,
      is_active,
      capacity_per_hour,
      capacity_source,
      capacity_entered_by_profile_id,
      capacity_entered_at,
      created_by_profile_id,
      updated_by_profile_id
    ) VALUES (
      v_profile.org_id,
      v_name,
      v_code,
      p_is_active,
      p_capacity_per_hour,
      'MANUAL_ESTIMATE',
      v_profile.id,
      clock_timestamp(),
      v_profile.id,
      v_profile.id
    )
    RETURNING * INTO v_machine;
  ELSE
    SELECT * INTO v_machine
    FROM public.wos_production_machines machine
    WHERE machine.id = p_machine_id
      AND machine.organization_id = v_profile.org_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_NOT_FOUND'
        USING ERRCODE = '42501';
    END IF;

    IF p_is_active = false AND EXISTS (
      SELECT 1
      FROM public.wos_production_schedule_resources resource
      WHERE resource.organization_id = v_profile.org_id
        AND resource.resource_type = 'MACHINE'
        AND resource.resource_id = v_machine.id
        AND resource.status = 'ACTIVE'
    ) THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_STILL_RESERVED'
        USING ERRCODE = 'PT409';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.wos_production_schedule_resources resource
      WHERE resource.organization_id = v_profile.org_id
        AND resource.resource_type = 'MACHINE'
        AND resource.resource_id = v_machine.id
        AND resource.status = 'ACTIVE'
    ) AND (
      v_machine.capacity_per_hour <> p_capacity_per_hour
      OR v_machine.machine_name <> v_name
      OR v_machine.machine_code IS DISTINCT FROM v_code
      OR cardinality(v_weekdays) <> (
        SELECT count(*)
        FROM public.wos_production_machine_windows schedule_window
        WHERE schedule_window.organization_id = v_profile.org_id
          AND schedule_window.machine_id = v_machine.id
      )
      OR EXISTS (
        SELECT 1
        FROM unnest(v_weekdays) selected_day(weekday)
        WHERE NOT EXISTS (
          SELECT 1
          FROM public.wos_production_machine_windows schedule_window
          WHERE schedule_window.organization_id = v_profile.org_id
            AND schedule_window.machine_id = v_machine.id
            AND schedule_window.weekday = selected_day.weekday
            AND schedule_window.local_start_time = p_local_start_time
            AND schedule_window.local_end_time = p_local_end_time
        )
      )
    ) THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_HAS_CURRENT_RESERVATION'
        USING ERRCODE = 'PT409';
    END IF;

    UPDATE public.wos_production_machines
    SET machine_name = v_name,
        machine_code = v_code,
        is_active = p_is_active,
        capacity_per_hour = p_capacity_per_hour,
        capacity_source = 'MANUAL_ESTIMATE',
        capacity_entered_by_profile_id = v_profile.id,
        capacity_entered_at = clock_timestamp(),
        updated_by_profile_id = v_profile.id,
        updated_at = clock_timestamp()
    WHERE id = v_machine.id
    RETURNING * INTO v_machine;
  END IF;

  DELETE FROM public.wos_production_machine_windows schedule_window
  WHERE schedule_window.organization_id = v_profile.org_id
    AND schedule_window.machine_id = v_machine.id;

  FOREACH v_day IN ARRAY v_weekdays LOOP
    INSERT INTO public.wos_production_machine_windows (
      organization_id,
      machine_id,
      weekday,
      local_start_time,
      local_end_time
    ) VALUES (
      v_profile.org_id,
      v_machine.id,
      v_day,
      p_local_start_time,
      p_local_end_time
    );
  END LOOP;

  v_result := jsonb_build_object(
    'status', 'SAVED',
    'machine', public.wos_v1_schedule_machine_json(v_machine.id),
    'timezone', 'Asia/Shanghai',
    'canStart', false
  );

  INSERT INTO public.wos_v1_scheduling_receipts (
    request_id,
    organization_id,
    operation,
    actor_profile_id,
    payload_fingerprint,
    result_json
  ) VALUES (
    p_request_id,
    v_profile.org_id,
    'SAVE_MACHINE',
    v_profile.id,
    v_fingerprint,
    v_result
  );

  RETURN v_result;
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_NAME_OR_CODE_CONFLICT'
      USING ERRCODE = '23505';
END;
$save_machine$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_save_machine(
  uuid, text, text, boolean, integer, smallint[], time, time, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_schedule_save_machine(
  uuid, text, text, boolean, integer, smallint[], time, time, uuid
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_accept_for_scheduling(
  p_order_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_baseline_id uuid,
  p_note text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $accept$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_baseline public.wos_visual_baselines%ROWTYPE;
  v_receipt public.wos_v1_scheduling_receipts%ROWTYPE;
  v_m2_request_id uuid;
  v_note text := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_fingerprint text;
  v_proof_digest text;
  v_proof_verified_at timestamptz;
  v_current_spec_digest text;
  v_result jsonb;
  v_resource_count integer;
BEGIN
  IF auth.uid() IS NULL
    OR p_order_id IS NULL
    OR p_request_id IS NULL
    OR p_baseline_id IS NULL
    OR p_expected_version IS NULL
    OR p_expected_version NOT BETWEEN 1 AND 2147483646
    OR (v_note IS NOT NULL AND length(v_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND OR v_profile.role NOT IN ('admin', 'manager') THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_ACCEPT_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'orderId', p_order_id,
    'expectedVersion', p_expected_version,
    'baselineId', p_baseline_id,
    'note', v_note
  )::text, 'UTF8')), 'hex');

  PERFORM pg_advisory_xact_lock(
    hashtextextended(
      'wos-v1-schedule-request:' || p_request_id::text,
      0
    )
  );

  SELECT * INTO v_receipt
  FROM public.wos_v1_scheduling_receipts receipt
  WHERE receipt.request_id = p_request_id;
  IF FOUND THEN
    IF v_receipt.organization_id <> v_profile.org_id
      OR v_receipt.operation <> 'ACCEPT_FOR_SCHEDULING'
      OR v_receipt.order_id <> p_order_id
      OR v_receipt.actor_profile_id <> v_profile.id
      OR v_receipt.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULING_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = 'PT409';
    END IF;
    RETURN jsonb_set(v_receipt.result_json, '{status}', '"REPLAYED"', true);
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-v1-m2:' || p_order_id::text, 0)
  );

  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_profile.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_order.workflow_status <> 'READINESS_CHECK'
    OR v_order.version <> p_expected_version
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_ACCEPT_STATE_CONFLICT'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT * INTO v_baseline
  FROM public.wos_visual_baselines baseline
  WHERE baseline.id = p_baseline_id
    AND baseline.organization_id = v_profile.org_id
    AND baseline.entity_type = 'PRODUCTION_ORDER'
    AND baseline.entity_id = p_order_id
    AND baseline.version_label = v_order.version_label
    AND baseline.status = 'CURRENT'
    AND baseline.superseded_at IS NULL
  FOR UPDATE;
  IF NOT FOUND
    OR v_baseline.confirmed_by_office_profile_id IS NULL
    OR v_baseline.confirmed_by_workshop_profile_id IS NULL
    OR v_baseline.office_confirmed_at IS NULL
    OR v_baseline.workshop_confirmed_at IS NULL
    OR v_baseline.office_confirmed_at > v_baseline.workshop_confirmed_at
    OR v_baseline.office_proof_set_digest IS NULL
    OR v_baseline.workshop_proof_set_digest IS NULL
    OR v_baseline.office_proof_set_digest IS DISTINCT FROM
      v_baseline.workshop_proof_set_digest
    OR v_baseline.confirmed_by_office_profile_id =
      v_baseline.confirmed_by_workshop_profile_id
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_DUAL_SIGNOFF_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT proof_digest, last_verified_at
  INTO v_proof_digest, v_proof_verified_at
  FROM public.wos_v1_m2_checked_proof_set(
    p_order_id,
    v_profile.org_id,
    v_baseline.id,
    v_order.version_label
  );
  IF v_proof_digest IS NULL
    OR v_proof_digest IS DISTINCT FROM v_baseline.office_proof_set_digest
    OR v_proof_digest IS DISTINCT FROM v_baseline.workshop_proof_set_digest
    OR v_proof_verified_at IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_CURRENT_PROOF_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;
  v_current_spec_digest := public.wos_v1_m2_spec_digest(p_order_id);
  IF v_current_spec_digest IS NULL THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_CURRENT_SPEC_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT receipt.request_id INTO v_m2_request_id
  FROM public.wos_v1_m2_receipts receipt
  JOIN public.profiles final_actor
    ON final_actor.id = receipt.actor_profile_id
    AND final_actor.org_id = v_profile.org_id
    AND final_actor.is_active = true
    AND final_actor.role IN ('operator', 'manager', 'admin')
  WHERE receipt.organization_id = v_profile.org_id
    AND receipt.order_id = p_order_id
    AND receipt.action = 'FINAL_READINESS_CONFIRM'
    AND receipt.expected_version = v_order.version - 1
    AND receipt.production_version_label = v_order.version_label
    AND receipt.result_json->>'baselineId' = p_baseline_id::text
    AND receipt.after_spec_digest = v_current_spec_digest
    AND receipt.actor_profile_id <>
      v_baseline.confirmed_by_office_profile_id
  ORDER BY receipt.created_at DESC
  LIMIT 1;
  IF v_m2_request_id IS NULL THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_FINAL_M2_RECEIPT_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT count(*) INTO v_resource_count
  FROM public.wos_resource_readiness resource
  WHERE resource.organization_id = v_profile.org_id
    AND resource.entity_type = 'PRODUCTION_ORDER'
    AND resource.entity_id = p_order_id
    AND resource.version_label = v_order.version_label
    AND resource.confirmed_by_profile_id IS NOT NULL
    AND resource.confirmed_at IS NOT NULL
    AND (
      (resource.resource_type = 'FILM'
        AND resource.status = 'VERSION_VERIFIED')
      OR (resource.resource_type = 'FIXTURE'
        AND resource.status = 'FIT_VERIFIED')
      OR (resource.resource_type = 'INCOMING_MATERIAL'
        AND resource.status = 'QUANTITY_VERIFIED'
        AND resource.quantity_expected IS NOT NULL
        AND resource.quantity_arrived IS NOT NULL
        AND resource.quantity_expected >= v_order.current_batch_quantity
        AND resource.quantity_arrived >= resource.quantity_expected)
      OR (resource.resource_type = 'SIGNED_SAMPLE'
        AND resource.status = 'VERIFIED')
    );
  IF v_resource_count <> 4 THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_FINAL_MATERIAL_SET_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.wos_blockers blocker
    WHERE blocker.organization_id = v_profile.org_id
      AND blocker.entity_type = 'PRODUCTION_ORDER'
      AND blocker.entity_id = p_order_id
      AND blocker.status <> 'RESOLVED'
  ) THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_OPEN_BLOCKERS_REMAIN'
      USING ERRCODE = 'PT409';
  END IF;

  UPDATE public.wos_v1_scheduling_acceptances acceptance
  SET status = 'SUPERSEDED',
      superseded_at = clock_timestamp()
  WHERE acceptance.organization_id = v_profile.org_id
    AND acceptance.order_id = p_order_id
    AND acceptance.status = 'CURRENT';

  INSERT INTO public.wos_v1_scheduling_acceptances (
    request_id,
    organization_id,
    order_id,
    accepted_order_version,
    result_order_version,
    production_version_label,
    baseline_id,
    m2_request_id,
    proof_set_digest,
    status,
    actor_profile_id,
    note
  ) VALUES (
    p_request_id,
    v_profile.org_id,
    p_order_id,
    p_expected_version,
    p_expected_version + 1,
    v_order.version_label,
    p_baseline_id,
    v_m2_request_id,
    v_proof_digest,
    'CURRENT',
    v_profile.id,
    v_note
  );

  UPDATE public.wos_production_orders
  SET workflow_status = 'READY_TO_SCHEDULE',
      version = version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_order_id
    AND organization_id = v_profile.org_id
    AND version = p_expected_version
    AND workflow_status = 'READINESS_CHECK';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_ACCEPT_CAS_CONFLICT'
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
    v_profile.org_id,
    'PRODUCTION_ORDER',
    p_order_id,
    'READINESS_CHECK',
    'READY_TO_SCHEDULE',
    v_profile.id,
    v_profile.role,
    'WOS_V1_SCHEDULING_ACCEPTED',
    v_note,
    jsonb_build_object(
      'requestId', p_request_id,
      'expectedVersion', p_expected_version,
      'newVersion', p_expected_version + 1,
      'baselineId', p_baseline_id,
      'proofSetDigest', v_proof_digest,
      'm2RequestId', v_m2_request_id
    )
  );

  v_result := jsonb_build_object(
    'status', 'APPLIED',
    'orderId', p_order_id,
    'requestId', p_request_id,
    'expectedVersion', p_expected_version,
    'version', p_expected_version + 1,
    'productionVersionLabel', v_order.version_label,
    'workflowStatus', 'READY_TO_SCHEDULE',
    'baselineId', p_baseline_id,
    'm2RequestId', v_m2_request_id,
    'proofSetDigest', v_proof_digest,
    'productionStarted', false,
    'canStart', false
  );

  INSERT INTO public.wos_v1_scheduling_receipts (
    request_id,
    organization_id,
    operation,
    order_id,
    actor_profile_id,
    payload_fingerprint,
    result_json
  ) VALUES (
    p_request_id,
    v_profile.org_id,
    'ACCEPT_FOR_SCHEDULING',
    p_order_id,
    v_profile.id,
    v_fingerprint,
    v_result
  );

  RETURN v_result;
EXCEPTION
  WHEN NO_DATA_FOUND OR TOO_MANY_ROWS THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_ACCEPT_FORBIDDEN'
      USING ERRCODE = '42501';
END;
$accept$;

REVOKE ALL ON FUNCTION public.wos_v1_accept_for_scheduling(
  uuid, integer, uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_accept_for_scheduling(
  uuid, integer, uuid, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_publish_internal(
  p_operation text,
  p_order_id uuid,
  p_expected_version integer,
  p_expected_schedule_revision integer,
  p_request_id uuid,
  p_machine_id uuid,
  p_scheduled_start timestamptz,
  p_scheduled_end timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $publish$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_acceptance public.wos_v1_scheduling_acceptances%ROWTYPE;
  v_machine public.wos_production_machines%ROWTYPE;
  v_previous public.wos_production_schedule_revisions%ROWTYPE;
  v_latest_revision public.wos_production_schedule_revisions%ROWTYPE;
  v_revision public.wos_production_schedule_revisions%ROWTYPE;
  v_assignment public.wos_production_assignments%ROWTYPE;
  v_new_assignment public.wos_production_assignments%ROWTYPE;
  v_receipt public.wos_v1_scheduling_receipts%ROWTYPE;
  v_assistants uuid[];
  v_note text := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_fingerprint text;
  v_proof_digest text;
  v_proof_verified_at timestamptz;
  v_local_start timestamp;
  v_local_end timestamp;
  v_weekday smallint;
  v_window public.wos_production_machine_windows%ROWTYPE;
  v_hours numeric;
  v_capacity_quantity integer;
  v_previous_revision integer := 0;
  v_next_revision integer;
  v_next_version integer;
  v_resource_conflict text;
  v_resource_key text;
  v_worker_count integer;
  v_resource_count integer;
  v_result jsonb;
  v_assignment_revision integer;
  v_previous_primary uuid;
  v_previous_assistants uuid[] := ARRAY[]::uuid[];
BEGIN
  IF auth.uid() IS NULL
    OR p_operation NOT IN ('PUBLISH_SCHEDULE', 'RESCHEDULE_SCHEDULE')
    OR p_order_id IS NULL
    OR p_request_id IS NULL
    OR p_machine_id IS NULL
    OR p_scheduled_start IS NULL
    OR p_scheduled_end IS NULL
    OR p_primary_worker_id IS NULL
    OR p_planned_quantity IS NULL
    OR p_planned_quantity <= 0
    OR p_expected_version IS NULL
    OR p_expected_version NOT BETWEEN 1 AND 2147483646
    OR (v_note IS NOT NULL AND length(v_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PUBLISH_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND OR v_profile.role NOT IN ('admin', 'manager', 'operator') THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PUBLISH_FORBIDDEN'
      USING ERRCODE = '42501';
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
    OR p_scheduled_start >= p_scheduled_end
    OR p_operation = 'PUBLISH_SCHEDULE'
      AND p_expected_schedule_revision IS NOT NULL
    OR p_operation = 'RESCHEDULE_SCHEDULE'
      AND (
        p_expected_schedule_revision IS NULL
        OR p_expected_schedule_revision < 1
        OR v_note IS NULL
        OR length(v_note) < 5
      )
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PUBLISH_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'operation', p_operation,
    'orderId', p_order_id,
    'expectedVersion', p_expected_version,
    'expectedScheduleRevision', p_expected_schedule_revision,
    'machineId', p_machine_id,
    'scheduledStart', p_scheduled_start,
    'scheduledEnd', p_scheduled_end,
    'primaryWorkerId', p_primary_worker_id,
    'assistantWorkerIds', to_jsonb(v_assistants),
    'plannedQuantity', p_planned_quantity,
    'note', v_note
  )::text, 'UTF8')), 'hex');

  PERFORM pg_advisory_xact_lock(
    hashtextextended(
      'wos-v1-schedule-request:' || p_request_id::text,
      0
    )
  );

  SELECT * INTO v_receipt
  FROM public.wos_v1_scheduling_receipts receipt
  WHERE receipt.request_id = p_request_id;
  IF FOUND THEN
    IF v_receipt.organization_id <> v_profile.org_id
      OR v_receipt.operation <> p_operation
      OR v_receipt.order_id <> p_order_id
      OR v_receipt.actor_profile_id <> v_profile.id
      OR v_receipt.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULING_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = 'PT409';
    END IF;
    RETURN jsonb_set(v_receipt.result_json, '{status}', '"REPLAYED"', true);
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-v1-schedule-order:' || p_order_id::text, 0)
  );

  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_profile.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_order.version <> p_expected_version
    OR (
      p_operation = 'PUBLISH_SCHEDULE'
      AND v_order.workflow_status <> 'READY_TO_SCHEDULE'
    )
    OR (
      p_operation = 'RESCHEDULE_SCHEDULE'
      AND v_order.workflow_status <> 'SCHEDULED'
    )
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_ORDER_STATE_CONFLICT'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT * INTO v_previous
  FROM public.wos_production_schedule_revisions revision
  WHERE revision.organization_id = v_profile.org_id
    AND revision.order_id = p_order_id
    AND revision.status = 'CURRENT'
  FOR UPDATE;
  IF FOUND THEN
    v_previous_revision := v_previous.revision;
  END IF;
  SELECT * INTO v_latest_revision
  FROM public.wos_production_schedule_revisions revision
  WHERE revision.organization_id = v_profile.org_id
    AND revision.order_id = p_order_id
  ORDER BY revision.revision DESC
  LIMIT 1
  FOR SHARE;
  v_next_revision := COALESCE(v_latest_revision.revision, 0) + 1;

  IF (
    p_operation = 'PUBLISH_SCHEDULE'
    AND v_previous_revision <> 0
  ) OR (
    p_operation = 'RESCHEDULE_SCHEDULE'
    AND v_previous_revision <> p_expected_schedule_revision
  ) THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_REVISION_CONFLICT'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT * INTO v_acceptance
  FROM public.wos_v1_scheduling_acceptances acceptance
  WHERE acceptance.organization_id = v_profile.org_id
    AND acceptance.order_id = p_order_id
    AND acceptance.status = 'CURRENT'
    AND acceptance.production_version_label = v_order.version_label
  FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_ACCEPTANCE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT proof_digest, last_verified_at
  INTO v_proof_digest, v_proof_verified_at
  FROM public.wos_v1_m2_checked_proof_set(
    p_order_id,
    v_profile.org_id,
    v_acceptance.baseline_id,
    v_order.version_label
  );
  IF v_proof_digest IS NULL
    OR v_proof_digest IS DISTINCT FROM v_acceptance.proof_set_digest
    OR v_proof_verified_at IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_ACCEPTANCE_PROOF_STALE'
      USING ERRCODE = 'PT409';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.wos_blockers blocker
    WHERE blocker.organization_id = v_profile.org_id
      AND blocker.entity_type = 'PRODUCTION_ORDER'
      AND blocker.entity_id = p_order_id
      AND blocker.status <> 'RESOLVED'
  ) THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_OPEN_BLOCKERS_REMAIN'
      USING ERRCODE = 'PT409';
  END IF;

  IF p_planned_quantity <> v_order.requested_quantity THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_WHOLE_ORDER_QUANTITY_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  IF p_operation = 'PUBLISH_SCHEDULE'
    AND p_scheduled_start <= clock_timestamp()
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PAST_START_DENIED'
      USING ERRCODE = 'PT409';
  END IF;
  IF p_scheduled_start <= clock_timestamp() THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_NEW_START_MUST_BE_FUTURE'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT * INTO v_machine
  FROM public.wos_production_machines machine
  WHERE machine.id = p_machine_id
    AND machine.organization_id = v_profile.org_id
  FOR SHARE;
  IF NOT FOUND OR v_machine.is_active IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  v_local_start := p_scheduled_start AT TIME ZONE 'Asia/Shanghai';
  v_local_end := p_scheduled_end AT TIME ZONE 'Asia/Shanghai';
  IF v_local_start::date <> v_local_end::date THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_SINGLE_WORK_WINDOW_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  v_weekday := extract(isodow FROM v_local_start)::smallint;
  SELECT * INTO v_window
  FROM public.wos_production_machine_windows schedule_window
  WHERE schedule_window.organization_id = v_profile.org_id
    AND schedule_window.machine_id = v_machine.id
    AND schedule_window.weekday = v_weekday
    AND schedule_window.local_start_time <= v_local_start::time
    AND schedule_window.local_end_time >= v_local_end::time
  ORDER BY schedule_window.local_start_time DESC
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_OUTSIDE_WORK_WINDOW'
      USING ERRCODE = 'PT409';
  END IF;

  v_hours := round(
    extract(epoch FROM (p_scheduled_end - p_scheduled_start))::numeric
      / 3600,
    2
  );
  v_capacity_quantity := floor(
    extract(epoch FROM (p_scheduled_end - p_scheduled_start))::numeric
      / 3600
      * v_machine.capacity_per_hour
  )::integer;
  IF v_hours <= 0 OR v_capacity_quantity < p_planned_quantity THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_CAPACITY_EXCEEDED'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT count(*) INTO v_worker_count
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.is_active = true
    AND (
      worker.id = p_primary_worker_id
      OR worker.id = ANY(v_assistants)
    );
  IF v_worker_count <> cardinality(v_assistants) + 1 THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_WORKER_NOT_ACTIVE_OR_CROSS_ORG'
      USING ERRCODE = 'PT409';
  END IF;

  PERFORM 1
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.id = ANY(ARRAY[p_primary_worker_id] || v_assistants)
  ORDER BY worker.id
  FOR SHARE;

  IF v_previous.id IS NOT NULL THEN
    UPDATE public.wos_production_schedule_resources resource
    SET status = 'RELEASED',
        released_at = clock_timestamp()
    WHERE resource.organization_id = v_profile.org_id
      AND resource.schedule_revision_id = v_previous.id
      AND resource.status = 'ACTIVE';
  END IF;

  FOR v_resource_key IN
    SELECT DISTINCT key
    FROM (
      SELECT format(
        'wos-v1-schedule-resource:%s:MACHINE:%s',
        v_profile.org_id,
        p_machine_id
      ) AS key
      UNION ALL
      SELECT format(
        'wos-v1-schedule-resource:%s:WORKER:%s',
        v_profile.org_id,
        worker_id
      )
      FROM unnest(ARRAY[p_primary_worker_id] || v_assistants) worker_id
    ) keys
    ORDER BY key
  LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended(v_resource_key, 0));
  END LOOP;

  SELECT resource.resource_type
  INTO v_resource_conflict
  FROM public.wos_production_schedule_resources resource
  JOIN public.wos_production_orders other_order
    ON other_order.id = resource.order_id
  WHERE resource.organization_id = v_profile.org_id
    AND resource.status = 'ACTIVE'
    AND resource.order_id <> p_order_id
    AND resource.active_from < p_scheduled_end
    AND resource.active_to > p_scheduled_start
    AND (
      (
        resource.resource_type = 'MACHINE'
        AND resource.resource_id = p_machine_id
      )
      OR (
        resource.resource_type = 'WORKER'
        AND resource.resource_id = ANY(
          ARRAY[p_primary_worker_id] || v_assistants
        )
      )
    )
  ORDER BY resource.resource_type, resource.resource_id
  LIMIT 1;
  IF FOUND THEN
    IF v_resource_conflict = 'MACHINE' THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_TIME_CONFLICT'
        USING ERRCODE = 'PT409';
    ELSE
      RAISE EXCEPTION 'WOS_V1_SCHEDULE_WORKER_TIME_CONFLICT'
        USING ERRCODE = 'PT409';
    END IF;
  END IF;

  v_next_version := p_expected_version + 1;

  IF v_previous.id IS NOT NULL THEN
    UPDATE public.wos_production_schedule_revisions
    SET status = 'SUPERSEDED',
        superseded_at = clock_timestamp()
    WHERE id = v_previous.id
      AND status = 'CURRENT';
  END IF;

  INSERT INTO public.wos_production_schedule_revisions (
    organization_id,
    order_id,
    source_order_version,
    order_version,
    production_version_label,
    revision,
    status,
    machine_id,
    machine_name_snapshot,
    machine_code_snapshot,
    scheduled_start,
    scheduled_end,
    timezone,
    shift_code,
    primary_worker_id,
    primary_worker_name_snapshot,
    primary_worker_code_snapshot,
    primary_worker_role_snapshot,
    assistant_worker_ids,
    planned_quantity,
    estimated_hours,
    capacity_per_hour_snapshot,
    capacity_quantity,
    capacity_source,
    proof_set_digest,
    baseline_id,
    acceptance_request_id,
    request_id,
    previous_revision_id,
    created_by_profile_id,
    note
  )
  SELECT
    v_profile.org_id,
    p_order_id,
    p_expected_version,
    v_next_version,
    v_order.version_label,
    v_next_revision,
    'CURRENT',
    v_machine.id,
    v_machine.machine_name,
    v_machine.machine_code,
    p_scheduled_start,
    p_scheduled_end,
    'Asia/Shanghai',
    to_char(v_local_start, 'YYYY-MM-DD')
      || ' '
      || to_char(v_window.local_start_time, 'HH24:MI')
      || '-'
      || to_char(v_window.local_end_time, 'HH24:MI'),
    worker.id,
    worker.employee_name,
    worker.employee_code,
    worker.worker_role,
    v_assistants,
    p_planned_quantity,
    v_hours,
    v_machine.capacity_per_hour,
    v_capacity_quantity,
    v_machine.capacity_source,
    v_proof_digest,
    v_acceptance.baseline_id,
    v_acceptance.request_id,
    p_request_id,
    v_latest_revision.id,
    v_profile.id,
    v_note
  FROM public.wos_workshop_workers worker
  WHERE worker.id = p_primary_worker_id
    AND worker.organization_id = v_profile.org_id
    AND worker.is_active = true
  RETURNING * INTO v_revision;

  IF v_revision.id IS NULL THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_WORKER_NOT_ACTIVE_OR_CROSS_ORG'
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_production_schedule_workers (
    organization_id,
    schedule_revision_id,
    worker_id,
    worker_name_snapshot,
    worker_code_snapshot,
    worker_role_snapshot,
    assignment_role
  )
  SELECT
    v_profile.org_id,
    v_revision.id,
    worker.id,
    worker.employee_name,
    worker.employee_code,
    worker.worker_role,
    CASE
      WHEN worker.id = p_primary_worker_id THEN 'PRIMARY'
      ELSE 'ASSISTANT'
    END
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.is_active = true
    AND worker.id = ANY(ARRAY[p_primary_worker_id] || v_assistants);

  INSERT INTO public.wos_production_schedule_resources (
    organization_id,
    order_id,
    schedule_revision_id,
    resource_type,
    resource_id,
    active_from,
    active_to,
    status
  )
  SELECT
    v_profile.org_id,
    p_order_id,
    v_revision.id,
    'MACHINE',
    v_machine.id,
    p_scheduled_start,
    p_scheduled_end,
    'ACTIVE'
  UNION ALL
  SELECT
    v_profile.org_id,
    p_order_id,
    v_revision.id,
    'WORKER',
    worker_id,
    p_scheduled_start,
    p_scheduled_end,
    'ACTIVE'
  FROM unnest(ARRAY[p_primary_worker_id] || v_assistants) worker_id;

  SELECT * INTO v_assignment
  FROM public.wos_production_assignments assignment
  WHERE assignment.organization_id = v_profile.org_id
    AND assignment.order_id = p_order_id
    AND assignment.status = 'ACTIVE'
  FOR UPDATE;

  IF NOT FOUND
    OR v_assignment.version_label <> v_order.version_label
    OR v_assignment.primary_worker_id <> p_primary_worker_id
    OR v_assignment.assistant_worker_ids <> v_assistants
  THEN
    IF FOUND THEN
      v_previous_primary := v_assignment.primary_worker_id;
      v_previous_assistants := v_assignment.assistant_worker_ids;
      v_assignment_revision := CASE
        WHEN v_assignment.version_label = v_order.version_label
          THEN v_assignment.assignment_revision + 1
        ELSE 1
      END;
      UPDATE public.wos_production_assignments
      SET status = 'SUPERSEDED',
          updated_at = clock_timestamp()
      WHERE id = v_assignment.id;
    ELSE
      v_assignment_revision := 1;
    END IF;

    INSERT INTO public.wos_production_assignments (
      organization_id,
      order_id,
      order_version,
      version_label,
      primary_worker_id,
      assistant_worker_ids,
      assignment_revision,
      status,
      assigned_by_profile_id,
      change_reason,
      request_id
    ) VALUES (
      v_profile.org_id,
      p_order_id,
      v_next_version,
      v_order.version_label,
      p_primary_worker_id,
      v_assistants,
      v_assignment_revision,
      'ACTIVE',
      v_profile.id,
      v_note,
      p_request_id
    )
    RETURNING * INTO v_new_assignment;

    INSERT INTO public.wos_production_assignment_history (
      organization_id,
      order_id,
      assignment_id,
      order_version,
      version_label,
      previous_primary_worker_id,
      new_primary_worker_id,
      previous_assistant_worker_ids,
      new_assistant_worker_ids,
      actor_profile_id,
      change_reason,
      request_id,
      result_json,
      request_fingerprint
    ) VALUES (
      v_profile.org_id,
      p_order_id,
      v_new_assignment.id,
      v_next_version,
      v_order.version_label,
      v_previous_primary,
      p_primary_worker_id,
      v_previous_assistants,
      v_assistants,
      v_profile.id,
      v_note,
      p_request_id,
      jsonb_build_object(
        'status', 'SAVED',
        'assignmentId', v_new_assignment.id,
        'orderId', p_order_id,
        'orderVersion', v_next_version,
        'versionLabel', v_order.version_label,
        'assignmentRevision', v_assignment_revision,
        'productionStarted', false,
        'canStart', false
      ),
      v_fingerprint
    );
  END IF;

  UPDATE public.wos_production_orders
  SET workflow_status = 'SCHEDULED',
      version = v_next_version,
      updated_at = clock_timestamp()
  WHERE id = p_order_id
    AND organization_id = v_profile.org_id
    AND version = p_expected_version
    AND workflow_status = CASE
      WHEN p_operation = 'PUBLISH_SCHEDULE' THEN 'READY_TO_SCHEDULE'
      ELSE 'SCHEDULED'
    END;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_ORDER_CAS_CONFLICT'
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
    v_profile.org_id,
    'PRODUCTION_ORDER',
    p_order_id,
    v_order.workflow_status,
    'SCHEDULED',
    v_profile.id,
    v_profile.role,
    CASE
      WHEN p_operation = 'PUBLISH_SCHEDULE'
        THEN 'WOS_V1_SCHEDULE_PUBLISHED'
      ELSE 'WOS_V1_SCHEDULE_RESCHEDULED'
    END,
    v_note,
    jsonb_build_object(
      'requestId', p_request_id,
      'expectedVersion', p_expected_version,
      'newVersion', v_next_version,
      'scheduleRevision', v_revision.revision,
      'previousScheduleRevision', NULLIF(v_previous_revision, 0),
      'machineId', p_machine_id,
      'scheduledStart', p_scheduled_start,
      'scheduledEnd', p_scheduled_end,
      'primaryWorkerId', p_primary_worker_id,
      'productionStarted', false
    )
  );

  v_result := jsonb_build_object(
    'status', 'APPLIED',
    'orderId', p_order_id,
    'requestId', p_request_id,
    'expectedVersion', p_expected_version,
    'version', v_next_version,
    'productionVersionLabel', v_order.version_label,
    'workflowStatus', 'SCHEDULED',
    'scheduleRevision', v_revision.revision,
    'previousScheduleRevision', NULLIF(v_previous_revision, 0),
    'schedule', public.wos_v1_schedule_revision_json(v_revision.id),
    'productionStarted', false,
    'canStart', false
  );

  INSERT INTO public.wos_v1_scheduling_receipts (
    request_id,
    organization_id,
    operation,
    order_id,
    actor_profile_id,
    payload_fingerprint,
    result_json
  ) VALUES (
    p_request_id,
    v_profile.org_id,
    p_operation,
    p_order_id,
    v_profile.id,
    v_fingerprint,
    v_result
  );

  RETURN v_result;
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_CONCURRENT_CONFLICT'
      USING ERRCODE = 'PT409';
END;
$publish$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_publish_internal(
  text, uuid, integer, integer, uuid, uuid, timestamptz, timestamptz,
  uuid, uuid[], integer, text
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_publish_schedule_revision(
  p_order_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_machine_id uuid,
  p_scheduled_start timestamptz,
  p_scheduled_end timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer,
  p_note text DEFAULT NULL
) RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $publish_wrapper$
  SELECT public.wos_v1_schedule_publish_internal(
    'PUBLISH_SCHEDULE',
    p_order_id,
    p_expected_version,
    NULL,
    p_request_id,
    p_machine_id,
    p_scheduled_start,
    p_scheduled_end,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_planned_quantity,
    p_note
  );
$publish_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_publish_schedule_revision(
  uuid, integer, uuid, uuid, timestamptz, timestamptz, uuid, uuid[],
  integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_publish_schedule_revision(
  uuid, integer, uuid, uuid, timestamptz, timestamptz, uuid, uuid[],
  integer, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_reschedule_schedule_revision(
  p_order_id uuid,
  p_expected_version integer,
  p_expected_schedule_revision integer,
  p_request_id uuid,
  p_machine_id uuid,
  p_scheduled_start timestamptz,
  p_scheduled_end timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer,
  p_note text
) RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $reschedule_wrapper$
  SELECT public.wos_v1_schedule_publish_internal(
    'RESCHEDULE_SCHEDULE',
    p_order_id,
    p_expected_version,
    p_expected_schedule_revision,
    p_request_id,
    p_machine_id,
    p_scheduled_start,
    p_scheduled_end,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_planned_quantity,
    p_note
  );
$reschedule_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_reschedule_schedule_revision(
  uuid, integer, integer, uuid, uuid, timestamptz, timestamptz, uuid,
  uuid[], integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_reschedule_schedule_revision(
  uuid, integer, integer, uuid, uuid, timestamptz, timestamptz, uuid,
  uuid[], integer, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_order_get(
  p_order_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $schedule_get$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_acceptance public.wos_v1_scheduling_acceptances%ROWTYPE;
  v_schedule public.wos_production_schedule_revisions%ROWTYPE;
  v_history jsonb;
  v_blockers jsonb := '[]'::jsonb;
  v_assignment jsonb := '[]'::jsonb;
BEGIN
  IF auth.uid() IS NULL OR p_order_id IS NULL THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_UNAUTHENTICATED'
      USING ERRCODE = '42501';
  END IF;

  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND
    OR v_profile.role NOT IN ('admin', 'manager', 'sales', 'operator')
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_READ_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_profile.org_id;
  IF NOT FOUND OR (
    v_profile.role = 'sales'
    AND v_profile.id NOT IN (
      v_order.created_by_profile_id,
      v_order.sales_owner_profile_id
    )
  ) THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_ORDER_NOT_FOUND'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_acceptance
  FROM public.wos_v1_scheduling_acceptances acceptance
  WHERE acceptance.organization_id = v_profile.org_id
    AND acceptance.order_id = p_order_id
    AND acceptance.status = 'CURRENT';

  SELECT * INTO v_schedule
  FROM public.wos_production_schedule_revisions revision
  WHERE revision.organization_id = v_profile.org_id
    AND revision.order_id = p_order_id
    AND revision.status = 'CURRENT';

  SELECT COALESCE(
    jsonb_agg(
      public.wos_v1_schedule_revision_json(revision.id)
      ORDER BY revision.revision DESC
    ),
    '[]'::jsonb
  )
  INTO v_history
  FROM (
    SELECT schedule.*
    FROM public.wos_production_schedule_revisions schedule
    WHERE schedule.organization_id = v_profile.org_id
      AND schedule.order_id = p_order_id
    ORDER BY schedule.revision DESC
    LIMIT 50
  ) revision;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'id', assignment.id,
      'orderVersion', assignment.order_version,
      'versionLabel', assignment.version_label,
      'assignmentRevision', assignment.assignment_revision,
      'primaryWorkerId', assignment.primary_worker_id,
      'assistantWorkerIds', assignment.assistant_worker_ids,
      'status', assignment.status
    )
    ORDER BY assignment.assignment_revision DESC
  ), '[]'::jsonb)
  INTO v_assignment
  FROM public.wos_production_assignments assignment
  WHERE assignment.organization_id = v_profile.org_id
    AND assignment.order_id = p_order_id
    AND assignment.status = 'ACTIVE'
    AND assignment.version_label = v_order.version_label;

  IF NOT EXISTS (
    SELECT 1
    FROM public.wos_production_machines machine
    WHERE machine.organization_id = v_profile.org_id
      AND machine.is_active = true
  ) THEN
    v_blockers := v_blockers || jsonb_build_array(jsonb_build_object(
      'code', 'NO_ACTIVE_MACHINE_CONFIGURED',
      'label', '尚未配置可用机台与工作时间'
    ));
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.wos_workshop_workers worker
    WHERE worker.organization_id = v_profile.org_id
      AND worker.is_active = true
  ) THEN
    v_blockers := v_blockers || jsonb_build_array(jsonb_build_object(
      'code', 'NO_ACTIVE_WORKER_ROSTER',
      'label', '尚未配置在职车间人员'
    ));
  END IF;

  IF v_order.workflow_status IN ('READY_TO_SCHEDULE', 'SCHEDULED')
    AND v_acceptance.id IS NULL
  THEN
    v_blockers := v_blockers || jsonb_build_array(jsonb_build_object(
      'code', 'SCHEDULING_ACCEPTANCE_REQUIRED',
      'label', '当前排产受理回执缺失或已失效'
    ));
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.wos_blockers blocker
    WHERE blocker.organization_id = v_profile.org_id
      AND blocker.entity_type = 'PRODUCTION_ORDER'
      AND blocker.entity_id = p_order_id
      AND blocker.status <> 'RESOLVED'
  ) THEN
    v_blockers := v_blockers || jsonb_build_array(jsonb_build_object(
      'code', 'OPEN_BUSINESS_BLOCKERS',
      'label', '当前订单仍有未解除的业务阻断'
    ));
  END IF;

  RETURN jsonb_build_object(
    'status', 'OK',
    'order', jsonb_build_object(
      'id', v_order.id,
      'orderNumber', v_order.order_number,
      'customerName', v_order.customer_name_snapshot,
      'productName', v_order.product_name,
      'requestedQuantity', v_order.requested_quantity,
      'currentBatchQuantity', v_order.current_batch_quantity,
      'workflowStatus', v_order.workflow_status,
      'version', v_order.version,
      'versionLabel', v_order.version_label,
      'plannedShipDate', v_order.planned_ship_date,
      'priority', v_order.priority,
      'isUrgent', v_order.is_urgent
    ),
    'acceptance', CASE
      WHEN v_acceptance.id IS NULL THEN NULL
      ELSE jsonb_build_object(
        'id', v_acceptance.id,
        'requestId', v_acceptance.request_id,
        'acceptedOrderVersion', v_acceptance.accepted_order_version,
        'resultOrderVersion', v_acceptance.result_order_version,
        'productionVersionLabel', v_acceptance.production_version_label,
        'baselineId', v_acceptance.baseline_id,
        'm2RequestId', v_acceptance.m2_request_id,
        'proofSetDigest', v_acceptance.proof_set_digest,
        'actorProfileId', v_acceptance.actor_profile_id,
        'note', v_acceptance.note,
        'createdAt', v_acceptance.created_at
      )
    END,
    'currentSchedule', CASE
      WHEN v_schedule.id IS NULL THEN NULL
      ELSE public.wos_v1_schedule_revision_json(v_schedule.id)
    END,
    'history', v_history,
    'assignment', v_assignment,
    'blockers', v_blockers,
    'capabilities', jsonb_build_object(
      'canAccept', v_profile.role IN ('admin', 'manager')
        AND v_order.workflow_status = 'READINESS_CHECK',
      'canPublish', v_profile.role IN ('admin', 'manager', 'operator')
        AND v_order.workflow_status = 'READY_TO_SCHEDULE',
      'canReschedule', v_profile.role IN ('admin', 'manager', 'operator')
        AND v_order.workflow_status = 'SCHEDULED',
      'canStart', false,
      'productionStarted', false
    )
  );
END;
$schedule_get$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_order_get(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_schedule_order_get(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_board()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $schedule_board$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_items jsonb;
  v_pending integer;
  v_scheduled integer;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_UNAUTHENTICATED'
      USING ERRCODE = '42501';
  END IF;

  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND
    OR v_profile.role NOT IN ('admin', 'manager', 'sales', 'operator')
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_READ_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;

  WITH scoped AS (
    SELECT production_order.*
    FROM public.wos_production_orders production_order
    WHERE production_order.organization_id = v_profile.org_id
      AND production_order.workflow_status IN (
        'READY_TO_SCHEDULE',
        'SCHEDULED'
      )
      AND (
        v_profile.role <> 'sales'
        OR production_order.created_by_profile_id = v_profile.id
        OR production_order.sales_owner_profile_id = v_profile.id
      )
  ),
  joined AS (
    SELECT
      scoped.*,
      revision.id AS schedule_id,
      revision.revision AS schedule_revision,
      revision.machine_name_snapshot,
      revision.scheduled_start,
      revision.scheduled_end,
      revision.shift_code,
      revision.primary_worker_name_snapshot,
      revision.primary_worker_role_snapshot,
      revision.assistant_worker_ids
    FROM scoped
    LEFT JOIN public.wos_production_schedule_revisions revision
      ON revision.organization_id = scoped.organization_id
      AND revision.order_id = scoped.id
      AND revision.status = 'CURRENT'
  )
  SELECT
    COALESCE(
      jsonb_agg(
        jsonb_build_object(
          'id', joined.id,
          'orderNumber', joined.order_number,
          'customerName', joined.customer_name_snapshot,
          'productName', joined.product_name,
          'requestedQuantity', joined.requested_quantity,
          'currentBatchQuantity', joined.current_batch_quantity,
          'workflowStatus', joined.workflow_status,
          'version', joined.version,
          'versionLabel', joined.version_label,
          'plannedShipDate', joined.planned_ship_date,
          'priority', joined.priority,
          'isUrgent', joined.is_urgent,
          'updatedAt', joined.updated_at,
          'schedule', CASE
            WHEN joined.schedule_id IS NULL THEN NULL
            ELSE jsonb_build_object(
              'id', joined.schedule_id,
              'revision', joined.schedule_revision,
              'machineName', joined.machine_name_snapshot,
              'scheduledStart', joined.scheduled_start,
              'scheduledEnd', joined.scheduled_end,
              'shiftCode', joined.shift_code,
              'primaryWorkerName', joined.primary_worker_name_snapshot,
              'primaryWorkerRole', joined.primary_worker_role_snapshot,
              'assistantWorkerIds', joined.assistant_worker_ids
            )
          END
        )
        ORDER BY
          CASE joined.workflow_status
            WHEN 'READY_TO_SCHEDULE' THEN 1
            ELSE 2
          END,
          joined.scheduled_start NULLS LAST,
          joined.updated_at DESC,
          joined.id DESC
      ),
      '[]'::jsonb
    ),
    count(*) FILTER (
      WHERE joined.workflow_status = 'READY_TO_SCHEDULE'
    )::integer,
    count(*) FILTER (
      WHERE joined.workflow_status = 'SCHEDULED'
    )::integer
  INTO v_items, v_pending, v_scheduled
  FROM joined;

  RETURN jsonb_build_object(
    'status', 'OK',
    'items', v_items,
    'counts', jsonb_build_object(
      'READY_TO_SCHEDULE', v_pending,
      'SCHEDULED', v_scheduled
    ),
    'timezone', 'Asia/Shanghai',
    'capabilities', jsonb_build_object(
      'canManageMachines', v_profile.role IN ('admin', 'manager'),
      'canPublish', v_profile.role IN ('admin', 'manager', 'operator'),
      'canStart', false,
      'productionStarted', false
    )
  );
END;
$schedule_board$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_board()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_schedule_board()
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_summaries(
  p_order_ids uuid[]
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $schedule_summaries$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_result jsonb;
BEGIN
  IF auth.uid() IS NULL
    OR p_order_ids IS NULL
    OR cardinality(p_order_ids) = 0
    OR cardinality(p_order_ids) > 100
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND
    OR v_profile.role NOT IN ('admin', 'manager', 'sales', 'operator')
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_READ_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;

  WITH requested AS (
    SELECT DISTINCT unnest(p_order_ids) AS order_id
  ),
  scoped AS (
    SELECT production_order.id
    FROM public.wos_production_orders production_order
    JOIN requested ON requested.order_id = production_order.id
    WHERE production_order.organization_id = v_profile.org_id
      AND (
        v_profile.role <> 'sales'
        OR production_order.created_by_profile_id = v_profile.id
        OR production_order.sales_owner_profile_id = v_profile.id
      )
  )
  SELECT COALESCE(
    jsonb_object_agg(
      revision.order_id::text,
      jsonb_build_object(
        'scheduleId', revision.id,
        'revision', revision.revision,
        'machineName', revision.machine_name_snapshot,
        'scheduledStart', revision.scheduled_start,
        'scheduledEnd', revision.scheduled_end,
        'shiftCode', revision.shift_code,
        'primaryWorkerId', revision.primary_worker_id,
        'primaryWorkerName', revision.primary_worker_name_snapshot,
        'primaryWorkerRole', revision.primary_worker_role_snapshot,
        'plannedQuantity', revision.planned_quantity,
        'current', revision.status = 'CURRENT'
      )
    ),
    '{}'::jsonb
  )
  INTO v_result
  FROM public.wos_production_schedule_revisions revision
  JOIN scoped ON scoped.id = revision.order_id
  WHERE revision.organization_id = v_profile.org_id
    AND revision.status = 'CURRENT';

  RETURN v_result;
END;
$schedule_summaries$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_summaries(uuid[])
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_schedule_summaries(uuid[])
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_invalidate_current_schedule(
  p_order_id uuid,
  p_organization_id uuid,
  p_actor_profile_id uuid,
  p_reason text
) RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $invalidate_schedule$
DECLARE
  v_revision public.wos_production_schedule_revisions%ROWTYPE;
BEGIN
  SELECT * INTO v_revision
  FROM public.wos_production_schedule_revisions revision
  WHERE revision.organization_id = p_organization_id
    AND revision.order_id = p_order_id
    AND revision.status = 'CURRENT'
  FOR UPDATE;

  IF NOT FOUND THEN
    UPDATE public.wos_v1_scheduling_acceptances acceptance
    SET status = 'CANCELLED',
        cancelled_at = clock_timestamp(),
        note = COALESCE(acceptance.note || E'\n', '') || p_reason
    WHERE acceptance.organization_id = p_organization_id
      AND acceptance.order_id = p_order_id
      AND acceptance.status = 'CURRENT';
    RETURN NULL;
  END IF;

  UPDATE public.wos_production_schedule_resources resource
  SET status = 'RELEASED',
      released_at = clock_timestamp()
  WHERE resource.organization_id = p_organization_id
    AND resource.schedule_revision_id = v_revision.id
    AND resource.status = 'ACTIVE';

  UPDATE public.wos_production_schedule_revisions
  SET status = 'CANCELLED',
      cancelled_at = clock_timestamp(),
      cancel_reason = left(p_reason, 500)
  WHERE id = v_revision.id
    AND status = 'CURRENT';

  UPDATE public.wos_v1_scheduling_acceptances acceptance
  SET status = 'CANCELLED',
      cancelled_at = clock_timestamp(),
      note = COALESCE(acceptance.note || E'\n', '') || left(p_reason, 500)
  WHERE acceptance.organization_id = p_organization_id
    AND acceptance.order_id = p_order_id
    AND acceptance.status = 'CURRENT';

  RETURN v_revision.id;
END;
$invalidate_schedule$;

REVOKE ALL ON FUNCTION public.wos_v1_invalidate_current_schedule(
  uuid, uuid, uuid, text
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_m2_invalidate_signoff(
 p_order_id uuid,
 p_org_id uuid,
 p_image_id uuid
) RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $invalidate$
DECLARE
 v_order public.wos_production_orders%ROWTYPE;
 v_actor public.profiles%ROWTYPE;
 v_actor_user_id uuid;
 v_cancelled_schedule_id uuid;
BEGIN
 PERFORM pg_catalog.pg_advisory_xact_lock(
   pg_catalog.hashtextextended('wos-v1-m2:' || p_order_id::text, 0)
 );
 SELECT * INTO v_order
 FROM public.wos_production_orders
 WHERE id = p_order_id
   AND organization_id = p_org_id
 FOR UPDATE;
 IF NOT FOUND THEN
   RETURN false;
 END IF;

 v_actor_user_id := COALESCE(
   auth.uid(),
   NULLIF(pg_catalog.current_setting('wos.v1.actor_user_id', true), '')::uuid
 );
 SELECT * INTO v_actor
 FROM public.profiles
 WHERE user_id = v_actor_user_id
   AND is_active = true
 LIMIT 1;
 IF NOT FOUND THEN
   RAISE EXCEPTION 'M2_EVIDENCE_CHANGE_ACTOR_REQUIRED'
     USING ERRCODE = '42501';
 END IF;

 v_cancelled_schedule_id := public.wos_v1_invalidate_current_schedule(
   p_order_id,
   p_org_id,
   v_actor.id,
   'Current-version image or Proof evidence changed after scheduling.'
 );

 IF NOT EXISTS (
   SELECT 1
   FROM public.wos_visual_baselines baseline
   WHERE baseline.organization_id = p_org_id
     AND baseline.entity_type = 'PRODUCTION_ORDER'
     AND baseline.entity_id = p_order_id
     AND baseline.version_label = v_order.version_label
     AND baseline.status = 'CURRENT'
     AND baseline.superseded_at IS NULL
     AND (
       baseline.office_proof_set_digest IS NOT NULL
       OR baseline.workshop_proof_set_digest IS NOT NULL
     )
 ) AND v_cancelled_schedule_id IS NULL THEN
   RETURN false;
 END IF;

 UPDATE public.wos_visual_baselines
 SET confirmed_by_office_profile_id = NULL,
     office_confirmed_at = NULL,
     office_proof_set_digest = NULL,
     office_post_order_version = NULL,
     confirmed_by_workshop_profile_id = NULL,
     workshop_confirmed_at = NULL,
     workshop_proof_set_digest = NULL,
     workshop_post_order_version = NULL
 WHERE organization_id = p_org_id
   AND entity_type = 'PRODUCTION_ORDER'
   AND entity_id = p_order_id
   AND version_label = v_order.version_label
   AND status = 'CURRENT'
   AND superseded_at IS NULL;

 UPDATE public.wos_resource_readiness
 SET status = CASE resource_type
       WHEN 'FILM' THEN 'ARRIVED'
       WHEN 'SIGNED_SAMPLE' THEN 'PHYSICAL_SAMPLE_RECEIVED'
       ELSE status
     END,
     confirmed_by_profile_id = NULL,
     confirmed_at = NULL,
     updated_at = pg_catalog.now()
 WHERE organization_id = p_org_id
   AND entity_type = 'PRODUCTION_ORDER'
   AND entity_id = p_order_id
   AND version_label = v_order.version_label
   AND resource_type IN ('FILM', 'SIGNED_SAMPLE');

 IF v_order.workflow_status IN (
   'READINESS_CHECK',
   'READY_TO_SCHEDULE',
   'SCHEDULED',
   'READY_TO_START'
 ) THEN
   UPDATE public.wos_production_orders
   SET workflow_status = 'WAITING_MATERIAL',
       version = version + 1,
       updated_at = pg_catalog.now()
   WHERE id = v_order.id
     AND organization_id = v_order.organization_id
     AND version = v_order.version
     AND workflow_status IN (
       'READINESS_CHECK',
       'READY_TO_SCHEDULE',
       'SCHEDULED',
       'READY_TO_START'
     );
   IF FOUND THEN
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
       v_order.organization_id,
       'PRODUCTION_ORDER',
       v_order.id,
       v_order.workflow_status,
       'WAITING_MATERIAL',
       v_actor.id,
       v_actor.role,
       'WOS_V1_M2_EVIDENCE_INVALIDATED',
       'Current-version image or Proof evidence changed after signoff.',
       pg_catalog.jsonb_build_object(
         'expectedVersion', v_order.version,
         'newVersion', v_order.version + 1,
         'imageId', p_image_id,
         'cancelledScheduleId', v_cancelled_schedule_id,
         'action', 'EVIDENCE_INVALIDATED'
       )
     );
   END IF;
 END IF;
 RETURN true;
END;
$invalidate$;

REVOKE ALL ON FUNCTION public.wos_v1_m2_invalidate_signoff(uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_block_unscheduled_start_release()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $block_start$
BEGIN
  IF OLD.workflow_status = 'READINESS_CHECK'
    AND NEW.workflow_status = 'READY_TO_START'
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_ACCEPTANCE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;
  RETURN NEW;
END;
$block_start$;

REVOKE ALL ON FUNCTION public.wos_v1_block_unscheduled_start_release()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS wos_v1_block_unscheduled_start_release
  ON public.wos_production_orders;
CREATE TRIGGER wos_v1_block_unscheduled_start_release
BEFORE UPDATE OF workflow_status
ON public.wos_production_orders
FOR EACH ROW
EXECUTE FUNCTION public.wos_v1_block_unscheduled_start_release();

CREATE OR REPLACE FUNCTION public.wos_v1_workshop_assignment_get(
  p_order_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $get_assignment$
DECLARE
  v_user_id uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_active public.wos_production_assignments%ROWTYPE;
  v_current jsonb;
  v_stale jsonb;
  v_history jsonb := '[]'::jsonb;
  v_workers jsonb := '[]'::jsonb;
  v_status text;
  v_can_edit boolean := false;
  v_can_manage boolean := false;
BEGIN
  IF v_user_id IS NULL OR p_order_id IS NULL THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_UNAUTHENTICATED' USING ERRCODE = '42501';
  END IF;
  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = v_user_id
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND OR v_profile.role NOT IN ('operator', 'admin', 'manager', 'sales') THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_READ_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  SELECT production_order.* INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_profile.org_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_ORDER_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  IF v_profile.role = 'sales'
    AND v_profile.id NOT IN (
      v_order.created_by_profile_id,
      v_order.sales_owner_profile_id
    )
  THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_ORDER_SCOPE_DENIED' USING ERRCODE = '42501';
  END IF;

  SELECT assignment.* INTO v_active
  FROM public.wos_production_assignments assignment
  WHERE assignment.organization_id = v_profile.org_id
    AND assignment.order_id = v_order.id
    AND assignment.status = 'ACTIVE'
  FOR SHARE;

  IF FOUND THEN
    IF v_active.version_label = v_order.version_label THEN
      v_status := 'CURRENT';
      v_current := jsonb_build_object(
        'id', v_active.id,
        'orderVersion', v_active.order_version,
        'versionLabel', v_active.version_label,
        'primaryWorker', public.wos_v1_workshop_worker_json(v_active.primary_worker_id),
        'assistantWorkers', public.wos_v1_workshop_worker_array(v_active.assistant_worker_ids),
        'assignmentRevision', v_active.assignment_revision,
        'assignedAt', v_active.assigned_at,
        'assignedByProfileId', v_active.assigned_by_profile_id,
        'assignedByProfile',
          public.wos_v1_workshop_profile_json(v_active.assigned_by_profile_id),
        'changeReason', v_active.change_reason
      );
    ELSE
      v_status := 'REASSIGNMENT_REQUIRED';
      v_stale := jsonb_build_object(
        'id', v_active.id,
        'orderVersion', v_active.order_version,
        'versionLabel', v_active.version_label,
        'primaryWorker', public.wos_v1_workshop_worker_json(v_active.primary_worker_id),
        'assistantWorkers', public.wos_v1_workshop_worker_array(v_active.assistant_worker_ids),
        'assignmentRevision', v_active.assignment_revision,
        'assignedAt', v_active.assigned_at,
        'assignedByProfileId', v_active.assigned_by_profile_id,
        'assignedByProfile',
          public.wos_v1_workshop_profile_json(v_active.assigned_by_profile_id),
        'changeReason', v_active.change_reason
      );
    END IF;
  ELSE
    v_status := 'UNASSIGNED';
  END IF;

  v_can_manage := v_profile.role IN ('operator', 'admin', 'manager');
  v_can_edit := v_can_manage
    AND v_order.workflow_status IN (
      'WORKSHOP_REVIEW',
      'WAITING_MATERIAL',
      'READINESS_CHECK',
      'READY_TO_START'
    );

  IF v_can_manage THEN
    SELECT COALESCE(
      jsonb_agg(
        public.wos_v1_workshop_worker_json(worker.id)
        ORDER BY worker.is_active DESC, worker.employee_name, worker.id
      ),
      '[]'::jsonb
    )
    INTO v_workers
    FROM public.wos_workshop_workers worker
    WHERE worker.organization_id = v_profile.org_id;

    SELECT COALESCE(
      jsonb_agg(
        jsonb_build_object(
          'id', history.id,
          'orderVersion', history.order_version,
          'versionLabel', history.version_label,
          'previousPrimaryWorker',
            public.wos_v1_workshop_worker_json(history.previous_primary_worker_id),
          'newPrimaryWorker',
            public.wos_v1_workshop_worker_json(history.new_primary_worker_id),
          'previousAssistantWorkers',
            public.wos_v1_workshop_worker_array(history.previous_assistant_worker_ids),
          'newAssistantWorkers',
            public.wos_v1_workshop_worker_array(history.new_assistant_worker_ids),
          'actorProfileId', history.actor_profile_id,
          'actorProfile',
            public.wos_v1_workshop_profile_json(history.actor_profile_id),
          'changeReason', history.change_reason,
          'requestId', history.request_id,
          'createdAt', history.created_at
        )
        ORDER BY history.created_at DESC
      ),
      '[]'::jsonb
    )
    INTO v_history
    FROM (
      SELECT assignment_history.*
      FROM public.wos_production_assignment_history assignment_history
      WHERE assignment_history.organization_id = v_profile.org_id
        AND assignment_history.order_id = v_order.id
      ORDER BY assignment_history.created_at DESC
      LIMIT 50
    ) history;
  END IF;

  RETURN jsonb_build_object(
    'status', v_status,
    'order', jsonb_build_object(
      'id', v_order.id,
      'orderNumber', v_order.order_number,
      'productName', v_order.product_name,
      'workflowStatus', v_order.workflow_status,
      'orderVersion', v_order.version,
      'versionLabel', v_order.version_label,
      'currentBatchQuantity', v_order.current_batch_quantity
    ),
    'assignment', v_current,
    'staleAssignment', v_stale,
    'workers', v_workers,
    'history', v_history,
    'canEdit', v_can_edit,
    'canManageRoster', v_can_manage,
    'canStart', false,
    'productionStarted', false
  );
END;
$get_assignment$;

REVOKE ALL ON FUNCTION public.wos_v1_workshop_assignment_get(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_workshop_assignment_get(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_workshop_assignment_save(
  p_order_id uuid,
  p_expected_order_version integer,
  p_expected_version_label text,
  p_expected_assignment_revision integer,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_change_reason text,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $save_assignment$
DECLARE
  v_user_id uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_current public.wos_production_assignments%ROWTYPE;
  v_previous_primary uuid;
  v_previous_assistants uuid[] := ARRAY[]::uuid[];
  v_assistants uuid[];
  v_reason text := NULLIF(btrim(COALESCE(p_change_reason, '')), '');
  v_next_revision integer;
  v_assignment public.wos_production_assignments%ROWTYPE;
  v_result jsonb;
  v_replay jsonb;
  v_replay_fingerprint text;
  v_replay_actor uuid;
  v_replay_order uuid;
  v_fingerprint text;
  v_expected_workers integer;
  v_matching_workers integer;
BEGIN
  IF v_user_id IS NULL OR p_request_id IS NULL OR p_order_id IS NULL THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_UNAUTHENTICATED' USING ERRCODE = '42501';
  END IF;
  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = v_user_id
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND OR v_profile.role NOT IN ('operator', 'admin', 'manager') THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_WRITE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_expected_order_version IS NULL
    OR p_expected_order_version < 1
    OR p_expected_version_label IS NULL
    OR p_expected_version_label !~ '^V[1-9][0-9]{0,20}$'
    OR p_expected_assignment_revision IS NULL
    OR p_expected_assignment_revision < 0
    OR (p_change_reason IS NOT NULL AND length(btrim(p_change_reason)) > 500)
  THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_SAVE_INPUT_INVALID' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(
      'wos-workshop-assignment-request:' || p_request_id::text,
      0
    )
  );

  v_assistants := ARRAY(
    SELECT DISTINCT assistant_id
    FROM unnest(COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[]))
      AS assistant(assistant_id)
    ORDER BY assistant_id
  );
  IF cardinality(v_assistants) <> cardinality(
      COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[])
    )
    OR cardinality(v_assistants) > 20
    OR p_primary_worker_id IS NULL
    OR p_primary_worker_id = ANY(v_assistants)
  THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_WORKER_SELECTION_INVALID'
      USING ERRCODE = '22023';
  END IF;

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'orderId', p_order_id,
    'expectedOrderVersion', p_expected_order_version,
    'expectedVersionLabel', p_expected_version_label,
    'expectedAssignmentRevision', p_expected_assignment_revision,
    'primaryWorkerId', p_primary_worker_id,
    'assistantWorkerIds', to_jsonb(v_assistants),
    'changeReason', v_reason
  )::text, 'UTF8')), 'hex');

  SELECT
    assignment_history.result_json,
    assignment_history.request_fingerprint,
    assignment_history.actor_profile_id,
    assignment_history.order_id
  INTO v_replay, v_replay_fingerprint, v_replay_actor, v_replay_order
  FROM public.wos_production_assignment_history assignment_history
  WHERE assignment_history.organization_id = v_profile.org_id
    AND assignment_history.request_id = p_request_id;
  IF FOUND THEN
    IF v_replay_actor <> v_profile.id
      OR v_replay_order <> p_order_id
      OR v_replay_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'WOS_ASSIGNMENT_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = 'PT409';
    END IF;
    RETURN jsonb_set(v_replay, '{status}', '"REPLAYED"'::jsonb, true);
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-workshop-assignment:' || p_order_id::text, 0)
  );
  SELECT production_order.* INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_profile.org_id
  FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_ORDER_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  IF v_order.version <> p_expected_order_version
    OR v_order.version_label <> p_expected_version_label
  THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_ORDER_VERSION_CONFLICT'
      USING ERRCODE = 'PT409';
  END IF;
  IF v_order.workflow_status NOT IN (
    'WORKSHOP_REVIEW',
    'WAITING_MATERIAL',
    'READINESS_CHECK',
    'READY_TO_START'
  ) THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_STATE_NOT_EDITABLE'
      USING ERRCODE = '42501';
  END IF;

  v_expected_workers := cardinality(v_assistants) + 1;
  SELECT count(*) INTO v_matching_workers
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.is_active = true
    AND (
      worker.id = p_primary_worker_id
      OR worker.id = ANY(v_assistants)
    );
  IF v_matching_workers <> v_expected_workers THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_WORKER_NOT_ACTIVE_OR_CROSS_ORG'
      USING ERRCODE = '42501';
  END IF;

  PERFORM 1
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.id = ANY(ARRAY[p_primary_worker_id] || v_assistants)
  ORDER BY worker.id
  FOR SHARE;

  SELECT assignment.* INTO v_current
  FROM public.wos_production_assignments assignment
  WHERE assignment.organization_id = v_profile.org_id
    AND assignment.order_id = v_order.id
    AND assignment.status = 'ACTIVE'
  FOR UPDATE;
  IF FOUND THEN
    IF p_expected_assignment_revision <> v_current.assignment_revision THEN
      RAISE EXCEPTION 'WOS_ASSIGNMENT_REVISION_CONFLICT'
        USING ERRCODE = 'PT409';
    END IF;
    v_previous_primary := v_current.primary_worker_id;
    v_previous_assistants := v_current.assistant_worker_ids;
    IF v_current.version_label = v_order.version_label
      AND v_current.primary_worker_id = p_primary_worker_id
      AND v_current.assistant_worker_ids = v_assistants
    THEN
      RETURN jsonb_build_object(
        'status', 'UNCHANGED',
        'assignmentId', v_current.id,
        'orderId', v_order.id,
        'orderVersion', v_order.version,
        'versionLabel', v_order.version_label,
        'assignmentRevision', v_current.assignment_revision,
        'productionStarted', false,
        'canStart', false
      );
    END IF;
    v_next_revision := CASE
      WHEN v_current.version_label = v_order.version_label
        THEN v_current.assignment_revision + 1
      ELSE 1
    END;
    IF v_reason IS NULL OR length(v_reason) < 5 THEN
      RAISE EXCEPTION 'WOS_ASSIGNMENT_CHANGE_REASON_REQUIRED'
        USING ERRCODE = '22023';
    END IF;
    UPDATE public.wos_production_assignments
    SET status = 'SUPERSEDED',
        updated_at = clock_timestamp()
    WHERE id = v_current.id;
  ELSE
    IF p_expected_assignment_revision <> 0 THEN
      RAISE EXCEPTION 'WOS_ASSIGNMENT_REVISION_CONFLICT'
        USING ERRCODE = 'PT409';
    END IF;
    v_next_revision := 1;
  END IF;

  INSERT INTO public.wos_production_assignments (
    organization_id, order_id, order_version, version_label,
    primary_worker_id, assistant_worker_ids, assignment_revision,
    status, assigned_by_profile_id, change_reason, request_id
  ) VALUES (
    v_profile.org_id, v_order.id, v_order.version, v_order.version_label,
    p_primary_worker_id, v_assistants, v_next_revision,
    'ACTIVE', v_profile.id, v_reason, p_request_id
  )
  RETURNING * INTO v_assignment;

  v_result := jsonb_build_object(
    'status', 'SAVED',
    'assignmentId', v_assignment.id,
    'orderId', v_order.id,
    'orderVersion', v_order.version,
    'versionLabel', v_order.version_label,
    'assignmentRevision', v_assignment.assignment_revision,
    'primaryWorkerId', v_assignment.primary_worker_id,
    'assistantWorkerIds', v_assignment.assistant_worker_ids,
    'productionStarted', false,
    'canStart', false
  );
  INSERT INTO public.wos_production_assignment_history (
    organization_id, order_id, assignment_id, order_version, version_label,
    previous_primary_worker_id, new_primary_worker_id,
    previous_assistant_worker_ids, new_assistant_worker_ids,
    actor_profile_id, change_reason, request_id, result_json,
    request_fingerprint
  ) VALUES (
    v_profile.org_id, v_order.id, v_assignment.id,
    v_order.version, v_order.version_label,
    v_previous_primary, p_primary_worker_id,
    v_previous_assistants, v_assistants,
    v_profile.id, v_reason, p_request_id, v_result, v_fingerprint
  );
  RETURN v_result;
END;
$save_assignment$;

REVOKE ALL ON FUNCTION public.wos_v1_workshop_assignment_save(
  uuid, integer, text, integer, uuid, uuid[], text, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_workshop_assignment_save(
  uuid, integer, text, integer, uuid, uuid[], text, uuid
) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
