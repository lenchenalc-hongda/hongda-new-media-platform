\set ON_ERROR_STOP on
BEGIN;
SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000004',
  false
);
SELECT pg_sleep(0.5);
SELECT public.wos_v1_manufacturing_spec_save(
  :'variant_id'::uuid,
  2,
  true,
  'Food-grade PP',
  'Satin',
  'Same-request full wrap',
  '1.1 mm',
  '16 mm below rim',
  'Same-request idempotent acceptance',
  'Same-request idempotent packaging',
  27,
  'Same-request idempotent label',
  'Same-request idempotent material',
  'Same-request idempotent film',
  'Same-request idempotent fixture',
  'Same-request concurrent idempotency check',
  '58300000-0000-4000-8000-000000000003'
);
COMMIT;
