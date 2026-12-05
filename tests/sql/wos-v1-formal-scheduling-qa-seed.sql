\set ON_ERROR_STOP 1

BEGIN;

SELECT set_config('wos.v1.actor_user_id', :'admin_user_id', false);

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
  incoming_material_quantity,
  current_batch_quantity,
  priority,
  is_urgent,
  planned_ship_date,
  created_by_profile_id,
  sales_owner_profile_id,
  project_owner_profile_id
) VALUES
  (
    :'order_a_id'::uuid,
    :'organization_id'::uuid,
    :'order_a_number',
    'WAITING_MATERIAL',
    7,
    'V2',
    NULL,
    'QA SYNTHETIC SCHEDULING CUSTOMER A',
    'QA SYNTHETIC SCHEDULING PRODUCT A',
    'QA SYNTHETIC MATERIAL',
    'QA SURFACE',
    'FULL',
    '1mm',
    'QA scheduling position',
    'QA acceptance',
    'QA packaging',
    50,
    'QA label',
    120,
    120,
    120,
    'HIGH',
    false,
    (clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 7,
    :'office_profile_id'::uuid,
    :'office_profile_id'::uuid,
    :'office_profile_id'::uuid
  ),
  (
    :'order_b_id'::uuid,
    :'organization_id'::uuid,
    :'order_b_number',
    'WAITING_MATERIAL',
    7,
    'V2',
    NULL,
    'QA SYNTHETIC SCHEDULING CUSTOMER B',
    'QA SYNTHETIC SCHEDULING PRODUCT B',
    'QA SYNTHETIC MATERIAL',
    'QA SURFACE',
    'FULL',
    '1mm',
    'QA scheduling position',
    'QA acceptance',
    'QA packaging',
    50,
    'QA label',
    120,
    120,
    120,
    'HIGH',
    false,
    (clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 7,
    :'office_profile_id'::uuid,
    :'office_profile_id'::uuid,
    :'office_profile_id'::uuid
  );

INSERT INTO storage.objects (
  id,
  bucket_id,
  name,
  version,
  updated_at,
  owner_id,
  is_delete_marker
)
SELECT
  gen_random_uuid(),
  source.storage_bucket,
  format(
    'organizations/%s/wos/production-order/%s/images/qa-scheduling/%s/%s/copy-%s/source.png',
    :'organization_id',
    target.order_id,
    source.category,
    source.id,
    copy_no
  ),
  'qa-scheduling-v1',
  clock_timestamp(),
  :'admin_user_id'::uuid,
  false
FROM (
  SELECT DISTINCT ON (image.category)
    image.*
  FROM public.wos_reference_images image
  WHERE image.entity_id = :'source_order_id'::uuid
    AND image.version_label = 'V2'
    AND image.image_status = 'READY'
    AND image.superseded_at IS NULL
    AND image.category IN (
      'PRODUCT',
      'FILM_PATTERN',
      'CUSTOMER_APPROVED_SAMPLE',
      'SIGNED_SAMPLE'
    )
  ORDER BY image.category, image.uploaded_at DESC, image.id DESC
) source
CROSS JOIN (
  VALUES
    (:'order_a_id'::uuid),
    (:'order_b_id'::uuid)
) target(order_id)
CROSS JOIN generate_series(1, 2) copy_no;

INSERT INTO public.wos_reference_images (
  id,
  organization_id,
  entity_type,
  entity_id,
  category,
  version_label,
  image_status,
  storage_bucket,
  storage_path,
  file_name,
  mime_type,
  file_size,
  uploaded_by_profile_id
)
SELECT
  gen_random_uuid(),
  :'organization_id'::uuid,
  'PRODUCTION_ORDER',
  target.order_id,
  source.category,
  'V2',
  'READY',
  source.storage_bucket,
  format(
    'organizations/%s/wos/production-order/%s/images/qa-scheduling/%s/%s/copy-%s/source.png',
    :'organization_id',
    target.order_id,
    source.category,
    source.id,
    copy_no
  ),
  source.file_name,
  source.mime_type,
  source.file_size,
  :'office_profile_id'::uuid
FROM (
  SELECT DISTINCT ON (image.category)
    image.*
  FROM public.wos_reference_images image
  WHERE image.entity_id = :'source_order_id'::uuid
    AND image.version_label = 'V2'
    AND image.image_status = 'READY'
    AND image.superseded_at IS NULL
    AND image.category IN (
      'PRODUCT',
      'FILM_PATTERN',
      'CUSTOMER_APPROVED_SAMPLE',
      'SIGNED_SAMPLE'
    )
  ORDER BY image.category, image.uploaded_at DESC, image.id DESC
) source
CROSS JOIN (
  VALUES
    (:'order_a_id'::uuid),
    (:'order_b_id'::uuid)
) target(order_id)
CROSS JOIN generate_series(1, 2) copy_no;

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
  :'admin_user_id'::uuid,
  encode(sha256(convert_to(image.id::text, 'UTF8')), 'hex'),
  clock_timestamp() - interval '1 minute',
  clock_timestamp() + interval '20 minutes'
FROM public.wos_reference_images image
JOIN storage.objects object
  ON object.bucket_id = image.storage_bucket
  AND object.name = image.storage_path
  AND object.archived_at IS NULL
  AND object.is_delete_marker IS DISTINCT FROM true
WHERE image.entity_id IN (
  :'order_a_id'::uuid,
  :'order_b_id'::uuid
);

SELECT jsonb_build_object(
  'status', 'SEEDED',
  'orderA', :'order_a_id',
  'orderB', :'order_b_id',
  'imagesA', (
    SELECT count(*)
    FROM public.wos_reference_images
    WHERE entity_id = :'order_a_id'::uuid
  ),
  'imagesB', (
    SELECT count(*)
    FROM public.wos_reference_images
    WHERE entity_id = :'order_b_id'::uuid
  )
);

COMMIT;
