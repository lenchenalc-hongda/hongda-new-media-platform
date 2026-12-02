\set ON_ERROR_STOP on

INSERT INTO public.organizations(id, name) VALUES
  ('10000000-0000-4000-8000-000000000001','Delivery Org A'),
  ('10000000-0000-4000-8000-000000000002','Delivery Org B');

INSERT INTO auth.users(id, email) VALUES
  ('21000000-0000-4000-8000-000000000001','delivery-sales@example.test'),
  ('21000000-0000-4000-8000-000000000002','delivery-other@example.test'),
  ('21000000-0000-4000-8000-000000000003','delivery-manager@example.test'),
  ('21000000-0000-4000-8000-000000000004','delivery-viewer@example.test');

INSERT INTO public.profiles(id,user_id,org_id,full_name,email,role,is_active) VALUES
  ('20000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','Delivery Sales','delivery-sales@example.test','sales',true),
  ('20000000-0000-4000-8000-000000000002','21000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000002','Delivery Other','delivery-other@example.test','sales',true),
  ('20000000-0000-4000-8000-000000000003','21000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000001','Delivery Manager','delivery-manager@example.test','manager',true),
  ('20000000-0000-4000-8000-000000000004','21000000-0000-4000-8000-000000000004','10000000-0000-4000-8000-000000000001','Delivery Viewer','delivery-viewer@example.test','viewer',true);

INSERT INTO public.cpc_customer_references(
  id,org_id,reference_kind,provisional_source_reference,
  display_name_snapshot,status,created_by_profile_id
) VALUES (
  '30000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  'provisional','DELIVERY-CUSTOMER','Delivery Customer','pending_review',
  '20000000-0000-4000-8000-000000000001'
);

INSERT INTO public.cpc_projects(
  id,org_id,customer_reference_id,title,objective_summary,
  project_type,owner_profile_id,status,stage,waiting_on,next_check_at,
  priority,created_by_profile_id
) VALUES (
  '31000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001',
  'Delivery Project','Delivery note test project','other',
  '20000000-0000-4000-8000-000000000001','active','in_progress',
  'customer',clock_timestamp()+interval '1 day','medium',
  '20000000-0000-4000-8000-000000000001'
);

INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES (
  'commercial-delivery-note-item-images',
  'organizations/10000000-0000-4000-8000-000000000001/20000000-0000-4000-8000-000000000001/61000000-0000-4000-8000-000000000001/40000000-0000-4000-8000-000000000001.jpg',
  '21000000-0000-4000-8000-000000000001'
);

SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000001',
  false
);
SELECT set_config('request.jwt.claim.role','authenticated',false);

CREATE TEMP TABLE delivery_test_ids(
  key text PRIMARY KEY,
  value text NOT NULL
);

DO $save$
DECLARE
  v_snapshot jsonb := jsonb_build_object(
    'kind','delivery_note',
    'language','zh',
    'documentNo','',
    'date','2026-12-01',
    'salespersonName','Spoofed Browser Sales',
    'customerReferenceId','30000000-0000-4000-8000-000000000001',
    'customerName','Delivery Customer',
    'customerOrderNo','PO-001',
    'quotationNo','Q-001',
    'cpcProjectId','31000000-0000-4000-8000-000000000001',
    'projectName','Delivery Project',
    'shipToCompany','Delivery Customer',
    'contactName','Receiver',
    'phone','13800000000',
    'deliveryAddress','Synthetic delivery address',
    'notes','',
    'showAmounts',true,
    'currency','USD',
    'items',jsonb_build_array(jsonb_build_object(
      'id','40000000-0000-4000-8000-000000000001',
      'name','Heat transfer film',
      'specification','Synthetic',
      'material','PET',
      'customerPartNo','P-01',
      'batch','B-01',
      'quantity','500000',
      'unit','pcs',
      'unitPrice','0.0064',
      'note','First batch',
      'photoPath','organizations/10000000-0000-4000-8000-000000000001/20000000-0000-4000-8000-000000000001/61000000-0000-4000-8000-000000000001/40000000-0000-4000-8000-000000000001.jpg'
    )),
    'logistics',jsonb_build_object(
      'method','company','carrier','Hongda Truck','trackingNo','',
      'plateNo','粤S12345','driver','Driver A','packaging','Carton',
      'packageCount','10','expectedArrivalDate','2026-12-02',
      'specialRequirements','','notes',''
    )
  );
  v_result jsonb;
BEGIN
  v_result := public.commercial_delivery_save_draft(
    NULL,0,'50000000-0000-4000-8000-000000000001',v_snapshot
  );
  IF v_result->>'status' <> 'SAVED' OR (v_result->>'revision')::int <> 1 THEN
    RAISE EXCEPTION 'DRAFT_CREATE_FAILED';
  END IF;
  INSERT INTO delivery_test_ids VALUES ('draft',v_result->>'draftId');
  INSERT INTO delivery_test_ids VALUES ('snapshot',v_snapshot::text);
  IF (
    SELECT snapshot->>'salespersonName'
    FROM public.commercial_delivery_draft_revisions
    WHERE draft_id = (v_result->>'draftId')::uuid AND revision = 1
  ) <> 'Delivery Sales' THEN
    RAISE EXCEPTION 'TRUSTED_SALESPERSON_NOT_ENFORCED_ON_DRAFT';
  END IF;

  v_result := public.commercial_delivery_save_draft(
    (v_result->>'draftId')::uuid,0,
    '50000000-0000-4000-8000-000000000001',v_snapshot
  );
  IF v_result->>'status' <> 'REPLAYED' THEN
    RAISE EXCEPTION 'DRAFT_REPLAY_FAILED';
  END IF;

  BEGIN
    PERFORM public.commercial_delivery_save_draft(
      (SELECT value::uuid FROM delivery_test_ids WHERE key='draft'),0,
      '50000000-0000-4000-8000-000000000001',
      v_snapshot || '{"customerName":"Different"}'::jsonb
    );
    RAISE EXCEPTION 'DRAFT_IDEMPOTENCY_CONFLICT_ALLOWED';
  EXCEPTION WHEN SQLSTATE '23505' THEN NULL;
  END;
  BEGIN
    PERFORM public.commercial_delivery_save_draft(
      NULL,0,'50000000-0000-4000-8000-000000000022',
      jsonb_set(
        v_snapshot,
        '{items,0,photoPath}',
        to_jsonb('organizations/10000000-0000-4000-8000-000000000001/20000000-0000-4000-8000-000000000003/61000000-0000-4000-8000-000000000002/40000000-0000-4000-8000-000000000001.jpg'::text)
      )
    );
    RAISE EXCEPTION 'INVALID_PHOTO_OWNER_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$save$;

DO $issue$
DECLARE
  v_draft uuid := (SELECT value::uuid FROM delivery_test_ids WHERE key='draft');
  v_snapshot jsonb := (SELECT value::jsonb FROM delivery_test_ids WHERE key='snapshot');
  v_result jsonb;
BEGIN
  BEGIN
    PERFORM public.commercial_delivery_issue_note(
      v_draft,NULL,1,'50000000-0000-4000-8000-000000000020',
      jsonb_set(v_snapshot,'{items,0,quantity}','"-1"'::jsonb)
    );
    RAISE EXCEPTION 'INVALID_ITEM_QUANTITY_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  v_result := public.commercial_delivery_issue_note(
    v_draft,NULL,1,'50000000-0000-4000-8000-000000000002',v_snapshot
  );
  IF v_result->>'status' <> 'ISSUED'
    OR v_result->>'documentNo' !~ '^HD-DN-[0-9]{4}-[0-9]{6}$'
    OR (v_result->>'version')::int <> 1
  THEN
    RAISE EXCEPTION 'DELIVERY_ISSUE_FAILED';
  END IF;
  INSERT INTO delivery_test_ids VALUES ('note',v_result->>'noteId');
  INSERT INTO delivery_test_ids VALUES ('document_no',v_result->>'documentNo');

  v_result := public.commercial_delivery_issue_note(
    v_draft,NULL,1,'50000000-0000-4000-8000-000000000002',v_snapshot
  );
  IF v_result->>'status' <> 'REPLAYED' THEN
    RAISE EXCEPTION 'DELIVERY_ISSUE_REPLAY_FAILED';
  END IF;

  v_result := public.commercial_delivery_issue_note(
    NULL,(SELECT value::uuid FROM delivery_test_ids WHERE key='note'),1,
    '50000000-0000-4000-8000-000000000003',
    v_snapshot || '{"deliveryAddress":"Corrected address"}'::jsonb
  );
  IF v_result->>'status' <> 'ISSUED'
    OR (v_result->>'version')::int <> 2
    OR v_result->>'documentNo' <> (SELECT value FROM delivery_test_ids WHERE key='document_no')
  THEN
    RAISE EXCEPTION 'DELIVERY_VERSION_V2_FAILED';
  END IF;
END;
$issue$;

DO $custom_document_no$
DECLARE
  v_base jsonb := (SELECT value::jsonb FROM delivery_test_ids WHERE key='snapshot');
  v_snapshot jsonb;
  v_result jsonb;
  v_draft_id uuid;
  v_custom_note uuid;
  v_custom_document_no constant text := 'CUSTOM/CN-2026-001';
BEGIN
  v_snapshot := jsonb_set(
    v_base, '{documentNo}', to_jsonb(v_custom_document_no), true
  );
  v_result := public.commercial_delivery_save_draft(
    NULL,0,'70000000-0000-4000-8000-000000000001',v_snapshot
  );
  v_draft_id := (v_result->>'draftId')::uuid;
  v_result := public.commercial_delivery_issue_note(
    v_draft_id,NULL,1,
    '70000000-0000-4000-8000-000000000002',v_snapshot
  );
  IF v_result->>'documentNo' <> v_custom_document_no THEN
    RAISE EXCEPTION 'CUSTOM_DOCUMENT_NO_NOT_HONORED';
  END IF;
  v_custom_note := (v_result->>'noteId')::uuid;

  v_result := public.commercial_delivery_issue_note(
    NULL,v_custom_note,1,
    '70000000-0000-4000-8000-000000000003',
    v_snapshot || '{"deliveryAddress":"Custom document number revision"}'::jsonb
  );
  IF v_result->>'documentNo' <> v_custom_document_no
    OR (v_result->>'version')::int <> 2
  THEN
    RAISE EXCEPTION 'CUSTOM_DOCUMENT_NO_REVISION_FAILED';
  END IF;

  v_result := public.commercial_delivery_save_draft(
    NULL,0,'70000000-0000-4000-8000-000000000004',
    jsonb_set(v_snapshot, '{customerOrderNo}', '"DOC-NO-COLLISION"'::jsonb)
  );
  v_draft_id := (v_result->>'draftId')::uuid;
  BEGIN
    PERFORM public.commercial_delivery_issue_note(
      v_draft_id,NULL,1,
      '70000000-0000-4000-8000-000000000005',
      jsonb_set(v_snapshot, '{customerOrderNo}', '"DOC-NO-COLLISION"'::jsonb)
    );
    RAISE EXCEPTION 'DUPLICATE_CUSTOM_DOCUMENT_NO_ALLOWED';
  EXCEPTION WHEN SQLSTATE '23505' THEN NULL;
  END;

  v_snapshot := jsonb_set(
    v_base, '{documentNo}', to_jsonb(repeat('X',81)), true
  );
  v_result := public.commercial_delivery_save_draft(
    NULL,0,'70000000-0000-4000-8000-000000000006',v_snapshot
  );
  v_draft_id := (v_result->>'draftId')::uuid;
  BEGIN
    PERFORM public.commercial_delivery_issue_note(
      v_draft_id,NULL,1,
      '70000000-0000-4000-8000-000000000007',v_snapshot
    );
    RAISE EXCEPTION 'OVERSIZED_DOCUMENT_NO_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;
END;
$custom_document_no$;

DO $verify$
DECLARE
  v_note uuid := (SELECT value::uuid FROM delivery_test_ids WHERE key='note');
  v_count int;
BEGIN
  SELECT count(*) INTO v_count FROM public.commercial_delivery_note_versions WHERE note_id=v_note;
  IF v_count <> 2 THEN RAISE EXCEPTION 'DELIVERY_VERSION_COUNT_INVALID'; END IF;
  IF (SELECT snapshot->>'deliveryAddress'
      FROM public.commercial_delivery_note_versions
      WHERE note_id=v_note AND version=1) <> 'Synthetic delivery address'
  THEN RAISE EXCEPTION 'DELIVERY_V1_SNAPSHOT_CHANGED'; END IF;
  IF (SELECT snapshot->>'deliveryAddress'
      FROM public.commercial_delivery_note_versions
      WHERE note_id=v_note AND version=2) <> 'Corrected address'
  THEN RAISE EXCEPTION 'DELIVERY_V2_SNAPSHOT_INVALID'; END IF;
  BEGIN
    UPDATE public.commercial_delivery_note_versions SET version=9 WHERE note_id=v_note AND version=1;
    RAISE EXCEPTION 'DELIVERY_VERSION_MUTABLE';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
  BEGIN
    UPDATE public.commercial_delivery_note_events SET event_type='REVISED' WHERE note_id=v_note;
    RAISE EXCEPTION 'DELIVERY_EVENT_MUTABLE';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
  IF NOT EXISTS (
    SELECT 1 FROM storage.objects
    WHERE bucket_id='commercial-delivery-note-item-images'
      AND name=(
        SELECT snapshot#>>'{items,0,photoPath}'
        FROM public.commercial_delivery_note_versions
        WHERE note_id=v_note AND version=1
      )
  ) THEN
    RAISE EXCEPTION 'DELIVERY_V1_PHOTO_MISSING';
  END IF;
  BEGIN
    PERFORM public.commercial_delivery_record_receipt(
      v_note,2,'50000000-0000-4000-8000-000000000023',
      'Receiver',clock_timestamp(),'500000 pcs','',
      'organizations/forged/receipt.jpg',
      'Unsupported receipt evidence path'
    );
    RAISE EXCEPTION 'RECEIPT_EVIDENCE_PATH_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  PERFORM public.commercial_delivery_record_receipt(
    v_note,2,'50000000-0000-4000-8000-000000000004',
    'Receiver',clock_timestamp(),'500000 pcs','','',
    'Signed paper delivery receipt'
  );
  IF (SELECT status FROM public.commercial_delivery_notes WHERE id=v_note) <> 'RECEIPT_RECORDED' THEN
    RAISE EXCEPTION 'DELIVERY_RECEIPT_STATUS_INVALID';
  END IF;
END;
$verify$;

DO $rbac$
BEGIN
  BEGIN
    PERFORM public.commercial_delivery_void_note(
      (SELECT value::uuid FROM delivery_test_ids WHERE key='note'),2,
      '50000000-0000-4000-8000-000000000021',
      'Sales must not void a receipted note'
    );
    RAISE EXCEPTION 'RECEIPTED_NOTE_SALES_VOID_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '21000000-0000-4000-8000-000000000002',
    true
  );
  BEGIN
    PERFORM public.commercial_delivery_issue_note(
      NULL,(SELECT value::uuid FROM delivery_test_ids WHERE key='note'),2,
      '50000000-0000-4000-8000-000000000005',
      (SELECT value::jsonb FROM delivery_test_ids WHERE key='snapshot')
    );
    RAISE EXCEPTION 'CROSS_ORG_REVISION_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '21000000-0000-4000-8000-000000000004',
    true
  );
  BEGIN
    PERFORM public.commercial_delivery_save_draft(
      NULL,0,'50000000-0000-4000-8000-000000000006',
      (SELECT value::jsonb FROM delivery_test_ids WHERE key='snapshot')
    );
    RAISE EXCEPTION 'VIEWER_WRITE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$rbac$;

DO $bucket$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM storage.buckets
    WHERE id='commercial-delivery-note-item-images' AND public=false
  ) THEN RAISE EXCEPTION 'DELIVERY_PRIVATE_BUCKET_MISSING'; END IF;
  IF has_table_privilege('authenticated','public.commercial_delivery_notes','INSERT')
    OR has_table_privilege('authenticated','public.commercial_delivery_note_versions','UPDATE')
  THEN RAISE EXCEPTION 'DELIVERY_DIRECT_WRITE_GRANTED'; END IF;
  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname='storage'
      AND tablename='objects'
      AND policyname='commercial_delivery_note_images_delete'
      AND cmd='DELETE'
  ) THEN
    RAISE EXCEPTION 'DELIVERY_HISTORICAL_PHOTO_DELETE_POLICY_PRESENT';
  END IF;
END;
$bucket$;

SELECT 'COMMERCIAL_DELIVERY_NOTES_PG17=PASS' AS check_name;
SELECT 'COMMERCIAL_DELIVERY_NOTES_IDEMPOTENCY_AND_VERSIONING=PASS' AS check_name;
SELECT 'COMMERCIAL_DELIVERY_NOTES_RBAC_AND_RECEIPT=PASS' AS check_name;
SELECT 'COMMERCIAL_DELIVERY_NOTES_PHOTO_REFERENCE_AND_DELETE_POLICY=PASS' AS check_name;
