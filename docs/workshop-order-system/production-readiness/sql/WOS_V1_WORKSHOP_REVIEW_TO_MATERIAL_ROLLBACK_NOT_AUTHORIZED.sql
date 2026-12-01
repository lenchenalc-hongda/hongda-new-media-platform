-- Data-retaining rollback for
-- 20261201090000_workshop_order_system_review_documents.sql.
-- Refuses after any REVIEW_DOCUMENTS business receipt or audit record exists.
BEGIN;

DO $guard$
DECLARE
  v_captured_at timestamptz;
  v_definition text;
  v_owner text;
BEGIN
  IF current_setting(
    'wos_v1.workshop_review_to_material_rollback_authorized',
    true
  ) IS DISTINCT FROM 'YES' THEN
    RAISE EXCEPTION
      'WOS_WORKSHOP_REVIEW_TO_MATERIAL_ROLLBACK_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass(
    'public.wos_operator_review_documents_migration_snapshots'
  ) IS NULL THEN
    RAISE EXCEPTION 'WOS_WORKSHOP_REVIEW_TO_MATERIAL_SNAPSHOT_MISSING'
      USING ERRCODE = '23514';
  END IF;

  SELECT captured_at INTO v_captured_at
  FROM public.wos_operator_review_documents_migration_snapshots
  WHERE object_name = '__migration_guard__';
  IF v_captured_at IS NULL THEN
    RAISE EXCEPTION 'WOS_WORKSHOP_REVIEW_TO_MATERIAL_GUARD_MISSING'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.wos_operator_action_receipts receipt
    WHERE receipt.action = 'REVIEW_DOCUMENTS'
      AND receipt.created_at >= v_captured_at
  ) OR EXISTS (
    SELECT 1
    FROM public.wos_status_history history
    WHERE history.reason_code = 'P2_OPERATOR_REVIEW_DOCUMENTS'
      AND history.created_at >= v_captured_at
  ) THEN
    RAISE EXCEPTION
      'WOS_WORKSHOP_REVIEW_TO_MATERIAL_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION'
      USING ERRCODE = '23514';
  END IF;

  SELECT definition, owner_name
  INTO v_definition, v_owner
  FROM public.wos_operator_review_documents_migration_snapshots
  WHERE object_name =
    'wos_operator_order_action(uuid,integer,uuid,text,text)';
  IF v_definition IS NULL OR v_owner IS NULL THEN
    RAISE EXCEPTION 'WOS_OPERATOR_ACTION_SNAPSHOT_MISSING'
      USING ERRCODE = '23514';
  END IF;

  ALTER TABLE public.wos_operator_action_receipts
    DROP CONSTRAINT wos_operator_action_receipts_action_check;
  ALTER TABLE public.wos_operator_action_receipts
    ADD CONSTRAINT wos_operator_action_receipts_action_check
    CHECK (action IN ('ACCEPT', 'RETURN_FOR_INFORMATION'));

  EXECUTE v_definition;
  EXECUTE format(
    'ALTER FUNCTION %s OWNER TO %I',
    substring(v_definition FROM 'FUNCTION ([^(]+)'),
    v_owner
  );

  DROP TABLE public.wos_operator_review_documents_migration_snapshots;
END;
$guard$;

COMMIT;

NOTIFY pgrst, 'reload schema';
