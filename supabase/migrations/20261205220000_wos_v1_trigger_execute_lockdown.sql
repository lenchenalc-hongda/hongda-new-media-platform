BEGIN;

DO $wos_trigger_guard$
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
      RAISE EXCEPTION 'WOS_TRIGGER_EXECUTE_FUNCTION_MISSING:%', v_name;
    END IF;

    IF (SELECT prorettype FROM pg_proc WHERE oid = v_function)
      <> 'pg_catalog.trigger'::regtype THEN
      RAISE EXCEPTION 'WOS_TRIGGER_EXECUTE_NOT_A_TRIGGER:%', v_name;
    END IF;

    IF NOT EXISTS (
      SELECT 1
      FROM pg_trigger trigger_record
      WHERE trigger_record.tgfoid = v_function
        AND NOT trigger_record.tgisinternal
    ) THEN
      RAISE EXCEPTION 'WOS_TRIGGER_EXECUTE_NOT_ATTACHED:%', v_name;
    END IF;
  END LOOP;
END;
$wos_trigger_guard$;

REVOKE ALL ON FUNCTION public.wos_v1_batch_allocate_run_number() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wos_v1_batch_machine_window_guard() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wos_v1_batch_resource_update_guard() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wos_v1_batch_terminal_child_guard() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wos_v1_batch_terminal_transition_guard() FROM PUBLIC;

REVOKE ALL ON FUNCTION public.wos_v1_batch_allocate_run_number() FROM anon;
REVOKE ALL ON FUNCTION public.wos_v1_batch_machine_window_guard() FROM anon;
REVOKE ALL ON FUNCTION public.wos_v1_batch_resource_update_guard() FROM anon;
REVOKE ALL ON FUNCTION public.wos_v1_batch_terminal_child_guard() FROM anon;
REVOKE ALL ON FUNCTION public.wos_v1_batch_terminal_transition_guard() FROM anon;

REVOKE ALL ON FUNCTION public.wos_v1_batch_allocate_run_number() FROM authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_batch_machine_window_guard() FROM authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_batch_resource_update_guard() FROM authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_batch_terminal_child_guard() FROM authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_batch_terminal_transition_guard() FROM authenticated;

COMMIT;
