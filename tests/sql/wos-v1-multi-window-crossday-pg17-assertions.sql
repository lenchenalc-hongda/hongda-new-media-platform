\set ON_ERROR_STOP 1

INSERT INTO public.wos_production_machines (
  id,
  organization_id,
  machine_name,
  machine_code,
  is_active,
  capacity_per_hour,
  capacity_source,
  capacity_entered_by_profile_id,
  created_by_profile_id,
  updated_by_profile_id
) VALUES (
  '19000000-0000-4000-8000-000000000019',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '19号机',
  '19',
  true,
  50,
  'MANUAL_ESTIMATE',
  '88888888-8888-4888-8888-888888888888',
  '88888888-8888-4888-8888-888888888888',
  '88888888-8888-4888-8888-888888888888'
)
ON CONFLICT (id) DO UPDATE
SET capacity_per_hour = 50,
    is_active = true;

INSERT INTO public.wos_production_machines (
  id,
  organization_id,
  machine_name,
  machine_code,
  is_active,
  capacity_per_hour,
  capacity_source,
  capacity_entered_by_profile_id,
  created_by_profile_id,
  updated_by_profile_id
) VALUES (
  '19000000-0000-4000-8000-000000000020',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '无时段测试机',
  'NO-WINDOW',
  true,
  50,
  'MANUAL_ESTIMATE',
  '88888888-8888-4888-8888-888888888888',
  '88888888-8888-4888-8888-888888888888',
  '88888888-8888-4888-8888-888888888888'
)
ON CONFLICT (id) DO UPDATE
SET capacity_per_hour = 50,
    is_active = true;

DELETE FROM public.wos_production_machine_windows
WHERE machine_id = '19000000-0000-4000-8000-000000000020';

DELETE FROM public.wos_production_machine_windows
WHERE machine_id = '19000000-0000-4000-8000-000000000019';

INSERT INTO public.wos_production_machine_windows (
  organization_id,
  machine_id,
  weekday,
  local_start_time,
  local_end_time
)
SELECT
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '19000000-0000-4000-8000-000000000019',
  weekday,
  work_window.start_time,
  work_window.end_time
FROM generate_series(1, 6) weekday
CROSS JOIN (
  VALUES
    ('07:30'::time, '11:45'::time),
    ('13:45'::time, '17:30'::time)
) work_window(start_time, end_time);

DO $plan_assertions$
DECLARE
  v_plan jsonb;
  v_midday_plan jsonb;
  v_sunday_plan jsonb;
  v_year_plan jsonb;
  v_first_segment jsonb;
  v_last_segment jsonb;
BEGIN
  SELECT public.wos_v1_schedule_plan(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '19000000-0000-4000-8000-000000000019',
    '2026-12-07 07:30:00+08'::timestamptz,
    3500
  ) INTO v_plan;

  IF (v_plan ->> 'requiredMinutes')::integer <> 4200
    OR (v_plan ->> 'effectiveMinutes')::integer <> 4200
    OR (v_plan ->> 'effectiveHours')::numeric <> 70
    OR (v_plan ->> 'workingDayCount')::integer <> 9
    OR (v_plan ->> 'segmentCount')::integer <> 18
  THEN
    RAISE EXCEPTION 'MACHINE_19_SUMMARY_MISMATCH: %', v_plan;
  END IF;

  IF (v_plan ->> 'scheduledStart')::timestamptz
      <> '2026-12-07 07:30:00+08'::timestamptz
    OR (v_plan ->> 'scheduledEnd')::timestamptz
      <> '2026-12-16 15:30:00+08'::timestamptz
  THEN
    RAISE EXCEPTION 'MACHINE_19_START_END_MISMATCH: %', v_plan;
  END IF;

  v_first_segment := v_plan -> 'segments' -> 0;
  v_last_segment := v_plan -> 'segments' -> 17;
  IF (v_first_segment ->> 'scheduledStart')::timestamptz
      <> '2026-12-07 07:30:00+08'::timestamptz
    OR (v_first_segment ->> 'scheduledEnd')::timestamptz
      <> '2026-12-07 11:45:00+08'::timestamptz
    OR (v_first_segment ->> 'effectiveMinutes')::integer <> 255
    OR (v_last_segment ->> 'scheduledStart')::timestamptz
      <> '2026-12-16 13:45:00+08'::timestamptz
    OR (v_last_segment ->> 'scheduledEnd')::timestamptz
      <> '2026-12-16 15:30:00+08'::timestamptz
    OR (v_last_segment ->> 'effectiveMinutes')::integer <> 105
  THEN
    RAISE EXCEPTION 'MACHINE_19_SEGMENT_BOUNDARY_MISMATCH';
  END IF;

  IF 255::numeric * 50 / 60 <> 212.5
    OR 225::numeric * 50 / 60 <> 187.5
    OR floor(480::numeric * 50 / 60) <> 400
    OR (v_plan ->> 'capacityQuantity')::integer <> 3500
  THEN
    RAISE EXCEPTION 'CAPACITY_ROUNDING_PARITY_MISMATCH';
  END IF;

  SELECT public.wos_v1_schedule_plan(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '19000000-0000-4000-8000-000000000019',
    '2026-12-07 12:00:00+08'::timestamptz,
    3500
  ) INTO v_midday_plan;
  IF (v_midday_plan ->> 'scheduledStart')::timestamptz
      <> '2026-12-07 13:45:00+08'::timestamptz
    OR (v_midday_plan ->> 'startAdjusted')::boolean IS DISTINCT FROM true
  THEN
    RAISE EXCEPTION 'MIDDAY_ADJUSTMENT_MISMATCH: %', v_midday_plan;
  END IF;

  SELECT public.wos_v1_schedule_plan(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '19000000-0000-4000-8000-000000000019',
    '2026-12-13 09:00:00+08'::timestamptz,
    3500
  ) INTO v_sunday_plan;
  IF (v_sunday_plan ->> 'scheduledStart')::timestamptz
      <> '2026-12-14 07:30:00+08'::timestamptz
  THEN
    RAISE EXCEPTION 'SUNDAY_EXCLUSION_MISMATCH: %', v_sunday_plan;
  END IF;

  SELECT public.wos_v1_schedule_plan(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '19000000-0000-4000-8000-000000000019',
    '2026-12-28 07:30:00+08'::timestamptz,
    3500
  ) INTO v_year_plan;
  IF (v_year_plan ->> 'scheduledEnd')::timestamptz
      <> '2027-01-06 15:30:00+08'::timestamptz
  THEN
    RAISE EXCEPTION 'CROSS_YEAR_MISMATCH: %', v_year_plan;
  END IF;
END;
$plan_assertions$;

DO $missing_window_assertion$
BEGIN
  BEGIN
    PERFORM public.wos_v1_schedule_plan(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      '19000000-0000-4000-8000-000000000020',
      '2026-12-07 07:30:00+08'::timestamptz,
      3500
    );
    RAISE EXCEPTION 'MISSING_WINDOW_PLAN_WAS_ALLOWED';
  EXCEPTION
    WHEN SQLSTATE 'PT409' THEN
      IF SQLERRM <> 'WOS_V1_SCHEDULE_WORK_WINDOWS_MISSING' THEN
        RAISE;
      END IF;
  END;
END;
$missing_window_assertion$;

DO $conflict_assertions$
DECLARE
  v_plan jsonb;
  v_conflicts jsonb;
  v_revision_id uuid;
  v_segment_id uuid;
  v_order_id uuid;
  v_mid_start timestamptz;
  v_mid_end timestamptz;
  v_last_start timestamptz;
  v_last_end timestamptz;
  v_machine_conflict text;
  v_first_machine text;
  v_first_worker text;
  v_last_machine text;
BEGIN
  SELECT public.wos_v1_schedule_plan(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '19000000-0000-4000-8000-000000000019',
    '2026-12-07 07:30:00+08'::timestamptz,
    3500
  ) INTO v_plan;

  SELECT
    revision.id,
    (v_plan -> 'segments' -> 5 ->> 'scheduledStart')::timestamptz,
    (v_plan -> 'segments' -> 5 ->> 'scheduledEnd')::timestamptz,
    (v_plan -> 'segments' -> 17 ->> 'scheduledStart')::timestamptz,
    (v_plan -> 'segments' -> 17 ->> 'scheduledEnd')::timestamptz,
    revision.order_id,
    segment.id
  INTO
    v_revision_id,
    v_mid_start,
    v_mid_end,
    v_last_start,
    v_last_end,
    v_order_id,
    v_segment_id
  FROM public.wos_production_schedule_revisions revision
  JOIN public.wos_production_schedule_segments segment
    ON segment.schedule_revision_id = revision.id
  LIMIT 1;

  IF v_revision_id IS NULL THEN
    RAISE EXCEPTION 'CONFLICT_FIXTURE_REVISION_MISSING';
  END IF;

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
  ) VALUES
    (
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      v_order_id,
      v_revision_id,
      v_segment_id,
      'MACHINE',
      '19000000-0000-4000-8000-000000000019',
      v_mid_start,
      v_mid_end,
      'ACTIVE'
    ),
    (
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      v_order_id,
      v_revision_id,
      v_segment_id,
      'WORKER',
      '19000000-0000-4000-8000-000000000099',
      v_mid_start,
      v_mid_end,
      'ACTIVE'
    );

  v_conflicts := public.wos_v1_schedule_plan_conflicts(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '19000000-0000-4000-8000-000000000099',
    '19000000-0000-4000-8000-000000000019',
    ARRAY['19000000-0000-4000-8000-000000000099']::uuid[],
    v_plan
  );
  IF jsonb_array_length(v_conflicts) <> 2 THEN
    RAISE EXCEPTION 'MIDDLE_DAY_CONFLICT_MISMATCH: %', v_conflicts;
  END IF;
  SELECT value ->> 'resourceType'
  INTO v_first_machine
  FROM jsonb_array_elements(v_conflicts)
  WHERE value ->> 'resourceType' = 'MACHINE';
  SELECT value ->> 'resourceType'
  INTO v_first_worker
  FROM jsonb_array_elements(v_conflicts)
  WHERE value ->> 'resourceType' = 'WORKER';
  IF v_first_machine IS DISTINCT FROM 'MACHINE'
    OR v_first_worker IS DISTINCT FROM 'WORKER'
  THEN
    RAISE EXCEPTION 'MIDDLE_DAY_RESOURCE_TYPES_MISMATCH';
  END IF;

  UPDATE public.wos_production_schedule_resources
  SET active_from = v_last_start,
      active_to = v_last_end
  WHERE schedule_revision_id = v_revision_id
    AND order_id = v_order_id
    AND resource_id IN (
      '19000000-0000-4000-8000-000000000019',
      '19000000-0000-4000-8000-000000000099'
    );

  v_conflicts := public.wos_v1_schedule_plan_conflicts(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '19000000-0000-4000-8000-000000000099',
    '19000000-0000-4000-8000-000000000019',
    ARRAY['19000000-0000-4000-8000-000000000099']::uuid[],
    v_plan
  );
  IF jsonb_array_length(v_conflicts) <> 2 THEN
    RAISE EXCEPTION 'LAST_DAY_CONFLICT_MISMATCH: %', v_conflicts;
  END IF;
  SELECT value ->> 'resourceType'
  INTO v_last_machine
  FROM jsonb_array_elements(v_conflicts)
  WHERE value ->> 'resourceType' = 'MACHINE';
  IF v_last_machine IS DISTINCT FROM 'MACHINE' THEN
    RAISE EXCEPTION 'LAST_DAY_MACHINE_CONFLICT_MISSING';
  END IF;

  DELETE FROM public.wos_production_schedule_resources
  WHERE schedule_revision_id = v_revision_id
    AND order_id = v_order_id
    AND resource_id IN (
      '19000000-0000-4000-8000-000000000019',
      '19000000-0000-4000-8000-000000000099'
    );
END;
$conflict_assertions$;

SELECT 'WOS_V1_MULTI_WINDOW_19_MACHINE_PLAN=PASS' AS assertion;
SELECT 'WOS_V1_MULTI_WINDOW_MULTI_SEGMENT_CONFLICTS=PASS' AS assertion;
