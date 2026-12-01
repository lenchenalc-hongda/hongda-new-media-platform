-- HongdaOS commercial delivery notes V1.
-- Independent from quotations and WOS. No inventory, receivable or auto-receipt side effects.
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.profiles') IS NULL
    OR to_regclass('public.organizations') IS NULL
    OR to_regclass('public.cpc_customer_references') IS NULL
    OR to_regclass('public.cpc_projects') IS NULL
    OR to_regclass('storage.buckets') IS NULL
  THEN
    RAISE EXCEPTION 'COMMERCIAL_DELIVERY_NOTE_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

CREATE TABLE public.commercial_delivery_drafts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  owner_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  customer_reference_id uuid REFERENCES public.cpc_customer_references(id),
  customer_name_snapshot text NOT NULL DEFAULT '',
  cpc_project_id uuid REFERENCES public.cpc_projects(id),
  project_name_snapshot text NOT NULL DEFAULT '',
  language text NOT NULL DEFAULT 'zh' CHECK (language IN ('zh','en')),
  revision integer NOT NULL DEFAULT 1 CHECK (revision >= 1),
  status text NOT NULL DEFAULT 'active'
    CHECK (status IN ('active','archived','deleted')),
  draft_json jsonb NOT NULL CHECK (jsonb_typeof(draft_json) = 'object'),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  updated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (id, org_id)
);

CREATE TABLE public.commercial_delivery_draft_revisions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  draft_id uuid NOT NULL,
  org_id uuid NOT NULL,
  revision integer NOT NULL CHECK (revision >= 1),
  request_id uuid NOT NULL,
  snapshot jsonb NOT NULL CHECK (jsonb_typeof(snapshot) = 'object'),
  editor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (draft_id, revision),
  UNIQUE (org_id, request_id),
  FOREIGN KEY (draft_id, org_id)
    REFERENCES public.commercial_delivery_drafts(id, org_id)
);

CREATE TABLE public.commercial_delivery_draft_receipts (
  request_id uuid PRIMARY KEY,
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  draft_id uuid NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  expected_revision integer NOT NULL CHECK (expected_revision >= 0),
  payload_fingerprint text NOT NULL CHECK (payload_fingerprint ~ '^[0-9a-f]{64}$'),
  response_json jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, request_id),
  FOREIGN KEY (draft_id, org_id)
    REFERENCES public.commercial_delivery_drafts(id, org_id)
);

CREATE TABLE public.commercial_delivery_number_sequences (
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  period text NOT NULL CHECK (period ~ '^[0-9]{4}$'),
  next_value bigint NOT NULL CHECK (next_value >= 2),
  PRIMARY KEY (org_id, period)
);

CREATE TABLE public.commercial_delivery_notes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  owner_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  customer_reference_id uuid REFERENCES public.cpc_customer_references(id),
  customer_name_snapshot text NOT NULL,
  cpc_project_id uuid REFERENCES public.cpc_projects(id),
  project_name_snapshot text NOT NULL DEFAULT '',
  document_no text NOT NULL CHECK (
    document_no ~ '^HD-DN-[0-9]{4}-[0-9]{6}$'
  ),
  status text NOT NULL DEFAULT 'ISSUED'
    CHECK (status IN ('ISSUED','RECEIPT_RECORDED','VOID')),
  latest_version integer NOT NULL DEFAULT 0 CHECK (latest_version >= 0),
  issued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  voided_at timestamptz,
  voided_by_profile_id uuid REFERENCES public.profiles(id),
  void_reason text,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, document_no),
  UNIQUE (id, org_id)
);

CREATE TABLE public.commercial_delivery_note_versions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  note_id uuid NOT NULL,
  org_id uuid NOT NULL,
  version integer NOT NULL CHECK (version >= 1),
  request_id uuid NOT NULL,
  snapshot jsonb NOT NULL CHECK (jsonb_typeof(snapshot) = 'object'),
  customer_reference_id uuid REFERENCES public.cpc_customer_references(id),
  customer_name_snapshot text NOT NULL,
  cpc_project_id uuid REFERENCES public.cpc_projects(id),
  project_name_snapshot text NOT NULL DEFAULT '',
  language text NOT NULL CHECK (language IN ('zh','en')),
  show_amounts boolean NOT NULL,
  issued_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  issued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (note_id, version),
  UNIQUE (org_id, request_id),
  FOREIGN KEY (note_id, org_id)
    REFERENCES public.commercial_delivery_notes(id, org_id)
);

CREATE TABLE public.commercial_delivery_note_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  note_id uuid NOT NULL,
  org_id uuid NOT NULL,
  request_id uuid,
  event_type text NOT NULL CHECK (
    event_type IN ('ISSUED','REVISED','VOIDED','RECEIPT_RECORDED')
  ),
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  version integer,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, request_id),
  FOREIGN KEY (note_id, org_id)
    REFERENCES public.commercial_delivery_notes(id, org_id)
);

CREATE TABLE public.commercial_delivery_receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  note_id uuid NOT NULL,
  org_id uuid NOT NULL,
  note_version integer NOT NULL CHECK (note_version >= 1),
  request_id uuid NOT NULL,
  received_by_name text NOT NULL,
  received_at timestamptz NOT NULL,
  received_quantity text NOT NULL DEFAULT '',
  difference_note text NOT NULL DEFAULT '',
  evidence_path text,
  evidence_source text NOT NULL,
  recorded_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (org_id, request_id),
  FOREIGN KEY (note_id, org_id)
    REFERENCES public.commercial_delivery_notes(id, org_id)
);

CREATE INDEX commercial_delivery_drafts_recent_idx
  ON public.commercial_delivery_drafts(org_id, owner_profile_id, updated_at DESC);
CREATE INDEX commercial_delivery_notes_recent_idx
  ON public.commercial_delivery_notes(org_id, owner_profile_id, issued_at DESC);
CREATE INDEX commercial_delivery_versions_recent_idx
  ON public.commercial_delivery_note_versions(org_id, note_id, version DESC);

ALTER TABLE public.commercial_delivery_drafts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_delivery_draft_revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_delivery_draft_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_delivery_number_sequences ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_delivery_notes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_delivery_note_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_delivery_note_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_delivery_receipts ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
  public.commercial_delivery_drafts,
  public.commercial_delivery_draft_revisions,
  public.commercial_delivery_draft_receipts,
  public.commercial_delivery_number_sequences,
  public.commercial_delivery_notes,
  public.commercial_delivery_note_versions,
  public.commercial_delivery_note_events,
  public.commercial_delivery_receipts
FROM PUBLIC, anon, authenticated;

GRANT SELECT ON
  public.commercial_delivery_drafts,
  public.commercial_delivery_draft_revisions,
  public.commercial_delivery_notes,
  public.commercial_delivery_note_versions,
  public.commercial_delivery_note_events,
  public.commercial_delivery_receipts
TO authenticated;

CREATE POLICY commercial_delivery_draft_read
ON public.commercial_delivery_drafts FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = org_id
      AND p.role IN ('admin','manager','sales')
      AND (p.id = owner_profile_id OR p.role IN ('admin','manager'))
  )
);

CREATE POLICY commercial_delivery_draft_revision_read
ON public.commercial_delivery_draft_revisions FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.commercial_delivery_drafts d
    JOIN public.profiles p ON p.org_id = d.org_id
    WHERE d.id = draft_id
      AND d.org_id = commercial_delivery_draft_revisions.org_id
      AND p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','sales')
      AND (p.id = d.owner_profile_id OR p.role IN ('admin','manager'))
  )
);

CREATE POLICY commercial_delivery_note_read
ON public.commercial_delivery_notes FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.org_id = org_id
      AND p.role IN ('admin','manager','sales')
      AND (p.id = owner_profile_id OR p.role IN ('admin','manager'))
  )
);

CREATE POLICY commercial_delivery_note_version_read
ON public.commercial_delivery_note_versions FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.commercial_delivery_notes n
    JOIN public.profiles p ON p.org_id = n.org_id
    WHERE n.id = note_id
      AND n.org_id = commercial_delivery_note_versions.org_id
      AND p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','sales')
      AND (p.id = n.owner_profile_id OR p.role IN ('admin','manager'))
  )
);

CREATE POLICY commercial_delivery_note_event_read
ON public.commercial_delivery_note_events FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.commercial_delivery_notes n
    JOIN public.profiles p ON p.org_id = n.org_id
    WHERE n.id = note_id
      AND n.org_id = commercial_delivery_note_events.org_id
      AND p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','sales')
      AND (p.id = n.owner_profile_id OR p.role IN ('admin','manager'))
  )
);

CREATE POLICY commercial_delivery_receipt_read
ON public.commercial_delivery_receipts FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.commercial_delivery_notes n
    JOIN public.profiles p ON p.org_id = n.org_id
    WHERE n.id = note_id
      AND n.org_id = commercial_delivery_receipts.org_id
      AND p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','sales')
      AND (p.id = n.owner_profile_id OR p.role IN ('admin','manager'))
  )
);

CREATE OR REPLACE FUNCTION public.commercial_delivery_assert_snapshot(
  p_snapshot jsonb,
  p_customer_reference_id uuid,
  p_cpc_project_id uuid,
  p_org_id uuid,
  p_issue_ready boolean
) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $assert$
DECLARE
  v_item jsonb;
  v_customer public.cpc_customer_references%ROWTYPE;
  v_project public.cpc_projects%ROWTYPE;
BEGIN
  IF p_snapshot IS NULL
    OR jsonb_typeof(p_snapshot) <> 'object'
    OR octet_length(p_snapshot::text) > 2097152
    OR p_snapshot->>'kind' <> 'delivery_note'
    OR p_snapshot->>'language' NOT IN ('zh','en')
    OR length(btrim(COALESCE(p_snapshot->>'customerName',''))) NOT BETWEEN 0 AND 300
    OR length(btrim(COALESCE(p_snapshot->>'salespersonName',''))) NOT BETWEEN 1 AND 200
    OR length(COALESCE(p_snapshot->>'deliveryAddress','')) > 2000
    OR jsonb_typeof(p_snapshot->'showAmounts') <> 'boolean'
    OR p_snapshot->>'currency' NOT IN ('CNY','USD','EUR')
    OR jsonb_typeof(p_snapshot->'items') <> 'array'
    OR jsonb_array_length(p_snapshot->'items') NOT BETWEEN 1 AND 100
    OR jsonb_typeof(p_snapshot->'logistics') <> 'object'
    OR p_snapshot#>>'{logistics,method}'
      NOT IN ('company','pickup','express','logistics','other')
  THEN
    RAISE EXCEPTION 'INVALID_DELIVERY_NOTE_SNAPSHOT' USING ERRCODE = '22023';
  END IF;

  IF p_issue_ready
    AND p_snapshot->>'date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
  THEN
    RAISE EXCEPTION 'INVALID_DELIVERY_NOTE_DATE' USING ERRCODE = '22023';
  END IF;

  IF p_customer_reference_id IS NOT NULL THEN
    SELECT * INTO v_customer
    FROM public.cpc_customer_references c
    WHERE c.id = p_customer_reference_id
      AND c.org_id = p_org_id;
    IF NOT FOUND
      OR (
        p_issue_ready
        AND (
          v_customer.status NOT IN ('active','pending_review')
          OR btrim(COALESCE(p_snapshot->>'customerName',''))
            <> btrim(v_customer.display_name_snapshot)
        )
      )
    THEN
      RAISE EXCEPTION 'CUSTOMER_REFERENCE_MISMATCH' USING ERRCODE = '42501';
    END IF;
  END IF;

  IF p_cpc_project_id IS NOT NULL THEN
    SELECT * INTO v_project
    FROM public.cpc_projects project
    WHERE project.id = p_cpc_project_id
      AND project.org_id = p_org_id;
    IF NOT FOUND
      OR p_customer_reference_id IS NULL
      OR v_project.customer_reference_id IS DISTINCT FROM p_customer_reference_id
      OR (
        p_issue_ready
        AND (
          v_project.status <> 'active'
          OR v_project.archived_at IS NOT NULL
          OR btrim(COALESCE(p_snapshot->>'projectName','')) <> btrim(v_project.title)
        )
      )
    THEN
      RAISE EXCEPTION 'PROJECT_REFERENCE_MISMATCH' USING ERRCODE = '42501';
    END IF;
  END IF;

  FOR v_item IN
    SELECT value FROM jsonb_array_elements(p_snapshot->'items')
  LOOP
    IF jsonb_typeof(v_item) <> 'object'
      OR length(COALESCE(v_item->>'name','')) > 300
      OR length(COALESCE(v_item->>'specification','')) > 2000
      OR length(COALESCE(v_item->>'material','')) > 2000
      OR length(COALESCE(v_item->>'customerPartNo','')) > 300
      OR length(COALESCE(v_item->>'batch','')) > 300
      OR length(COALESCE(v_item->>'note','')) > 2000
      OR length(COALESCE(v_item->>'unit','')) > 50
    THEN
      RAISE EXCEPTION 'INVALID_DELIVERY_NOTE_ITEM' USING ERRCODE = '22023';
    END IF;

    IF p_issue_ready AND (
      length(btrim(COALESCE(v_item->>'name',''))) NOT BETWEEN 1 AND 300
      OR length(btrim(COALESCE(v_item->>'unit',''))) NOT BETWEEN 1 AND 50
      OR COALESCE(v_item->>'quantity','')
        !~ '^[0-9]{1,9}([.][0-9]{1,3})?$'
      OR (v_item->>'quantity')::numeric <= 0
      OR (
        (p_snapshot->>'showAmounts')::boolean
        AND (
          COALESCE(v_item->>'unitPrice','')
            !~ '^[0-9]{1,11}([.][0-9]{1,4})?$'
          OR (v_item->>'unitPrice')::numeric < 0
        )
      )
    ) THEN
      RAISE EXCEPTION 'INVALID_DELIVERY_NOTE_ITEM' USING ERRCODE = '22023';
    END IF;
  END LOOP;
END;
$assert$;

REVOKE ALL ON FUNCTION public.commercial_delivery_assert_snapshot(
  jsonb,uuid,uuid,uuid,boolean
) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.commercial_delivery_assert_photo_paths(
  p_snapshot jsonb,
  p_org_id uuid,
  p_owner_profile_id uuid
) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $photos$
DECLARE
  v_item jsonb;
  v_path text;
  v_item_id text;
  v_folders text[];
BEGIN
  FOR v_item IN
    SELECT value FROM jsonb_array_elements(p_snapshot->'items')
  LOOP
    v_path := btrim(COALESCE(v_item->>'photoPath',''));
    CONTINUE WHEN v_path = '';

    v_item_id := COALESCE(v_item->>'id','');
    v_folders := storage.foldername(v_path);
    IF v_item_id !~* '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
      OR COALESCE(array_length(v_folders,1),0) <> 4
      OR v_folders[1] <> 'organizations'
      OR v_folders[2] <> p_org_id::text
      OR v_folders[3] <> p_owner_profile_id::text
      OR v_folders[4] !~* '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
      OR storage.filename(v_path) <> v_item_id || '.jpg'
      OR NOT EXISTS (
        SELECT 1
        FROM storage.objects object
        WHERE object.bucket_id = 'commercial-delivery-note-item-images'
          AND object.name = v_path
      )
    THEN
      RAISE EXCEPTION 'DELIVERY_PHOTO_REFERENCE_INVALID' USING ERRCODE = '42501';
    END IF;
  END LOOP;
END;
$photos$;

REVOKE ALL ON FUNCTION public.commercial_delivery_assert_photo_paths(
  jsonb,uuid,uuid
) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.commercial_delivery_save_draft(
  p_draft_id uuid,
  p_expected_revision integer,
  p_request_id uuid,
  p_snapshot jsonb
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $save$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_draft public.commercial_delivery_drafts%ROWTYPE;
  v_receipt public.commercial_delivery_draft_receipts%ROWTYPE;
  v_id uuid;
  v_revision integer;
  v_customer_id uuid;
  v_project_id uuid;
  v_fingerprint text;
  v_response jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager','sales');
  IF NOT FOUND OR p_request_id IS NULL OR p_snapshot IS NULL THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-delivery-request:' || p_request_id::text, 0)
  );
  p_snapshot := jsonb_set(
    p_snapshot,
    '{salespersonName}',
    to_jsonb(COALESCE(
      NULLIF(btrim(v_actor.full_name),''),
      NULLIF(btrim(v_actor.email),''),
      '未命名用户'
    )),
    true
  );
  v_customer_id := NULLIF(p_snapshot->>'customerReferenceId','')::uuid;
  v_project_id := NULLIF(p_snapshot->>'cpcProjectId','')::uuid;
  PERFORM public.commercial_delivery_assert_snapshot(
    p_snapshot, v_customer_id, v_project_id, v_actor.org_id, false
  );

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'expectedRevision', p_expected_revision,
    'requestId', p_request_id,
    'snapshot', p_snapshot
  )::text, 'UTF8')), 'hex');

  SELECT * INTO v_receipt
  FROM public.commercial_delivery_draft_receipts r
  WHERE r.request_id = p_request_id;
  IF FOUND THEN
    IF v_receipt.org_id <> v_actor.org_id
      OR v_receipt.actor_profile_id <> v_actor.id
      OR (p_draft_id IS NOT NULL AND v_receipt.draft_id <> p_draft_id)
      OR v_receipt.expected_revision <> COALESCE(p_expected_revision, 0)
      OR v_receipt.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN v_receipt.response_json || jsonb_build_object('status','REPLAYED');
  END IF;

  IF p_draft_id IS NULL THEN
    IF COALESCE(p_expected_revision, 0) <> 0 THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    PERFORM public.commercial_delivery_assert_photo_paths(
      p_snapshot, v_actor.org_id, v_actor.id
    );
    v_id := gen_random_uuid();
    v_revision := 1;
    INSERT INTO public.commercial_delivery_drafts (
      id, org_id, owner_profile_id, customer_reference_id,
      customer_name_snapshot, cpc_project_id, project_name_snapshot,
      language, revision, status, draft_json,
      created_by_profile_id, updated_by_profile_id
    ) VALUES (
      v_id, v_actor.org_id, v_actor.id, v_customer_id,
      btrim(p_snapshot->>'customerName'), v_project_id,
      COALESCE(p_snapshot->>'projectName',''), p_snapshot->>'language',
      1, 'active', p_snapshot, v_actor.id, v_actor.id
    );
  ELSE
    PERFORM pg_advisory_xact_lock(
      hashtextextended('commercial-delivery-draft:' || p_draft_id::text, 0)
    );
    SELECT * INTO v_draft
    FROM public.commercial_delivery_drafts d
    WHERE d.id = p_draft_id
      AND d.org_id = v_actor.org_id
      AND d.status = 'active'
      AND (d.owner_profile_id = v_actor.id OR v_actor.role IN ('admin','manager'))
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'DRAFT_FORBIDDEN' USING ERRCODE = '42501';
    END IF;
    IF v_draft.owner_profile_id <> v_actor.id THEN
      RAISE EXCEPTION 'DRAFT_READ_ONLY' USING ERRCODE = '42501';
    END IF;
    PERFORM public.commercial_delivery_assert_photo_paths(
      p_snapshot, v_actor.org_id, v_draft.owner_profile_id
    );
    IF v_draft.revision <> p_expected_revision THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    v_id := v_draft.id;
    v_revision := v_draft.revision + 1;
    UPDATE public.commercial_delivery_drafts
    SET customer_reference_id = v_customer_id,
        customer_name_snapshot = btrim(p_snapshot->>'customerName'),
        cpc_project_id = v_project_id,
        project_name_snapshot = COALESCE(p_snapshot->>'projectName',''),
        language = p_snapshot->>'language',
        revision = v_revision,
        draft_json = p_snapshot,
        updated_by_profile_id = v_actor.id,
        updated_at = clock_timestamp()
    WHERE id = v_id;
  END IF;

  INSERT INTO public.commercial_delivery_draft_revisions (
    draft_id, org_id, revision, request_id, snapshot, editor_profile_id
  ) VALUES (
    v_id, v_actor.org_id, v_revision, p_request_id, p_snapshot, v_actor.id
  );

  v_response := jsonb_build_object(
    'status','SAVED',
    'draftId',v_id,
    'revision',v_revision,
    'requestId',p_request_id
  );
  INSERT INTO public.commercial_delivery_draft_receipts (
    request_id, org_id, draft_id, actor_profile_id,
    expected_revision, payload_fingerprint, response_json
  ) VALUES (
    p_request_id, v_actor.org_id, v_id, v_actor.id,
    COALESCE(p_expected_revision,0), v_fingerprint, v_response
  );
  RETURN v_response;
END;
$save$;

CREATE OR REPLACE FUNCTION public.commercial_delivery_issue_note(
  p_draft_id uuid,
  p_note_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_snapshot jsonb
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $issue$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_draft public.commercial_delivery_drafts%ROWTYPE;
  v_note public.commercial_delivery_notes%ROWTYPE;
  v_version public.commercial_delivery_note_versions%ROWTYPE;
  v_customer_id uuid;
  v_project_id uuid;
  v_period text;
  v_sequence bigint;
  v_document_no text;
  v_final_snapshot jsonb;
  v_version_id uuid;
  v_next integer;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager','sales');
  IF NOT FOUND OR p_request_id IS NULL OR p_snapshot IS NULL THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_draft_id IS NOT NULL AND p_note_id IS NOT NULL THEN
    RAISE EXCEPTION 'INVALID_ISSUE_MODE' USING ERRCODE = '22023';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-delivery-request:' || p_request_id::text, 0)
  );
  p_snapshot := jsonb_set(
    p_snapshot,
    '{salespersonName}',
    to_jsonb(COALESCE(
      NULLIF(btrim(v_actor.full_name),''),
      NULLIF(btrim(v_actor.email),''),
      '未命名用户'
    )),
    true
  );
  IF length(btrim(COALESCE(p_snapshot->>'customerName',''))) NOT BETWEEN 1 AND 300
    OR length(btrim(COALESCE(p_snapshot->>'deliveryAddress',''))) NOT BETWEEN 1 AND 2000
  THEN
    RAISE EXCEPTION 'MISSING_ISSUE_FIELDS' USING ERRCODE = '22023';
  END IF;

  v_customer_id := NULLIF(p_snapshot->>'customerReferenceId','')::uuid;
  v_project_id := NULLIF(p_snapshot->>'cpcProjectId','')::uuid;
  PERFORM public.commercial_delivery_assert_snapshot(
    p_snapshot, v_customer_id, v_project_id, v_actor.org_id, true
  );

  SELECT * INTO v_version
  FROM public.commercial_delivery_note_versions nv
  WHERE nv.org_id = v_actor.org_id AND nv.request_id = p_request_id;
  IF FOUND THEN
    IF (p_note_id IS NOT NULL AND v_version.note_id <> p_note_id)
      OR (v_version.snapshot - 'documentNo') IS DISTINCT FROM
        (p_snapshot - 'documentNo')
      OR v_version.issued_by_profile_id <> v_actor.id
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    SELECT * INTO v_note
    FROM public.commercial_delivery_notes n
    WHERE n.id = v_version.note_id AND n.org_id = v_actor.org_id;
    RETURN jsonb_build_object(
      'status','REPLAYED',
      'noteId',v_note.id,
      'documentNo',v_note.document_no,
      'version',v_version.version,
      'versionId',v_version.id,
      'issuedAt',v_version.issued_at,
      'workflowStatus',v_note.status
    );
  END IF;

  IF p_draft_id IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(
      hashtextextended('commercial-delivery-draft:' || p_draft_id::text, 0)
    );
    SELECT * INTO v_draft
    FROM public.commercial_delivery_drafts d
    WHERE d.id = p_draft_id
      AND d.org_id = v_actor.org_id
      AND d.owner_profile_id = v_actor.id
      AND d.status = 'active'
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'DRAFT_FORBIDDEN' USING ERRCODE = '42501';
    END IF;
    IF v_draft.revision <> p_expected_version
      OR v_draft.draft_json IS DISTINCT FROM p_snapshot
    THEN
      RAISE EXCEPTION 'SAVE_DRAFT_BEFORE_ISSUE' USING ERRCODE = 'PT409';
    END IF;
    PERFORM public.commercial_delivery_assert_photo_paths(
      p_snapshot, v_actor.org_id, v_draft.owner_profile_id
    );
  END IF;

  IF p_note_id IS NULL THEN
    IF p_draft_id IS NULL THEN
      PERFORM public.commercial_delivery_assert_photo_paths(
        p_snapshot, v_actor.org_id, v_actor.id
      );
    END IF;
    v_period := to_char(
      clock_timestamp() AT TIME ZONE 'Asia/Shanghai',
      'YYMM'
    );
    INSERT INTO public.commercial_delivery_number_sequences (
      org_id, period, next_value
    ) VALUES (v_actor.org_id, v_period, 2)
    ON CONFLICT (org_id, period)
    DO UPDATE SET next_value =
      public.commercial_delivery_number_sequences.next_value + 1
    RETURNING next_value - 1 INTO v_sequence;
    v_document_no := 'HD-DN-' || v_period || '-' ||
      lpad(v_sequence::text, 6, '0');
    v_final_snapshot := jsonb_set(
      p_snapshot, '{documentNo}', to_jsonb(v_document_no), true
    );
    INSERT INTO public.commercial_delivery_notes (
      org_id, owner_profile_id, customer_reference_id,
      customer_name_snapshot, cpc_project_id, project_name_snapshot,
      document_no, status, latest_version, issued_at
    ) VALUES (
      v_actor.org_id, v_actor.id, v_customer_id,
      btrim(p_snapshot->>'customerName'), v_project_id,
      COALESCE(p_snapshot->>'projectName',''), v_document_no,
      'ISSUED', 1, clock_timestamp()
    ) RETURNING * INTO v_note;
    v_next := 1;
  ELSE
    SELECT * INTO v_note
    FROM public.commercial_delivery_notes n
    WHERE n.id = p_note_id
      AND n.org_id = v_actor.org_id
      AND n.status <> 'VOID'
      AND (
        n.owner_profile_id = v_actor.id
        OR v_actor.role IN ('admin','manager')
      )
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'NOTE_FORBIDDEN' USING ERRCODE = '42501';
    END IF;
    IF v_note.status = 'RECEIPT_RECORDED'
      AND v_actor.role NOT IN ('admin','manager')
    THEN
      RAISE EXCEPTION 'RECEIPTED_NOTE_REQUIRES_MANAGER' USING ERRCODE = '42501';
    END IF;
    IF v_note.latest_version <> p_expected_version THEN
      RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    PERFORM public.commercial_delivery_assert_photo_paths(
      p_snapshot, v_actor.org_id, v_note.owner_profile_id
    );
    v_document_no := v_note.document_no;
    v_final_snapshot := jsonb_set(
      p_snapshot, '{documentNo}', to_jsonb(v_document_no), true
    );
    v_next := v_note.latest_version + 1;
  END IF;

  INSERT INTO public.commercial_delivery_note_versions (
    note_id, org_id, version, request_id, snapshot,
    customer_reference_id, customer_name_snapshot,
    cpc_project_id, project_name_snapshot,
    language, show_amounts, issued_by_profile_id
  ) VALUES (
    v_note.id, v_actor.org_id, v_next, p_request_id, v_final_snapshot,
    v_customer_id, btrim(p_snapshot->>'customerName'),
    v_project_id, COALESCE(p_snapshot->>'projectName',''),
    p_snapshot->>'language',
    COALESCE((p_snapshot->>'showAmounts')::boolean,false),
    v_actor.id
  ) RETURNING * INTO v_version;

  UPDATE public.commercial_delivery_notes
  SET latest_version = v_next,
      customer_reference_id = v_customer_id,
      customer_name_snapshot = btrim(p_snapshot->>'customerName'),
      cpc_project_id = v_project_id,
      project_name_snapshot = COALESCE(p_snapshot->>'projectName',''),
      updated_at = clock_timestamp()
  WHERE id = v_note.id;

  INSERT INTO public.commercial_delivery_note_events (
    note_id, org_id, request_id, event_type, actor_profile_id, version, metadata
  ) VALUES (
    v_note.id, v_actor.org_id, p_request_id,
    CASE WHEN v_next = 1 THEN 'ISSUED' ELSE 'REVISED' END,
    v_actor.id, v_next,
    jsonb_build_object('documentNo',v_document_no,'requestId',p_request_id)
  );

  IF p_draft_id IS NOT NULL THEN
    UPDATE public.commercial_delivery_drafts
    SET status = 'archived',
        revision = revision + 1,
        updated_by_profile_id = v_actor.id,
        updated_at = clock_timestamp()
    WHERE id = p_draft_id AND status = 'active';
  END IF;

  RETURN jsonb_build_object(
    'status','ISSUED',
    'noteId',v_note.id,
    'documentNo',v_document_no,
    'version',v_next,
    'versionId',v_version.id,
    'issuedAt',v_version.issued_at,
    'workflowStatus',v_note.status
  );
END;
$issue$;

CREATE OR REPLACE FUNCTION public.commercial_delivery_delete_draft(
  p_draft_id uuid,
  p_expected_revision integer
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $delete$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_draft public.commercial_delivery_drafts%ROWTYPE;
BEGIN
  SELECT * INTO v_actor FROM public.profiles p
  WHERE p.user_id = auth.uid() AND p.is_active AND p.role IN ('admin','manager','sales');
  IF NOT FOUND THEN RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501'; END IF;
  SELECT * INTO v_draft FROM public.commercial_delivery_drafts d
  WHERE d.id = p_draft_id AND d.org_id = v_actor.org_id AND d.status = 'active'
    AND (d.owner_profile_id = v_actor.id OR v_actor.role IN ('admin','manager'))
  FOR UPDATE;
  IF NOT FOUND OR v_draft.owner_profile_id <> v_actor.id THEN
    RAISE EXCEPTION 'DRAFT_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_draft.revision <> p_expected_revision THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;
  UPDATE public.commercial_delivery_drafts
  SET status = 'deleted', revision = revision + 1,
      updated_by_profile_id = v_actor.id, updated_at = clock_timestamp()
  WHERE id = p_draft_id;
  RETURN jsonb_build_object('status','DELETED','draftId',p_draft_id,'revision',v_draft.revision + 1);
END;
$delete$;

CREATE OR REPLACE FUNCTION public.commercial_delivery_void_note(
  p_note_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $void$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_note public.commercial_delivery_notes%ROWTYPE;
  v_event public.commercial_delivery_note_events%ROWTYPE;
BEGIN
  SELECT * INTO v_actor FROM public.profiles p
  WHERE p.user_id = auth.uid() AND p.is_active AND p.role IN ('admin','manager','sales');
  IF NOT FOUND OR p_request_id IS NULL OR length(btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN
    RAISE EXCEPTION 'INVALID_VOID' USING ERRCODE = '22023';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-delivery-request:' || p_request_id::text, 0)
  );
  SELECT * INTO v_event FROM public.commercial_delivery_note_events e
  WHERE e.org_id = v_actor.org_id AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_event.note_id <> p_note_id
      OR v_event.actor_profile_id <> v_actor.id
      OR v_event.version IS DISTINCT FROM p_expected_version
      OR btrim(COALESCE(v_event.metadata->>'reason','')) <> btrim(p_reason)
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object('status','REPLAYED','noteId',v_event.note_id,'workflowStatus','VOID');
  END IF;
  SELECT * INTO v_note FROM public.commercial_delivery_notes n
  WHERE n.id = p_note_id AND n.org_id = v_actor.org_id
    AND n.status <> 'VOID'
    AND (n.owner_profile_id = v_actor.id OR v_actor.role IN ('admin','manager'))
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOTE_FORBIDDEN' USING ERRCODE = '42501'; END IF;
  IF v_note.status = 'RECEIPT_RECORDED'
    AND v_actor.role NOT IN ('admin','manager')
  THEN
    RAISE EXCEPTION 'RECEIPTED_NOTE_REQUIRES_MANAGER' USING ERRCODE = '42501';
  END IF;
  IF v_note.latest_version <> p_expected_version THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;
  UPDATE public.commercial_delivery_notes
  SET status = 'VOID', voided_at = clock_timestamp(),
      voided_by_profile_id = v_actor.id, void_reason = btrim(p_reason),
      updated_at = clock_timestamp()
  WHERE id = p_note_id;
  INSERT INTO public.commercial_delivery_note_events (
    note_id, org_id, request_id, event_type, actor_profile_id, version, metadata
  ) VALUES (
    p_note_id, v_actor.org_id, p_request_id, 'VOIDED',
    v_actor.id, p_expected_version, jsonb_build_object('reason',btrim(p_reason))
  );
  RETURN jsonb_build_object('status','VOIDED','noteId',p_note_id,'workflowStatus','VOID');
END;
$void$;

CREATE OR REPLACE FUNCTION public.commercial_delivery_record_receipt(
  p_note_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_received_by_name text,
  p_received_at timestamptz,
  p_received_quantity text,
  p_difference_note text,
  p_evidence_path text,
  p_evidence_source text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $receipt$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_note public.commercial_delivery_notes%ROWTYPE;
  v_existing public.commercial_delivery_receipts%ROWTYPE;
BEGIN
  SELECT * INTO v_actor FROM public.profiles p
  WHERE p.user_id = auth.uid() AND p.is_active AND p.role IN ('admin','manager','sales');
  IF NOT FOUND OR p_request_id IS NULL
    OR length(btrim(p_received_by_name)) NOT BETWEEN 1 AND 200
    OR p_received_at IS NULL OR p_received_at > clock_timestamp() + interval '5 minutes'
    OR length(btrim(p_evidence_source)) NOT BETWEEN 3 AND 300
    OR NULLIF(btrim(COALESCE(p_evidence_path,'')),'') IS NOT NULL
  THEN
    RAISE EXCEPTION 'INVALID_RECEIPT' USING ERRCODE = '22023';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-delivery-request:' || p_request_id::text, 0)
  );
  SELECT * INTO v_existing FROM public.commercial_delivery_receipts r
  WHERE r.org_id = v_actor.org_id AND r.request_id = p_request_id;
  IF FOUND THEN
    IF v_existing.note_id <> p_note_id
      OR v_existing.note_version <> p_expected_version
      OR v_existing.recorded_by_profile_id <> v_actor.id
      OR v_existing.received_by_name <> btrim(p_received_by_name)
      OR v_existing.received_at IS DISTINCT FROM p_received_at
      OR v_existing.received_quantity <> btrim(COALESCE(p_received_quantity,''))
      OR v_existing.difference_note <> btrim(COALESCE(p_difference_note,''))
      OR v_existing.evidence_path IS DISTINCT FROM
        NULLIF(btrim(COALESCE(p_evidence_path,'')),'')
      OR v_existing.evidence_source <> btrim(p_evidence_source)
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'status','REPLAYED','noteId',v_existing.note_id,
      'version',v_existing.note_version,'workflowStatus','RECEIPT_RECORDED'
    );
  END IF;
  SELECT * INTO v_note FROM public.commercial_delivery_notes n
  WHERE n.id = p_note_id AND n.org_id = v_actor.org_id
    AND n.status = 'ISSUED'
    AND (n.owner_profile_id = v_actor.id OR v_actor.role IN ('admin','manager'))
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOTE_FORBIDDEN' USING ERRCODE = '42501'; END IF;
  IF v_note.latest_version <> p_expected_version THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;
  INSERT INTO public.commercial_delivery_receipts (
    note_id, org_id, note_version, request_id,
    received_by_name, received_at, received_quantity,
    difference_note, evidence_path, evidence_source, recorded_by_profile_id
  ) VALUES (
    p_note_id, v_actor.org_id, p_expected_version, p_request_id,
    btrim(p_received_by_name), p_received_at, btrim(COALESCE(p_received_quantity,'')),
    btrim(COALESCE(p_difference_note,'')), NULLIF(btrim(COALESCE(p_evidence_path,'')),''),
    btrim(p_evidence_source), v_actor.id
  );
  UPDATE public.commercial_delivery_notes
  SET status = 'RECEIPT_RECORDED', updated_at = clock_timestamp()
  WHERE id = p_note_id;
  INSERT INTO public.commercial_delivery_note_events (
    note_id, org_id, request_id, event_type, actor_profile_id, version, metadata
  ) VALUES (
    p_note_id, v_actor.org_id, p_request_id, 'RECEIPT_RECORDED',
    v_actor.id, p_expected_version,
    jsonb_build_object(
      'receivedByName',btrim(p_received_by_name),
      'receivedAt',p_received_at,
      'evidenceSource',btrim(p_evidence_source)
    )
  );
  RETURN jsonb_build_object(
    'status','RECORDED','noteId',p_note_id,
    'version',p_expected_version,'workflowStatus','RECEIPT_RECORDED'
  );
END;
$receipt$;

REVOKE ALL ON FUNCTION public.commercial_delivery_save_draft(
  uuid,integer,uuid,jsonb
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.commercial_delivery_issue_note(
  uuid,uuid,integer,uuid,jsonb
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.commercial_delivery_delete_draft(
  uuid,integer
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.commercial_delivery_void_note(
  uuid,integer,uuid,text
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.commercial_delivery_record_receipt(
  uuid,integer,uuid,text,timestamptz,text,text,text,text
) FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.commercial_delivery_save_draft(
  uuid,integer,uuid,jsonb
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_delivery_issue_note(
  uuid,uuid,integer,uuid,jsonb
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_delivery_delete_draft(
  uuid,integer
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_delivery_void_note(
  uuid,integer,uuid,text
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_delivery_record_receipt(
  uuid,integer,uuid,text,timestamptz,text,text,text,text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.commercial_delivery_version_immutable()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $immutable$
BEGIN
  RAISE EXCEPTION 'DELIVERY_VERSION_IMMUTABLE' USING ERRCODE = '42501';
END;
$immutable$;
REVOKE ALL ON FUNCTION public.commercial_delivery_version_immutable()
FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS commercial_delivery_note_versions_immutable
  ON public.commercial_delivery_note_versions;
CREATE TRIGGER commercial_delivery_note_versions_immutable
BEFORE UPDATE OR DELETE ON public.commercial_delivery_note_versions
FOR EACH ROW EXECUTE FUNCTION public.commercial_delivery_version_immutable();

DROP TRIGGER IF EXISTS commercial_delivery_draft_revisions_immutable
  ON public.commercial_delivery_draft_revisions;
CREATE TRIGGER commercial_delivery_draft_revisions_immutable
BEFORE UPDATE OR DELETE ON public.commercial_delivery_draft_revisions
FOR EACH ROW EXECUTE FUNCTION public.commercial_delivery_version_immutable();

DROP TRIGGER IF EXISTS commercial_delivery_note_events_immutable
  ON public.commercial_delivery_note_events;
CREATE TRIGGER commercial_delivery_note_events_immutable
BEFORE UPDATE OR DELETE ON public.commercial_delivery_note_events
FOR EACH ROW EXECUTE FUNCTION public.commercial_delivery_version_immutable();

DROP TRIGGER IF EXISTS commercial_delivery_receipts_immutable
  ON public.commercial_delivery_receipts;
CREATE TRIGGER commercial_delivery_receipts_immutable
BEFORE UPDATE OR DELETE ON public.commercial_delivery_receipts
FOR EACH ROW EXECUTE FUNCTION public.commercial_delivery_version_immutable();

INSERT INTO storage.buckets (
  id, name, public, file_size_limit, allowed_mime_types
) VALUES (
  'commercial-delivery-note-item-images',
  'commercial-delivery-note-item-images',
  false,
  3145728,
  ARRAY['image/jpeg','image/png','image/webp']
)
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS commercial_delivery_note_images_insert
  ON storage.objects;
CREATE POLICY commercial_delivery_note_images_insert
ON storage.objects FOR INSERT TO authenticated
WITH CHECK (
  bucket_id = 'commercial-delivery-note-item-images'
  AND (storage.foldername(name))[1] = 'organizations'
  AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','sales')
      AND p.org_id::text = (storage.foldername(name))[2]
      AND p.id::text = (storage.foldername(name))[3]
  )
);

DROP POLICY IF EXISTS commercial_delivery_note_images_select
  ON storage.objects;
CREATE POLICY commercial_delivery_note_images_select
ON storage.objects FOR SELECT TO authenticated
USING (
  bucket_id = 'commercial-delivery-note-item-images'
  AND (storage.foldername(name))[1] = 'organizations'
  AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = (SELECT auth.uid())
      AND p.is_active
      AND p.role IN ('admin','manager','sales')
      AND p.org_id::text = (storage.foldername(name))[2]
      AND (
        p.id::text = (storage.foldername(name))[3]
        OR p.role IN ('admin','manager')
      )
  )
);

-- V1 intentionally has no authenticated DELETE policy. Removing a photo from
-- a draft only unlinks it; immutable formal versions retain the Storage object.
DROP POLICY IF EXISTS commercial_delivery_note_images_delete
  ON storage.objects;

COMMIT;

NOTIFY pgrst, 'reload schema';
