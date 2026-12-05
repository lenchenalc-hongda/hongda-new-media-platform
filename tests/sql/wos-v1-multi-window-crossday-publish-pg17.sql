\set ON_ERROR_STOP 1

INSERT INTO public.wos_workshop_workers (
  id,
  organization_id,
  employee_name,
  employee_code,
  worker_role,
  is_active,
  created_by_profile_id,
  updated_by_profile_id
) VALUES (
  '60000000-0000-4000-8000-000000000106',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'QA Multi Segment Producer',
  'QA-106',
  'PRODUCTION_WORKER',
  true,
  '88888888-8888-4888-8888-888888888888',
  '88888888-8888-4888-8888-888888888888'
);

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
  '19000000-0000-4000-8000-000000000021',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'QA Multi Segment Press',
  'QA-MULTI-21',
  true,
  10,
  'MANUAL_ESTIMATE',
  '88888888-8888-4888-8888-888888888888',
  '88888888-8888-4888-8888-888888888888',
  '88888888-8888-4888-8888-888888888888'
);

INSERT INTO public.wos_production_machine_windows (
  organization_id,
  machine_id,
  weekday,
  local_start_time,
  local_end_time
)
SELECT
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '19000000-0000-4000-8000-000000000021',
  weekday,
  work_window.start_time,
  work_window.end_time
FROM generate_series(1, 6) weekday
CROSS JOIN (
  VALUES
    ('07:30'::time, '11:45'::time),
    ('13:45'::time, '17:30'::time)
) work_window(start_time, end_time);

DO $multi_segment_publish$
DECLARE
  v_order_id uuid;
  v_order_version integer;
  v_quantity integer;
  v_config_revision integer;
  v_publish jsonb;
  v_replay jsonb;
  v_reschedule jsonb;
  v_revision_id uuid;
  v_segment_count integer;
  v_working_day_count integer;
  v_active_resources integer;
  v_released_resources integer;
  v_total_segments integer;
  v_current_revisions integer;
BEGIN
  SELECT id, version, requested_quantity
  INTO v_order_id, v_order_version, v_quantity
  FROM public.wos_production_orders
  WHERE id IN (
    '33333333-3333-4333-8333-333333333335',
    '33333333-3333-4333-8333-333333333336'
  )
    AND workflow_status = 'READY_TO_SCHEDULE'
  LIMIT 1;

  IF v_order_id IS NULL THEN
    RAISE EXCEPTION 'MULTI_SEGMENT_READY_ORDER_MISSING';
  END IF;

  SELECT configuration_revision
  INTO v_config_revision
  FROM public.wos_production_machines
  WHERE id = '19000000-0000-4000-8000-000000000021';

  PERFORM set_config(
    'request.jwt.claim.sub',
    '20202020-2020-4020-8020-202020202020',
    false
  );

  BEGIN
    PERFORM public.wos_v1_publish_schedule_revision_v3(
      v_order_id,
      v_order_version,
      '67000000-0000-4000-8000-000000000099',
      '19000000-0000-4000-8000-000000000021',
      v_config_revision + 1,
      '2027-05-10 07:30:00+08'::timestamptz,
      '60000000-0000-4000-8000-000000000106',
      ARRAY[]::uuid[],
      v_quantity,
      'PG17 stale preview must reject.'
    );
    RAISE EXCEPTION 'STALE_PREVIEW_WAS_ALLOWED';
  EXCEPTION
    WHEN SQLSTATE 'PT409' THEN
      IF SQLERRM <> 'WOS_V1_SCHEDULE_PREVIEW_STALE' THEN
        RAISE;
      END IF;
  END;

  BEGIN
    PERFORM public.wos_v1_publish_schedule_revision(
      v_order_id,
      v_order_version,
      '67000000-0000-4000-8000-000000000098',
      '19000000-0000-4000-8000-000000000021',
      '2027-05-10 07:30:00+08'::timestamptz,
      '2027-05-10 15:30:00+08'::timestamptz,
      '60000000-0000-4000-8000-000000000106',
      ARRAY[]::uuid[],
      v_quantity,
      'Legacy multi-window must reject.'
    );
    RAISE EXCEPTION 'LEGACY_MULTI_WINDOW_WAS_ALLOWED';
  EXCEPTION
    WHEN SQLSTATE 'PT409' THEN
      IF SQLERRM <> 'WOS_V1_SCHEDULE_MACHINE_VERSIONED_RPC_REQUIRED' THEN
        RAISE;
      END IF;
  END;

  v_publish := public.wos_v1_publish_schedule_revision_v3(
    v_order_id,
    v_order_version,
    '67000000-0000-4000-8000-000000000001',
    '19000000-0000-4000-8000-000000000021',
    v_config_revision,
    '2027-05-10 07:30:00+08'::timestamptz,
    '60000000-0000-4000-8000-000000000106',
    ARRAY[]::uuid[],
    v_quantity,
    'PG17 multi-segment publish.'
  );

  v_revision_id := (
    v_publish #>> '{schedule,id}'
  )::uuid;
  v_segment_count := (
    v_publish #>> '{schedule,segmentCount}'
  )::integer;
  v_working_day_count := (
    v_publish #>> '{schedule,workingDayCount}'
  )::integer;
  IF v_publish ->> 'status' <> 'APPLIED'
    OR v_publish ->> 'workflowStatus' <> 'SCHEDULED'
    OR v_segment_count <> 3
    OR v_working_day_count <> 2
    OR (v_publish #>> '{schedule,effectiveMinutes}')::integer
      <> ceil(v_quantity::numeric * 60 / 10)::integer
  THEN
    RAISE EXCEPTION 'MULTI_SEGMENT_PUBLISH_MISMATCH: %', v_publish;
  END IF;

  SELECT count(*) INTO v_active_resources
  FROM public.wos_production_schedule_resources
  WHERE schedule_revision_id = v_revision_id
    AND status = 'ACTIVE';
  IF v_active_resources <> 6 THEN
    RAISE EXCEPTION 'MULTI_SEGMENT_ACTIVE_RESOURCE_MISMATCH: %',
      v_active_resources;
  END IF;

  v_replay := public.wos_v1_publish_schedule_revision_v3(
    v_order_id,
    v_order_version,
    '67000000-0000-4000-8000-000000000001',
    '19000000-0000-4000-8000-000000000021',
    v_config_revision,
    '2027-05-10 07:30:00+08'::timestamptz,
    '60000000-0000-4000-8000-000000000106',
    ARRAY[]::uuid[],
    v_quantity,
    'PG17 multi-segment publish.'
  );
  IF v_replay ->> 'status' <> 'REPLAYED' THEN
    RAISE EXCEPTION 'MULTI_SEGMENT_IDEMPOTENCY_MISMATCH: %', v_replay;
  END IF;
  IF (
    SELECT count(*)
    FROM public.wos_production_schedule_segments
    WHERE schedule_revision_id = v_revision_id
  ) <> 3 THEN
    RAISE EXCEPTION 'MULTI_SEGMENT_IDEMPOTENCY_DUPLICATED_SEGMENTS';
  END IF;

  v_reschedule := public.wos_v1_reschedule_schedule_revision_v3(
    v_order_id,
    v_order_version + 1,
    1,
    '67000000-0000-4000-8000-000000000002',
    '19000000-0000-4000-8000-000000000021',
    v_config_revision,
    '2027-05-17 07:30:00+08'::timestamptz,
    '60000000-0000-4000-8000-000000000106',
    ARRAY[]::uuid[],
    v_quantity,
    'PG17 full revision reschedule.'
  );
  IF v_reschedule ->> 'status' <> 'APPLIED'
    OR (v_reschedule ->> 'scheduleRevision')::integer <> 2
    OR (v_reschedule #>> '{schedule,segmentCount}')::integer <> 3
  THEN
    RAISE EXCEPTION 'MULTI_SEGMENT_RESCHEDULE_MISMATCH: %', v_reschedule;
  END IF;

  SELECT count(*) INTO v_current_revisions
  FROM public.wos_production_schedule_revisions
  WHERE order_id = v_order_id
    AND status = 'CURRENT';
  IF v_current_revisions <> 1 THEN
    RAISE EXCEPTION 'MULTI_SEGMENT_CURRENT_REVISION_MISMATCH';
  END IF;

  SELECT count(*) INTO v_total_segments
  FROM public.wos_production_schedule_segments segment
  JOIN public.wos_production_schedule_revisions revision
    ON revision.id = segment.schedule_revision_id
  WHERE revision.order_id = v_order_id;
  IF v_total_segments <> 6 THEN
    RAISE EXCEPTION 'MULTI_SEGMENT_HISTORY_NOT_PRESERVED: %',
      v_total_segments;
  END IF;

  SELECT count(*) INTO v_released_resources
  FROM public.wos_production_schedule_resources resource
  JOIN public.wos_production_schedule_revisions revision
    ON revision.id = resource.schedule_revision_id
  WHERE revision.order_id = v_order_id
    AND revision.revision = 1
    AND resource.status = 'RELEASED';
  SELECT count(*) INTO v_active_resources
  FROM public.wos_production_schedule_resources resource
  JOIN public.wos_production_schedule_revisions revision
    ON revision.id = resource.schedule_revision_id
  WHERE revision.order_id = v_order_id
    AND revision.revision = 2
    AND resource.status = 'ACTIVE';
  IF v_released_resources <> 6 OR v_active_resources <> 6 THEN
    RAISE EXCEPTION 'MULTI_SEGMENT_RESCHEDULE_RESOURCE_MISMATCH';
  END IF;

  BEGIN
    PERFORM public.wos_v1_reschedule_schedule_revision_v3(
      v_order_id,
      v_order_version + 2,
      2,
      '67000000-0000-4000-8000-000000000003',
      '19000000-0000-4000-8000-000000000021',
      v_config_revision,
      '2020-01-01 07:30:00+08'::timestamptz,
      '60000000-0000-4000-8000-000000000106',
      ARRAY[]::uuid[],
      v_quantity,
      'PG17 failed reschedule preserves data.'
    );
    RAISE EXCEPTION 'MULTI_SEGMENT_FAILED_RESCHEDULE_WAS_ALLOWED';
  EXCEPTION
    WHEN SQLSTATE 'PT409' THEN
      IF SQLERRM <> 'WOS_V1_SCHEDULE_NEW_START_MUST_BE_FUTURE' THEN
        RAISE;
      END IF;
  END;

  SELECT count(*) INTO v_active_resources
  FROM public.wos_production_schedule_resources resource
  JOIN public.wos_production_schedule_revisions revision
    ON revision.id = resource.schedule_revision_id
  WHERE revision.order_id = v_order_id
    AND revision.revision = 2
    AND resource.status = 'ACTIVE';
  IF v_active_resources <> 6 THEN
    RAISE EXCEPTION 'FAILED_RESCHEDULE_RELEASED_OLD_RESOURCES';
  END IF;

  PERFORM public.wos_v1_invalidate_current_schedule(
    v_order_id,
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '88888888-8888-4888-8888-888888888888',
    'PG17 invalidation releases every segment.'
  );

  IF EXISTS (
    SELECT 1
    FROM public.wos_production_schedule_resources resource
    JOIN public.wos_production_schedule_revisions revision
      ON revision.id = resource.schedule_revision_id
    WHERE revision.order_id = v_order_id
      AND resource.status = 'ACTIVE'
  ) THEN
    RAISE EXCEPTION 'MULTI_SEGMENT_INVALIDATION_LEFT_ACTIVE_RESOURCES';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.wos_production_schedule_revisions
    WHERE order_id = v_order_id
      AND revision = 2
      AND status = 'CANCELLED'
  ) THEN
    RAISE EXCEPTION 'MULTI_SEGMENT_INVALIDATION_REVISION_STATUS_MISMATCH';
  END IF;

  -- Restore the synthetic order to the pre-test ready state so later
  -- concurrency assertions can reuse the same fixture. This is test-only.
  UPDATE public.wos_v1_scheduling_acceptances
  SET status = 'CURRENT',
      cancelled_at = NULL,
      cancelled_by_profile_id = NULL,
      cancel_reason = NULL
  WHERE id = (
    SELECT id
    FROM public.wos_v1_scheduling_acceptances
    WHERE order_id = v_order_id
    ORDER BY created_at DESC
    LIMIT 1
  );
  UPDATE public.wos_production_orders
  SET workflow_status = 'READY_TO_SCHEDULE',
      version = v_order_version,
      updated_at = clock_timestamp()
  WHERE id = v_order_id;
END;
$multi_segment_publish$;

SELECT 'WOS_V1_MULTI_SEGMENT_ATOMIC_PUBLISH=PASS' AS assertion;
SELECT 'WOS_V1_MULTI_SEGMENT_ATOMIC_RESCHEDULE=PASS' AS assertion;
SELECT 'WOS_V1_MULTI_SEGMENT_INVALIDATION_RELEASE=PASS' AS assertion;
