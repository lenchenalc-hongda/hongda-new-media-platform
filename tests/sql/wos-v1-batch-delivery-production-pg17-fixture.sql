BEGIN;

CREATE SCHEMA IF NOT EXISTS auth;

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    CREATE ROLE anon NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
END;
$roles$;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $auth_uid$
  SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::uuid
$auth_uid$;

CREATE TABLE public.organizations (
  id uuid PRIMARY KEY
);

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL UNIQUE,
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  role text NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  full_name text
);

CREATE TABLE public.wos_production_orders (
  id uuid PRIMARY KEY,
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_number text NOT NULL,
  workflow_status text NOT NULL,
  version integer NOT NULL,
  version_label text NOT NULL,
  customer_name_snapshot text NOT NULL,
  project_name_snapshot text,
  product_name text NOT NULL,
  product_material text NOT NULL,
  surface_treatment text,
  pattern_scope text,
  position_reference text,
  customer_acceptance_standard text,
  requested_quantity integer NOT NULL CHECK (requested_quantity > 0),
  current_batch_quantity integer NOT NULL CHECK (current_batch_quantity > 0),
  planned_ship_date date,
  split_delivery boolean NOT NULL DEFAULT false,
  manufacturing_spec_revision_id uuid,
  film_quantity numeric(18, 3),
  film_quantity_unit text,
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  sales_owner_profile_id uuid REFERENCES public.profiles(id),
  closed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.wos_production_order_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  version_label text NOT NULL,
  batch_number integer NOT NULL CHECK (batch_number BETWEEN 1 AND 20),
  batch_quantity integer NOT NULL CHECK (batch_quantity > 0),
  planned_ship_date date NOT NULL,
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  request_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (order_id, version_label, batch_number)
);

CREATE TABLE public.wos_production_machines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  machine_code text,
  machine_name text NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  capacity_per_hour integer NOT NULL CHECK (capacity_per_hour > 0),
  configuration_revision integer NOT NULL DEFAULT 1,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.wos_production_machine_windows (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  machine_id uuid NOT NULL REFERENCES public.wos_production_machines(id),
  weekday smallint NOT NULL CHECK (weekday BETWEEN 1 AND 7),
  local_start_time time NOT NULL,
  local_end_time time NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (local_start_time < local_end_time)
);

CREATE TABLE public.wos_workshop_workers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  employee_name text NOT NULL,
  employee_code text,
  worker_role text NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.wos_visual_baselines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  entity_type text NOT NULL,
  entity_id uuid NOT NULL,
  version_label text NOT NULL,
  status text NOT NULL,
  confirmed_by_office_profile_id uuid,
  confirmed_by_workshop_profile_id uuid,
  office_confirmed_at timestamptz,
  workshop_confirmed_at timestamptz,
  office_proof_set_digest text,
  workshop_proof_set_digest text,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  superseded_at timestamptz
);

CREATE TABLE public.wos_production_schedule_revisions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  order_id uuid NOT NULL,
  status text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE public.wos_production_schedule_resources (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  order_id uuid NOT NULL,
  schedule_revision_id uuid NOT NULL,
  resource_type text NOT NULL,
  resource_id uuid NOT NULL,
  active_from timestamptz NOT NULL,
  active_to timestamptz NOT NULL,
  status text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  released_at timestamptz
);

CREATE TABLE public.wos_status_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL,
  entity_type text NOT NULL,
  entity_id uuid NOT NULL,
  previous_status text,
  next_status text NOT NULL,
  actor_profile_id uuid,
  actor_role text,
  reason_code text NOT NULL,
  note text,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

INSERT INTO public.organizations (id)
VALUES ('10000000-0000-4000-8000-000000000001');

INSERT INTO public.profiles (
  id, user_id, org_id, role, is_active, full_name
) VALUES
  (
    '20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000001',
    'manager',
    true,
    'QA Manager'
  ),
  (
    '20000000-0000-4000-8000-000000000002',
    '30000000-0000-4000-8000-000000000002',
    '10000000-0000-4000-8000-000000000001',
    'operator',
    true,
    'QA Operator'
  ),
  (
    '20000000-0000-4000-8000-000000000003',
    '30000000-0000-4000-8000-000000000003',
    '10000000-0000-4000-8000-000000000001',
    'sales',
    true,
    'QA Sales'
  );

INSERT INTO public.wos_production_orders (
  id,
  organization_id,
  order_number,
  workflow_status,
  version,
  version_label,
  customer_name_snapshot,
  project_name_snapshot,
  product_name,
  product_material,
  surface_treatment,
  pattern_scope,
  position_reference,
  customer_acceptance_standard,
  requested_quantity,
  current_batch_quantity,
  planned_ship_date,
  split_delivery,
  manufacturing_spec_revision_id,
  film_quantity,
  film_quantity_unit,
  created_by_profile_id,
  sales_owner_profile_id
) VALUES (
  '40000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  'WOS-QA-BATCH-3500',
  'WAITING_MATERIAL',
  7,
  'V1',
  'QA Batch Customer',
  'QA Batch Project',
  'QA Batch Product',
  '马口铁',
  '无',
  'FULL',
  'QA position',
  'QA acceptance',
  3500,
  1000,
  '2027-03-20',
  true,
  '50000000-0000-4000-8000-000000000001',
  12.5,
  'ROLL',
  '20000000-0000-4000-8000-000000000003',
  '20000000-0000-4000-8000-000000000003'
);

INSERT INTO public.wos_production_order_batches (
  id,
  organization_id,
  order_id,
  version_label,
  batch_number,
  batch_quantity,
  planned_ship_date,
  created_by_profile_id,
  request_id
) VALUES
  (
    '41000000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000001',
    '40000000-0000-4000-8000-000000000001',
    'V1',
    1,
    1000,
    '2027-03-06',
    '20000000-0000-4000-8000-000000000003',
    '42000000-0000-4000-8000-000000000001'
  ),
  (
    '41000000-0000-4000-8000-000000000002',
    '10000000-0000-4000-8000-000000000001',
    '40000000-0000-4000-8000-000000000001',
    'V1',
    2,
    1000,
    '2027-03-12',
    '20000000-0000-4000-8000-000000000003',
    '42000000-0000-4000-8000-000000000001'
  ),
  (
    '41000000-0000-4000-8000-000000000003',
    '10000000-0000-4000-8000-000000000001',
    '40000000-0000-4000-8000-000000000001',
    'V1',
    3,
    1500,
    '2027-03-20',
    '20000000-0000-4000-8000-000000000003',
    '42000000-0000-4000-8000-000000000001'
  );

INSERT INTO public.wos_production_machines (
  id,
  organization_id,
  machine_code,
  machine_name,
  is_active,
  capacity_per_hour,
  configuration_revision
) VALUES (
  '60000000-0000-4000-8000-000000000019',
  '10000000-0000-4000-8000-000000000001',
  '19',
  '19号机',
  true,
  50,
  1
);

INSERT INTO public.wos_production_machine_windows (
  organization_id,
  machine_id,
  weekday,
  local_start_time,
  local_end_time
)
SELECT
  '10000000-0000-4000-8000-000000000001',
  '60000000-0000-4000-8000-000000000019',
  weekday,
  window_start,
  window_end
FROM generate_series(1, 6) weekday
CROSS JOIN (
  VALUES
    ('07:30'::time, '11:45'::time),
    ('13:45'::time, '17:30'::time)
) windows(window_start, window_end);

INSERT INTO public.wos_workshop_workers (
  id,
  organization_id,
  employee_name,
  employee_code,
  worker_role,
  is_active
) VALUES
  (
    '61000000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000001',
    'QA 机长',
    'QA-W-01',
    'MACHINE_OPERATOR',
    true
  ),
  (
    '61000000-0000-4000-8000-000000000002',
    '10000000-0000-4000-8000-000000000001',
    'QA 临时工',
    'QA-W-02',
    'TEMPORARY',
    true
  );

INSERT INTO public.wos_visual_baselines (
  id,
  organization_id,
  entity_type,
  entity_id,
  version_label,
  status,
  confirmed_by_office_profile_id,
  confirmed_by_workshop_profile_id,
  office_confirmed_at,
  workshop_confirmed_at,
  office_proof_set_digest,
  workshop_proof_set_digest
) VALUES (
  '70000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  'PRODUCTION_ORDER',
  '40000000-0000-4000-8000-000000000001',
  'V1',
  'CURRENT',
  '20000000-0000-4000-8000-000000000003',
  '20000000-0000-4000-8000-000000000002',
  clock_timestamp() - interval '2 hours',
  clock_timestamp() - interval '1 hour',
  repeat('a', 64),
  repeat('a', 64)
);

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_plan(
  p_organization_id uuid,
  p_machine_id uuid,
  p_requested_start timestamptz,
  p_planned_quantity integer,
  p_max_days integer DEFAULT 370,
  p_max_segments integer DEFAULT 1000
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SET search_path = ''
AS $schedule_plan$
DECLARE
  v_machine public.wos_production_machines%ROWTYPE;
  v_required_minutes integer;
  v_remaining integer;
  v_cursor timestamptz;
  v_origin_date date;
  v_day_offset integer;
  v_window record;
  v_start timestamptz;
  v_end timestamptz;
  v_take integer;
  v_sequence integer := 0;
  v_segments jsonb := '[]'::jsonb;
BEGIN
  SELECT * INTO v_machine
  FROM public.wos_production_machines
  WHERE id = p_machine_id
    AND organization_id = p_organization_id
    AND is_active = true;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;
  v_required_minutes := ceil(
    p_planned_quantity::numeric * 60 / v_machine.capacity_per_hour
  )::integer;
  v_remaining := v_required_minutes;
  v_cursor := date_trunc(
    'minute',
    p_requested_start AT TIME ZONE 'Asia/Shanghai'
  ) AT TIME ZONE 'Asia/Shanghai';
  v_origin_date := (v_cursor AT TIME ZONE 'Asia/Shanghai')::date;

  <<days>>
  FOR v_day_offset IN 0..p_max_days LOOP
    FOR v_window IN
      SELECT *
      FROM public.wos_production_machine_windows
      WHERE organization_id = p_organization_id
        AND machine_id = p_machine_id
        AND weekday = extract(isodow FROM v_origin_date + v_day_offset)
      ORDER BY local_start_time, id
    LOOP
      v_start := greatest(
        v_cursor,
        (
          (v_origin_date + v_day_offset)::text || ' '
            || v_window.local_start_time::text
        )::timestamp AT TIME ZONE 'Asia/Shanghai'
      );
      v_end := (
        (v_origin_date + v_day_offset)::text || ' '
          || v_window.local_end_time::text
      )::timestamp AT TIME ZONE 'Asia/Shanghai';
      IF v_end <= v_start THEN
        CONTINUE;
      END IF;
      v_take := least(
        v_remaining,
        floor(extract(epoch FROM (v_end - v_start)) / 60)::integer
      );
      IF v_take <= 0 THEN
        CONTINUE;
      END IF;
      v_sequence := v_sequence + 1;
      v_segments := v_segments || jsonb_build_array(jsonb_build_object(
        'sequence', v_sequence,
        'workDate', v_origin_date + v_day_offset,
        'weekday', extract(isodow FROM v_origin_date + v_day_offset)::smallint,
        'sourceWindowId', v_window.id,
        'windowLocalStartTime', v_window.local_start_time,
        'windowLocalEndTime', v_window.local_end_time,
        'scheduledStart', v_start,
        'scheduledEnd', v_start + v_take * interval '1 minute',
        'effectiveMinutes', v_take,
        'capacityPerHour', v_machine.capacity_per_hour
      ));
      v_remaining := v_remaining - v_take;
      v_cursor := v_start + v_take * interval '1 minute';
      IF v_remaining = 0 THEN
        EXIT days;
      END IF;
    END LOOP;
  END LOOP;
  IF v_remaining > 0 THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_CALENDAR_LIMIT_EXCEEDED'
      USING ERRCODE = 'PT409';
  END IF;
  RETURN jsonb_build_object(
    'requestedStart', p_requested_start,
    'scheduledStart', (v_segments -> 0 ->> 'scheduledStart')::timestamptz,
    'scheduledEnd',
      (v_segments -> (jsonb_array_length(v_segments) - 1)
        ->> 'scheduledEnd')::timestamptz,
    'startAdjusted', false,
    'startAdjustmentReason', null,
    'requiredMinutes', v_required_minutes,
    'effectiveMinutes', v_required_minutes,
    'effectiveHours', round(v_required_minutes::numeric / 60, 2),
    'workingDayCount', (
      SELECT count(DISTINCT value ->> 'workDate')
      FROM jsonb_array_elements(v_segments)
    ),
    'segmentCount', v_sequence,
    'capacityPerHour', v_machine.capacity_per_hour,
    'capacityQuantity', p_planned_quantity,
    'shiftCode', 'QA test schedule',
    'segments', v_segments
  );
END;
$schedule_plan$;

COMMIT;
