\set ON_ERROR_STOP on

DO $assert$
DECLARE
  v_request uuid;
  v_value text;
  v_draft uuid;
  v_note uuid;
BEGIN
  SELECT value::uuid INTO v_request
  FROM public.delivery_concurrency_context
  WHERE key = 'request_save_create';
  IF (SELECT array_agg(outcome ORDER BY outcome)
      FROM public.delivery_concurrency_results
      WHERE mode = 'save-create')
    <> ARRAY['REPLAYED','SAVED']
    OR (SELECT count(*) FROM public.commercial_delivery_draft_receipts
        WHERE request_id = v_request) <> 1
    OR (SELECT count(*) FROM public.commercial_delivery_draft_revisions
        WHERE request_id = v_request) <> 1
  THEN
    RAISE EXCEPTION 'CONCURRENT_SAVE_CREATE_INVALID';
  END IF;

  SELECT value::uuid INTO v_request
  FROM public.delivery_concurrency_context
  WHERE key = 'request_save_conflict';
  IF (SELECT array_agg(outcome ORDER BY outcome)
      FROM public.delivery_concurrency_results
      WHERE mode = 'save-conflict')
    <> ARRAY['ERROR','SAVED']
    OR (SELECT count(*) FROM public.commercial_delivery_draft_receipts
        WHERE request_id = v_request) <> 1
    OR (SELECT count(*) FROM public.commercial_delivery_draft_revisions
        WHERE request_id = v_request) <> 1
    OR NOT EXISTS (
      SELECT 1 FROM public.delivery_concurrency_results
      WHERE mode = 'save-conflict' AND error_code LIKE '23505:%'
    )
  THEN
    RAISE EXCEPTION 'CONCURRENT_SAVE_CONFLICT_INVALID';
  END IF;

  SELECT value::uuid INTO v_draft
  FROM public.delivery_concurrency_context WHERE key = 'cas_draft';
  IF (SELECT array_agg(outcome ORDER BY outcome)
      FROM public.delivery_concurrency_results
      WHERE mode = 'save-cas')
    <> ARRAY['ERROR','SAVED']
    OR (SELECT count(*) FROM public.commercial_delivery_draft_revisions
        WHERE draft_id = v_draft) <> 2
    OR NOT EXISTS (
      SELECT 1 FROM public.delivery_concurrency_results
      WHERE mode = 'save-cas' AND error_code LIKE 'PT409:%'
    )
  THEN
    RAISE EXCEPTION 'CONCURRENT_SAVE_CAS_INVALID';
  END IF;

  SELECT value::uuid INTO v_request
  FROM public.delivery_concurrency_context WHERE key = 'request_issue';
  IF (SELECT array_agg(outcome ORDER BY outcome)
      FROM public.delivery_concurrency_results
      WHERE mode = 'issue')
    <> ARRAY['ISSUED','REPLAYED']
    OR (SELECT count(*) FROM public.commercial_delivery_note_versions
        WHERE request_id = v_request) <> 1
  THEN
    RAISE EXCEPTION 'CONCURRENT_ISSUE_INVALID';
  END IF;

  SELECT value::uuid INTO v_request
  FROM public.delivery_concurrency_context WHERE key = 'request_issue_conflict';
  IF (SELECT array_agg(outcome ORDER BY outcome)
      FROM public.delivery_concurrency_results
      WHERE mode = 'issue-conflict')
    <> ARRAY['ERROR','ISSUED']
    OR (SELECT count(*) FROM public.commercial_delivery_note_versions
        WHERE request_id = v_request) <> 1
    OR NOT EXISTS (
      SELECT 1 FROM public.delivery_concurrency_results
      WHERE mode = 'issue-conflict' AND error_code LIKE '23505:%'
    )
  THEN
    RAISE EXCEPTION 'CONCURRENT_ISSUE_CONFLICT_INVALID %', (
      SELECT jsonb_agg(to_jsonb(r) ORDER BY label)
      FROM public.delivery_concurrency_results r
      WHERE mode = 'issue-conflict'
    );
  END IF;

  SELECT value::uuid INTO v_note
  FROM public.delivery_concurrency_context WHERE key = 'revise_note';
  IF (SELECT array_agg(outcome ORDER BY outcome)
      FROM public.delivery_concurrency_results
      WHERE mode = 'revise')
    <> ARRAY['ERROR','ISSUED']
    OR (SELECT count(*) FROM public.commercial_delivery_note_versions
        WHERE note_id = v_note) <> 2
    OR NOT EXISTS (
      SELECT 1 FROM public.delivery_concurrency_results
      WHERE mode = 'revise' AND error_code LIKE 'PT409:%'
    )
  THEN
    RAISE EXCEPTION 'CONCURRENT_REVISION_CAS_INVALID % / versions=%', (
      SELECT jsonb_agg(to_jsonb(r) ORDER BY label)
      FROM public.delivery_concurrency_results r
      WHERE mode = 'revise'
    ), (
      SELECT count(*) FROM public.commercial_delivery_note_versions
      WHERE note_id = v_note
    );
  END IF;

  SELECT value::uuid INTO v_note
  FROM public.delivery_concurrency_context WHERE key = 'receipt_note';
  IF (SELECT array_agg(outcome ORDER BY outcome)
      FROM public.delivery_concurrency_results
      WHERE mode = 'receipt')
    <> ARRAY['RECORDED','REPLAYED']
    OR (SELECT count(*) FROM public.commercial_delivery_receipts
        WHERE note_id = v_note) <> 1
  THEN
    RAISE EXCEPTION 'CONCURRENT_RECEIPT_INVALID';
  END IF;

  SELECT value::uuid INTO v_note
  FROM public.delivery_concurrency_context WHERE key = 'void_note';
  IF (SELECT array_agg(outcome ORDER BY outcome)
      FROM public.delivery_concurrency_results
      WHERE mode = 'void')
    <> ARRAY['REPLAYED','VOIDED']
    OR (SELECT count(*) FROM public.commercial_delivery_note_events
        WHERE note_id = v_note AND event_type = 'VOIDED') <> 1
  THEN
    RAISE EXCEPTION 'CONCURRENT_VOID_INVALID';
  END IF;

  SELECT value::uuid INTO v_note
  FROM public.delivery_concurrency_context WHERE key = 'return_note';
  IF (SELECT array_agg(outcome ORDER BY outcome)
      FROM public.delivery_concurrency_results
      WHERE mode = 'return')
    <> ARRAY['REPLAYED','RETURNED_TO_DRAFT']
    OR (SELECT status FROM public.commercial_delivery_notes WHERE id = v_note)
      <> 'RETURNED_TO_DRAFT'
    OR (SELECT count(*) FROM public.commercial_delivery_drafts
        WHERE source_note_id = v_note) <> 1
    OR (SELECT count(*) FROM public.commercial_delivery_note_events
        WHERE note_id = v_note AND event_type = 'RETURNED_TO_DRAFT') <> 1
  THEN
    RAISE EXCEPTION 'CONCURRENT_RETURN_INVALID';
  END IF;

  SELECT value::uuid INTO v_note
  FROM public.delivery_concurrency_context WHERE key = 'reissue_note';
  IF (SELECT array_agg(outcome ORDER BY outcome)
      FROM public.delivery_concurrency_results
      WHERE mode = 'reissue')
    <> ARRAY['ISSUED','REPLAYED']
    OR (SELECT status FROM public.commercial_delivery_notes WHERE id = v_note)
      <> 'ISSUED'
    OR (SELECT count(*) FROM public.commercial_delivery_note_versions
        WHERE note_id = v_note) <> 2
    OR (SELECT count(*) FROM public.commercial_delivery_note_events
        WHERE note_id = v_note AND event_type = 'REISSUED') <> 1
  THEN
    RAISE EXCEPTION 'CONCURRENT_REISSUE_INVALID';
  END IF;

  SELECT value::uuid INTO v_note
  FROM public.delivery_concurrency_context WHERE key = 'delete_note';
  IF (SELECT array_agg(outcome ORDER BY outcome)
      FROM public.delivery_concurrency_results
      WHERE mode = 'delete')
    <> ARRAY['DELETED','REPLAYED']
    OR (SELECT status FROM public.commercial_delivery_notes WHERE id = v_note)
      <> 'DELETED'
    OR (SELECT count(*) FROM public.commercial_delivery_note_versions
        WHERE note_id = v_note) <> 1
    OR (SELECT count(*) FROM public.commercial_delivery_note_events
        WHERE note_id = v_note AND event_type = 'DELETED') <> 1
  THEN
    RAISE EXCEPTION 'CONCURRENT_DELETE_INVALID';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.commercial_delivery_draft_revisions
    WHERE snapshot->>'salespersonName' = 'Trusted Delivery Clerk'
      AND request_id = (
        SELECT value::uuid FROM public.delivery_concurrency_context
        WHERE key = 'request_save_create'
      )
  ) THEN
    RAISE EXCEPTION 'TRUSTED_SALESPERSON_NOT_ENFORCED';
  END IF;
END;
$assert$;

SELECT 'COMMERCIAL_DELIVERY_NOTES_CONCURRENCY=PASS' AS check_name;
