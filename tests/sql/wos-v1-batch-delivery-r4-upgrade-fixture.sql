BEGIN;

ALTER TABLE public.wos_production_orders
  DISABLE TRIGGER wos_batch_terminal_transition_guard;

INSERT INTO public.wos_production_tasks (
  id,
  organization_id,
  order_id,
  task_number,
  version_label,
  target_quantity,
  status,
  created_by_profile_id
) VALUES (
  '4a000000-0000-4000-8000-000000000099',
  '10000000-0000-4000-8000-000000000001',
  '40000000-0000-4000-8000-000000000001',
  'T9',
  'V1',
  10,
  'COMPLETED',
  '20000000-0000-4000-8000-000000000001'
);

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
  '4b000000-0000-4000-8000-000000000099',
  '10000000-0000-4000-8000-000000000001',
  '40000000-0000-4000-8000-000000000001',
  '4a000000-0000-4000-8000-000000000099',
  1,
  'CURRENT',
  '60000000-0000-4000-8000-000000000019',
  1,
  '2026-01-01T00:00:00Z',
  '2026-01-01T00:00:00Z',
  '2026-01-01T01:00:00Z',
  10,
  60,
  1,
  1,
  '61000000-0000-4000-8000-000000000001',
  ARRAY[]::uuid[],
  0,
  repeat('a', 64),
  '{}'::jsonb,
  '20000000-0000-4000-8000-000000000001'
);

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
  '4c000000-0000-4000-8000-000000000099',
  '10000000-0000-4000-8000-000000000001',
  '40000000-0000-4000-8000-000000000001',
  '4a000000-0000-4000-8000-000000000099',
  '4b000000-0000-4000-8000-000000000099',
  '60000000-0000-4000-8000-000000000019',
  '61000000-0000-4000-8000-000000000001',
  ARRAY[]::uuid[],
  0,
  repeat('a', 64),
  'ACTIVE',
  '20000000-0000-4000-8000-000000000001',
  'Pre-R4 upgrade fixture.'
);

INSERT INTO public.wos_task_runs (
  id,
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
  ended_at,
  started_by_profile_id,
  ended_by_profile_id,
  actual_workers_held
) VALUES (
  '4d000000-0000-4000-8000-000000000099',
  '10000000-0000-4000-8000-000000000001',
  '40000000-0000-4000-8000-000000000001',
  '4a000000-0000-4000-8000-000000000099',
  1,
  '4c000000-0000-4000-8000-000000000099',
  '4b000000-0000-4000-8000-000000000099',
  '60000000-0000-4000-8000-000000000019',
  '61000000-0000-4000-8000-000000000001',
  ARRAY[]::uuid[],
  'ENDED',
  false,
  '2026-01-01T00:00:00Z',
  '2026-01-01T01:00:00Z',
  '20000000-0000-4000-8000-000000000002',
  '20000000-0000-4000-8000-000000000002',
  true
);

UPDATE public.wos_production_tasks
SET execution_sealed = true
WHERE id = '4a000000-0000-4000-8000-000000000099';

UPDATE public.wos_production_orders
SET workflow_status = 'CLOSED'
WHERE id = '40000000-0000-4000-8000-000000000001';

ALTER TABLE public.wos_production_orders
  ENABLE TRIGGER wos_batch_terminal_transition_guard;

INSERT INTO public.wos_v1_batch_delivery_receipts (
  request_id,
  organization_id,
  operation,
  aggregate_id,
  actor_profile_id,
  payload_fingerprint,
  response_json
) VALUES (
  '4e000000-0000-4000-8000-000000000099',
  '10000000-0000-4000-8000-000000000001',
  'FINISH_TASK',
  '4a000000-0000-4000-8000-000000000099',
  '20000000-0000-4000-8000-000000000002',
  public.wos_v1_batch_fingerprint(
    'FINISH_TASK',
    '4a000000-0000-4000-8000-000000000099',
    jsonb_build_object(
      'taskId', '4a000000-0000-4000-8000-000000000099'::uuid,
      'runId', '4d000000-0000-4000-8000-000000000099'::uuid,
      'finishMode', 'NORMAL',
      'reason', NULL,
      'finishedAt', '2026-01-01T01:00:00Z'::timestamptz
    )
  ),
  jsonb_build_object(
    'status', 'COMPLETED',
    'taskId', '4a000000-0000-4000-8000-000000000099'::uuid,
    'runId', '4d000000-0000-4000-8000-000000000099'::uuid,
    'goodQuantity', 10,
    'defectQuantity', 0,
    'shortageQuantity', 0,
    'machineHeld', false,
    'parentOrderAutoClosed', false
  )
);

COMMIT;
