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
  '18000000-0000-4000-8000-000000000001',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'Legacy Single Window Press',
  'LEGACY-ONE',
  true,
  1000,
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
  '18000000-0000-4000-8000-000000000001',
  weekday,
  '09:00'::time,
  '17:00'::time
FROM generate_series(1, 6) weekday;

INSERT INTO public.wos_v1_scheduling_acceptances (
  id,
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
  '17000000-0000-4000-8000-000000000001',
  '17000000-0000-4000-8000-000000000002',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '33333333-3333-4333-8333-333333333333',
  14,
  15,
  'V1',
  'aaaaaaaa-1111-4111-8111-111111111201',
  '61000000-0000-4000-8000-000000000301',
  repeat('a', 64),
  'CURRENT',
  '88888888-8888-4888-8888-888888888888',
  'Legacy single-window upgrade fixture.'
);

UPDATE public.wos_production_orders
SET workflow_status = 'SCHEDULED',
    version = 15
WHERE id = '33333333-3333-4333-8333-333333333333';

INSERT INTO public.wos_production_schedule_revisions (
  id,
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
  created_by_profile_id,
  note
)
SELECT
  '17000000-0000-4000-8000-000000000003',
  production_order.organization_id,
  production_order.id,
  14,
  15,
  production_order.version_label,
  1,
  'CURRENT',
  '18000000-0000-4000-8000-000000000001',
  'Legacy Single Window Press',
  'LEGACY-ONE',
  ((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 10)::timestamp
    AT TIME ZONE 'Asia/Shanghai' + interval '9 hours',
  ((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 10)::timestamp
    AT TIME ZONE 'Asia/Shanghai' + interval '17 hours',
  'Asia/Shanghai',
  (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 10)::text
    || ' 09:00-17:00'),
  '60000000-0000-4000-8000-000000000101',
  'PR321 Legacy Worker',
  'PR321-W-001',
  'PRODUCTION_WORKER',
  ARRAY[]::uuid[],
  production_order.requested_quantity,
  8,
  1000,
  8000,
  'MANUAL_ESTIMATE',
  repeat('a', 64),
  'aaaaaaaa-1111-4111-8111-111111111201',
  '17000000-0000-4000-8000-000000000002',
  '17000000-0000-4000-8000-000000000004',
  '88888888-8888-4888-8888-888888888888',
  'Legacy single-window schedule preserved through upgrade.'
FROM public.wos_production_orders production_order
WHERE production_order.id =
  '33333333-3333-4333-8333-333333333333';

INSERT INTO public.wos_production_schedule_workers (
  organization_id,
  schedule_revision_id,
  worker_id,
  worker_name_snapshot,
  worker_code_snapshot,
  worker_role_snapshot,
  assignment_role
) VALUES (
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '17000000-0000-4000-8000-000000000003',
  '60000000-0000-4000-8000-000000000101',
  'PR321 Legacy Worker',
  'PR321-W-001',
  'PRODUCTION_WORKER',
  'PRIMARY'
);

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
  revision.organization_id,
  revision.order_id,
  revision.id,
  resource.resource_type,
  resource.resource_id,
  revision.scheduled_start,
  revision.scheduled_end,
  'ACTIVE'
FROM public.wos_production_schedule_revisions revision
CROSS JOIN (
  VALUES
    (
      'MACHINE'::text,
      '18000000-0000-4000-8000-000000000001'::uuid
    ),
    (
      'WORKER'::text,
      '60000000-0000-4000-8000-000000000101'::uuid
    )
) resource(resource_type, resource_id)
WHERE revision.id = '17000000-0000-4000-8000-000000000003';
