-- Protected rollback for the read-only production stage workspace.
-- It removes functions only. Orders, projects, history, assignments and all
-- business records remain untouched.

BEGIN;

DO $rollback_guard$
BEGIN
  IF current_setting(
    'wos_v1.production_stage_workspace_rollback_authorized',
    true
  ) IS DISTINCT FROM 'yes' THEN
    RAISE EXCEPTION
      'WOS_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_REQUIRES_AUTHORIZATION';
  END IF;

  IF to_regprocedure(
    'public.wos_v1_production_order_workspace(text,text,date,date,text,timestamptz,uuid,integer)'
  ) IS NULL
    OR to_regprocedure(
      'public.wos_v1_production_stage_origins(uuid[])'
    ) IS NULL
    OR to_regprocedure(
      'public.wos_v1_production_stage_key(text,text)'
    ) IS NULL THEN
    RAISE EXCEPTION
      'WOS_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_TARGET_MISMATCH';
  END IF;
END;
$rollback_guard$;

DROP FUNCTION public.wos_v1_production_order_workspace(
  text, text, date, date, text, timestamptz, uuid, integer
);
DROP FUNCTION public.wos_v1_production_stage_origins(uuid[]);
DROP FUNCTION public.wos_v1_production_stage_key(text, text);

COMMIT;
