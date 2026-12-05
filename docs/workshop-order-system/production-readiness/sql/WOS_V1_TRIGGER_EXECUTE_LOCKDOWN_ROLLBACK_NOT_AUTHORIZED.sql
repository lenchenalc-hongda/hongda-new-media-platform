-- This rollback is retained for controlled recovery review only.
-- It must not be executed on Production without a separate Owner authorization.
-- Direct trigger-function execution is not a supported application path.

GRANT EXECUTE ON FUNCTION public.wos_v1_batch_allocate_run_number() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_batch_machine_window_guard() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_batch_resource_update_guard() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_batch_terminal_child_guard() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_batch_terminal_transition_guard() TO authenticated;
