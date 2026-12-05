\set ON_ERROR_STOP 1

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS full_name text;
ALTER TABLE public.wos_production_orders
  ADD COLUMN IF NOT EXISTS priority text NOT NULL DEFAULT 'MEDIUM',
  ADD COLUMN IF NOT EXISTS is_urgent boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS planned_ship_date date;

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
  '60000000-0000-4000-8000-000000000101',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'PR321 Legacy Worker',
  'PR321-W-001',
  'PRODUCTION_WORKER',
  true,
  '88888888-8888-4888-8888-888888888888',
  '88888888-8888-4888-8888-888888888888'
);

UPDATE public.wos_production_orders
SET workflow_status = 'READY_TO_START',
    version = 14,
    version_label = 'V1',
    priority = 'HIGH',
    planned_ship_date = (clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 5
WHERE id = '33333333-3333-4333-8333-333333333333';

INSERT INTO public.wos_production_assignments (
  id,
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
  '70000000-0000-4000-8000-000000000101',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '33333333-3333-4333-8333-333333333333',
  14,
  'V1',
  '60000000-0000-4000-8000-000000000101',
  ARRAY[]::uuid[],
  1,
  'ACTIVE',
  '88888888-8888-4888-8888-888888888888',
  'PR #321 upgrade fixture assignment.',
  '70000000-0000-4000-8000-000000000102'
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
  workshop_proof_set_digest,
  office_post_order_version,
  workshop_post_order_version
) VALUES (
  'aaaaaaaa-1111-4111-8111-111111111201',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'PRODUCTION_ORDER',
  '33333333-3333-4333-8333-333333333333',
  'V1',
  'CURRENT',
  '11111111-1111-4111-8111-111111111111',
  '22222222-2222-4222-8222-222222222222',
  clock_timestamp() - interval '5 minutes',
  clock_timestamp() - interval '4 minutes',
  repeat('a', 64),
  repeat('a', 64),
  12,
  13
);

INSERT INTO public.wos_visual_baseline_items (
  baseline_id,
  reference_image_id,
  display_order,
  is_required
) VALUES
  (
    'aaaaaaaa-1111-4111-8111-111111111201',
    '41111111-1111-4111-8111-111111111111',
    0,
    true
  ),
  (
    'aaaaaaaa-1111-4111-8111-111111111201',
    '42222222-2222-4222-8222-222222222222',
    1,
    true
  ),
  (
    'aaaaaaaa-1111-4111-8111-111111111201',
    '43333333-3333-4333-8333-333333333333',
    2,
    true
  ),
  (
    'aaaaaaaa-1111-4111-8111-111111111201',
    '44444444-4444-4444-8444-444444444444',
    3,
    true
  );

INSERT INTO public.wos_v1_m2_receipts (
  request_id,
  organization_id,
  order_id,
  actor_profile_id,
  action,
  expected_version,
  payload_fingerprint,
  before_spec_digest,
  after_spec_digest,
  receipt_digest,
  production_version_label,
  result_json
) VALUES (
  '61000000-0000-4000-8000-000000000301',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '33333333-3333-4333-8333-333333333333',
  '22222222-2222-4222-8222-222222222222',
  'FINAL_READINESS_CONFIRM',
  13,
  repeat('b', 64),
  repeat('c', 64),
  repeat('d', 64),
  repeat('e', 64),
  'V1',
  jsonb_build_object(
    'baselineId', 'aaaaaaaa-1111-4111-8111-111111111201',
    'workflowStatus', 'READY_TO_START'
  )
);

INSERT INTO public.wos_v1_start_releases (
  request_id,
  organization_id,
  order_id,
  baseline_id,
  actor_profile_id,
  expected_version,
  payload_fingerprint,
  proof_set_digest,
  office_profile_id,
  workshop_profile_id,
  result_json
) VALUES (
  '62000000-0000-4000-8000-000000000301',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '33333333-3333-4333-8333-333333333333',
  'aaaaaaaa-1111-4111-8111-111111111201',
  '88888888-8888-4888-8888-888888888888',
  13,
  repeat('f', 64),
  repeat('a', 64),
  '11111111-1111-4111-8111-111111111111',
  '22222222-2222-4222-8222-222222222222',
  jsonb_build_object('status', 'AUTHORIZED', 'workflowStatus', 'READY_TO_START')
);

CREATE OR REPLACE FUNCTION public.wos_formal_upgrade_fingerprint()
RETURNS text
LANGUAGE sql
STABLE
SET search_path = ''
AS $fingerprint$
  SELECT md5(jsonb_build_object(
    'orders', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_production_orders row
    ),
    'assignments', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_production_assignments row
    ),
    'workers', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_workshop_workers row
    ),
    'images', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_reference_images row
    ),
    'baselines', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.id)
      FROM public.wos_visual_baselines row
    ),
    'baselineItems', (
      SELECT jsonb_agg(
        to_jsonb(row)
        ORDER BY row.baseline_id, row.display_order
      )
      FROM public.wos_visual_baseline_items row
    ),
    'proofs', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.image_id)
      FROM public.wos_verified_image_proofs row
    ),
    'm2Receipts', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.request_id)
      FROM public.wos_v1_m2_receipts row
    ),
    'startReleases', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.request_id)
      FROM public.wos_v1_start_releases row
    ),
    'history', (
      SELECT jsonb_agg(to_jsonb(row) ORDER BY row.created_at, row.id)
      FROM public.wos_status_history row
    )
  )::text)
$fingerprint$;

CREATE TABLE IF NOT EXISTS public.wos_formal_upgrade_evidence (
  id integer PRIMARY KEY CHECK (id = 1),
  before_fingerprint text NOT NULL,
  captured_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

INSERT INTO public.wos_formal_upgrade_evidence (id, before_fingerprint)
VALUES (1, public.wos_formal_upgrade_fingerprint());
