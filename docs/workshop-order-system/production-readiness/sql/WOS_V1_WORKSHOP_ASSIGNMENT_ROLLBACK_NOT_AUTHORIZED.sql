-- WOS workshop roster and assignment data-retaining rollback.
-- ROLLBACK_NOT_AUTHORIZED
--
-- Removes executable functionality and immutable-history triggers while
-- retaining all worker, assignment, and history rows for audit and recovery.

BEGIN;

DO $guard$
BEGIN
  IF current_database() <> 'wos_prod_bootstrap_ci'
    AND current_database() !~ '^wos_v1_workshop_assignment_v[0-9]+_ci$'
    AND current_setting(
      'wos_v1.workshop_assignment_rollback_authorized',
      true
    ) IS DISTINCT FROM 'yes'
  THEN
    RAISE EXCEPTION 'WOS_V1_WORKSHOP_ASSIGNMENT_ROLLBACK_NOT_AUTHORIZED';
  END IF;
END;
$guard$;

REVOKE ALL ON FUNCTION public.wos_v1_workshop_assignment_save(
  uuid, integer, text, integer, uuid, uuid[], text, uuid
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_workshop_assignment_get(uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_workshop_worker_save(
  uuid, text, text, text, boolean, text, uuid
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_workshop_roster_list(text, boolean)
  FROM PUBLIC, anon, authenticated;

DROP FUNCTION IF EXISTS public.wos_v1_workshop_assignment_save(
  uuid, integer, text, integer, uuid, uuid[], text, uuid
);
DROP FUNCTION IF EXISTS public.wos_v1_workshop_assignment_get(uuid);
DROP FUNCTION IF EXISTS public.wos_v1_workshop_worker_save(
  uuid, text, text, text, boolean, text, uuid
);
DROP FUNCTION IF EXISTS public.wos_v1_workshop_roster_list(text, boolean);

DROP TRIGGER IF EXISTS wos_assignment_history_no_update
  ON public.wos_production_assignment_history;
DROP TRIGGER IF EXISTS wos_worker_event_no_update
  ON public.wos_workshop_worker_events;

DROP FUNCTION IF EXISTS public.wos_v1_reject_immutable_assignment_history();
DROP FUNCTION IF EXISTS public.wos_v1_workshop_worker_array(uuid[]);
DROP FUNCTION IF EXISTS public.wos_v1_workshop_profile_json(uuid);
DROP FUNCTION IF EXISTS public.wos_v1_workshop_worker_json(uuid);

COMMENT ON TABLE public.wos_workshop_workers IS
  'Retained by WOS_V1_WORKSHOP_ASSIGNMENT_ROLLBACK_NOT_AUTHORIZED';
COMMENT ON TABLE public.wos_workshop_worker_events IS
  'Retained by WOS_V1_WORKSHOP_ASSIGNMENT_ROLLBACK_NOT_AUTHORIZED';
COMMENT ON TABLE public.wos_production_assignments IS
  'Retained by WOS_V1_WORKSHOP_ASSIGNMENT_ROLLBACK_NOT_AUTHORIZED';
COMMENT ON TABLE public.wos_production_assignment_history IS
  'Retained by WOS_V1_WORKSHOP_ASSIGNMENT_ROLLBACK_NOT_AUTHORIZED';

COMMIT;
