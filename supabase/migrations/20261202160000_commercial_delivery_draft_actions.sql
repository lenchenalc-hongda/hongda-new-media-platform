-- Delivery note print, return-to-draft and soft-delete lifecycle.
-- Issued versions, receipts and audit events remain immutable.
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.commercial_delivery_notes') IS NULL
    OR to_regclass('public.commercial_delivery_note_versions') IS NULL
    OR to_regclass('public.commercial_delivery_note_events') IS NULL
    OR to_regclass('public.commercial_delivery_drafts') IS NULL
    OR to_regclass('public.commercial_delivery_draft_revisions') IS NULL
    OR to_regclass('public.commercial_delivery_receipts') IS NULL
    OR to_regprocedure(
      'public.commercial_delivery_issue_note(uuid,uuid,integer,uuid,jsonb)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'COMMERCIAL_DELIVERY_ACTION_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

ALTER TABLE public.commercial_delivery_notes
  DROP CONSTRAINT IF EXISTS commercial_delivery_notes_status_check;
ALTER TABLE public.commercial_delivery_notes
  ADD CONSTRAINT commercial_delivery_notes_status_check
  CHECK (
    status IN (
      'ISSUED','RECEIPT_RECORDED','VOID','RETURNED_TO_DRAFT','DELETED'
    )
  );

ALTER TABLE public.commercial_delivery_note_events
  DROP CONSTRAINT IF EXISTS commercial_delivery_note_events_event_type_check;
ALTER TABLE public.commercial_delivery_note_events
  ADD CONSTRAINT commercial_delivery_note_events_event_type_check
  CHECK (
    event_type IN (
      'ISSUED','REVISED','REISSUED','RETURNED_TO_DRAFT','DELETED',
      'VOIDED','RECEIPT_RECORDED'
    )
  );

ALTER TABLE public.commercial_delivery_drafts
  ADD COLUMN source_note_id uuid,
  ADD COLUMN source_note_version integer;

ALTER TABLE public.commercial_delivery_drafts
  ADD CONSTRAINT commercial_delivery_drafts_source_note_link_check
    CHECK (
      (source_note_id IS NULL AND source_note_version IS NULL)
      OR (
        source_note_id IS NOT NULL
        AND source_note_version IS NOT NULL
        AND source_note_version >= 1
      )
    ),
  ADD CONSTRAINT commercial_delivery_drafts_source_note_fk
    FOREIGN KEY (source_note_id, org_id)
    REFERENCES public.commercial_delivery_notes(id, org_id);

CREATE UNIQUE INDEX commercial_delivery_drafts_active_source_note_idx
  ON public.commercial_delivery_drafts(org_id, source_note_id)
  WHERE source_note_id IS NOT NULL AND status = 'active';

ALTER TABLE public.commercial_delivery_notes
  ADD COLUMN deleted_at timestamptz,
  ADD COLUMN deleted_by_profile_id uuid REFERENCES public.profiles(id);

CREATE OR REPLACE FUNCTION public.commercial_delivery_guard_returned_draft()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $guard_draft$
DECLARE
  v_document_no text;
BEGIN
  IF NEW.source_note_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' AND NEW.status = 'deleted' THEN
    RAISE EXCEPTION 'RETURNED_DRAFT_DELETE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  SELECT n.document_no INTO v_document_no
  FROM public.commercial_delivery_notes n
  WHERE n.id = NEW.source_note_id AND n.org_id = NEW.org_id;
  IF NOT FOUND
    OR btrim(COALESCE(NEW.draft_json->>'documentNo','')) <> v_document_no
  THEN
    RAISE EXCEPTION 'DOCUMENT_NO_LOCKED' USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$guard_draft$;

REVOKE ALL ON FUNCTION public.commercial_delivery_guard_returned_draft()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS commercial_delivery_returned_draft_guard
  ON public.commercial_delivery_drafts;
CREATE TRIGGER commercial_delivery_returned_draft_guard
BEFORE INSERT OR UPDATE OF source_note_id, source_note_version, draft_json, status
ON public.commercial_delivery_drafts
FOR EACH ROW EXECUTE FUNCTION public.commercial_delivery_guard_returned_draft();

CREATE OR REPLACE FUNCTION public.commercial_delivery_guard_note_transition()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $guard_transition$
BEGIN
  IF OLD.status = 'DELETED' THEN
    RAISE EXCEPTION 'DELETED_DELIVERY_NOTE_IMMUTABLE' USING ERRCODE = '42501';
  END IF;

  IF OLD.status = 'RETURNED_TO_DRAFT'
    AND (
      NEW.status <> 'ISSUED'
      OR COALESCE(
        current_setting('commercial_delivery.allow_reissue', true),
        ''
      ) <> OLD.id::text
    )
  THEN
    RAISE EXCEPTION 'RETURNED_DELIVERY_NOTE_REQUIRES_REISSUE'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$guard_transition$;

REVOKE ALL ON FUNCTION public.commercial_delivery_guard_note_transition()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS commercial_delivery_note_transition_guard
  ON public.commercial_delivery_notes;
CREATE TRIGGER commercial_delivery_note_transition_guard
BEFORE UPDATE ON public.commercial_delivery_notes
FOR EACH ROW EXECUTE FUNCTION public.commercial_delivery_guard_note_transition();

CREATE OR REPLACE FUNCTION public.commercial_delivery_return_note_to_draft(
  p_note_id uuid,
  p_expected_version integer,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $return_draft$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_note public.commercial_delivery_notes%ROWTYPE;
  v_version public.commercial_delivery_note_versions%ROWTYPE;
  v_event public.commercial_delivery_note_events%ROWTYPE;
  v_draft_id uuid;
  v_snapshot jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager','sales');
  IF NOT FOUND OR p_note_id IS NULL OR p_request_id IS NULL
    OR p_expected_version IS NULL OR p_expected_version < 1
  THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-delivery-request:' || p_request_id::text, 0)
  );

  SELECT * INTO v_event
  FROM public.commercial_delivery_note_events e
  WHERE e.org_id = v_actor.org_id AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_event.note_id <> p_note_id
      OR v_event.actor_profile_id <> v_actor.id
      OR v_event.version IS DISTINCT FROM p_expected_version
      OR v_event.event_type <> 'RETURNED_TO_DRAFT'
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'status','REPLAYED',
      'noteId',v_event.note_id,
      'draftId',v_event.metadata->>'draftId',
      'documentNo',v_event.metadata->>'documentNo',
      'sourceVersion',p_expected_version,
      'draftRevision',1,
      'workflowStatus','RETURNED_TO_DRAFT'
    );
  END IF;

  SELECT * INTO v_note
  FROM public.commercial_delivery_notes n
  WHERE n.id = p_note_id AND n.org_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (
      v_note.owner_profile_id <> v_actor.id
      AND v_actor.role NOT IN ('admin','manager')
    )
  THEN
    RAISE EXCEPTION 'NOTE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_note.status <> 'ISSUED' THEN
    RAISE EXCEPTION 'NOTE_NOT_RETURNABLE' USING ERRCODE = '42501';
  END IF;
  IF v_note.latest_version <> p_expected_version THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.commercial_delivery_receipts r
    WHERE r.note_id = v_note.id AND r.org_id = v_note.org_id
  ) THEN
    RAISE EXCEPTION 'RECEIPTED_NOTE_LOCKED' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_version
  FROM public.commercial_delivery_note_versions nv
  WHERE nv.note_id = v_note.id
    AND nv.org_id = v_note.org_id
    AND nv.version = v_note.latest_version;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOTE_VERSION_MISSING' USING ERRCODE = '55000';
  END IF;

  v_snapshot := jsonb_set(
    v_version.snapshot,
    '{documentNo}',
    to_jsonb(v_note.document_no),
    true
  );
  v_draft_id := gen_random_uuid();

  INSERT INTO public.commercial_delivery_drafts (
    id, org_id, owner_profile_id, customer_reference_id,
    customer_name_snapshot, cpc_project_id, project_name_snapshot,
    language, revision, status, draft_json, source_note_id,
    source_note_version, created_by_profile_id, updated_by_profile_id
  ) VALUES (
    v_draft_id, v_actor.org_id, v_note.owner_profile_id,
    v_version.customer_reference_id, v_version.customer_name_snapshot,
    v_version.cpc_project_id, v_version.project_name_snapshot,
    v_version.language, 1, 'active', v_snapshot, v_note.id,
    v_note.latest_version, v_actor.id, v_actor.id
  );

  INSERT INTO public.commercial_delivery_draft_revisions (
    draft_id, org_id, revision, request_id, snapshot, editor_profile_id
  ) VALUES (
    v_draft_id, v_actor.org_id, 1, p_request_id, v_snapshot, v_actor.id
  );

  UPDATE public.commercial_delivery_notes
  SET status = 'RETURNED_TO_DRAFT',
      updated_at = clock_timestamp()
  WHERE id = v_note.id;

  INSERT INTO public.commercial_delivery_note_events (
    note_id, org_id, request_id, event_type, actor_profile_id, version, metadata
  ) VALUES (
    v_note.id, v_actor.org_id, p_request_id, 'RETURNED_TO_DRAFT',
    v_actor.id, p_expected_version,
    jsonb_build_object(
      'documentNo',v_note.document_no,
      'draftId',v_draft_id,
      'sourceVersion',p_expected_version
    )
  );

  RETURN jsonb_build_object(
    'status','RETURNED_TO_DRAFT',
    'noteId',v_note.id,
    'draftId',v_draft_id,
    'documentNo',v_note.document_no,
    'sourceVersion',p_expected_version,
    'draftRevision',1,
    'workflowStatus','RETURNED_TO_DRAFT'
  );
END;
$return_draft$;

CREATE OR REPLACE FUNCTION public.commercial_delivery_delete_note(
  p_note_id uuid,
  p_expected_version integer,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $delete_note$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_note public.commercial_delivery_notes%ROWTYPE;
  v_event public.commercial_delivery_note_events%ROWTYPE;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager','sales');
  IF NOT FOUND OR p_note_id IS NULL OR p_request_id IS NULL
    OR p_expected_version IS NULL OR p_expected_version < 1
  THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-delivery-request:' || p_request_id::text, 0)
  );

  SELECT * INTO v_event
  FROM public.commercial_delivery_note_events e
  WHERE e.org_id = v_actor.org_id AND e.request_id = p_request_id;
  IF FOUND THEN
    IF v_event.note_id <> p_note_id
      OR v_event.actor_profile_id <> v_actor.id
      OR v_event.version IS DISTINCT FROM p_expected_version
      OR v_event.event_type <> 'DELETED'
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'status','REPLAYED',
      'noteId',v_event.note_id,
      'documentNo',v_event.metadata->>'documentNo',
      'workflowStatus','DELETED'
    );
  END IF;

  SELECT * INTO v_note
  FROM public.commercial_delivery_notes n
  WHERE n.id = p_note_id AND n.org_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR (
      v_note.owner_profile_id <> v_actor.id
      AND v_actor.role NOT IN ('admin','manager')
    )
  THEN
    RAISE EXCEPTION 'NOTE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_note.status <> 'ISSUED' THEN
    RAISE EXCEPTION 'NOTE_NOT_DELETABLE' USING ERRCODE = '42501';
  END IF;
  IF v_note.latest_version <> p_expected_version THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.commercial_delivery_receipts r
    WHERE r.note_id = v_note.id AND r.org_id = v_note.org_id
  ) THEN
    RAISE EXCEPTION 'RECEIPTED_NOTE_LOCKED' USING ERRCODE = '42501';
  END IF;

  UPDATE public.commercial_delivery_notes
  SET status = 'DELETED',
      deleted_at = clock_timestamp(),
      deleted_by_profile_id = v_actor.id,
      updated_at = clock_timestamp()
  WHERE id = v_note.id;

  INSERT INTO public.commercial_delivery_note_events (
    note_id, org_id, request_id, event_type, actor_profile_id, version, metadata
  ) VALUES (
    v_note.id, v_actor.org_id, p_request_id, 'DELETED',
    v_actor.id, p_expected_version,
    jsonb_build_object(
      'documentNo',v_note.document_no,
      'deletedAt',clock_timestamp()
    )
  );

  RETURN jsonb_build_object(
    'status','DELETED',
    'noteId',v_note.id,
    'documentNo',v_note.document_no,
    'workflowStatus','DELETED'
  );
END;
$delete_note$;

CREATE OR REPLACE FUNCTION public.commercial_delivery_reissue_note(
  p_draft_id uuid,
  p_note_id uuid,
  p_expected_revision integer,
  p_expected_note_version integer,
  p_request_id uuid,
  p_snapshot jsonb
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $reissue$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_draft public.commercial_delivery_drafts%ROWTYPE;
  v_note public.commercial_delivery_notes%ROWTYPE;
  v_version public.commercial_delivery_note_versions%ROWTYPE;
  v_existing public.commercial_delivery_note_versions%ROWTYPE;
  v_customer_id uuid;
  v_project_id uuid;
  v_final_snapshot jsonb;
  v_next integer;
BEGIN
  SELECT * INTO v_actor
  FROM public.profiles p
  WHERE p.user_id = auth.uid()
    AND p.is_active
    AND p.role IN ('admin','manager','sales');
  IF NOT FOUND OR p_draft_id IS NULL OR p_note_id IS NULL
    OR p_request_id IS NULL OR p_snapshot IS NULL
    OR p_expected_revision IS NULL OR p_expected_revision < 1
    OR p_expected_note_version IS NULL OR p_expected_note_version < 1
  THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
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

  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-delivery-request:' || p_request_id::text, 0)
  );

  SELECT * INTO v_existing
  FROM public.commercial_delivery_note_versions nv
  WHERE nv.org_id = v_actor.org_id AND nv.request_id = p_request_id;
  IF FOUND THEN
    IF v_existing.note_id <> p_note_id
      OR v_existing.issued_by_profile_id <> v_actor.id
      OR (v_existing.snapshot - 'documentNo') IS DISTINCT FROM
        (p_snapshot - 'documentNo')
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'status','REPLAYED',
      'noteId',p_note_id,
      'documentNo',v_existing.snapshot->>'documentNo',
      'version',v_existing.version,
      'versionId',v_existing.id,
      'issuedAt',v_existing.issued_at,
      'workflowStatus','ISSUED',
      'snapshot',v_existing.snapshot
    );
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('commercial-delivery-draft:' || p_draft_id::text, 0)
  );
  SELECT * INTO v_draft
  FROM public.commercial_delivery_drafts d
  WHERE d.id = p_draft_id
    AND d.org_id = v_actor.org_id
    AND d.owner_profile_id = v_actor.id
    AND d.status = 'active'
    AND d.source_note_id = p_note_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'DRAFT_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_draft.revision <> p_expected_revision
    OR v_draft.draft_json IS DISTINCT FROM p_snapshot
  THEN
    RAISE EXCEPTION 'SAVE_DRAFT_BEFORE_ISSUE' USING ERRCODE = 'PT409';
  END IF;

  SELECT * INTO v_note
  FROM public.commercial_delivery_notes n
  WHERE n.id = p_note_id
    AND n.org_id = v_actor.org_id
    AND n.owner_profile_id = v_actor.id
    AND n.status = 'RETURNED_TO_DRAFT'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOTE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_note.latest_version <> p_expected_note_version
    OR v_draft.source_note_version <> p_expected_note_version
  THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;
  IF btrim(COALESCE(p_snapshot->>'documentNo','')) <> v_note.document_no THEN
    RAISE EXCEPTION 'DOCUMENT_NO_LOCKED' USING ERRCODE = '42501';
  END IF;

  v_final_snapshot := jsonb_set(
    p_snapshot,
    '{salespersonName}',
    to_jsonb(COALESCE(
      NULLIF(btrim(v_actor.full_name),''),
      NULLIF(btrim(v_actor.email),''),
      '未命名用户'
    )),
    true
  );
  v_final_snapshot := jsonb_set(
    v_final_snapshot,
    '{documentNo}',
    to_jsonb(v_note.document_no),
    true
  );
  v_customer_id := NULLIF(v_final_snapshot->>'customerReferenceId','')::uuid;
  v_project_id := NULLIF(v_final_snapshot->>'cpcProjectId','')::uuid;
  PERFORM public.commercial_delivery_assert_snapshot(
    v_final_snapshot, v_customer_id, v_project_id, v_actor.org_id, true
  );
  PERFORM public.commercial_delivery_assert_photo_paths(
    v_final_snapshot, v_actor.org_id, v_note.owner_profile_id
  );

  v_next := v_note.latest_version + 1;
  INSERT INTO public.commercial_delivery_note_versions (
    note_id, org_id, version, request_id, snapshot,
    customer_reference_id, customer_name_snapshot,
    cpc_project_id, project_name_snapshot,
    language, show_amounts, issued_by_profile_id
  ) VALUES (
    v_note.id, v_actor.org_id, v_next, p_request_id, v_final_snapshot,
    v_customer_id, btrim(v_final_snapshot->>'customerName'),
    v_project_id, COALESCE(v_final_snapshot->>'projectName',''),
    v_final_snapshot->>'language',
    COALESCE((v_final_snapshot->>'showAmounts')::boolean,false),
    v_actor.id
  ) RETURNING * INTO v_version;

  PERFORM set_config(
    'commercial_delivery.allow_reissue',
    v_note.id::text,
    true
  );
  UPDATE public.commercial_delivery_notes
  SET status = 'ISSUED',
      latest_version = v_next,
      customer_reference_id = v_customer_id,
      customer_name_snapshot = btrim(v_final_snapshot->>'customerName'),
      cpc_project_id = v_project_id,
      project_name_snapshot = COALESCE(v_final_snapshot->>'projectName',''),
      updated_at = clock_timestamp()
  WHERE id = v_note.id;

  INSERT INTO public.commercial_delivery_note_events (
    note_id, org_id, request_id, event_type, actor_profile_id, version, metadata
  ) VALUES (
    v_note.id, v_actor.org_id, p_request_id, 'REISSUED',
    v_actor.id, v_next,
    jsonb_build_object(
      'documentNo',v_note.document_no,
      'draftId',v_draft.id,
      'sourceVersion',v_draft.source_note_version
    )
  );

  UPDATE public.commercial_delivery_drafts
  SET status = 'archived',
      revision = revision + 1,
      updated_by_profile_id = v_actor.id,
      updated_at = clock_timestamp()
  WHERE id = v_draft.id AND status = 'active';

  RETURN jsonb_build_object(
    'status','ISSUED',
    'noteId',v_note.id,
    'documentNo',v_note.document_no,
    'version',v_next,
    'versionId',v_version.id,
    'issuedAt',v_version.issued_at,
    'workflowStatus','ISSUED',
    'snapshot',v_final_snapshot
  );
END;
$reissue$;

REVOKE ALL ON FUNCTION public.commercial_delivery_return_note_to_draft(
  uuid,integer,uuid
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.commercial_delivery_delete_note(
  uuid,integer,uuid
) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.commercial_delivery_reissue_note(
  uuid,uuid,integer,integer,uuid,jsonb
) FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.commercial_delivery_return_note_to_draft(
  uuid,integer,uuid
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_delivery_delete_note(
  uuid,integer,uuid
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.commercial_delivery_reissue_note(
  uuid,uuid,integer,integer,uuid,jsonb
) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
