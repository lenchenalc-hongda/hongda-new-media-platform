\set ON_ERROR_STOP on
SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000004',
  false
);
SELECT public.wos_v1_manufacturing_spec_save(
  :'variant_id'::uuid,
  2,
  true,
  'Food-grade PP',
  'Matte',
  'Full wrap',
  '0.7 mm',
  '9 mm below rim',
  'Synthetic concurrent acceptance A',
  'Concurrent packaging A',
  61,
  'Concurrent label A',
  'Concurrent material A',
  'Concurrent film A',
  'Concurrent fixture A',
  'Concurrent synthetic spec request A',
  '51000000-0000-4000-8000-000000000001'
);
