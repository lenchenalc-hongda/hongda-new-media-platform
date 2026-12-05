-- WOS multi-window and cross-workday whole-order scheduling.
--
-- This migration extends the released formal scheduling model without
-- reinterpreting existing single-window schedules. It adds immutable ordered
-- schedule segments, plans whole orders across configured weekly windows, and
-- creates machine/worker reservations for every productive segment only.

BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN (
    'wos_prod_bootstrap_ci',
    'wos_v1_formal_scheduling_fresh_ci',
    'wos_v1_formal_scheduling_upgrade_ci',
    'wos_v1_multi_window_crossday_ci'
  )
    AND current_setting(
      'wos_v1.multi_window_crossday_authorized',
      true
    ) IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION 'WOS_V1_MULTI_WINDOW_CROSSDAY_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass('public.wos_production_machines') IS NULL
    OR to_regclass('public.wos_production_machine_windows') IS NULL
    OR to_regclass('public.wos_production_schedule_revisions') IS NULL
    OR to_regclass('public.wos_production_schedule_resources') IS NULL
    OR to_regclass('public.wos_v1_scheduling_receipts') IS NULL
    OR to_regprocedure(
      'public.wos_v1_schedule_publish_internal(text,uuid,integer,integer,uuid,uuid,timestamptz,timestamptz,uuid,uuid[],integer,text)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_MULTI_WINDOW_CROSSDAY_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

ALTER TABLE public.wos_production_machines
  ADD COLUMN IF NOT EXISTS configuration_revision integer NOT NULL DEFAULT 1
    CHECK (configuration_revision > 0);

ALTER TABLE public.wos_production_schedule_revisions
  ADD COLUMN IF NOT EXISTS requested_start timestamptz,
  ADD COLUMN IF NOT EXISTS start_adjusted boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS start_adjustment_reason text
    CHECK (
      start_adjustment_reason IS NULL
      OR length(start_adjustment_reason) <= 500
    ),
  ADD COLUMN IF NOT EXISTS effective_minutes integer,
  ADD COLUMN IF NOT EXISTS working_day_count integer,
  ADD COLUMN IF NOT EXISTS segment_count integer,
  ADD COLUMN IF NOT EXISTS configuration_snapshot jsonb NOT NULL
    DEFAULT '{}'::jsonb;

CREATE TABLE IF NOT EXISTS public.wos_production_schedule_segments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  schedule_revision_id uuid NOT NULL
    REFERENCES public.wos_production_schedule_revisions(id),
  sequence_no integer NOT NULL CHECK (sequence_no > 0),
  work_date date NOT NULL,
  weekday smallint NOT NULL CHECK (weekday BETWEEN 1 AND 7),
  source_window_id uuid,
  window_local_start_time time NOT NULL,
  window_local_end_time time NOT NULL,
  scheduled_start timestamptz NOT NULL,
  scheduled_end timestamptz NOT NULL,
  effective_minutes integer NOT NULL CHECK (effective_minutes > 0),
  capacity_per_hour_snapshot integer NOT NULL
    CHECK (capacity_per_hour_snapshot > 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (window_local_start_time < window_local_end_time),
  CHECK (scheduled_start < scheduled_end),
  UNIQUE (schedule_revision_id, sequence_no),
  UNIQUE (schedule_revision_id, scheduled_start, scheduled_end)
);

CREATE INDEX IF NOT EXISTS wos_production_schedule_segments_org_date
  ON public.wos_production_schedule_segments (
    organization_id,
    work_date,
    scheduled_start,
    schedule_revision_id
  );

ALTER TABLE public.wos_production_schedule_resources
  ADD COLUMN IF NOT EXISTS segment_id uuid
    REFERENCES public.wos_production_schedule_segments(id);

UPDATE public.wos_production_schedule_revisions revision
SET requested_start = COALESCE(revision.requested_start, revision.scheduled_start),
    effective_minutes = COALESCE(
      revision.effective_minutes,
      GREATEST(
        1,
        ceil(
          extract(epoch FROM (
            revision.scheduled_end - revision.scheduled_start
          ))::numeric / 60
        )::integer
      )
    ),
    working_day_count = COALESCE(revision.working_day_count, 1),
    segment_count = COALESCE(revision.segment_count, 1)
WHERE revision.requested_start IS NULL
  OR revision.effective_minutes IS NULL
  OR revision.working_day_count IS NULL
  OR revision.segment_count IS NULL;

ALTER TABLE public.wos_production_schedule_revisions
  ALTER COLUMN requested_start SET NOT NULL,
  ALTER COLUMN effective_minutes SET NOT NULL,
  ALTER COLUMN working_day_count SET NOT NULL,
  ALTER COLUMN segment_count SET NOT NULL,
  ADD CONSTRAINT wos_production_schedule_revisions_effective_minutes_positive
    CHECK (effective_minutes > 0),
  ADD CONSTRAINT wos_production_schedule_revisions_working_days_positive
    CHECK (working_day_count > 0),
  ADD CONSTRAINT wos_production_schedule_revisions_segments_positive
    CHECK (segment_count > 0);

INSERT INTO public.wos_production_schedule_segments (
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
)
SELECT
  revision.organization_id,
  revision.id,
  1,
  (revision.scheduled_start AT TIME ZONE 'Asia/Shanghai')::date,
  extract(
    isodow FROM (revision.scheduled_start AT TIME ZONE 'Asia/Shanghai')
  )::smallint,
  NULL,
  (revision.scheduled_start AT TIME ZONE 'Asia/Shanghai')::time,
  (revision.scheduled_end AT TIME ZONE 'Asia/Shanghai')::time,
  revision.scheduled_start,
  revision.scheduled_end,
  revision.effective_minutes,
  revision.capacity_per_hour_snapshot
FROM public.wos_production_schedule_revisions revision
WHERE NOT EXISTS (
  SELECT 1
  FROM public.wos_production_schedule_segments segment
  WHERE segment.schedule_revision_id = revision.id
);

UPDATE public.wos_production_schedule_resources resource
SET segment_id = segment.id
FROM public.wos_production_schedule_segments segment
WHERE resource.segment_id IS NULL
  AND segment.schedule_revision_id = resource.schedule_revision_id
  AND segment.sequence_no = 1;

DO $resource_constraint$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.wos_production_schedule_resources
    WHERE segment_id IS NULL
  ) THEN
    RAISE EXCEPTION 'WOS_V1_MULTI_WINDOW_RESOURCE_SEGMENT_BACKFILL_REQUIRED'
      USING ERRCODE = '55000';
  END IF;
END;
$resource_constraint$;

ALTER TABLE public.wos_production_schedule_resources
  ALTER COLUMN segment_id SET NOT NULL;

DO $drop_legacy_resource_unique$
DECLARE
  v_constraint text;
BEGIN
  FOR v_constraint IN
    SELECT constraint_row.conname
    FROM pg_constraint constraint_row
    WHERE constraint_row.conrelid =
      'public.wos_production_schedule_resources'::regclass
      AND constraint_row.contype = 'u'
      AND pg_get_constraintdef(constraint_row.oid) =
        'UNIQUE (schedule_revision_id, resource_type, resource_id)'
  LOOP
    EXECUTE format(
      'ALTER TABLE public.wos_production_schedule_resources '
      'DROP CONSTRAINT %I',
      v_constraint
    );
  END LOOP;
END;
$drop_legacy_resource_unique$;

CREATE UNIQUE INDEX IF NOT EXISTS wos_production_schedule_resources_segment_unique
  ON public.wos_production_schedule_resources (
    segment_id,
    resource_type,
    resource_id
  );

ALTER TABLE public.wos_production_schedule_segments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.wos_production_schedule_segments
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
    'configurationRevision', machine.configuration_revision,
    'windows', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'id', schedule_window.id,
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

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_segment_json(
  p_segment_id uuid
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $segment_json$
  SELECT jsonb_build_object(
    'id', segment.id,
    'sequence', segment.sequence_no,
    'workDate', segment.work_date,
    'weekday', segment.weekday,
    'windowLocalStartTime', segment.window_local_start_time,
    'windowLocalEndTime', segment.window_local_end_time,
    'scheduledStart', segment.scheduled_start,
    'scheduledEnd', segment.scheduled_end,
    'effectiveMinutes', segment.effective_minutes,
    'capacityPerHour', segment.capacity_per_hour_snapshot
  )
  FROM public.wos_production_schedule_segments segment
  WHERE segment.id = p_segment_id;
$segment_json$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_segment_json(uuid)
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
    'requestedStart', revision.requested_start,
    'scheduledStart', revision.scheduled_start,
    'scheduledEnd', revision.scheduled_end,
    'startAdjusted', revision.start_adjusted,
    'startAdjustmentReason', revision.start_adjustment_reason,
    'timezone', revision.timezone,
    'shiftCode', revision.shift_code,
    'effectiveMinutes', revision.effective_minutes,
    'estimatedHours', revision.estimated_hours,
    'workingDayCount', revision.working_day_count,
    'segmentCount', revision.segment_count,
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
    'cancelReason', revision.cancel_reason,
    'configurationSnapshot', revision.configuration_snapshot,
    'segments', COALESCE((
      SELECT jsonb_agg(
        public.wos_v1_schedule_segment_json(segment.id)
        ORDER BY segment.sequence_no
      )
      FROM public.wos_production_schedule_segments segment
      WHERE segment.schedule_revision_id = revision.id
    ), '[]'::jsonb)
  )
  FROM public.wos_production_schedule_revisions revision
  WHERE revision.id = p_schedule_revision_id;
$schedule_json$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_revision_json(uuid)
  FROM PUBLIC, anon, authenticated;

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
SECURITY DEFINER
SET search_path = ''
AS $schedule_plan$
DECLARE
  v_machine public.wos_production_machines%ROWTYPE;
  v_required_minutes integer;
  v_remaining_minutes integer;
  v_normalized_start timestamptz;
  v_origin_date date;
  v_day_date date;
  v_day_offset integer;
  v_cursor timestamptz;
  v_window record;
  v_window_start timestamptz;
  v_window_end timestamptz;
  v_segment_start timestamptz;
  v_segment_end timestamptz;
  v_available_minutes integer;
  v_take_minutes integer;
  v_sequence integer := 0;
  v_segments jsonb := '[]'::jsonb;
  v_scheduled_start timestamptz;
  v_scheduled_end timestamptz;
  v_start_adjusted boolean := false;
  v_adjustment_reason text;
  v_working_day_count integer;
  v_capacity_quantity integer;
  v_local_start timestamp;
  v_local_end timestamp;
BEGIN
  IF p_organization_id IS NULL
    OR p_machine_id IS NULL
    OR p_requested_start IS NULL
    OR p_planned_quantity IS NULL
    OR p_planned_quantity <= 0
    OR p_max_days IS NULL
    OR p_max_days NOT BETWEEN 1 AND 730
    OR p_max_segments IS NULL
    OR p_max_segments NOT BETWEEN 1 AND 5000
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PLAN_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_machine
  FROM public.wos_production_machines machine
  WHERE machine.id = p_machine_id
    AND machine.organization_id = p_organization_id;
  IF NOT FOUND OR v_machine.is_active IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.wos_production_machine_windows schedule_window
    WHERE schedule_window.organization_id = p_organization_id
      AND schedule_window.machine_id = p_machine_id
  ) THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_WORK_WINDOWS_MISSING'
      USING ERRCODE = 'PT409';
  END IF;

  v_required_minutes := ceil(
    p_planned_quantity::numeric * 60 / v_machine.capacity_per_hour
  )::integer;
  IF v_required_minutes <= 0
    OR v_required_minutes > p_max_days * 24 * 60
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_CALENDAR_LIMIT_EXCEEDED'
      USING ERRCODE = 'PT409';
  END IF;

  v_remaining_minutes := v_required_minutes;
  v_normalized_start := date_trunc(
    'minute',
    p_requested_start AT TIME ZONE 'Asia/Shanghai'
  ) AT TIME ZONE 'Asia/Shanghai';
  IF p_requested_start <> v_normalized_start THEN
    v_normalized_start := v_normalized_start + interval '1 minute';
    v_start_adjusted := true;
    v_adjustment_reason :=
      '开始时间已向上调整到下一整分钟，以整数分钟计算有效生产时间。';
  END IF;

  v_cursor := v_normalized_start;
  v_origin_date := (v_normalized_start AT TIME ZONE 'Asia/Shanghai')::date;

  <<day_loop>>
  FOR v_day_offset IN 0..p_max_days LOOP
    v_day_date := v_origin_date + v_day_offset;

    FOR v_window IN
      SELECT schedule_window.*
      FROM public.wos_production_machine_windows schedule_window
      WHERE schedule_window.organization_id = p_organization_id
        AND schedule_window.machine_id = p_machine_id
        AND schedule_window.weekday = extract(isodow FROM v_day_date)::smallint
      ORDER BY schedule_window.local_start_time, schedule_window.id
    LOOP
      v_window_start := (
        v_day_date::text || ' ' || v_window.local_start_time::text
      )::timestamp AT TIME ZONE 'Asia/Shanghai';
      v_window_end := (
        v_day_date::text || ' ' || v_window.local_end_time::text
      )::timestamp AT TIME ZONE 'Asia/Shanghai';

      IF v_window_end <= v_cursor THEN
        CONTINUE;
      END IF;

      v_segment_start := greatest(v_cursor, v_window_start);
      IF v_sequence = 0 AND v_segment_start > p_requested_start THEN
        v_start_adjusted := true;
        v_adjustment_reason := format(
          '所选开始时间不在有效工作时段内，已顺序调整到 %s。',
          to_char(
            v_segment_start AT TIME ZONE 'Asia/Shanghai',
            'YYYY-MM-DD HH24:MI'
          )
        );
      END IF;

      v_available_minutes := floor(
        extract(epoch FROM (v_window_end - v_segment_start))::numeric / 60
      )::integer;
      IF v_available_minutes <= 0 THEN
        CONTINUE;
      END IF;

      v_take_minutes := least(v_remaining_minutes, v_available_minutes);
      v_segment_end := v_segment_start
        + v_take_minutes * interval '1 minute';
      v_sequence := v_sequence + 1;

      IF v_sequence > p_max_segments THEN
        RAISE EXCEPTION 'WOS_V1_SCHEDULE_SEGMENT_LIMIT_EXCEEDED'
          USING ERRCODE = 'PT409';
      END IF;

      v_segments := v_segments || jsonb_build_array(
        jsonb_build_object(
          'sequence', v_sequence,
          'workDate', v_day_date,
          'weekday', extract(isodow FROM v_day_date)::smallint,
          'sourceWindowId', v_window.id,
          'windowLocalStartTime', v_window.local_start_time,
          'windowLocalEndTime', v_window.local_end_time,
          'scheduledStart', v_segment_start,
          'scheduledEnd', v_segment_end,
          'effectiveMinutes', v_take_minutes,
          'capacityPerHour', v_machine.capacity_per_hour
        )
      );

      v_remaining_minutes := v_remaining_minutes - v_take_minutes;
      v_cursor := v_segment_end;
      IF v_remaining_minutes = 0 THEN
        EXIT day_loop;
      END IF;
    END LOOP;
  END LOOP;

  IF v_remaining_minutes > 0 OR v_sequence = 0 THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_CALENDAR_LIMIT_EXCEEDED'
      USING ERRCODE = 'PT409';
  END IF;

  v_scheduled_start := (
    v_segments -> 0 ->> 'scheduledStart'
  )::timestamptz;
  v_scheduled_end := (
    v_segments -> (jsonb_array_length(v_segments) - 1)
      ->> 'scheduledEnd'
  )::timestamptz;
  v_local_start := v_scheduled_start AT TIME ZONE 'Asia/Shanghai';
  v_local_end := v_scheduled_end AT TIME ZONE 'Asia/Shanghai';

  SELECT count(DISTINCT segment.value ->> 'workDate')::integer
  INTO v_working_day_count
  FROM jsonb_array_elements(v_segments) segment;

  v_capacity_quantity := floor(
    v_required_minutes::numeric * v_machine.capacity_per_hour / 60
  )::integer;

  RETURN jsonb_build_object(
    'requestedStart', p_requested_start,
    'scheduledStart', v_scheduled_start,
    'scheduledEnd', v_scheduled_end,
    'startAdjusted', v_start_adjusted,
    'startAdjustmentReason', v_adjustment_reason,
    'requiredMinutes', v_required_minutes,
    'effectiveMinutes', v_required_minutes,
    'effectiveHours', round(v_required_minutes::numeric / 60, 2),
    'workingDayCount', v_working_day_count,
    'segmentCount', v_sequence,
    'capacityPerHour', v_machine.capacity_per_hour,
    'capacityQuantity', v_capacity_quantity,
    'shiftCode', format(
      '%s -> %s',
      to_char(v_local_start, 'YYYY-MM-DD HH24:MI'),
      to_char(v_local_end, 'YYYY-MM-DD HH24:MI')
    ),
    'segments', v_segments
  );
END;
$schedule_plan$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_plan(
  uuid, uuid, timestamptz, integer, integer, integer
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_plan_conflicts(
  p_organization_id uuid,
  p_order_id uuid,
  p_machine_id uuid,
  p_worker_ids uuid[],
  p_plan jsonb
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $plan_conflicts$
DECLARE
  v_segment jsonb;
  v_conflicts jsonb := '[]'::jsonb;
BEGIN
  FOR v_segment IN
    SELECT value
    FROM jsonb_array_elements(p_plan -> 'segments')
  LOOP
    v_conflicts := v_conflicts || COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'sequence', (v_segment ->> 'sequence')::integer,
          'scheduledStart', (v_segment ->> 'scheduledStart')::timestamptz,
          'scheduledEnd', (v_segment ->> 'scheduledEnd')::timestamptz,
          'resourceType', conflict.resource_type,
          'resourceId', conflict.resource_id,
          'resourceLabel', conflict.resource_label,
          'conflictingOrderNumber', conflict.order_number,
          'conflictingRevision', conflict.revision
        )
        ORDER BY conflict.resource_type, conflict.resource_label,
          conflict.order_number
      )
      FROM (
        SELECT
          resource.resource_type,
          resource.resource_id,
          CASE resource.resource_type
            WHEN 'MACHINE' THEN COALESCE(machine.machine_name,
              resource.resource_id::text)
            ELSE COALESCE(worker.employee_name, resource.resource_id::text)
          END AS resource_label,
          other_order.order_number,
          revision.revision
        FROM public.wos_production_schedule_resources resource
        JOIN public.wos_production_schedule_revisions revision
          ON revision.id = resource.schedule_revision_id
        JOIN public.wos_production_orders other_order
          ON other_order.id = resource.order_id
        LEFT JOIN public.wos_production_machines machine
          ON resource.resource_type = 'MACHINE'
          AND machine.id = resource.resource_id
        LEFT JOIN public.wos_workshop_workers worker
          ON resource.resource_type = 'WORKER'
          AND worker.id = resource.resource_id
        WHERE resource.organization_id = p_organization_id
          AND resource.status = 'ACTIVE'
          AND resource.order_id <> p_order_id
          AND resource.active_from < (
            v_segment ->> 'scheduledEnd'
          )::timestamptz
          AND resource.active_to > (
            v_segment ->> 'scheduledStart'
          )::timestamptz
          AND (
            (
              resource.resource_type = 'MACHINE'
              AND resource.resource_id = p_machine_id
            )
            OR (
              resource.resource_type = 'WORKER'
              AND resource.resource_id = ANY(p_worker_ids)
            )
          )
      ) conflict
    ), '[]'::jsonb);
  END LOOP;

  RETURN v_conflicts;
END;
$plan_conflicts$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_plan_conflicts(
  uuid, uuid, uuid, uuid[], jsonb
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_save_machine_v2(
  p_machine_id uuid,
  p_machine_name text,
  p_machine_code text,
  p_is_active boolean,
  p_capacity_per_hour integer,
  p_windows jsonb,
  p_expected_configuration_revision integer,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $save_machine_v2$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_machine public.wos_production_machines%ROWTYPE;
  v_receipt public.wos_v1_scheduling_receipts%ROWTYPE;
  v_name text := btrim(COALESCE(p_machine_name, ''));
  v_code text := NULLIF(btrim(COALESCE(p_machine_code, '')), '');
  v_windows jsonb := COALESCE(p_windows, '[]'::jsonb);
  v_fingerprint text;
  v_result jsonb;
  v_window jsonb;
  v_previous jsonb;
  v_weekday integer;
  v_start time;
  v_end time;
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

  IF length(v_name) NOT BETWEEN 1 AND 120
    OR (v_code IS NOT NULL AND length(v_code) > 60)
    OR p_is_active IS NULL
    OR p_capacity_per_hour IS NULL
    OR p_capacity_per_hour NOT BETWEEN 1 AND 1000000
    OR jsonb_typeof(v_windows) <> 'array'
    OR jsonb_array_length(v_windows) = 0
    OR jsonb_array_length(v_windows) > 70
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  FOR v_window IN SELECT value FROM jsonb_array_elements(v_windows)
  LOOP
    BEGIN
      v_weekday := (v_window ->> 'weekday')::integer;
      v_start := (v_window ->> 'localStartTime')::time;
      v_end := (v_window ->> 'localEndTime')::time;
    EXCEPTION WHEN others THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_INPUT_INVALID'
        USING ERRCODE = '22023';
    END;
    IF v_weekday NOT BETWEEN 1 AND 7
      OR v_start IS NULL
      OR v_end IS NULL
      OR v_start >= v_end
    THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_INPUT_INVALID'
        USING ERRCODE = '22023';
    END IF;
  END LOOP;

  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(v_windows) left_window
    JOIN jsonb_array_elements(v_windows) right_window
      ON (left_window ->> 'weekday')::integer =
        (right_window ->> 'weekday')::integer
      AND (left_window ->> 'localStartTime')::time <
        (right_window ->> 'localEndTime')::time
      AND (left_window ->> 'localEndTime')::time >
        (right_window ->> 'localStartTime')::time
      AND left_window <> right_window
  ) OR EXISTS (
    SELECT 1
    FROM jsonb_array_elements(v_windows) duplicate_window
    GROUP BY
      (duplicate_window ->> 'weekday'),
      (duplicate_window ->> 'localStartTime'),
      (duplicate_window ->> 'localEndTime')
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_WINDOWS_OVERLAP'
      USING ERRCODE = '22023';
  END IF;

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'machineId', p_machine_id,
    'machineName', v_name,
    'machineCode', v_code,
    'isActive', p_is_active,
    'capacityPerHour', p_capacity_per_hour,
    'windows', v_windows,
    'expectedConfigurationRevision', p_expected_configuration_revision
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
      updated_by_profile_id,
      configuration_revision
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
      v_profile.id,
      1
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
    IF p_expected_configuration_revision IS NULL
      OR p_expected_configuration_revision <>
        v_machine.configuration_revision
    THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_CONFIGURATION_CONFLICT'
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
      OR v_machine.is_active <> p_is_active
      OR v_windows IS DISTINCT FROM COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'weekday', schedule_window.weekday,
            'localStartTime', schedule_window.local_start_time,
            'localEndTime', schedule_window.local_end_time
          )
          ORDER BY schedule_window.weekday, schedule_window.local_start_time
        )
        FROM public.wos_production_machine_windows schedule_window
        WHERE schedule_window.organization_id = v_profile.org_id
          AND schedule_window.machine_id = v_machine.id
      ), '[]'::jsonb)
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
        updated_at = clock_timestamp(),
        configuration_revision = configuration_revision + 1
    WHERE id = v_machine.id
    RETURNING * INTO v_machine;
  END IF;

  DELETE FROM public.wos_production_machine_windows schedule_window
  WHERE schedule_window.organization_id = v_profile.org_id
    AND schedule_window.machine_id = v_machine.id;

  FOR v_window IN
    SELECT value
    FROM jsonb_array_elements(v_windows)
    ORDER BY
      (value ->> 'weekday')::integer,
      (value ->> 'localStartTime')::time,
      (value ->> 'localEndTime')::time
  LOOP
    INSERT INTO public.wos_production_machine_windows (
      organization_id,
      machine_id,
      weekday,
      local_start_time,
      local_end_time
    ) VALUES (
      v_profile.org_id,
      v_machine.id,
      (v_window ->> 'weekday')::smallint,
      (v_window ->> 'localStartTime')::time,
      (v_window ->> 'localEndTime')::time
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
$save_machine_v2$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_save_machine_v2(
  uuid, text, text, boolean, integer, jsonb, integer, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_schedule_save_machine_v2(
  uuid, text, text, boolean, integer, jsonb, integer, uuid
) TO authenticated;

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
AS $legacy_save_machine$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_current public.wos_production_machines%ROWTYPE;
  v_weekdays smallint[];
  v_windows jsonb;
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

  IF p_machine_id IS NOT NULL THEN
    SELECT * INTO v_current
    FROM public.wos_production_machines machine
    WHERE machine.id = p_machine_id
      AND machine.organization_id = v_profile.org_id;
    IF FOUND AND (
      EXISTS (
        SELECT 1
        FROM public.wos_production_machine_windows schedule_window
        WHERE schedule_window.machine_id = p_machine_id
        GROUP BY schedule_window.weekday
        HAVING count(*) > 1
      )
    ) THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_VERSIONED_RPC_REQUIRED'
        USING ERRCODE = 'PT409';
    END IF;
  END IF;

  SELECT ARRAY(
    SELECT DISTINCT unnest(COALESCE(p_weekdays, ARRAY[]::smallint[]))
    ORDER BY 1
  ) INTO v_weekdays;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'weekday', weekday,
        'localStartTime', p_local_start_time,
        'localEndTime', p_local_end_time
      )
      ORDER BY weekday
    ),
    '[]'::jsonb
  )
  INTO v_windows
  FROM unnest(v_weekdays) weekday;

  RETURN public.wos_v1_schedule_save_machine_v2(
    p_machine_id,
    p_machine_name,
    p_machine_code,
    p_is_active,
    p_capacity_per_hour,
    v_windows,
    CASE WHEN p_machine_id IS NULL THEN NULL
      ELSE v_current.configuration_revision END,
    p_request_id
  );
END;
$legacy_save_machine$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_save_machine(
  uuid, text, text, boolean, integer, smallint[], time, time, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_schedule_save_machine(
  uuid, text, text, boolean, integer, smallint[], time, time, uuid
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_preview_schedule_revision(
  p_order_id uuid,
  p_expected_version integer,
  p_machine_id uuid,
  p_requested_start timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer
) RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $preview_schedule$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_acceptance public.wos_v1_scheduling_acceptances%ROWTYPE;
  v_machine public.wos_production_machines%ROWTYPE;
  v_assistants uuid[];
  v_worker_ids uuid[];
  v_plan jsonb;
  v_conflicts jsonb;
  v_proof_digest text;
  v_proof_verified_at timestamptz;
  v_worker_count integer;
BEGIN
  IF auth.uid() IS NULL
    OR p_order_id IS NULL
    OR p_expected_version IS NULL
    OR p_machine_id IS NULL
    OR p_requested_start IS NULL
    OR p_primary_worker_id IS NULL
    OR p_planned_quantity IS NULL
    OR p_planned_quantity <= 0
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PREVIEW_INPUT_INVALID'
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
  v_worker_ids := ARRAY[p_primary_worker_id] || v_assistants;
  IF cardinality(v_assistants) <> cardinality(
      COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[])
    )
    OR cardinality(v_assistants) > 20
    OR p_primary_worker_id = ANY(v_assistants)
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PREVIEW_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_profile.org_id;
  IF NOT FOUND
    OR v_order.version <> p_expected_version
    OR v_order.workflow_status NOT IN ('READY_TO_SCHEDULE', 'SCHEDULED')
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_ORDER_STATE_CONFLICT'
      USING ERRCODE = 'PT409';
  END IF;
  IF p_planned_quantity <> v_order.requested_quantity THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_WHOLE_ORDER_QUANTITY_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;
  IF p_requested_start <= clock_timestamp() THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_NEW_START_MUST_BE_FUTURE'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT * INTO v_machine
  FROM public.wos_production_machines machine
  WHERE machine.id = p_machine_id
    AND machine.organization_id = v_profile.org_id;
  IF NOT FOUND OR v_machine.is_active IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT count(*) INTO v_worker_count
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.is_active = true
    AND worker.id = ANY(v_worker_ids);
  IF v_worker_count <> cardinality(v_worker_ids) THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_WORKER_NOT_ACTIVE_OR_CROSS_ORG'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT * INTO v_acceptance
  FROM public.wos_v1_scheduling_acceptances acceptance
  WHERE acceptance.organization_id = v_profile.org_id
    AND acceptance.order_id = p_order_id
    AND acceptance.status = 'CURRENT'
    AND acceptance.production_version_label = v_order.version_label;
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

  v_plan := public.wos_v1_schedule_plan(
    v_profile.org_id,
    p_machine_id,
    p_requested_start,
    p_planned_quantity
  );
  v_conflicts := public.wos_v1_schedule_plan_conflicts(
    v_profile.org_id,
    p_order_id,
    p_machine_id,
    v_worker_ids,
    v_plan
  );

  RETURN jsonb_build_object(
    'status', 'OK',
    'schedulable', jsonb_array_length(v_conflicts) = 0,
    'orderId', p_order_id,
    'expectedVersion', p_expected_version,
    'workflowStatus', v_order.workflow_status,
    'machine', jsonb_build_object(
      'id', v_machine.id,
      'machineName', v_machine.machine_name,
      'machineCode', v_machine.machine_code,
      'configurationRevision', v_machine.configuration_revision
    ),
    'primaryWorkerId', p_primary_worker_id,
    'assistantWorkerIds', to_jsonb(v_assistants),
    'plannedQuantity', p_planned_quantity,
    'plan', v_plan,
    'conflicts', v_conflicts,
    'productionStarted', false,
    'canStart', false
  );
END;
$preview_schedule$;

REVOKE ALL ON FUNCTION public.wos_v1_preview_schedule_revision(
  uuid, integer, uuid, timestamptz, uuid, uuid[], integer
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_preview_schedule_revision(
  uuid, integer, uuid, timestamptz, uuid, uuid[], integer
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_publish_internal_v2(
  p_operation text,
  p_order_id uuid,
  p_expected_version integer,
  p_expected_schedule_revision integer,
  p_request_id uuid,
  p_machine_id uuid,
  p_requested_start timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $publish_v2$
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
  v_worker_ids uuid[];
  v_note text := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_fingerprint text;
  v_proof_digest text;
  v_proof_verified_at timestamptz;
  v_plan jsonb;
  v_conflicts jsonb;
  v_conflict jsonb;
  v_lock_key text;
  v_scheduled_start timestamptz;
  v_scheduled_end timestamptz;
  v_effective_minutes integer;
  v_working_day_count integer;
  v_segment_count integer;
  v_configuration_snapshot jsonb;
  v_previous_revision integer := 0;
  v_next_revision integer;
  v_next_version integer;
  v_worker_count integer;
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
    OR p_requested_start IS NULL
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
  v_worker_ids := ARRAY[p_primary_worker_id] || v_assistants;

  IF cardinality(v_assistants) <> cardinality(
      COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[])
    )
    OR cardinality(v_assistants) > 20
    OR p_primary_worker_id = ANY(v_assistants)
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
    'requestedStart', p_requested_start,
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

  SELECT * INTO v_machine
  FROM public.wos_production_machines machine
  WHERE machine.id = p_machine_id
    AND machine.organization_id = v_profile.org_id
  FOR SHARE;
  IF NOT FOUND OR v_machine.is_active IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT count(*) INTO v_worker_count
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.is_active = true
    AND worker.id = ANY(v_worker_ids);
  IF v_worker_count <> cardinality(v_worker_ids) THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_WORKER_NOT_ACTIVE_OR_CROSS_ORG'
      USING ERRCODE = 'PT409';
  END IF;
  PERFORM 1
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.id = ANY(v_worker_ids)
  ORDER BY worker.id
  FOR SHARE;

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
  IF p_requested_start <= clock_timestamp() THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_NEW_START_MUST_BE_FUTURE'
      USING ERRCODE = 'PT409';
  END IF;

  FOR v_lock_key IN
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
      FROM unnest(v_worker_ids) worker_id
    ) keys
    ORDER BY key
  LOOP
    PERFORM pg_advisory_xact_lock(
      hashtextextended(v_lock_key, 0)
    );
  END LOOP;

  v_plan := public.wos_v1_schedule_plan(
    v_profile.org_id,
    p_machine_id,
    p_requested_start,
    p_planned_quantity
  );
  v_conflicts := public.wos_v1_schedule_plan_conflicts(
    v_profile.org_id,
    p_order_id,
    p_machine_id,
    v_worker_ids,
    v_plan
  );

  IF jsonb_array_length(v_conflicts) > 0 THEN
    v_conflict := v_conflicts -> 0;
    RAISE EXCEPTION USING
      ERRCODE = 'PT409',
      MESSAGE = CASE v_conflict ->> 'resourceType'
        WHEN 'MACHINE'
          THEN 'WOS_V1_SCHEDULE_MACHINE_TIME_CONFLICT'
        ELSE 'WOS_V1_SCHEDULE_WORKER_TIME_CONFLICT'
      END,
      DETAIL = (v_conflict ->> 'resourceLabel')
        || ' | ' || (v_conflict ->> 'scheduledStart')
        || ' -> ' || (v_conflict ->> 'scheduledEnd')
        || ' | ' || (v_conflict ->> 'conflictingOrderNumber');
  END IF;

  v_scheduled_start := (v_plan ->> 'scheduledStart')::timestamptz;
  v_scheduled_end := (v_plan ->> 'scheduledEnd')::timestamptz;
  v_effective_minutes := (v_plan ->> 'effectiveMinutes')::integer;
  v_working_day_count := (v_plan ->> 'workingDayCount')::integer;
  v_segment_count := (v_plan ->> 'segmentCount')::integer;
  v_configuration_snapshot := jsonb_build_object(
    'machineId', v_machine.id,
    'machineName', v_machine.machine_name,
    'machineCode', v_machine.machine_code,
    'configurationRevision', v_machine.configuration_revision,
    'capacityPerHour', v_machine.capacity_per_hour,
    'capacitySource', v_machine.capacity_source,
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
      WHERE schedule_window.organization_id = v_profile.org_id
        AND schedule_window.machine_id = v_machine.id
    ), '[]'::jsonb)
  );

  IF v_previous.id IS NOT NULL THEN
    UPDATE public.wos_production_schedule_resources resource
    SET status = 'RELEASED',
        released_at = clock_timestamp()
    WHERE resource.organization_id = v_profile.org_id
      AND resource.schedule_revision_id = v_previous.id
      AND resource.status = 'ACTIVE';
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
    requested_start,
    scheduled_start,
    scheduled_end,
    start_adjusted,
    start_adjustment_reason,
    timezone,
    shift_code,
    effective_minutes,
    estimated_hours,
    working_day_count,
    segment_count,
    primary_worker_id,
    primary_worker_name_snapshot,
    primary_worker_code_snapshot,
    primary_worker_role_snapshot,
    assistant_worker_ids,
    planned_quantity,
    capacity_per_hour_snapshot,
    capacity_quantity,
    capacity_source,
    proof_set_digest,
    baseline_id,
    acceptance_request_id,
    request_id,
    previous_revision_id,
    created_by_profile_id,
    note,
    configuration_snapshot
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
    p_requested_start,
    v_scheduled_start,
    v_scheduled_end,
    (v_plan ->> 'startAdjusted')::boolean,
    v_plan ->> 'startAdjustmentReason',
    'Asia/Shanghai',
    v_plan ->> 'shiftCode',
    v_effective_minutes,
    round(v_effective_minutes::numeric / 60, 2),
    v_working_day_count,
    v_segment_count,
    worker.id,
    worker.employee_name,
    worker.employee_code,
    worker.worker_role,
    v_assistants,
    p_planned_quantity,
    v_machine.capacity_per_hour,
    (v_plan ->> 'capacityQuantity')::integer,
    v_machine.capacity_source,
    v_proof_digest,
    v_acceptance.baseline_id,
    v_acceptance.request_id,
    p_request_id,
    v_latest_revision.id,
    v_profile.id,
    v_note,
    v_configuration_snapshot
  FROM public.wos_workshop_workers worker
  WHERE worker.id = p_primary_worker_id
    AND worker.organization_id = v_profile.org_id
    AND worker.is_active = true
  RETURNING * INTO v_revision;

  IF v_revision.id IS NULL THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_WORKER_NOT_ACTIVE_OR_CROSS_ORG'
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_production_schedule_segments (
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
  )
  SELECT
    v_profile.org_id,
    v_revision.id,
    (segment ->> 'sequence')::integer,
    (segment ->> 'workDate')::date,
    (segment ->> 'weekday')::smallint,
    NULLIF(segment ->> 'sourceWindowId', '')::uuid,
    (segment ->> 'windowLocalStartTime')::time,
    (segment ->> 'windowLocalEndTime')::time,
    (segment ->> 'scheduledStart')::timestamptz,
    (segment ->> 'scheduledEnd')::timestamptz,
    (segment ->> 'effectiveMinutes')::integer,
    (segment ->> 'capacityPerHour')::integer
  FROM jsonb_array_elements(v_plan -> 'segments') segment;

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
    AND worker.id = ANY(v_worker_ids);

  INSERT INTO public.wos_production_schedule_resources (
    organization_id,
    order_id,
    schedule_revision_id,
    segment_id,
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
    segment.id,
    'MACHINE',
    v_machine.id,
    segment.scheduled_start,
    segment.scheduled_end,
    'ACTIVE'
  FROM public.wos_production_schedule_segments segment
  WHERE segment.schedule_revision_id = v_revision.id
  UNION ALL
  SELECT
    v_profile.org_id,
    p_order_id,
    v_revision.id,
    segment.id,
    'WORKER',
    worker_id,
    segment.scheduled_start,
    segment.scheduled_end,
    'ACTIVE'
  FROM public.wos_production_schedule_segments segment
  CROSS JOIN unnest(v_worker_ids) worker_id
  WHERE segment.schedule_revision_id = v_revision.id;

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
      'requestedStart', p_requested_start,
      'scheduledStart', v_scheduled_start,
      'scheduledEnd', v_scheduled_end,
      'effectiveMinutes', v_effective_minutes,
      'workingDayCount', v_working_day_count,
      'segmentCount', v_segment_count,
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
$publish_v2$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_publish_internal_v2(
  text, uuid, integer, integer, uuid, uuid, timestamptz, uuid, uuid[],
  integer, text
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_publish_schedule_revision_v2(
  p_order_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_machine_id uuid,
  p_requested_start timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer,
  p_note text DEFAULT NULL
) RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $publish_wrapper_v2$
  SELECT public.wos_v1_schedule_publish_internal_v2(
    'PUBLISH_SCHEDULE',
    p_order_id,
    p_expected_version,
    NULL,
    p_request_id,
    p_machine_id,
    p_requested_start,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_planned_quantity,
    p_note
  );
$publish_wrapper_v2$;

REVOKE ALL ON FUNCTION public.wos_v1_publish_schedule_revision_v2(
  uuid, integer, uuid, uuid, timestamptz, uuid, uuid[], integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_publish_schedule_revision_v2(
  uuid, integer, uuid, uuid, timestamptz, uuid, uuid[], integer, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_reschedule_schedule_revision_v2(
  p_order_id uuid,
  p_expected_version integer,
  p_expected_schedule_revision integer,
  p_request_id uuid,
  p_machine_id uuid,
  p_requested_start timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer,
  p_note text
) RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $reschedule_wrapper_v2$
  SELECT public.wos_v1_schedule_publish_internal_v2(
    'RESCHEDULE_SCHEDULE',
    p_order_id,
    p_expected_version,
    p_expected_schedule_revision,
    p_request_id,
    p_machine_id,
    p_requested_start,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_planned_quantity,
    p_note
  );
$reschedule_wrapper_v2$;

REVOKE ALL ON FUNCTION public.wos_v1_reschedule_schedule_revision_v2(
  uuid, integer, integer, uuid, uuid, timestamptz, uuid, uuid[], integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_reschedule_schedule_revision_v2(
  uuid, integer, integer, uuid, uuid, timestamptz, uuid, uuid[], integer, text
) TO authenticated;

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
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $legacy_publish_wrapper$
DECLARE
  v_result jsonb;
BEGIN
  v_result := public.wos_v1_publish_schedule_revision_v2(
    p_order_id,
    p_expected_version,
    p_request_id,
    p_machine_id,
    p_scheduled_start,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_planned_quantity,
    p_note
  );
  RETURN v_result;
END;
$legacy_publish_wrapper$;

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
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $legacy_reschedule_wrapper$
DECLARE
  v_result jsonb;
BEGIN
  v_result := public.wos_v1_reschedule_schedule_revision_v2(
    p_order_id,
    p_expected_version,
    p_expected_schedule_revision,
    p_request_id,
    p_machine_id,
    p_scheduled_start,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_planned_quantity,
    p_note
  );
  RETURN v_result;
END;
$legacy_reschedule_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_reschedule_schedule_revision(
  uuid, integer, integer, uuid, uuid, timestamptz, timestamptz, uuid,
  uuid[], integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_reschedule_schedule_revision(
  uuid, integer, integer, uuid, uuid, timestamptz, timestamptz, uuid,
  uuid[], integer, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_board()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $schedule_board_v2$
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
      revision.effective_minutes,
      revision.estimated_hours,
      revision.working_day_count,
      revision.segment_count,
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
              'effectiveMinutes', joined.effective_minutes,
              'estimatedHours', joined.estimated_hours,
              'workingDayCount', joined.working_day_count,
              'segmentCount', joined.segment_count,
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
$schedule_board_v2$;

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
AS $schedule_summaries_v2$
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
        'effectiveMinutes', revision.effective_minutes,
        'estimatedHours', revision.estimated_hours,
        'workingDayCount', revision.working_day_count,
        'segmentCount', revision.segment_count,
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
$schedule_summaries_v2$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_summaries(uuid[])
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_schedule_summaries(uuid[])
  TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
