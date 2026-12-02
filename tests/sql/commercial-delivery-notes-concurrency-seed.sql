\set ON_ERROR_STOP on

INSERT INTO public.organizations(id, name) VALUES (
  '11000000-0000-4000-8000-000000000001',
  'Delivery Concurrency Org'
);

INSERT INTO auth.users(id, email) VALUES (
  '22000000-0000-4000-8000-000000000001',
  'delivery-concurrency@example.test'
);

INSERT INTO public.profiles(
  id,user_id,org_id,full_name,email,role,is_active
) VALUES (
  '22000000-0000-4000-8000-000000000001',
  '22000000-0000-4000-8000-000000000001',
  '11000000-0000-4000-8000-000000000001',
  'Trusted Delivery Clerk',
  'delivery-concurrency@example.test',
  'sales',
  true
);

INSERT INTO public.cpc_customer_references(
  id,org_id,reference_kind,external_source,external_customer_id,
  display_name_snapshot,source_synced_at,status
) VALUES (
  '32000000-0000-4000-8000-000000000001',
  '11000000-0000-4000-8000-000000000001',
  'canonical',
  'DELIVERY-CONCURRENCY-TEST',
  'DELIVERY-CONCURRENCY-CUSTOMER',
  'Concurrency Customer',
  clock_timestamp(),
  'active'
);

INSERT INTO public.cpc_projects(
  id,org_id,customer_reference_id,title,objective_summary,
  project_type,owner_profile_id,status,stage,waiting_on,next_check_at,
  priority,created_by_profile_id
) VALUES (
  '33000000-0000-4000-8000-000000000001',
  '11000000-0000-4000-8000-000000000001',
  '32000000-0000-4000-8000-000000000001',
  'Concurrency Project',
  'Delivery concurrency test project',
  'other',
  '22000000-0000-4000-8000-000000000001',
  'active',
  'in_progress',
  'customer',
  clock_timestamp() + interval '1 day',
  'medium',
  '22000000-0000-4000-8000-000000000001'
);

CREATE TABLE public.delivery_concurrency_context(
  key text PRIMARY KEY,
  value text NOT NULL
);

CREATE TABLE public.delivery_concurrency_results(
  label text PRIMARY KEY,
  mode text NOT NULL,
  outcome text NOT NULL,
  result jsonb,
  error_code text,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

SELECT set_config(
  'request.jwt.claim.sub',
  '22000000-0000-4000-8000-000000000001',
  false
);
SELECT set_config('request.jwt.claim.role','authenticated',false);

DO $seed$
DECLARE
  v_snapshot jsonb := jsonb_build_object(
    'kind','delivery_note',
    'language','zh',
    'documentNo','',
    'date','2026-12-01',
    'salespersonName','Spoofed Browser Name',
    'customerReferenceId','32000000-0000-4000-8000-000000000001',
    'customerName','Concurrency Customer',
    'customerOrderNo','PO-CONCURRENT',
    'quotationNo','Q-CONCURRENT',
    'cpcProjectId','33000000-0000-4000-8000-000000000001',
    'projectName','Concurrency Project',
    'shipToCompany','Concurrency Customer',
    'contactName','Receiver',
    'phone','13800000000',
    'deliveryAddress','Concurrency delivery address',
    'notes','',
    'showAmounts',true,
    'currency','CNY',
    'items',jsonb_build_array(jsonb_build_object(
      'id','44000000-0000-4000-8000-000000000001',
      'name','Heat transfer film',
      'specification','Concurrency specification',
      'material','PET',
      'customerPartNo','P-CONCURRENT',
      'batch','B-CONCURRENT',
      'quantity','5000',
      'unit','pcs',
      'unitPrice','1.2345',
      'note',''
    )),
    'logistics',jsonb_build_object(
      'method','company',
      'carrier','Hongda Truck',
      'trackingNo','',
      'plateNo','粤S12345',
      'driver','Driver A',
      'packaging','Carton',
      'packageCount','10',
      'expectedArrivalDate','2026-12-02',
      'specialRequirements','',
      'notes',''
    )
  );
  v_result jsonb;
BEGIN
  INSERT INTO public.delivery_concurrency_context VALUES
    ('snapshot',v_snapshot::text),
    ('request_save_create','55000000-0000-4000-8000-000000000001'),
    ('request_save_conflict','55000000-0000-4000-8000-000000000002'),
    ('request_save_cas_a','55000000-0000-4000-8000-000000000003'),
    ('request_save_cas_b','55000000-0000-4000-8000-000000000004'),
    ('request_issue','55000000-0000-4000-8000-000000000005'),
    ('request_issue_conflict','55000000-0000-4000-8000-000000000006'),
    ('request_revise_a','55000000-0000-4000-8000-000000000007'),
    ('request_revise_b','55000000-0000-4000-8000-000000000008'),
    ('request_receipt','55000000-0000-4000-8000-000000000009'),
    ('request_void','55000000-0000-4000-8000-000000000010'),
    ('request_return','55000000-0000-4000-8000-000000000020'),
    ('request_reissue','55000000-0000-4000-8000-000000000021'),
    ('request_delete','55000000-0000-4000-8000-000000000022');

  v_result := public.commercial_delivery_save_draft(
    NULL,0,'55000000-0000-4000-8000-000000000011',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('cas_draft',v_result->>'draftId');

  v_result := public.commercial_delivery_save_draft(
    NULL,0,'55000000-0000-4000-8000-000000000012',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('issue_draft',v_result->>'draftId');

  v_result := public.commercial_delivery_save_draft(
    NULL,0,'55000000-0000-4000-8000-000000000013',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('issue_conflict_draft',v_result->>'draftId');

  v_result := public.commercial_delivery_save_draft(
    NULL,0,'55000000-0000-4000-8000-000000000014',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('revise_draft',v_result->>'draftId');
  v_result := public.commercial_delivery_issue_note(
    (v_result->>'draftId')::uuid,NULL,1,
    '55000000-0000-4000-8000-000000000015',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('revise_note',v_result->>'noteId');

  v_result := public.commercial_delivery_save_draft(
    NULL,0,'55000000-0000-4000-8000-000000000016',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('receipt_draft',v_result->>'draftId');
  v_result := public.commercial_delivery_issue_note(
    (v_result->>'draftId')::uuid,NULL,1,
    '55000000-0000-4000-8000-000000000017',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('receipt_note',v_result->>'noteId');

  v_result := public.commercial_delivery_save_draft(
    NULL,0,'55000000-0000-4000-8000-000000000018',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('void_draft',v_result->>'draftId');
  v_result := public.commercial_delivery_issue_note(
    (v_result->>'draftId')::uuid,NULL,1,
    '55000000-0000-4000-8000-000000000019',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('void_note',v_result->>'noteId');

  v_result := public.commercial_delivery_save_draft(
    NULL,0,'55000000-0000-4000-8000-000000000023',v_snapshot
  );
  v_result := public.commercial_delivery_issue_note(
    (v_result->>'draftId')::uuid,NULL,1,
    '55000000-0000-4000-8000-000000000024',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('return_note',v_result->>'noteId');

  v_result := public.commercial_delivery_save_draft(
    NULL,0,'55000000-0000-4000-8000-000000000025',v_snapshot
  );
  v_result := public.commercial_delivery_issue_note(
    (v_result->>'draftId')::uuid,NULL,1,
    '55000000-0000-4000-8000-000000000026',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('reissue_note',v_result->>'noteId');
  v_result := public.commercial_delivery_return_note_to_draft(
    (v_result->>'noteId')::uuid,1,
    '55000000-0000-4000-8000-000000000027'
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('reissue_draft',v_result->>'draftId');

  v_result := public.commercial_delivery_save_draft(
    NULL,0,'55000000-0000-4000-8000-000000000028',v_snapshot
  );
  v_result := public.commercial_delivery_issue_note(
    (v_result->>'draftId')::uuid,NULL,1,
    '55000000-0000-4000-8000-000000000029',v_snapshot
  );
  INSERT INTO public.delivery_concurrency_context
  VALUES ('delete_note',v_result->>'noteId');
END;
$seed$;
