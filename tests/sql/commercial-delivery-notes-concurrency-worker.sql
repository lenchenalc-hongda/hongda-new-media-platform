\set ON_ERROR_STOP on

SELECT set_config(
  'request.jwt.claim.sub',
  '22000000-0000-4000-8000-000000000001',
  false
);
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('delivery.test_mode', :'mode', false);
SELECT set_config('delivery.test_label', :'label', false);

DO $worker$
DECLARE
  v_mode text := current_setting('delivery.test_mode');
  v_label text := current_setting('delivery.test_label');
  v_snapshot jsonb := (
    SELECT value::jsonb
    FROM public.delivery_concurrency_context
    WHERE key = 'snapshot'
  );
  v_result jsonb;
  v_outcome text := 'ERROR';
  v_error_code text;
  v_context text;
  v_request_a uuid;
  v_request_b uuid;
  v_draft_id uuid;
  v_note_id uuid;
  v_expected integer;
BEGIN
  PERFORM pg_sleep(1);

  BEGIN
    IF v_mode = 'save-create' THEN
      v_context := 'request_save_create';
      SELECT value::uuid INTO v_request_a
      FROM public.delivery_concurrency_context WHERE key = v_context;
      v_result := public.commercial_delivery_save_draft(
        NULL,0,v_request_a,v_snapshot
      );
    ELSIF v_mode = 'save-conflict' THEN
      v_context := 'request_save_conflict';
      SELECT value::uuid INTO v_request_a
      FROM public.delivery_concurrency_context WHERE key = v_context;
      v_result := public.commercial_delivery_save_draft(
        NULL,0,v_request_a,
        v_snapshot || jsonb_build_object('notes',v_label)
      );
    ELSIF v_mode = 'save-cas' THEN
      SELECT value::uuid INTO v_draft_id
      FROM public.delivery_concurrency_context WHERE key = 'cas_draft';
      SELECT value::uuid INTO v_request_a
      FROM public.delivery_concurrency_context WHERE key = 'request_save_cas_a';
      SELECT value::uuid INTO v_request_b
      FROM public.delivery_concurrency_context WHERE key = 'request_save_cas_b';
      v_result := public.commercial_delivery_save_draft(
        v_draft_id,1,
        CASE WHEN v_label LIKE '%-a' THEN v_request_a ELSE v_request_b END,
        v_snapshot || jsonb_build_object('notes',v_label)
      );
    ELSIF v_mode = 'issue' THEN
      SELECT value::uuid INTO v_draft_id
      FROM public.delivery_concurrency_context WHERE key = 'issue_draft';
      SELECT value::uuid INTO v_request_a
      FROM public.delivery_concurrency_context WHERE key = 'request_issue';
      v_result := public.commercial_delivery_issue_note(
        v_draft_id,NULL,1,v_request_a,v_snapshot
      );
    ELSIF v_mode = 'issue-conflict' THEN
      SELECT value::uuid INTO v_request_a
      FROM public.delivery_concurrency_context WHERE key = 'request_issue_conflict';
      v_result := public.commercial_delivery_issue_note(
        NULL,NULL,0,v_request_a,
        v_snapshot || jsonb_build_object('deliveryAddress',v_label)
      );
    ELSIF v_mode = 'revise' THEN
      SELECT value::uuid INTO v_note_id
      FROM public.delivery_concurrency_context WHERE key = 'revise_note';
      SELECT value::uuid INTO v_request_a
      FROM public.delivery_concurrency_context WHERE key = 'request_revise_a';
      SELECT value::uuid INTO v_request_b
      FROM public.delivery_concurrency_context WHERE key = 'request_revise_b';
      SELECT latest_version INTO v_expected
      FROM public.commercial_delivery_notes WHERE id = v_note_id;
      v_result := public.commercial_delivery_issue_note(
        NULL,v_note_id,v_expected,
        CASE WHEN v_label LIKE '%-a' THEN v_request_a ELSE v_request_b END,
        v_snapshot || jsonb_build_object('deliveryAddress',v_label)
      );
    ELSIF v_mode = 'receipt' THEN
      SELECT value::uuid INTO v_note_id
      FROM public.delivery_concurrency_context WHERE key = 'receipt_note';
      SELECT value::uuid INTO v_request_a
      FROM public.delivery_concurrency_context WHERE key = 'request_receipt';
      SELECT latest_version INTO v_expected
      FROM public.commercial_delivery_notes WHERE id = v_note_id;
      v_result := public.commercial_delivery_record_receipt(
        v_note_id,v_expected,v_request_a,
        'Concurrency Receiver','2026-12-01 10:00:00+08'::timestamptz,
        '5000 pcs','','','Signed paper receipt'
      );
    ELSIF v_mode = 'void' THEN
      SELECT value::uuid INTO v_note_id
      FROM public.delivery_concurrency_context WHERE key = 'void_note';
      SELECT value::uuid INTO v_request_a
      FROM public.delivery_concurrency_context WHERE key = 'request_void';
      SELECT latest_version INTO v_expected
      FROM public.commercial_delivery_notes WHERE id = v_note_id;
      v_result := public.commercial_delivery_void_note(
        v_note_id,v_expected,v_request_a,
        'Concurrent void authorization test'
      );
    ELSIF v_mode = 'return' THEN
      SELECT value::uuid INTO v_note_id
      FROM public.delivery_concurrency_context WHERE key = 'return_note';
      SELECT value::uuid INTO v_request_a
      FROM public.delivery_concurrency_context WHERE key = 'request_return';
      v_result := public.commercial_delivery_return_note_to_draft(
        v_note_id,1,v_request_a
      );
    ELSIF v_mode = 'reissue' THEN
      SELECT value::uuid INTO v_note_id
      FROM public.delivery_concurrency_context WHERE key = 'reissue_note';
      SELECT value::uuid INTO v_draft_id
      FROM public.delivery_concurrency_context WHERE key = 'reissue_draft';
      SELECT value::uuid INTO v_request_a
      FROM public.delivery_concurrency_context WHERE key = 'request_reissue';
      SELECT draft_json INTO v_snapshot
      FROM public.commercial_delivery_drafts WHERE id = v_draft_id;
      v_result := public.commercial_delivery_reissue_note(
        v_draft_id,v_note_id,1,1,v_request_a,v_snapshot
      );
    ELSIF v_mode = 'delete' THEN
      SELECT value::uuid INTO v_note_id
      FROM public.delivery_concurrency_context WHERE key = 'delete_note';
      SELECT value::uuid INTO v_request_a
      FROM public.delivery_concurrency_context WHERE key = 'request_delete';
      v_result := public.commercial_delivery_delete_note(
        v_note_id,1,v_request_a
      );
    ELSE
      RAISE EXCEPTION 'UNKNOWN_CONCURRENCY_MODE';
    END IF;
    v_outcome := v_result->>'status';
  EXCEPTION WHEN OTHERS THEN
    v_outcome := 'ERROR';
    v_error_code := SQLSTATE || ':' || SQLERRM;
  END;

  INSERT INTO public.delivery_concurrency_results(
    label,mode,outcome,result,error_code
  ) VALUES (
    v_label,v_mode,v_outcome,v_result,v_error_code
  );
END;
$worker$;
