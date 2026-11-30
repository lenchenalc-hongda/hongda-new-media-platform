\set ON_ERROR_STOP on
SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000004',
  false
);
SELECT public.wos_v1_manufacturing_spec_save(
  :'variant_id'::uuid,
  1,
  true,
  'Food-grade PP',
  'Gloss',
  'Front panel',
  '1.3 mm',
  '21 mm below rim',
  'Incoming-material concurrent acceptance A',
  'Concurrent packaging A',
  25,
  'Concurrent label A',
  'Concurrent material A',
  'Concurrent film A',
  'Concurrent fixture A',
  'Concurrent incoming-material spec request A',
  '58300000-0000-4000-8000-000000000001'
);
