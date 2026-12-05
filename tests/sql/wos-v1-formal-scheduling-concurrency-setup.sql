\set ON_ERROR_STOP 1

SELECT set_config(
  'wos.v1.actor_user_id',
  '10101010-1010-4010-8010-101010101010',
  false
);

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
) VALUES
  (
    '33333333-3333-4333-8333-333333333335',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'WOS-SCHEDULING-CONCURRENT-003',
    'READINESS_CHECK',
    15,
    'V1',
    NULL,
    'QA CONCURRENT CUSTOMER 3',
    'QA CONCURRENT PRODUCT 3',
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
    (clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 6
  ),
  (
    '33333333-3333-4333-8333-333333333336',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'WOS-SCHEDULING-CONCURRENT-004',
    'READINESS_CHECK',
    15,
    'V1',
    NULL,
    'QA CONCURRENT CUSTOMER 4',
    'QA CONCURRENT PRODUCT 4',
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
    (clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 6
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
)
SELECT
  gen_random_uuid(),
  source.organization_id,
  'PRODUCTION_ORDER',
  target.order_id,
  source.category,
  source.version_label,
  source.image_status,
  source.storage_bucket,
  source.storage_path
FROM public.wos_reference_images source
CROSS JOIN (
  VALUES
    ('33333333-3333-4333-8333-333333333335'::uuid),
    ('33333333-3333-4333-8333-333333333336'::uuid)
) target(order_id)
WHERE source.entity_id = '33333333-3333-4333-8333-333333333334'
  AND source.image_status = 'READY';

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
WHERE image.entity_id IN (
  '33333333-3333-4333-8333-333333333335',
  '33333333-3333-4333-8333-333333333336'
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
  office_post_order_version,
  workshop_post_order_version,
  superseded_at
) VALUES
  (
    'aaaaaaaa-1111-4111-8111-111111111113',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'PRODUCTION_ORDER',
    '33333333-3333-4333-8333-333333333335',
    'V1',
    'CURRENT',
    '11111111-1111-4111-8111-111111111111',
    '22222222-2222-4222-8222-222222222222',
    clock_timestamp() - interval '5 minutes',
    clock_timestamp() - interval '4 minutes',
    13,
    14,
    NULL
  ),
  (
    'aaaaaaaa-1111-4111-8111-111111111114',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'PRODUCTION_ORDER',
    '33333333-3333-4333-8333-333333333336',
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
)
SELECT
  baseline.id,
  image.id,
  row_number() OVER (
    PARTITION BY baseline.entity_id
    ORDER BY image.category
  ) - 1,
  true
FROM public.wos_visual_baselines baseline
JOIN public.wos_reference_images image
  ON image.entity_id = baseline.entity_id
  AND image.version_label = baseline.version_label
  AND image.image_status = 'READY'
WHERE baseline.id IN (
  'aaaaaaaa-1111-4111-8111-111111111113',
  'aaaaaaaa-1111-4111-8111-111111111114'
);

DO $$
DECLARE
  order_row record;
  baseline_row public.wos_visual_baselines%ROWTYPE;
  proof text;
  request_id uuid;
BEGIN
  FOR order_row IN
    SELECT *
    FROM (
      VALUES
        (
          '33333333-3333-4333-8333-333333333335'::uuid,
          'aaaaaaaa-1111-4111-8111-111111111113'::uuid,
          '61000000-0000-4000-8000-000000000205'::uuid
        ),
        (
          '33333333-3333-4333-8333-333333333336'::uuid,
          'aaaaaaaa-1111-4111-8111-111111111114'::uuid,
          '61000000-0000-4000-8000-000000000206'::uuid
        )
    ) requests(order_id, baseline_id, m2_request_id)
  LOOP
    SELECT * INTO baseline_row
    FROM public.wos_visual_baselines baseline
    WHERE baseline.id = order_row.baseline_id;

    SELECT checked.proof_digest
    INTO proof
    FROM public.wos_v1_m2_checked_proof_set(
      order_row.order_id,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      order_row.baseline_id,
      'V1'
    ) checked;

    UPDATE public.wos_visual_baselines
    SET office_proof_set_digest = proof,
        workshop_proof_set_digest = proof
    WHERE id = order_row.baseline_id;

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
      order_row.m2_request_id,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      order_row.order_id,
      '22222222-2222-4222-8222-222222222222',
      'FINAL_READINESS_CONFIRM',
      14,
      repeat('e', 64),
      repeat('f', 64),
      public.wos_v1_m2_spec_digest(order_row.order_id),
      repeat('b', 64),
      'V1',
      jsonb_build_object(
        'baselineId', order_row.baseline_id,
        'proofDigest', proof
      )
    );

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
        order_row.order_id,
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
        order_row.order_id,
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
        order_row.order_id,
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
        order_row.order_id,
        'SIGNED_SAMPLE',
        'VERIFIED',
        'V1',
        NULL,
        NULL,
        '22222222-2222-4222-8222-222222222222',
        clock_timestamp() - interval '3 minutes'
      );
  END LOOP;
END;
$$;

SELECT set_config(
  'request.jwt.claim.sub',
  '80808080-8080-4080-8080-808080808080',
  false
);
SELECT public.wos_v1_accept_for_scheduling(
  '33333333-3333-4333-8333-333333333335',
  15,
  '63000000-0000-4000-8000-000000000001',
  'aaaaaaaa-1111-4111-8111-111111111113',
  NULL
);
SELECT public.wos_v1_accept_for_scheduling(
  '33333333-3333-4333-8333-333333333336',
  15,
  '63000000-0000-4000-8000-000000000002',
  'aaaaaaaa-1111-4111-8111-111111111114',
  NULL
);

SELECT 'WOS_V1_FORMAL_SCHEDULING_CONCURRENCY_SETUP=PASS';
