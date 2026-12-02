-- Allow a user-supplied delivery note number while preserving server fallback
-- generation, organization uniqueness and immutable issued revisions.
BEGIN;

DO $guard$
BEGIN
  IF to_regclass('public.commercial_delivery_notes') IS NULL
    OR to_regprocedure(
      'public.commercial_delivery_issue_note(uuid,uuid,integer,uuid,jsonb)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'COMMERCIAL_DELIVERY_EDITABLE_DOCUMENT_NO_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

ALTER TABLE public.commercial_delivery_notes
  DROP CONSTRAINT IF EXISTS commercial_delivery_notes_document_no_check;

ALTER TABLE public.commercial_delivery_notes
  ADD CONSTRAINT commercial_delivery_notes_document_no_check
  CHECK (
    document_no = btrim(document_no)
    AND char_length(document_no) BETWEEN 1 AND 80
    AND document_no !~ '[[:cntrl:]]'
  );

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

  IF p_note_id IS NULL THEN
    v_document_no := NULLIF(btrim(COALESCE(p_snapshot->>'documentNo','')), '');
    IF v_document_no IS NOT NULL
      AND (
        char_length(v_document_no) > 80
        OR v_document_no ~ '[[:cntrl:]]'
      )
    THEN
      RAISE EXCEPTION 'INVALID_DOCUMENT_NO' USING ERRCODE = '22023';
    END IF;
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
      OR (
        p_note_id IS NULL
        AND NULLIF(btrim(COALESCE(p_snapshot->>'documentNo','')), '') IS NOT NULL
        AND btrim(p_snapshot->>'documentNo')
          <> COALESCE(v_version.snapshot->>'documentNo','')
      )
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
    IF v_document_no IS NULL THEN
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
    ELSE
      PERFORM pg_advisory_xact_lock(
        hashtextextended(
          'commercial-delivery-document:' || v_actor.org_id::text
            || ':' || v_document_no,
          0
        )
      );
      IF EXISTS (
        SELECT 1
        FROM public.commercial_delivery_notes n
        WHERE n.org_id = v_actor.org_id
          AND n.document_no = v_document_no
      ) THEN
        RAISE EXCEPTION 'DOCUMENT_NO_CONFLICT' USING ERRCODE = '23505';
      END IF;
    END IF;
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

REVOKE ALL ON FUNCTION public.commercial_delivery_issue_note(
  uuid,uuid,integer,uuid,jsonb
) FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.commercial_delivery_issue_note(
  uuid,uuid,integer,uuid,jsonb
) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
