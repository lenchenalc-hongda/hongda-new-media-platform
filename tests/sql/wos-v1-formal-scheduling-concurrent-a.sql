\set ON_ERROR_STOP 1
SELECT set_config(
  'request.jwt.claim.sub',
  '20202020-2020-4020-8020-202020202020',
  false
);
SELECT pg_sleep(1);
SELECT public.wos_v1_publish_schedule_revision(
  '33333333-3333-4333-8333-333333333335',
  16,
  '64000000-0000-4000-8000-000000000001',
  :'machine_id'::uuid,
  (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 3)::timestamp
    + time '13:00') AT TIME ZONE 'Asia/Shanghai',
  (((clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 3)::timestamp
    + time '14:00') AT TIME ZONE 'Asia/Shanghai',
  :'worker_id'::uuid,
  ARRAY[]::uuid[],
  100,
  NULL
);
