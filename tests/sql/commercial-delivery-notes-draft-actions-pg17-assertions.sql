\set ON_ERROR_STOP on

INSERT INTO public.organizations(id, name) VALUES
  ('12000000-0000-4000-8000-000000000001','Delivery Actions Org A'),
  ('12000000-0000-4000-8000-000000000002','Delivery Actions Org B');

INSERT INTO auth.users(id, email) VALUES
  ('24000000-0000-4000-8000-000000000001','delivery-actions-owner@example.test'),
  ('24000000-0000-4000-8000-000000000002','delivery-actions-peer@example.test'),
  ('24000000-0000-4000-8000-000000000003','delivery-actions-manager@example.test'),
  ('24000000-0000-4000-8000-000000000004','delivery-actions-cross@example.test');

INSERT INTO public.profiles(
  id,user_id,org_id,full_name,email,role,is_active
) VALUES
  ('23000000-0000-4000-8000-000000000001','24000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001','Delivery Actions Owner','delivery-actions-owner@example.test','sales',true),
  ('23000000-0000-4000-8000-000000000002','24000000-0000-4000-8000-000000000002','12000000-0000-4000-8000-000000000001','Delivery Actions Peer','delivery-actions-peer@example.test','sales',true),
  ('23000000-0000-4000-8000-000000000003','24000000-0000-4000-8000-000000000003','12000000-0000-4000-8000-000000000001','Delivery Actions Manager','delivery-actions-manager@example.test','manager',true),
  ('23000000-0000-4000-8000-000000000004','24000000-0000-4000-8000-000000000004','12000000-0000-4000-8000-000000000002','Delivery Actions Cross Org','delivery-actions-cross@example.test','sales',true);

INSERT INTO public.cpc_customer_references(
  id,org_id,reference_kind,external_source,external_customer_id,
  display_name_snapshot,source_synced_at,status
) VALUES (
  '34000000-0000-4000-8000-000000000001',
  '12000000-0000-4000-8000-000000000001',
  'canonical','DELIVERY-ACTIONS-TEST','DELIVERY-ACTIONS-CUSTOMER',
  'Delivery Actions Customer',clock_timestamp(),'active'
);

INSERT INTO public.cpc_projects(
  id,org_id,customer_reference_id,title,objective_summary,
  project_type,owner_profile_id,status,stage,waiting_on,next_check_at,
  priority,created_by_profile_id
) VALUES (
  '35000000-0000-4000-8000-000000000001',
  '12000000-0000-4000-8000-000000000001',
  '34000000-0000-4000-8000-000000000001',
  'Delivery Actions Project','Delivery return/delete transaction test','other',
  '23000000-0000-4000-8000-000000000001','active','in_progress',
  'customer',clock_timestamp()+interval '1 day','medium',
  '23000000-0000-4000-8000-000000000001'
);

INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES (
  'commercial-delivery-note-item-images',
  'organizations/12000000-0000-4000-8000-000000000001/23000000-0000-4000-8000-000000000001/65000000-0000-4000-8000-000000000001/45000000-0000-4000-8000-000000000001.jpg',
  '24000000-0000-4000-8000-000000000001'
);

CREATE TEMP TABLE delivery_action_ids(
  key text PRIMARY KEY,
  value text NOT NULL
);

SELECT set_config(
  'request.jwt.claim.sub',
  '24000000-0000-4000-8000-000000000001',
  false
);
SELECT set_config('request.jwt.claim.role','authenticated',false);

DO $create_notes$
DECLARE
  v_snapshot jsonb := jsonb_build_object(
    'kind','delivery_note',
    'templateVersion','delivery_note_v2',
    'language','zh',
    'documentNo','HD-DN-2612-900001',
    'date','2026-12-02',
    'salespersonName','Spoofed Browser Sales',
    'customerReferenceId','34000000-0000-4000-8000-000000000001',
    'customerName','Delivery Actions Customer',
    'customerOrderNo','PO-ACTIONS-001',
    'quotationNo','',
    'cpcProjectId','35000000-0000-4000-8000-000000000001',
    'projectName','Delivery Actions Project',
    'shipToCompany','Delivery Actions Customer',
    'contactName','Receiver',
    'phone','13800000000',
    'deliveryAddress','Synthetic return/delete address',
    'notes','',
    'showAmounts',true,
    'currency','CNY',
    'items',jsonb_build_array(jsonb_build_object(
      'id','45000000-0000-4000-8000-000000000001',
      'name','Return delete sample',
      'specification','Synthetic',
      'material','PET',
      'customerPartNo','P-ACTIONS',
      'batch','B-ACTIONS',
      'quantity','1000',
      'unit','pcs',
      'unitPrice','1.2500',
      'note','V1 immutable',
      'photoPath','organizations/12000000-0000-4000-8000-000000000001/23000000-0000-4000-8000-000000000001/65000000-0000-4000-8000-000000000001/45000000-0000-4000-8000-000000000001.jpg'
    )),
    'logistics',jsonb_build_object(
      'method','company','carrier','','trackingNo','','plateNo','',
      'driver','','packaging','Carton','packageCount','2',
      'expectedArrivalDate','','specialRequirements','','notes',''
    )
  );
  v_draft jsonb;
  v_note jsonb;
BEGIN
  INSERT INTO delivery_action_ids VALUES ('snapshot',v_snapshot::text);

  v_draft := public.commercial_delivery_save_draft(
    NULL,0,'56000000-0000-4000-8000-000000000001',v_snapshot
  );
  v_note := public.commercial_delivery_issue_note(
    (v_draft->>'draftId')::uuid,NULL,1,
    '56000000-0000-4000-8000-000000000002',v_snapshot
  );
  INSERT INTO delivery_action_ids VALUES
    ('note_return',v_note->>'noteId'),
    ('document_return',v_note->>'documentNo');

  v_draft := public.commercial_delivery_save_draft(
    NULL,0,'56000000-0000-4000-8000-000000000011',
    jsonb_set(v_snapshot,'{documentNo}','"HD-DN-2612-900002"'::jsonb,true)
  );
  v_note := public.commercial_delivery_issue_note(
    (v_draft->>'draftId')::uuid,NULL,1,
    '56000000-0000-4000-8000-000000000012',
    jsonb_set(v_snapshot,'{documentNo}','"HD-DN-2612-900002"'::jsonb,true)
  );
  INSERT INTO delivery_action_ids VALUES
    ('note_manager_return',v_note->>'noteId'),
    ('document_manager_return',v_note->>'documentNo');
END;
$create_notes$;

DO $sales_return$
DECLARE
  v_note uuid := (SELECT value::uuid FROM delivery_action_ids WHERE key='note_return');
  v_result jsonb;
  v_draft uuid;
  v_snapshot jsonb := (SELECT value::jsonb FROM delivery_action_ids WHERE key='snapshot');
  v_reissue_snapshot jsonb;
BEGIN
  v_result := public.commercial_delivery_return_note_to_draft(
    v_note,1,'56000000-0000-4000-8000-000000000003'
  );
  v_draft := (v_result->>'draftId')::uuid;
  INSERT INTO delivery_action_ids VALUES
    ('returned_draft',v_draft::text),
    ('return_request','56000000-0000-4000-8000-000000000003');

  IF v_result->>'status' <> 'RETURNED_TO_DRAFT'
    OR v_result->>'documentNo' <> (
      SELECT value FROM delivery_action_ids WHERE key='document_return'
    )
    OR (SELECT status FROM public.commercial_delivery_notes WHERE id=v_note)
      <> 'RETURNED_TO_DRAFT'
    OR (
      SELECT source_note_id <> v_note OR source_note_version <> 1
      FROM public.commercial_delivery_drafts WHERE id=v_draft
    )
  THEN
    RAISE EXCEPTION 'RETURN_TO_DRAFT_FAILED';
  END IF;

  v_result := public.commercial_delivery_return_note_to_draft(
    v_note,1,'56000000-0000-4000-8000-000000000003'
  );
  IF v_result->>'status' <> 'REPLAYED'
    OR (SELECT count(*) FROM public.commercial_delivery_drafts
        WHERE source_note_id=v_note AND status='active') <> 1
  THEN
    RAISE EXCEPTION 'RETURN_REPLAY_INVALID';
  END IF;

  BEGIN
    PERFORM public.commercial_delivery_return_note_to_draft(
      v_note,1,'56000000-0000-4000-8000-000000000004'
    );
    RAISE EXCEPTION 'SECOND_RETURN_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  BEGIN
    PERFORM public.commercial_delivery_save_draft(
      v_draft,1,'56000000-0000-4000-8000-000000000005',
      jsonb_set(v_snapshot,'{documentNo}','"CHANGED-RETURNED-NO"'::jsonb,true)
    );
    RAISE EXCEPTION 'RETURNED_DOCUMENT_NO_MUTABLE';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  BEGIN
    PERFORM public.commercial_delivery_issue_note(
      NULL,v_note,1,'56000000-0000-4000-8000-000000000006',v_snapshot
    );
    RAISE EXCEPTION 'OLD_ISSUE_ALLOWED_FOR_RETURNED_NOTE';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  IF (SELECT count(*) FROM public.commercial_delivery_note_versions
      WHERE note_id=v_note) <> 1
  THEN
    RAISE EXCEPTION 'OLD_ISSUE_CHANGED_RETURNED_NOTE';
  END IF;

  v_result := public.commercial_delivery_save_draft(
    v_draft,1,'56000000-0000-4000-8000-000000000007',
    jsonb_set(v_snapshot,'{deliveryAddress}','"Corrected return address"'::jsonb,true)
  );
  IF (v_result->>'revision')::int <> 2 THEN
    RAISE EXCEPTION 'RETURNED_DRAFT_SAVE_FAILED';
  END IF;
  SELECT draft_json INTO v_reissue_snapshot
  FROM public.commercial_delivery_drafts WHERE id=v_draft;

  BEGIN
    PERFORM public.commercial_delivery_reissue_note(
      v_draft,v_note,1,1,
      '56000000-0000-4000-8000-000000000008',
      v_reissue_snapshot
    );
    RAISE EXCEPTION 'REISSUE_OLD_DRAFT_REVISION_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;

  v_result := public.commercial_delivery_reissue_note(
    v_draft,v_note,2,1,
    '56000000-0000-4000-8000-000000000009',
    v_reissue_snapshot
  );
  IF v_result->>'status' <> 'ISSUED'
    OR (v_result->>'version')::int <> 2
    OR v_result->>'documentNo' <> (
      SELECT value FROM delivery_action_ids WHERE key='document_return'
    )
    OR v_result#>>'{snapshot,deliveryAddress}' <> 'Corrected return address'
  THEN
    RAISE EXCEPTION 'REISSUE_V2_FAILED';
  END IF;

  v_result := public.commercial_delivery_reissue_note(
    v_draft,v_note,2,1,
    '56000000-0000-4000-8000-000000000009',
    v_reissue_snapshot
  );
  IF v_result->>'status' <> 'REPLAYED' THEN
    RAISE EXCEPTION 'REISSUE_REPLAY_FAILED';
  END IF;

  IF (SELECT status FROM public.commercial_delivery_notes WHERE id=v_note) <> 'ISSUED'
    OR (SELECT latest_version FROM public.commercial_delivery_notes WHERE id=v_note) <> 2
    OR (SELECT snapshot->>'deliveryAddress'
        FROM public.commercial_delivery_note_versions
        WHERE note_id=v_note AND version=1) <> 'Synthetic return/delete address'
    OR (SELECT snapshot->>'deliveryAddress'
        FROM public.commercial_delivery_note_versions
        WHERE note_id=v_note AND version=2) <> 'Corrected return address'
  THEN
    RAISE EXCEPTION 'REISSUE_HISTORY_INVALID';
  END IF;
END;
$sales_return$;

DO $manager_return$
DECLARE
  v_note uuid := (
    SELECT value::uuid FROM delivery_action_ids WHERE key='note_manager_return'
  );
  v_result jsonb;
  v_draft uuid;
  v_snapshot jsonb := jsonb_set(
    (SELECT value::jsonb FROM delivery_action_ids WHERE key='snapshot'),
    '{documentNo}',
    to_jsonb((SELECT value FROM delivery_action_ids WHERE key='document_manager_return')),
    true
  );
BEGIN
  PERFORM set_config(
    'request.jwt.claim.sub',
    '24000000-0000-4000-8000-000000000003',
    true
  );
  v_result := public.commercial_delivery_return_note_to_draft(
    v_note,1,'56000000-0000-4000-8000-000000000013'
  );
  v_draft := (v_result->>'draftId')::uuid;
  IF v_result->>'status' <> 'RETURNED_TO_DRAFT'
    OR (SELECT owner_profile_id FROM public.commercial_delivery_drafts WHERE id=v_draft)
      <> '23000000-0000-4000-8000-000000000001'
  THEN
    RAISE EXCEPTION 'MANAGER_RETURN_FAILED';
  END IF;
  SELECT draft_json INTO v_snapshot
  FROM public.commercial_delivery_drafts WHERE id=v_draft;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '24000000-0000-4000-8000-000000000001',
    true
  );
  v_result := public.commercial_delivery_reissue_note(
    v_draft,v_note,1,1,'56000000-0000-4000-8000-000000000014',v_snapshot
  );
  IF v_result->>'status' <> 'ISSUED' OR (v_result->>'version')::int <> 2 THEN
    RAISE EXCEPTION 'MANAGER_RETURN_SALES_REISSUE_FAILED';
  END IF;

  PERFORM public.commercial_delivery_record_receipt(
    v_note,2,'56000000-0000-4000-8000-000000000015',
    'Signed Receiver',clock_timestamp(),'1000 pcs','','',
    'Signed paper delivery receipt'
  );
END;
$manager_return$;

DO $delete_security$
DECLARE
  v_note uuid := (SELECT value::uuid FROM delivery_action_ids WHERE key='note_return');
  v_receipted uuid := (
    SELECT value::uuid FROM delivery_action_ids WHERE key='note_manager_return'
  );
BEGIN
  PERFORM set_config(
    'request.jwt.claim.sub',
    '24000000-0000-4000-8000-000000000002',
    true
  );
  BEGIN
    PERFORM public.commercial_delivery_delete_note(
      v_note,2,'56000000-0000-4000-8000-000000000016'
    );
    RAISE EXCEPTION 'NON_OWNER_SALES_DELETE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '24000000-0000-4000-8000-000000000004',
    true
  );
  BEGIN
    PERFORM public.commercial_delivery_delete_note(
      v_note,2,'56000000-0000-4000-8000-000000000017'
    );
    RAISE EXCEPTION 'CROSS_ORG_DELETE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '24000000-0000-4000-8000-000000000003',
    true
  );
  BEGIN
    PERFORM public.commercial_delivery_return_note_to_draft(
      v_receipted,2,'56000000-0000-4000-8000-000000000018'
    );
    RAISE EXCEPTION 'RECEIPTED_NOTE_RETURN_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
  BEGIN
    PERFORM public.commercial_delivery_delete_note(
      v_receipted,2,'56000000-0000-4000-8000-000000000019'
    );
    RAISE EXCEPTION 'RECEIPTED_NOTE_DELETE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '24000000-0000-4000-8000-000000000001',
    true
  );
  BEGIN
    PERFORM public.commercial_delivery_delete_draft(
      (SELECT value::uuid FROM delivery_action_ids WHERE key='returned_draft'),
      3
    );
    RAISE EXCEPTION 'RETURNED_DRAFT_DELETE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '24000000-0000-4000-8000-000000000003',
    true
  );
  PERFORM public.commercial_delivery_delete_note(
    v_note,2,'56000000-0000-4000-8000-000000000020'
  );
  IF (SELECT status FROM public.commercial_delivery_notes WHERE id=v_note)
      <> 'DELETED'
    OR (SELECT deleted_by_profile_id
        FROM public.commercial_delivery_notes WHERE id=v_note)
      <> '23000000-0000-4000-8000-000000000003'
    OR (SELECT deleted_at IS NOT NULL
        FROM public.commercial_delivery_notes WHERE id=v_note) IS NOT TRUE
    OR (SELECT count(*) FROM public.commercial_delivery_note_versions
        WHERE note_id=v_note) <> 2
    OR (SELECT count(*) FROM public.commercial_delivery_note_events
        WHERE note_id=v_note AND event_type='DELETED') <> 1
  THEN
    RAISE EXCEPTION 'SOFT_DELETE_AUDIT_INVALID';
  END IF;

  PERFORM public.commercial_delivery_delete_note(
    v_note,2,'56000000-0000-4000-8000-000000000020'
  );
  IF (SELECT count(*) FROM public.commercial_delivery_note_events
      WHERE note_id=v_note AND event_type='DELETED') <> 1
  THEN
    RAISE EXCEPTION 'DELETE_REPLAY_CREATED_DUPLICATE';
  END IF;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '24000000-0000-4000-8000-000000000001',
    true
  );
  BEGIN
    PERFORM public.commercial_delivery_issue_note(
      NULL,v_note,2,'56000000-0000-4000-8000-000000000021',
      (SELECT value::jsonb FROM delivery_action_ids WHERE key='snapshot')
    );
    RAISE EXCEPTION 'DELETED_NOTE_ISSUE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  IF (SELECT count(*) FROM public.commercial_delivery_note_versions
      WHERE note_id=v_note) <> 2
    OR NOT EXISTS (
      SELECT 1 FROM public.commercial_delivery_notes WHERE id=v_note
    )
  THEN
    RAISE EXCEPTION 'DELETED_NOTE_HISTORY_LOST';
  END IF;
END;
$delete_security$;

SELECT 'COMMERCIAL_DELIVERY_NOTES_RETURN_TO_DRAFT=PASS' AS check_name;
SELECT 'COMMERCIAL_DELIVERY_NOTES_REISSUE_VERSIONING=PASS' AS check_name;
SELECT 'COMMERCIAL_DELIVERY_NOTES_SOFT_DELETE_AND_RBAC=PASS' AS check_name;
