-- Restore the pre-V1.2 workshop RPC note requirements.
--
-- The rollback refuses if a new no-note ACCEPT, REVIEW_DOCUMENTS or
-- REVIEW_CORRECTION receipt was written after installation. Those records are
-- valid business history and require a manual compatibility decision before
-- reverting to code that requires every note.

BEGIN;

DO $gate_lock$
BEGIN
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-operator-optional-notes-v1.2', 0)
  );
END;
$gate_lock$;

LOCK TABLE public.wos_production_orders IN ACCESS EXCLUSIVE MODE;

LOCK TABLE
  public.wos_operator_action_receipts,
  public.wos_operator_review_receipts,
  public.wos_status_history
IN SHARE ROW EXCLUSIVE MODE;

DO $guard$
DECLARE
  v_installed_at timestamptz;
BEGIN
  IF current_setting(
    'wos_v1.operator_optional_notes_rollback_authorized',
    true
  ) IS DISTINCT FROM 'YES' THEN
    RAISE EXCEPTION
      'WOS_OPERATOR_OPTIONAL_NOTES_ROLLBACK_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass(
    'public.wos_operator_optional_note_migration_snapshots'
  ) IS NULL THEN
    RAISE EXCEPTION
      'WOS_OPERATOR_OPTIONAL_NOTES_ROLLBACK_SNAPSHOT_MISSING'
      USING ERRCODE = '55000';
  END IF;

  IF to_regclass(
    'public.wos_operator_optional_note_runtime_gate'
  ) IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.wos_operator_optional_note_runtime_gate gate
    WHERE gate.gate_name = 'OPERATOR_OPTIONAL_NOTES_V1_2'
  ) THEN
    RAISE EXCEPTION
      'WOS_OPERATOR_OPTIONAL_NOTES_ROLLBACK_GATE_MISSING'
      USING ERRCODE = '55000';
  END IF;

  SELECT captured_at
  INTO v_installed_at
  FROM public.wos_operator_optional_note_migration_snapshots
  WHERE object_name = '__migration_guard__';
  IF v_installed_at IS NULL THEN
    RAISE EXCEPTION
      'WOS_OPERATOR_OPTIONAL_NOTES_ROLLBACK_GUARD_MISSING'
      USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.wos_status_history history
    WHERE history.created_at >= v_installed_at
      AND history.reason_code IN (
        'P2_OPERATOR_ACCEPT',
        'P2_OPERATOR_REVIEW_DOCUMENTS',
        'P2_OPERATOR_REVIEW_CORRECTION'
      )
      AND (
        history.note IS NULL
        OR length(history.note) NOT BETWEEN 10 AND 500
      )
  ) THEN
    RAISE EXCEPTION
      'WOS_OPERATOR_OPTIONAL_NOTES_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

UPDATE public.wos_operator_optional_note_runtime_gate
SET enabled = false,
    updated_at = clock_timestamp()
WHERE gate_name = 'OPERATOR_OPTIONAL_NOTES_V1_2';

DO $restore$
DECLARE
  v_snapshot record;
BEGIN
  FOR v_snapshot IN
    SELECT definition
    FROM public.wos_operator_optional_note_migration_snapshots
    WHERE object_name IN (
      'wos_operator_order_action(uuid,integer,uuid,text,text)',
      'wos_operator_review_correction(uuid,integer,uuid,text)'
    )
    ORDER BY object_name
  LOOP
    EXECUTE v_snapshot.definition;
  END LOOP;
END;
$restore$;

REVOKE ALL ON FUNCTION public.wos_operator_order_action(
  uuid, integer, uuid, text, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_operator_order_action(
  uuid, integer, uuid, text, text
) TO authenticated;

REVOKE ALL ON FUNCTION public.wos_operator_review_correction(
  uuid, integer, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_operator_review_correction(
  uuid, integer, uuid, text
) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
