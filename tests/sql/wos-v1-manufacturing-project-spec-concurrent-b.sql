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
  'Gloss',
  'Front panel',
  '1.1 mm',
  '20 mm below rim',
  'Synthetic concurrent acceptance B',
  'Concurrent packaging B',
  62,
  'Concurrent label B',
  'Concurrent material B',
  'Concurrent film B',
  'Concurrent fixture B',
  'Concurrent synthetic spec request B',
  '51000000-0000-4000-8000-000000000002'
);
