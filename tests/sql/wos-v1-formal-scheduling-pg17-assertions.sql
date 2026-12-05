-- PG17 assertions for WOS formal scheduling V1.
-- The fixture is synthetic and must never run against Production.

\set ON_ERROR_STOP 1

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS full_name text;
ALTER TABLE public.wos_production_orders
  ADD COLUMN IF NOT EXISTS priority text NOT NULL DEFAULT 'MEDIUM',
  ADD COLUMN IF NOT EXISTS is_urgent boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS planned_ship_date date,
  ADD COLUMN IF NOT EXISTS incoming_material_quantity integer,
  ADD COLUMN IF NOT EXISTS project_owner_profile_id uuid;

UPDATE public.wos_production_orders
SET priority = 'HIGH',
    is_urgent = false,
    planned_ship_date = ((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 5)
WHERE id = '33333333-3333-4333-8333-333333333333';

INSERT INTO public.wos_workshop_workers (
  id,
  organization_id,
  employee_name,
  employee_code,
  worker_role,
  is_active,
  created_by_profile_id,
  updated_by_profile_id
) VALUES
  (
    '60000000-0000-4000-8000-000000000001',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'QA 主生产人',
    'QA-001',
    'PRODUCTION_WORKER',
    true,
    '88888888-8888-4888-8888-888888888888',
    '88888888-8888-4888-8888-888888888888'
  ),
  (
    '60000000-0000-4000-8000-000000000002',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'QA 临时工',
    'QA-002',
    'TEMPORARY',
    true,
    '88888888-8888-4888-8888-888888888888',
    '88888888-8888-4888-8888-888888888888'
  );

-- Complete the real M2 command chain on the first synthetic order.
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
DO $$
DECLARE
  result jsonb;
  expected integer := 7;
BEGIN
  result := public.wos_v1_m2_action(
    '33333333-3333-4333-8333-333333333333',
    expected,
    '61000000-0000-4000-8000-000000000001',
    'MATERIAL_RECORD',
    jsonb_build_object(
      'productionVersionLabel', 'V1',
      'note', 'PG17 synthetic film arrival.',
      'resourceType', 'FILM',
      'resourceStatus', 'ARRIVED',
      'arrivedAt', clock_timestamp() - interval '20 minutes',
      'physicalCheckAttested', true
    )
  );
  IF result->>'status' <> 'APPLIED' THEN
    RAISE EXCEPTION 'SCHEDULING_M2_FILM_FAILED: %', result;
  END IF;

  result := public.wos_v1_m2_action(
    '33333333-3333-4333-8333-333333333333',
    8,
    '61000000-0000-4000-8000-000000000002',
    'MATERIAL_RECORD',
    jsonb_build_object(
      'productionVersionLabel', 'V1',
      'note', 'PG17 synthetic fixture arrival.',
      'resourceType', 'FIXTURE',
      'resourceStatus', 'ARRIVED',
      'arrivedAt', clock_timestamp() - interval '19 minutes',
      'physicalCheckAttested', true
    )
  );
  IF result->>'status' <> 'APPLIED' THEN
    RAISE EXCEPTION 'SCHEDULING_M2_FIXTURE_FAILED: %', result;
  END IF;

  result := public.wos_v1_m2_action(
    '33333333-3333-4333-8333-333333333333',
    9,
    '61000000-0000-4000-8000-000000000003',
    'MATERIAL_RECORD',
    jsonb_build_object(
      'productionVersionLabel', 'V1',
      'note', 'PG17 synthetic incoming material.',
      'resourceType', 'INCOMING_MATERIAL',
      'resourceStatus', 'ARRIVED',
      'arrivedAt', clock_timestamp() - interval '18 minutes',
      'quantityExpected', 100,
      'quantityArrived', 100,
      'physicalCheckAttested', true
    )
  );
  IF result->>'status' <> 'APPLIED' THEN
    RAISE EXCEPTION 'SCHEDULING_M2_INCOMING_FAILED: %', result;
  END IF;

  result := public.wos_v1_m2_action(
    '33333333-3333-4333-8333-333333333333',
    10,
    '61000000-0000-4000-8000-000000000004',
    'MATERIAL_RECORD',
    jsonb_build_object(
      'productionVersionLabel', 'V1',
      'note', 'PG17 synthetic signed sample.',
      'resourceType', 'SIGNED_SAMPLE',
      'resourceStatus', 'PHYSICAL_SAMPLE_RECEIVED',
      'arrivedAt', clock_timestamp() - interval '17 minutes',
      'physicalCheckAttested', true
    )
  );
  IF result->>'status' <> 'APPLIED' THEN
    RAISE EXCEPTION 'SCHEDULING_M2_SAMPLE_FAILED: %', result;
  END IF;
END;
$$;
SELECT set_config(
  'request.jwt.claim.sub',
  '10101010-1010-4010-8010-101010101010',
  false
);
DO $$
DECLARE
  result jsonb;
  image_ids jsonb;
BEGIN
  SELECT jsonb_agg(id::text ORDER BY category)
  INTO image_ids
  FROM public.wos_reference_images
  WHERE entity_id = '33333333-3333-4333-8333-333333333333'
    AND version_label = 'V1'
    AND image_status = 'READY';

  result := public.wos_v1_m2_action(
    '33333333-3333-4333-8333-333333333333',
    11,
    '61000000-0000-4000-8000-000000000005',
    'BASELINE_SELECT',
    jsonb_build_object(
      'productionVersionLabel', 'V1',
      'note', 'PG17 synthetic current image baseline.',
      'imageIds', image_ids
    )
  );
  IF result->>'status' <> 'APPLIED' THEN
    RAISE EXCEPTION 'SCHEDULING_M2_BASELINE_FAILED: %', result;
  END IF;

  result := public.wos_v1_m2_action(
    '33333333-3333-4333-8333-333333333333',
    12,
    '61000000-0000-4000-8000-000000000006',
    'BASELINE_OFFICE_CONFIRM',
    jsonb_build_object(
      'productionVersionLabel', 'V1',
      'note', 'PG17 synthetic Office signoff.',
      'baselineId', result->>'baselineId'
    )
  );
  IF result->>'status' <> 'APPLIED' THEN
    RAISE EXCEPTION 'SCHEDULING_M2_OFFICE_FAILED: %', result;
  END IF;
END;
$$;
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
DO $$
DECLARE
  result jsonb;
  baseline_id uuid;
BEGIN
  SELECT id INTO baseline_id
  FROM public.wos_visual_baselines
  WHERE entity_id = '33333333-3333-4333-8333-333333333333'
    AND version_label = 'V1'
    AND status = 'CURRENT';

  result := public.wos_v1_m2_action(
    '33333333-3333-4333-8333-333333333333',
    13,
    '61000000-0000-4000-8000-000000000007',
    'BASELINE_WORKSHOP_CONFIRM',
    jsonb_build_object(
      'productionVersionLabel', 'V1',
      'note', 'PG17 synthetic Workshop signoff.',
      'baselineId', baseline_id
    )
  );
  IF result->>'status' <> 'APPLIED' THEN
    RAISE EXCEPTION 'SCHEDULING_M2_WORKSHOP_FAILED: %', result;
  END IF;

  result := public.wos_v1_m2_action(
    '33333333-3333-4333-8333-333333333333',
    14,
    '61000000-0000-4000-8000-000000000008',
    'FINAL_READINESS_CONFIRM',
    jsonb_build_object(
      'productionVersionLabel', 'V1',
      'note', 'PG17 synthetic final readiness confirmation.',
      'baselineId', baseline_id,
      'physicalCheckAttested', true,
      'filmArrivedAt', clock_timestamp() - interval '6 minutes',
      'fixtureArrivedAt', clock_timestamp() - interval '5 minutes',
      'incomingArrivedAt', clock_timestamp() - interval '4 minutes',
      'signedSampleArrivedAt', clock_timestamp() - interval '3 minutes',
      'quantityExpected', 100,
      'quantityArrived', 100
    )
  );
  IF result->>'status' <> 'APPLIED'
    OR result->>'workflowStatus' <> 'READINESS_CHECK'
    OR (result->>'version')::integer <> 15
  THEN
    RAISE EXCEPTION 'SCHEDULING_M2_FINAL_FAILED: %', result;
  END IF;
END;
$$;
-- Legacy READINESS_CHECK -> READY_TO_START is blocked before scheduling.
DO $$
BEGIN
  BEGIN
    UPDATE public.wos_production_orders
    SET workflow_status = 'READY_TO_START'
    WHERE id = '33333333-3333-4333-8333-333333333333'
      AND workflow_status = 'READINESS_CHECK';
    RAISE EXCEPTION 'SCHEDULING_OLD_START_BYPASS_WAS_NOT_BLOCKED';
  EXCEPTION
    WHEN SQLSTATE 'PT409' THEN
      IF SQLERRM <> 'WOS_V1_SCHEDULING_ACCEPTANCE_REQUIRED' THEN
        RAISE;
      END IF;
  END;
END;
$$;

-- Existing assignment remains current across pure scheduling version changes.
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SELECT public.wos_v1_workshop_assignment_save(
  '33333333-3333-4333-8333-333333333333',
  15,
  'V1',
  0,
  '60000000-0000-4000-8000-000000000001',
  ARRAY[]::uuid[],
  NULL,
  '60000000-0000-4000-8000-000000000003'
);
-- Machine configuration requires Manager/Admin.
SELECT set_config(
  'request.jwt.claim.sub',
  '80808080-8080-4080-8080-808080808080',
  false
);
DO $$
DECLARE
  result jsonb;
BEGIN
  result := public.wos_v1_schedule_save_machine(
    NULL,
    'QA 合成印刷机 A',
    'QA-PRESS-A',
    true,
    1000,
    ARRAY[1, 2, 3, 4, 5, 6, 7]::smallint[],
    '09:00'::time,
    '18:00'::time,
    '62000000-0000-4000-8000-000000000001'
  );
  IF result->>'status' <> 'SAVED'
    OR result#>>'{machine,capacitySource}' <> 'MANUAL_ESTIMATE'
  THEN
    RAISE EXCEPTION 'SCHEDULING_MACHINE_SAVE_FAILED: %', result;
  END IF;

  result := public.wos_v1_schedule_save_machine(
    NULL,
    'QA 合成印刷机 B',
    'QA-PRESS-B',
    true,
    1000,
    ARRAY[1, 2, 3, 4, 5, 6, 7]::smallint[],
    '09:00'::time,
    '18:00'::time,
    '62000000-0000-4000-8000-000000000002'
  );
  IF result->>'status' <> 'SAVED' THEN
    RAISE EXCEPTION 'SCHEDULING_SECOND_MACHINE_SAVE_FAILED: %', result;
  END IF;
END;
$$;
-- Operator cannot accept for scheduling.
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
DO $$
BEGIN
  BEGIN
    PERFORM public.wos_v1_accept_for_scheduling(
      '33333333-3333-4333-8333-333333333333',
      15,
      '62000000-0000-4000-8000-000000000003',
      (
        SELECT id
        FROM public.wos_visual_baselines
        WHERE entity_id = '33333333-3333-4333-8333-333333333333'
          AND status = 'CURRENT'
      ),
      NULL
    );
    RAISE EXCEPTION 'SCHEDULING_OPERATOR_ACCEPT_WAS_NOT_DENIED';
  EXCEPTION
    WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$$;

-- Manager accepts and a strict replay survives the changed order version/state.
SELECT set_config(
  'request.jwt.claim.sub',
  '80808080-8080-4080-8080-808080808080',
  false
);
DO $$
DECLARE
  result jsonb;
  replay jsonb;
  baseline_id uuid;
  stale_rejected boolean := false;
BEGIN
  SELECT id INTO baseline_id
  FROM public.wos_visual_baselines
  WHERE entity_id = '33333333-3333-4333-8333-333333333333'
    AND status = 'CURRENT';

  UPDATE public.wos_v1_m2_receipts
  SET after_spec_digest = repeat('0', 64)
  WHERE request_id = '61000000-0000-4000-8000-000000000008';
  BEGIN
    PERFORM public.wos_v1_accept_for_scheduling(
      '33333333-3333-4333-8333-333333333333',
      15,
      '62000000-0000-4000-8000-000000000011',
      baseline_id,
      NULL
    );
    RAISE EXCEPTION 'SCHEDULING_STALE_SPEC_ACCEPT_WAS_NOT_DENIED';
  EXCEPTION
    WHEN SQLSTATE 'PT409' THEN
      stale_rejected := true;
  END;
  IF stale_rejected IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'SCHEDULING_STALE_SPEC_ACCEPT_WAS_NOT_DENIED';
  END IF;
  UPDATE public.wos_v1_m2_receipts
  SET after_spec_digest = public.wos_v1_m2_spec_digest(
    '33333333-3333-4333-8333-333333333333'
  )
  WHERE request_id = '61000000-0000-4000-8000-000000000008';

  result := public.wos_v1_accept_for_scheduling(
    '33333333-3333-4333-8333-333333333333',
    15,
    '62000000-0000-4000-8000-000000000004',
    baseline_id,
    repeat('N', 500)
  );
  IF result->>'status' <> 'APPLIED'
    OR result->>'workflowStatus' <> 'READY_TO_SCHEDULE'
    OR (result->>'version')::integer <> 16
  THEN
    RAISE EXCEPTION 'SCHEDULING_ACCEPT_FAILED: %', result;
  END IF;

  replay := public.wos_v1_accept_for_scheduling(
    '33333333-3333-4333-8333-333333333333',
    15,
    '62000000-0000-4000-8000-000000000004',
    baseline_id,
    repeat('N', 500)
  );
  IF replay->>'status' <> 'REPLAYED'
    OR (replay->>'version')::integer <> 16
  THEN
    RAISE EXCEPTION 'SCHEDULING_ACCEPT_REPLAY_FAILED: %', replay;
  END IF;
END;
$$;

SELECT set_config(
  'request.jwt.claim.sub',
  '10101010-1010-4010-8010-101010101010',
  false
);
DO $$
BEGIN
  BEGIN
    PERFORM public.wos_v1_schedule_worker_list();
    RAISE EXCEPTION 'SCHEDULING_SALES_WORKER_ROSTER_WAS_ALLOWED';
  EXCEPTION
    WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$$;
-- Assignment remains CURRENT after acceptance advanced only the transaction version.
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
DO $$
DECLARE
  result jsonb;
BEGIN
  result := public.wos_v1_workshop_assignment_get(
    '33333333-3333-4333-8333-333333333333'
  );
  IF result->>'status' <> 'CURRENT'
    OR (SELECT count(*) FROM public.wos_production_assignment_history
        WHERE order_id = '33333333-3333-4333-8333-333333333333') <> 1
  THEN
    RAISE EXCEPTION 'SCHEDULING_ASSIGNMENT_VERSION_CONTINUITY_FAILED';
  END IF;
END;
$$;
-- First publication, replay, and pure M2 continuity.
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
DO $$
DECLARE
  result jsonb;
  replay jsonb;
  machine_id uuid;
  original_receipt jsonb;
BEGIN
  SELECT id INTO machine_id
  FROM public.wos_production_machines
  WHERE machine_code = 'QA-PRESS-A';
  SELECT to_jsonb(receipt) INTO original_receipt
  FROM public.wos_v1_m2_receipts receipt
  WHERE request_id = '61000000-0000-4000-8000-000000000008';

  result := public.wos_v1_publish_schedule_revision(
    '33333333-3333-4333-8333-333333333333',
    16,
    '62000000-0000-4000-8000-000000000005',
    machine_id,
    (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
      + time '09:00') AT TIME ZONE 'Asia/Shanghai',
    (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
      + time '10:00') AT TIME ZONE 'Asia/Shanghai',
    '60000000-0000-4000-8000-000000000001',
    ARRAY[]::uuid[],
    100,
    NULL
  );
  IF result->>'status' <> 'APPLIED'
    OR result->>'workflowStatus' <> 'SCHEDULED'
    OR (result->>'version')::integer <> 17
    OR (result->>'scheduleRevision')::integer <> 1
  THEN
    RAISE EXCEPTION 'SCHEDULING_PUBLISH_FAILED: %', result;
  END IF;

  replay := public.wos_v1_publish_schedule_revision(
    '33333333-3333-4333-8333-333333333333',
    16,
    '62000000-0000-4000-8000-000000000005',
    machine_id,
    (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
      + time '09:00') AT TIME ZONE 'Asia/Shanghai',
    (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
      + time '10:00') AT TIME ZONE 'Asia/Shanghai',
    '60000000-0000-4000-8000-000000000001',
    ARRAY[]::uuid[],
    100,
    NULL
  );
  IF replay->>'status' <> 'REPLAYED'
    OR (replay->>'version')::integer <> 17
    OR (
      SELECT count(*)
      FROM public.wos_production_schedule_revisions
      WHERE order_id = '33333333-3333-4333-8333-333333333333'
    ) <> 1
  THEN
    RAISE EXCEPTION 'SCHEDULING_PUBLISH_REPLAY_FAILED: %', replay;
  END IF;

  IF original_receipt IS DISTINCT FROM (
    SELECT to_jsonb(receipt)
    FROM public.wos_v1_m2_receipts receipt
    WHERE request_id = '61000000-0000-4000-8000-000000000008'
  ) OR NOT EXISTS (
    SELECT 1
    FROM public.wos_visual_baselines
    WHERE entity_id = '33333333-3333-4333-8333-333333333333'
      AND status = 'CURRENT'
      AND confirmed_by_office_profile_id IS NOT NULL
      AND confirmed_by_workshop_profile_id IS NOT NULL
      AND office_proof_set_digest = workshop_proof_set_digest
  ) THEN
    RAISE EXCEPTION 'SCHEDULING_M2_CONTINUITY_FAILED';
  END IF;
END;
$$;
-- Reschedule creates V2, releases V1 resources, and keeps assignment version continuity.
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
DO $$
DECLARE
  result jsonb;
  machine_id uuid;
BEGIN
  SELECT id INTO machine_id
  FROM public.wos_production_machines
  WHERE machine_code = 'QA-PRESS-A';

  result := public.wos_v1_reschedule_schedule_revision(
    '33333333-3333-4333-8333-333333333333',
    17,
    1,
    '62000000-0000-4000-8000-000000000006',
    machine_id,
    (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
      + time '10:00') AT TIME ZONE 'Asia/Shanghai',
    (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
      + time '11:00') AT TIME ZONE 'Asia/Shanghai',
    '60000000-0000-4000-8000-000000000001',
    ARRAY[]::uuid[],
    100,
    'PG17 synthetic reschedule retains M2 evidence.'
  );
  IF result->>'status' <> 'APPLIED'
    OR (result->>'version')::integer <> 18
    OR (result->>'scheduleRevision')::integer <> 2
  THEN
    RAISE EXCEPTION 'SCHEDULING_RESCHEDULE_FAILED: %', result;
  END IF;

  IF (
    SELECT count(*)
    FROM public.wos_production_schedule_revisions
    WHERE order_id = '33333333-3333-4333-8333-333333333333'
      AND status = 'CURRENT'
  ) <> 1
    OR (
      SELECT count(*)
      FROM public.wos_production_schedule_resources resource
      JOIN public.wos_production_schedule_revisions revision
        ON revision.id = resource.schedule_revision_id
      WHERE revision.order_id = '33333333-3333-4333-8333-333333333333'
        AND revision.revision = 1
        AND resource.status = 'RELEASED'
    ) <> 2
    OR (
      SELECT count(*)
      FROM public.wos_production_assignment_history
      WHERE order_id = '33333333-3333-4333-8333-333333333333'
    ) <> 1
  THEN
    RAISE EXCEPTION 'SCHEDULING_RESCHEDULE_HISTORY_INVALID';
  END IF;
END;
$$;
-- Prepare a second synthetic order at READINESS_CHECK with complete current proof.
INSERT INTO public.wos_production_orders (
  id,
  organization_id,
  order_number,
  workflow_status,
  version,
  version_label,
  customer_id,
  customer_name_snapshot,
  product_name,
  product_material,
  surface_treatment,
  pattern_scope,
  seam_tolerance,
  position_reference,
  customer_acceptance_standard,
  packaging_method,
  carton_quantity,
  label_marking_rule,
  requested_quantity,
  current_batch_quantity,
  priority,
  is_urgent,
  planned_ship_date
) VALUES (
  '33333333-3333-4333-8333-333333333334',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'WOS-SCHEDULING-CONFLICT-002',
  'READINESS_CHECK',
  15,
  'V1',
  NULL,
  'QA CONFLICT CUSTOMER',
  'QA CONFLICT PRODUCT',
  'QA MATERIAL',
  'QA SURFACE',
  'FULL',
  '1mm',
  'QA position',
  'QA acceptance',
  'QA packaging',
  50,
  'QA label',
  100,
  100,
  'HIGH',
  false,
  (clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 5
);

INSERT INTO public.wos_reference_images (
  id,
  organization_id,
  entity_type,
  entity_id,
  category,
  version_label,
  image_status,
  storage_bucket,
  storage_path
) VALUES
  (
    '41111111-1111-4111-8111-111111111112',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'PRODUCTION_ORDER',
    '33333333-3333-4333-8333-333333333334',
    'PRODUCT',
    'V1',
    'READY',
    'wos-private',
    'organizations/qa/conflict-product.png'
  ),
  (
    '42222222-2222-4222-8222-222222222223',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'PRODUCTION_ORDER',
    '33333333-3333-4333-8333-333333333334',
    'FILM_PATTERN',
    'V1',
    'READY',
    'wos-private',
    'organizations/qa/conflict-film.png'
  ),
  (
    '43333333-3333-4333-8333-333333333334',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'PRODUCTION_ORDER',
    '33333333-3333-4333-8333-333333333334',
    'SIGNED_SAMPLE',
    'V1',
    'READY',
    'wos-private',
    'organizations/qa/conflict-signed.png'
  ),
  (
    '44444444-4444-4444-8444-444444444445',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'PRODUCTION_ORDER',
    '33333333-3333-4333-8333-333333333334',
    'CUSTOMER_APPROVED_SAMPLE',
    'V1',
    'READY',
    'wos-private',
    'organizations/qa/conflict-customer.png'
  );

INSERT INTO storage.objects (
  id,
  bucket_id,
  name,
  version,
  updated_at,
  owner_id,
  is_delete_marker
) VALUES
  (
    '51111111-1111-4111-8111-111111111112',
    'wos-private',
    'organizations/qa/conflict-product.png',
    'v1',
    now(),
    '10101010-1010-4010-8010-101010101010',
    false
  ),
  (
    '52222222-2222-4222-8222-222222222223',
    'wos-private',
    'organizations/qa/conflict-film.png',
    'v1',
    now(),
    '10101010-1010-4010-8010-101010101010',
    false
  ),
  (
    '53333333-3333-4333-8333-333333333334',
    'wos-private',
    'organizations/qa/conflict-signed.png',
    'v1',
    now(),
    '10101010-1010-4010-8010-101010101010',
    false
  ),
  (
    '54444444-4444-4444-8444-444444444445',
    'wos-private',
    'organizations/qa/conflict-customer.png',
    'v1',
    now(),
    '10101010-1010-4010-8010-101010101010',
    false
  );

INSERT INTO public.wos_verified_image_proofs (
  image_id,
  organization_id,
  order_id,
  storage_bucket,
  storage_path,
  storage_object_id,
  storage_object_version,
  storage_object_updated_at,
  actor_user_id,
  verified_sha256,
  verified_at,
  expires_at
)
SELECT
  image.id,
  image.organization_id,
  image.entity_id,
  image.storage_bucket,
  image.storage_path,
  object.id,
  object.version,
  object.updated_at,
  '10101010-1010-4010-8010-101010101010',
  encode(sha256(convert_to(image.id::text, 'UTF8')), 'hex'),
  now() - interval '1 minute',
  now() + interval '1 hour'
FROM public.wos_reference_images image
JOIN storage.objects object ON object.name = image.storage_path
WHERE image.entity_id = '33333333-3333-4333-8333-333333333334';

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
  office_post_order_version,
  workshop_post_order_version,
  superseded_at
) VALUES (
  'aaaaaaaa-1111-4111-8111-111111111112',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'PRODUCTION_ORDER',
  '33333333-3333-4333-8333-333333333334',
  'V1',
  'CURRENT',
  '11111111-1111-4111-8111-111111111111',
  '22222222-2222-4222-8222-222222222222',
  clock_timestamp() - interval '5 minutes',
  clock_timestamp() - interval '4 minutes',
  13,
  14,
  NULL
);

INSERT INTO public.wos_visual_baseline_items (
  baseline_id,
  reference_image_id,
  display_order,
  is_required
) VALUES
  (
    'aaaaaaaa-1111-4111-8111-111111111112',
    '41111111-1111-4111-8111-111111111112',
    0,
    true
  ),
  (
    'aaaaaaaa-1111-4111-8111-111111111112',
    '42222222-2222-4222-8222-222222222223',
    1,
    true
  ),
  (
    'aaaaaaaa-1111-4111-8111-111111111112',
    '43333333-3333-4333-8333-333333333334',
    2,
    true
  ),
  (
    'aaaaaaaa-1111-4111-8111-111111111112',
    '44444444-4444-4444-8444-444444444445',
    3,
    true
  );

DO $$
DECLARE
  proof text;
BEGIN
  SELECT proof_digest INTO proof
  FROM public.wos_v1_m2_checked_proof_set(
    '33333333-3333-4333-8333-333333333334',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'aaaaaaaa-1111-4111-8111-111111111112',
    'V1'
  );

  UPDATE public.wos_visual_baselines
  SET office_proof_set_digest = proof,
      workshop_proof_set_digest = proof
  WHERE id = 'aaaaaaaa-1111-4111-8111-111111111112';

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
    '61000000-0000-4000-8000-000000000108',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '33333333-3333-4333-8333-333333333334',
    '22222222-2222-4222-8222-222222222222',
    'FINAL_READINESS_CONFIRM',
    14,
    repeat('a', 64),
    repeat('b', 64),
    public.wos_v1_m2_spec_digest(
      '33333333-3333-4333-8333-333333333334'
    ),
    repeat('d', 64),
    'V1',
    jsonb_build_object(
      'baselineId', 'aaaaaaaa-1111-4111-8111-111111111112',
      'proofDigest', proof
    )
  );
END;
$$;

INSERT INTO public.wos_resource_readiness (
  organization_id,
  entity_type,
  entity_id,
  resource_type,
  status,
  version_label,
  quantity_expected,
  quantity_arrived,
  confirmed_by_profile_id,
  confirmed_at
) VALUES
  (
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'PRODUCTION_ORDER',
    '33333333-3333-4333-8333-333333333334',
    'FILM',
    'VERSION_VERIFIED',
    'V1',
    NULL,
    NULL,
    '22222222-2222-4222-8222-222222222222',
    clock_timestamp() - interval '3 minutes'
  ),
  (
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'PRODUCTION_ORDER',
    '33333333-3333-4333-8333-333333333334',
    'FIXTURE',
    'FIT_VERIFIED',
    'V1',
    NULL,
    NULL,
    '22222222-2222-4222-8222-222222222222',
    clock_timestamp() - interval '3 minutes'
  ),
  (
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'PRODUCTION_ORDER',
    '33333333-3333-4333-8333-333333333334',
    'INCOMING_MATERIAL',
    'QUANTITY_VERIFIED',
    'V1',
    100,
    100,
    '22222222-2222-4222-8222-222222222222',
    clock_timestamp() - interval '3 minutes'
  ),
  (
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'PRODUCTION_ORDER',
    '33333333-3333-4333-8333-333333333334',
    'SIGNED_SAMPLE',
    'VERIFIED',
    'V1',
    NULL,
    NULL,
    '22222222-2222-4222-8222-222222222222',
    clock_timestamp() - interval '3 minutes'
  );

SELECT set_config(
  'request.jwt.claim.sub',
  '80808080-8080-4080-8080-808080808080',
  false
);
SELECT public.wos_v1_accept_for_scheduling(
  '33333333-3333-4333-8333-333333333334',
  15,
  '62000000-0000-4000-8000-000000000007',
  'aaaaaaaa-1111-4111-8111-111111111112',
  NULL
);
-- Machine and worker conflicts are database-enforced and leave no half-write.
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
DO $$
DECLARE
  machine_a uuid;
  machine_b uuid;
BEGIN
  SELECT id INTO machine_a
  FROM public.wos_production_machines
  WHERE machine_code = 'QA-PRESS-A';
  SELECT id INTO machine_b
  FROM public.wos_production_machines
  WHERE machine_code = 'QA-PRESS-B';

  BEGIN
    PERFORM public.wos_v1_publish_schedule_revision(
      '33333333-3333-4333-8333-333333333334',
      16,
      '62000000-0000-4000-8000-000000000008',
      machine_a,
      (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
        + time '10:00') AT TIME ZONE 'Asia/Shanghai',
      (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
        + time '11:00') AT TIME ZONE 'Asia/Shanghai',
      '60000000-0000-4000-8000-000000000001',
      ARRAY[]::uuid[],
      100,
      NULL
    );
    RAISE EXCEPTION 'SCHEDULING_MACHINE_CONFLICT_WAS_NOT_DENIED';
  EXCEPTION
    WHEN SQLSTATE 'PT409' THEN
      IF SQLERRM <> 'WOS_V1_SCHEDULE_MACHINE_TIME_CONFLICT' THEN
        RAISE;
      END IF;
  END;

  IF (
    SELECT workflow_status
    FROM public.wos_production_orders
    WHERE id = '33333333-3333-4333-8333-333333333334'
  ) <> 'READY_TO_SCHEDULE'
    OR (
      SELECT count(*)
      FROM public.wos_production_schedule_revisions
      WHERE order_id = '33333333-3333-4333-8333-333333333334'
    ) <> 0
  THEN
    RAISE EXCEPTION 'SCHEDULING_MACHINE_CONFLICT_LEFT_HALF_WRITE';
  END IF;

  BEGIN
    PERFORM public.wos_v1_publish_schedule_revision(
      '33333333-3333-4333-8333-333333333334',
      16,
      '62000000-0000-4000-8000-000000000009',
      machine_b,
      (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
        + time '10:00') AT TIME ZONE 'Asia/Shanghai',
      (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
        + time '11:00') AT TIME ZONE 'Asia/Shanghai',
      '60000000-0000-4000-8000-000000000001',
      ARRAY[]::uuid[],
      100,
      NULL
    );
    RAISE EXCEPTION 'SCHEDULING_WORKER_CONFLICT_WAS_NOT_DENIED';
  EXCEPTION
    WHEN SQLSTATE 'PT409' THEN
      IF SQLERRM <> 'WOS_V1_SCHEDULE_WORKER_TIME_CONFLICT' THEN
        RAISE;
      END IF;
  END;

  -- Adjacent [start,end) intervals are legal with a non-conflicting worker.
  PERFORM public.wos_v1_publish_schedule_revision(
    '33333333-3333-4333-8333-333333333334',
    16,
    '62000000-0000-4000-8000-000000000010',
    machine_a,
    (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
      + time '11:00') AT TIME ZONE 'Asia/Shanghai',
    (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
      + time '12:00') AT TIME ZONE 'Asia/Shanghai',
    '60000000-0000-4000-8000-000000000002',
    ARRAY[]::uuid[],
    100,
    NULL
  );
  IF (
    SELECT workflow_status
    FROM public.wos_production_orders
    WHERE id = '33333333-3333-4333-8333-333333333334'
  ) <> 'SCHEDULED' THEN
    RAISE EXCEPTION 'SCHEDULING_ADJACENT_INTERVAL_FAILED';
  END IF;
END;
$$;

SELECT set_config(
  'request.jwt.claim.sub',
  '80808080-8080-4080-8080-808080808080',
  false
);
DO $$
DECLARE
  machine_row public.wos_production_machines%ROWTYPE;
BEGIN
  SELECT * INTO machine_row
  FROM public.wos_production_machines
  WHERE machine_code = 'QA-PRESS-A';
  BEGIN
    PERFORM public.wos_v1_schedule_save_machine(
      machine_row.id,
      machine_row.machine_name,
      machine_row.machine_code,
      true,
      machine_row.capacity_per_hour,
      ARRAY[1, 2, 3, 4, 5, 6, 7]::smallint[],
      '09:00'::time,
      '17:00'::time,
      '62000000-0000-4000-8000-000000000012'
    );
    RAISE EXCEPTION 'SCHEDULING_ACTIVE_WINDOW_CHANGE_WAS_ALLOWED';
  EXCEPTION
    WHEN SQLSTATE 'PT409' THEN
      IF SQLERRM <> 'WOS_V1_SCHEDULE_MACHINE_HAS_CURRENT_RESERVATION' THEN
        RAISE;
      END IF;
  END;
END;
$$;

-- Real evidence invalidation cancels the schedule and releases resources.
SELECT set_config(
  'wos.v1.actor_user_id',
  '10101010-1010-4010-8010-101010101010',
  false
);
UPDATE public.wos_reference_images
SET image_status = 'SUPERSEDED',
    superseded_at = clock_timestamp()
WHERE id = '41111111-1111-4111-8111-111111111111';

DO $$
BEGIN
  IF (
    SELECT workflow_status
    FROM public.wos_production_orders
    WHERE id = '33333333-3333-4333-8333-333333333333'
  ) <> 'WAITING_MATERIAL'
    OR NOT EXISTS (
      SELECT 1
      FROM public.wos_production_schedule_revisions
      WHERE order_id = '33333333-3333-4333-8333-333333333333'
        AND revision = 2
        AND status = 'CANCELLED'
        AND cancelled_at IS NOT NULL
    )
    OR EXISTS (
      SELECT 1
      FROM public.wos_production_schedule_resources resource
      JOIN public.wos_production_schedule_revisions revision
        ON revision.id = resource.schedule_revision_id
      WHERE revision.order_id = '33333333-3333-4333-8333-333333333333'
        AND resource.status = 'ACTIVE'
    )
    OR (
      SELECT status
      FROM public.wos_v1_scheduling_acceptances
      WHERE order_id = '33333333-3333-4333-8333-333333333333'
    ) <> 'CANCELLED'
    OR (
      SELECT note
      FROM public.wos_v1_scheduling_acceptances
      WHERE order_id = '33333333-3333-4333-8333-333333333333'
    ) IS DISTINCT FROM repeat('N', 500)
    OR (
      SELECT cancel_reason
      FROM public.wos_v1_scheduling_acceptances
      WHERE order_id = '33333333-3333-4333-8333-333333333333'
    ) IS NULL
    OR (
      SELECT workflow_status
      FROM public.wos_production_orders
      WHERE id = '33333333-3333-4333-8333-333333333334'
    ) <> 'SCHEDULED'
  THEN
    RAISE EXCEPTION 'SCHEDULING_INVALIDATION_RELEASE_FAILED';
  END IF;
END;
$$;

-- A 500-character acceptance note survives invalidation before publication.
DO $$
DECLARE
  baseline_row public.wos_visual_baselines%ROWTYPE;
  acceptance_row public.wos_v1_scheduling_acceptances%ROWTYPE;
BEGIN
  INSERT INTO public.wos_production_orders (
    id,
    organization_id,
    order_number,
    workflow_status,
    version,
    version_label,
    customer_id,
    customer_name_snapshot,
    product_name,
    product_material,
    requested_quantity,
    incoming_material_quantity,
    current_batch_quantity,
    priority,
    is_urgent,
    planned_ship_date,
    created_by_profile_id,
    sales_owner_profile_id,
    project_owner_profile_id
  ) VALUES (
    '33333333-3333-4333-8333-333333333337',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'QA-SCHEDULING-LONG-NOTE',
    'READINESS_CHECK',
    15,
    'V1',
    NULL,
    'QA LONG NOTE CUSTOMER',
    'QA LONG NOTE PRODUCT',
    'QA MATERIAL',
    100,
    100,
    100,
    'HIGH',
    false,
    (clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 5,
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-111111111111'
  );

  SELECT * INTO baseline_row
  FROM public.wos_visual_baselines
  WHERE entity_id = '33333333-3333-4333-8333-333333333334'
    AND status = 'CURRENT';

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
    '62000000-0000-4000-8000-000000000015',
    baseline_row.organization_id,
    '33333333-3333-4333-8333-333333333337',
    15,
    16,
    'V1',
    baseline_row.id,
    '61000000-0000-4000-8000-000000000108',
    baseline_row.office_proof_set_digest,
    'CURRENT',
    '88888888-8888-4888-8888-888888888888',
    repeat('L', 500)
  );

  PERFORM public.wos_v1_invalidate_current_schedule(
    '33333333-3333-4333-8333-333333333337',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '88888888-8888-4888-8888-888888888888',
    'PG17 acceptance-only invalidation reason.'
  );

  SELECT * INTO acceptance_row
  FROM public.wos_v1_scheduling_acceptances
  WHERE request_id = '62000000-0000-4000-8000-000000000015';
  IF acceptance_row.status <> 'CANCELLED'
    OR acceptance_row.note IS DISTINCT FROM repeat('L', 500)
    OR acceptance_row.cancel_reason IS NULL
    OR acceptance_row.cancelled_by_profile_id IS NULL
  THEN
    RAISE EXCEPTION 'SCHEDULING_LONG_ACCEPTANCE_NOTE_INVALIDATION_FAILED';
  END IF;
END;
$$;

-- A cancelled historical revision must not block a later republish.
DO $$
DECLARE
  current_acceptance public.wos_v1_scheduling_acceptances%ROWTYPE;
  current_revision public.wos_production_schedule_revisions%ROWTYPE;
BEGIN
  SELECT * INTO current_acceptance
  FROM public.wos_v1_scheduling_acceptances
  WHERE order_id = '33333333-3333-4333-8333-333333333334'
    AND status = 'CURRENT';
  SELECT * INTO current_revision
  FROM public.wos_production_schedule_revisions
  WHERE order_id = '33333333-3333-4333-8333-333333333334'
    AND status = 'CURRENT';

  UPDATE public.wos_production_schedule_resources
  SET status = 'RELEASED',
      released_at = clock_timestamp()
  WHERE schedule_revision_id = current_revision.id
    AND status = 'ACTIVE';
  UPDATE public.wos_production_schedule_revisions
  SET status = 'CANCELLED',
      cancelled_at = clock_timestamp(),
      cancel_reason = 'PG17 synthetic cancellation before republish.'
  WHERE id = current_revision.id;
  UPDATE public.wos_v1_scheduling_acceptances
  SET status = 'CANCELLED',
      cancelled_at = clock_timestamp()
  WHERE id = current_acceptance.id;
  UPDATE public.wos_production_orders
  SET workflow_status = 'READY_TO_SCHEDULE',
      version = 18
  WHERE id = '33333333-3333-4333-8333-333333333334';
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
    '62000000-0000-4000-8000-000000000013',
    current_acceptance.organization_id,
    current_acceptance.order_id,
    18,
    19,
    current_acceptance.production_version_label,
    current_acceptance.baseline_id,
    current_acceptance.m2_request_id,
    current_acceptance.proof_set_digest,
    'CURRENT',
    current_acceptance.actor_profile_id,
    'PG17 synthetic republish acceptance.'
  );
END;
$$;

SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
DO $$
DECLARE
  result jsonb;
  machine_id uuid;
BEGIN
  SELECT id INTO machine_id
  FROM public.wos_production_machines
  WHERE machine_code = 'QA-PRESS-A';
  result := public.wos_v1_publish_schedule_revision(
    '33333333-3333-4333-8333-333333333334',
    18,
    '62000000-0000-4000-8000-000000000014',
    machine_id,
    (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
      + time '13:00') AT TIME ZONE 'Asia/Shanghai',
    (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 2)::timestamp
      + time '14:00') AT TIME ZONE 'Asia/Shanghai',
    '60000000-0000-4000-8000-000000000002',
    ARRAY[]::uuid[],
    100,
    NULL
  );
  IF (result->>'scheduleRevision')::integer <> 2
    OR result->>'workflowStatus' <> 'SCHEDULED'
  THEN
    RAISE EXCEPTION 'SCHEDULING_CANCELLED_REPUBLISH_FAILED: %', result;
  END IF;
END;
$$;

-- Direct base-table access is denied; read models use scoped RPCs only.
SELECT set_config(
  'request.jwt.claim.sub',
  '80808080-8080-4080-8080-808080808080',
  false
);
SET ROLE authenticated;
DO $$
BEGIN
  BEGIN
    PERFORM count(*) FROM public.wos_production_schedule_revisions;
    RAISE EXCEPTION 'SCHEDULING_BASE_TABLE_SELECT_WAS_ALLOWED';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END;
$$;
RESET ROLE;

DO $$
DECLARE
  board jsonb;
BEGIN
  board := public.wos_v1_schedule_board();
  IF board->>'status' <> 'OK'
    OR (board#>>'{counts,SCHEDULED}')::integer <> 1
    OR (board#>>'{capabilities,canStart}')::boolean <> false
    OR (board#>>'{capabilities,productionStarted}')::boolean <> false
  THEN
    RAISE EXCEPTION 'SCHEDULING_BOARD_READ_FAILED: %', board;
  END IF;
END;
$$;

SELECT 'WOS_V1_FORMAL_SCHEDULING_PG17=PASS';
SELECT 'WOS_V1_FORMAL_SCHEDULING_RESOURCE_CONFLICT=PASS';
SELECT 'WOS_V1_FORMAL_SCHEDULING_IDEMPOTENCY=PASS';
SELECT 'WOS_V1_FORMAL_SCHEDULING_M2_CONTINUITY=PASS';
SELECT 'WOS_V1_FORMAL_SCHEDULING_INVALIDATION_RELEASE=PASS';
