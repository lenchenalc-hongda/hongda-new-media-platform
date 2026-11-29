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
  'Matte',
  'Full wrap',
  '0.9 mm',
  '11 mm below rim',
  'Incoming-material concurrent acceptance B',
  'Concurrent packaging B',
  26,
  'Concurrent label B',
  'Concurrent material B',
  'Concurrent film B',
  'Concurrent fixture B',
  'Concurrent incoming-material spec request B',
  '58300000-0000-4000-8000-000000000002'
);
