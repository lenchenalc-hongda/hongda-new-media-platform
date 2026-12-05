\set ON_ERROR_STOP on

DO $assertions$
DECLARE
  v_name text;
  v_function oid;
BEGIN
  FOREACH v_name IN ARRAY ARRAY[
    'wos_v1_batch_allocate_run_number',
    'wos_v1_batch_machine_window_guard',
    'wos_v1_batch_resource_update_guard',
    'wos_v1_batch_terminal_child_guard',
    'wos_v1_batch_terminal_transition_guard'
  ]
  LOOP
    v_function := to_regprocedure('public.' || v_name || '()');
    IF v_function IS NULL THEN
      RAISE EXCEPTION 'WOS_TRIGGER_EXECUTE_ASSERTION_FUNCTION_MISSING:%', v_name;
    END IF;

    IF has_function_privilege('anon', v_function, 'EXECUTE') THEN
      RAISE EXCEPTION 'WOS_TRIGGER_EXECUTE_ASSERTION_ANON_ALLOWED:%', v_name;
    END IF;

    IF has_function_privilege('authenticated', v_function, 'EXECUTE') THEN
      RAISE EXCEPTION 'WOS_TRIGGER_EXECUTE_ASSERTION_AUTHENTICATED_ALLOWED:%', v_name;
    END IF;

    IF NOT EXISTS (
      SELECT 1
      FROM pg_proc function_record
      JOIN pg_trigger trigger_record
        ON trigger_record.tgfoid = function_record.oid
       AND NOT trigger_record.tgisinternal
      WHERE function_record.oid = v_function
    ) THEN
      RAISE EXCEPTION 'WOS_TRIGGER_EXECUTE_ASSERTION_NOT_ATTACHED:%', v_name;
    END IF;
  END LOOP;
END;
$assertions$;

\echo 'WOS_V1_TRIGGER_EXECUTE_LOCKDOWN=PASS'
