\set ON_ERROR_STOP on

INSERT INTO public.organizations(id,name) VALUES
  ('81000000-0000-4000-8000-000000000001','Machine Lock Org A'),
  ('81000000-0000-4000-8000-000000000002','Machine Lock Org B');

INSERT INTO auth.users(id,email) VALUES
  ('82000000-0000-4000-8000-000000000001','machine-admin@example.test'),
  ('82000000-0000-4000-8000-000000000002','machine-manager@example.test'),
  ('82000000-0000-4000-8000-000000000003','machine-sales@example.test'),
  ('82000000-0000-4000-8000-000000000004','machine-viewer@example.test'),
  ('82000000-0000-4000-8000-000000000005','machine-cross@example.test');

INSERT INTO public.profiles(
  id,user_id,org_id,full_name,email,role,is_active
) VALUES
  ('83000000-0000-4000-8000-000000000001','82000000-0000-4000-8000-000000000001','81000000-0000-4000-8000-000000000001','Machine Admin','machine-admin@example.test','admin',true),
  ('83000000-0000-4000-8000-000000000002','82000000-0000-4000-8000-000000000002','81000000-0000-4000-8000-000000000001','Machine Manager','machine-manager@example.test','manager',true),
  ('83000000-0000-4000-8000-000000000003','82000000-0000-4000-8000-000000000003','81000000-0000-4000-8000-000000000001','Machine Sales','machine-sales@example.test','sales',true),
  ('83000000-0000-4000-8000-000000000004','82000000-0000-4000-8000-000000000004','81000000-0000-4000-8000-000000000001','Machine Viewer','machine-viewer@example.test','viewer',true),
  ('83000000-0000-4000-8000-000000000005','82000000-0000-4000-8000-000000000005','81000000-0000-4000-8000-000000000002','Machine Cross','machine-cross@example.test','sales',true);

SELECT set_config(
  'request.jwt.claim.sub',
  '82000000-0000-4000-8000-000000000001',
  false
);
SELECT set_config('request.jwt.claim.role','authenticated',false);

CREATE TEMP TABLE machine_ids(
  key text PRIMARY KEY,
  value text NOT NULL
);

DO $fixture$
DECLARE
  v_supplier jsonb;
  v_product jsonb;
  v_machine jsonb;
  v_supplier_id uuid;
  v_non_equipment_supplier_id uuid;
  v_product_id uuid;
  v_machine_id uuid;
  v_no_lock_id uuid;
  v_locks jsonb;
BEGIN
  v_supplier := public.commercial_supplier_save_supplier(
    NULL,0,'88000000-0000-4000-8000-000000000001',
    jsonb_build_object(
      'companyName','QA Equipment Supplier',
      'category','设备供应商',
      'contactName','Equipment Contact',
      'phone','13800001001',
      'address','Synthetic equipment address',
      'defaultPaymentTerms','月结30天',
      'defaultDeliveryTerms','送货到厂',
      'notes','Machine lock QA only',
      'status','active'
    )
  );
  v_supplier_id := (v_supplier->>'id')::uuid;

  v_product := public.commercial_supplier_save_product(
    NULL,v_supplier_id,0,'88000000-0000-4000-8000-000000000002',
    jsonb_build_object(
      'name','QA Hot Stamping Machine',
      'category','机器设备',
      'specModel','QA-MODEL-01',
      'materialProcess','Servo',
      'unit','台',
      'priceType','FIXED',
      'basePriceThousandths',120000000,
      'notes','Synthetic machine product',
      'status','active',
      'imagePath',''
    ),
    'QA initial price'
  );
  v_product_id := (v_product->>'id')::uuid;

  v_supplier := public.commercial_supplier_save_supplier(
    NULL,0,'88000000-0000-4000-8000-000000000015',
    jsonb_build_object(
      'companyName','QA Non Equipment Supplier',
      'category','花膜供应商',
      'contactName','Film Contact',
      'phone','13800001002',
      'address','Synthetic film address',
      'defaultPaymentTerms','',
      'defaultDeliveryTerms','',
      'notes','Machine lock negative-path QA only',
      'status','active'
    )
  );
  v_non_equipment_supplier_id := (v_supplier->>'id')::uuid;

  BEGIN
    PERFORM public.commercial_supplier_machine_lock_save(
      NULL,
      v_non_equipment_supplier_id,
      0,
      '88000000-0000-4000-8000-000000000016',
      jsonb_build_object(
        'clientDraftId','88000000-0000-4000-8000-000000000017',
        'supplierProductId',NULL,
        'name','Blocked Machine',
        'model','',
        'serialNo','',
        'purchaseOrderRef','',
        'notes','Must be rejected',
        'lockEnabled',false
      ),
      '[]'::jsonb
    );
    RAISE EXCEPTION 'NON_EQUIPMENT_MACHINE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  v_machine := public.commercial_supplier_machine_lock_save(
    NULL,
    v_supplier_id,
    0,
    '88000000-0000-4000-8000-000000000003',
    jsonb_build_object(
      'clientDraftId','88000000-0000-4000-8000-000000000099',
      'supplierProductId',v_product_id,
      'name','QA Machine A',
      'model','QA-MODEL-01',
      'serialNo','QA-SN-001',
      'purchaseOrderRef','QA-PO-001',
      'notes','No lock default',
      'lockEnabled',false
    ),
    '[]'::jsonb
  );
  v_no_lock_id := (v_machine->>'id')::uuid;
  IF (v_machine->>'lockEnabled')::boolean
    OR jsonb_array_length(v_machine->'locks') <> 0
    OR EXISTS (
      SELECT 1 FROM public.commercial_supplier_machine_lock_passwords
      WHERE machine_id = v_no_lock_id
    )
  THEN
    RAISE EXCEPTION 'DEFAULT_NO_LOCK_FAILED';
  END IF;

  v_locks := jsonb_build_array(
    jsonb_build_object(
      'sequence',1,
      'lockedAt','2027-01-01T09:00:00+08:00',
      'note','First lock',
      'passwordEnvelope',jsonb_build_object(
        'ciphertext',repeat('A',32),
        'iv',repeat('B',16),
        'tag',repeat('C',22),
        'keyVersion','qa-v1',
        'fingerprint',repeat('1',64)
      )
    ),
    jsonb_build_object(
      'sequence',2,
      'lockedAt','2027-02-01T09:00:00+08:00',
      'note','Second lock',
      'passwordEnvelope',jsonb_build_object(
        'ciphertext',repeat('D',32),
        'iv',repeat('E',16),
        'tag',repeat('F',22),
        'keyVersion','qa-v1',
        'fingerprint',repeat('2',64)
      )
    ),
    jsonb_build_object(
      'sequence',3,
      'lockedAt','2027-03-01T09:00:00+08:00',
      'note','Third lock',
      'passwordEnvelope',jsonb_build_object(
        'ciphertext',repeat('G',32),
        'iv',repeat('H',16),
        'tag',repeat('J',22),
        'keyVersion','qa-v1',
        'fingerprint',repeat('3',64)
      )
    )
  );

  v_machine := public.commercial_supplier_machine_lock_save(
    v_no_lock_id,
    v_supplier_id,
    1,
    '88000000-0000-4000-8000-000000000004',
    jsonb_build_object(
      'clientDraftId',v_no_lock_id,
      'supplierProductId',v_product_id,
      'name','QA Machine A',
      'model','QA-MODEL-01',
      'serialNo','QA-SN-001',
      'purchaseOrderRef','QA-PO-001',
      'notes','Three independent locks',
      'lockEnabled',true
    ),
    v_locks
  );
  IF jsonb_array_length(v_machine->'locks') <> 3
    OR (SELECT count(*) FROM public.commercial_supplier_machine_lock_passwords
        WHERE machine_id=v_no_lock_id) <> 3
  THEN
    RAISE EXCEPTION 'THREE_LOCK_SAVE_FAILED';
  END IF;

  v_machine := public.commercial_supplier_machine_lock_save(
    v_no_lock_id,
    v_supplier_id,
    1,
    '88000000-0000-4000-8000-000000000004',
    jsonb_build_object(
      'clientDraftId',v_no_lock_id,
      'supplierProductId',v_product_id,
      'name','QA Machine A',
      'model','QA-MODEL-01',
      'serialNo','QA-SN-001',
      'purchaseOrderRef','QA-PO-001',
      'notes','Three independent locks',
      'lockEnabled',true
    ),
    v_locks
  );
  IF (SELECT count(*) FROM public.commercial_supplier_machine_lock_passwords
      WHERE machine_id=v_no_lock_id) <> 3
  THEN
    RAISE EXCEPTION 'IDEMPOTENT_REPLAY_CREATED_PASSWORD';
  END IF;

  BEGIN
    PERFORM public.commercial_supplier_machine_lock_save(
      v_no_lock_id,
      v_supplier_id,
      1,
      '88000000-0000-4000-8000-000000000013',
      jsonb_build_object(
        'clientDraftId',v_no_lock_id,
        'supplierProductId',v_product_id,
        'name','QA Machine A',
        'model','QA-MODEL-01',
        'serialNo','QA-SN-001',
        'purchaseOrderRef','QA-PO-001',
        'notes','Stale write',
        'lockEnabled',false
      ),
      '[]'::jsonb
    );
    RAISE EXCEPTION 'STALE_MACHINE_VERSION_ALLOWED';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;

  BEGIN
    PERFORM public.commercial_supplier_machine_lock_save(
      v_no_lock_id,
      v_supplier_id,
      2,
      '88000000-0000-4000-8000-000000000014',
      jsonb_build_object(
        'clientDraftId',v_no_lock_id,
        'supplierProductId',v_product_id,
        'name','QA Machine A',
        'model','QA-MODEL-01',
        'serialNo','QA-SN-001',
        'purchaseOrderRef','QA-PO-001',
        'notes','Fourth lock attempt',
        'lockEnabled',true
      ),
      jsonb_build_array(
        '{}'::jsonb,'{}'::jsonb,'{}'::jsonb,'{}'::jsonb
      )
    );
    RAISE EXCEPTION 'FOURTH_LOCK_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.commercial_supplier_machine_lock_save(
      v_no_lock_id,
      v_supplier_id,
      2,
      '88000000-0000-4000-8000-000000000005',
      jsonb_build_object(
        'clientDraftId',v_no_lock_id,
        'supplierProductId',v_product_id,
        'name','QA Machine A',
        'model','QA-MODEL-01',
        'serialNo','QA-SN-001',
        'purchaseOrderRef','QA-PO-001',
        'notes','Bad order',
        'lockEnabled',true
      ),
      jsonb_build_array(
        jsonb_build_object(
          'sequence',1,
          'lockedAt','2027-03-01T09:00:00+08:00',
          'note','',
          'passwordEnvelope',jsonb_build_object(
            'ciphertext',repeat('K',32),
            'iv',repeat('L',16),
            'tag',repeat('M',22),
            'keyVersion','qa-v1',
            'fingerprint',repeat('4',64)
          )
        ),
        jsonb_build_object(
          'sequence',2,
          'lockedAt','2027-02-01T09:00:00+08:00',
          'note','',
          'passwordEnvelope',jsonb_build_object(
            'ciphertext',repeat('N',32),
            'iv',repeat('P',16),
            'tag',repeat('Q',22),
            'keyVersion','qa-v1',
            'fingerprint',repeat('5',64)
          )
        )
      )
    );
    RAISE EXCEPTION 'OUT_OF_ORDER_DATETIME_ALLOWED';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.commercial_supplier_machine_lock_save(
      v_no_lock_id,
      v_supplier_id,
      2,
      '88000000-0000-4000-8000-000000000006',
      jsonb_build_object(
        'clientDraftId',v_no_lock_id,
        'supplierProductId',v_product_id,
        'name','QA Machine A',
        'model','QA-MODEL-01',
        'serialNo','QA-SN-001',
        'purchaseOrderRef','QA-PO-001',
        'notes','Duplicate password fingerprint',
        'lockEnabled',true
      ),
      jsonb_build_array(
        jsonb_build_object(
          'sequence',1,
          'lockedAt','2027-01-01T09:00:00+08:00',
          'note','',
          'passwordEnvelope',jsonb_build_object(
            'ciphertext',repeat('A',32),
            'iv',repeat('B',16),
            'tag',repeat('C',22),
            'keyVersion','qa-v1',
            'fingerprint',repeat('1',64)
          )
        )
      )
    );
    RAISE EXCEPTION 'DUPLICATE_PASSWORD_ALLOWED';
  EXCEPTION WHEN SQLSTATE '23505' THEN NULL;
  END;

  v_machine := public.commercial_supplier_machine_lock_save(
    v_no_lock_id,
    v_supplier_id,
    2,
    '88000000-0000-4000-8000-000000000007',
    jsonb_build_object(
      'clientDraftId',v_no_lock_id,
      'supplierProductId',v_product_id,
      'name','QA Machine A',
      'model','QA-MODEL-01',
      'serialNo','QA-SN-001',
      'purchaseOrderRef','QA-PO-001',
      'notes','Temporarily disabled',
      'lockEnabled',false
    ),
    '[]'::jsonb
  );
  IF (SELECT count(*) FROM public.commercial_supplier_machine_locks
      WHERE machine_id=v_no_lock_id AND status='disabled') <> 3
    OR (SELECT count(*) FROM public.commercial_supplier_machine_lock_passwords
        WHERE machine_id=v_no_lock_id) <> 3
  THEN
    RAISE EXCEPTION 'DISABLE_LOCK_HISTORY_FAILED';
  END IF;

  INSERT INTO machine_ids VALUES
    ('supplier',v_supplier_id::text),
    ('non_equipment_supplier',v_non_equipment_supplier_id::text),
    ('product',v_product_id::text),
    ('machine',v_no_lock_id::text);
END;
$fixture$;

DO $password_access$
DECLARE
  v_machine uuid := (SELECT value::uuid FROM machine_ids WHERE key='machine');
  v_lock uuid;
  v_result jsonb;
BEGIN
  PERFORM public.commercial_supplier_machine_lock_save(
    v_machine,
    (SELECT value::uuid FROM machine_ids WHERE key='supplier'),
    3,
    '88000000-0000-4000-8000-000000000008',
    jsonb_build_object(
      'clientDraftId',v_machine,
      'supplierProductId',(SELECT value::uuid FROM machine_ids WHERE key='product'),
      'name','QA Machine A',
      'model','QA-MODEL-01',
      'serialNo','QA-SN-001',
      'purchaseOrderRef','QA-PO-001',
      'notes','Re-enabled',
      'lockEnabled',true
    ),
    jsonb_build_array(
      jsonb_build_object(
        'sequence',1,
        'lockedAt','2027-04-01T09:00:00+08:00',
        'note','Replacement first lock',
        'passwordEnvelope',jsonb_build_object(
          'ciphertext',repeat('R',32),
          'iv',repeat('S',16),
          'tag',repeat('T',22),
          'keyVersion','qa-v1',
          'fingerprint',repeat('6',64)
        )
      )
    )
  );
  SELECT id INTO v_lock
  FROM public.commercial_supplier_machine_locks
  WHERE machine_id=v_machine AND lock_sequence=1 AND status='active';
  v_result := public.commercial_supplier_machine_lock_password_access(
    v_machine,
    v_lock,
    '88000000-0000-4000-8000-000000000009',
    'REVEAL'
  );
  IF v_result->>'keyVersion' <> 'qa-v1'
    OR length(v_result->>'ciphertext') < 24
    OR v_result ? 'password'
  THEN
    RAISE EXCEPTION 'PASSWORD_ACCESS_ENVELOPE_INVALID';
  END IF;
  IF (SELECT count(*) FROM public.commercial_supplier_audit_events
      WHERE machine_id=v_machine
        AND action='MACHINE_LOCK_PASSWORD_REVEALED') <> 1
  THEN
    RAISE EXCEPTION 'PASSWORD_REVEAL_AUDIT_MISSING';
  END IF;

  v_result := public.commercial_supplier_machine_lock_password_access(
    v_machine,
    v_lock,
    '88000000-0000-4000-8000-000000000010',
    'COPY'
  );
  IF (SELECT count(*) FROM public.commercial_supplier_audit_events
      WHERE machine_id=v_machine
        AND action='MACHINE_LOCK_PASSWORD_COPIED') <> 1
  THEN
    RAISE EXCEPTION 'PASSWORD_COPY_AUDIT_MISSING';
  END IF;

  BEGIN
    UPDATE public.commercial_supplier_machine_lock_passwords
    SET key_version='changed'
    WHERE machine_id=v_machine;
    RAISE EXCEPTION 'PASSWORD_HISTORY_MUTABLE';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$password_access$;

DO $security$
DECLARE
  v_supplier uuid := (SELECT value::uuid FROM machine_ids WHERE key='supplier');
  v_machine uuid := (SELECT value::uuid FROM machine_ids WHERE key='machine');
  v_lock uuid := (
    SELECT id FROM public.commercial_supplier_machine_locks
    WHERE machine_id=v_machine AND status='active' LIMIT 1
  );
  v_result jsonb;
BEGIN
  IF has_table_privilege('authenticated',
      'public.commercial_supplier_machine_lock_passwords','SELECT')
    OR has_table_privilege('authenticated',
      'public.commercial_supplier_machine_lock_passwords','INSERT')
    OR has_table_privilege('authenticated',
      'public.commercial_supplier_machine_lock_passwords','UPDATE')
  THEN
    RAISE EXCEPTION 'AUTHENTICATED_PASSWORD_TABLE_PRIVILEGE_TOO_BROAD';
  END IF;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '82000000-0000-4000-8000-000000000003',
    false
  );
  v_result := public.commercial_supplier_machine_lock_list(v_supplier);
  IF (v_result->>'canViewPasswords')::boolean
    OR v_result->'machines'->0 ? 'ciphertext'
  THEN
    RAISE EXCEPTION 'SALES_RECEIVED_SENSITIVE_DATA';
  END IF;
  BEGIN
    PERFORM public.commercial_supplier_machine_lock_password_access(
      v_machine,
      v_lock,
      '88000000-0000-4000-8000-000000000011',
      'REVEAL'
    );
    RAISE EXCEPTION 'SALES_PASSWORD_ACCESS_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '82000000-0000-4000-8000-000000000004',
    false
  );
  BEGIN
    PERFORM public.commercial_supplier_machine_lock_list(v_supplier);
    RAISE EXCEPTION 'VIEWER_MACHINE_LIST_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '82000000-0000-4000-8000-000000000005',
    false
  );
  BEGIN
    PERFORM public.commercial_supplier_machine_lock_list(v_supplier);
    RAISE EXCEPTION 'CROSS_ORG_MACHINE_LIST_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '82000000-0000-4000-8000-000000000003',
    false
  );
  BEGIN
    PERFORM public.commercial_supplier_machine_lock_save(
      v_machine,
      v_supplier,
      4,
      '88000000-0000-4000-8000-000000000012',
      jsonb_build_object(
        'clientDraftId',v_machine,
        'name','Sales cannot save',
        'model','',
        'serialNo','',
        'purchaseOrderRef','',
        'notes','',
        'lockEnabled',false
      ),
      '[]'::jsonb
    );
    RAISE EXCEPTION 'SALES_MACHINE_WRITE_ALLOWED';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END;
$security$;
