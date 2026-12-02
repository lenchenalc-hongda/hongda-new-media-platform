\set ON_ERROR_STOP on

INSERT INTO public.organizations(id,name) VALUES
  ('74000000-0000-4000-8000-000000000001','Production Baseline Sentinel Org');

INSERT INTO auth.users(id,email) VALUES
  ('75000000-0000-4000-8000-000000000001','production-baseline-sentinel@example.test'),
  ('75000000-0000-4000-8000-000000000002','foundation-sales@example.test'),
  ('75000000-0000-4000-8000-000000000003','foundation-other-sales@example.test'),
  ('75000000-0000-4000-8000-000000000004','foundation-manager@example.test'),
  ('75000000-0000-4000-8000-000000000005','foundation-admin@example.test');

INSERT INTO public.profiles(
  id,user_id,org_id,full_name,email,role,is_active
) VALUES (
  '76000000-0000-4000-8000-000000000001',
  '75000000-0000-4000-8000-000000000001',
  '74000000-0000-4000-8000-000000000001',
  'Production Baseline Sentinel',
  'production-baseline-sentinel@example.test',
  'viewer',
  true
), (
  '76000000-0000-4000-8000-000000000002',
  '75000000-0000-4000-8000-000000000002',
  '74000000-0000-4000-8000-000000000001',
  'Foundation Sales',
  'foundation-sales@example.test',
  'sales',
  true
), (
  '76000000-0000-4000-8000-000000000003',
  '75000000-0000-4000-8000-000000000003',
  '74000000-0000-4000-8000-000000000001',
  'Foundation Other Sales',
  'foundation-other-sales@example.test',
  'sales',
  true
), (
  '76000000-0000-4000-8000-000000000004',
  '75000000-0000-4000-8000-000000000004',
  '74000000-0000-4000-8000-000000000001',
  'Foundation Manager',
  'foundation-manager@example.test',
  'manager',
  true
), (
  '76000000-0000-4000-8000-000000000005',
  '75000000-0000-4000-8000-000000000005',
  '74000000-0000-4000-8000-000000000001',
  'Foundation Admin',
  'foundation-admin@example.test',
  'admin',
  true
);

INSERT INTO public.site_data(key,data) VALUES (
  'pr308-production-baseline-sentinel',
  '{"version":1,"unchanged":true}'::jsonb
);

INSERT INTO public.commercial_delivery_notes(
  id,org_id,owner_profile_id,customer_name_snapshot,document_no
) VALUES (
  '77000000-0000-4000-8000-000000000001',
  '74000000-0000-4000-8000-000000000001',
  '76000000-0000-4000-8000-000000000001',
  'Production Baseline Customer',
  'HD-DN-2612-000099'
);

INSERT INTO public.commercial_delivery_note_versions(
  id,note_id,org_id,version,request_id,snapshot,
  customer_name_snapshot,language,show_amounts,issued_by_profile_id
) VALUES (
  '78000000-0000-4000-8000-000000000001',
  '77000000-0000-4000-8000-000000000001',
  '74000000-0000-4000-8000-000000000001',
  1,
  '79000000-0000-4000-8000-000000000001',
  '{"sentinel":true}'::jsonb,
  'Production Baseline Customer',
  'zh',
  false,
  '76000000-0000-4000-8000-000000000001'
);

SELECT 'COMMERCIAL_SUPPLIER_PRODUCTION_BASELINE_PREPARED=PASS'
  AS check_name;
