-- Restore the previous machine-operator-only primary-worker rules.
-- Refuse automatic rollback when an ACTIVE assignment already points to a
-- non-machine-operator worker; that requires an explicit data decision.

BEGIN;

-- Serialize the compatibility check with assignment and roster DML. Without
-- these locks a concurrent transaction could create an incompatible ACTIVE
-- primary after the guard passes but before the old trigger is restored.
LOCK TABLE
  public.wos_production_assignments,
  public.wos_workshop_workers
IN SHARE ROW EXCLUSIVE MODE;

DO $guard$
BEGIN
  IF current_setting(
    'wos_v1.primary_producer_all_roles_rollback_authorized',
    true
  ) IS DISTINCT FROM 'YES' THEN
    RAISE EXCEPTION 'WOS_PRIMARY_PRODUCER_ALL_ROLES_ROLLBACK_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.wos_production_assignments assignment
    JOIN public.wos_workshop_workers worker
      ON worker.id = assignment.primary_worker_id
      AND worker.organization_id = assignment.organization_id
    WHERE assignment.status = 'ACTIVE'
      AND worker.worker_role <> 'MACHINE_OPERATOR'
  ) THEN
    RAISE EXCEPTION
      'WOS_PRIMARY_PRODUCER_ALL_ROLES_ROLLBACK_REQUIRES_MANUAL_DECISION'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

CREATE OR REPLACE FUNCTION public.wos_v1_enforce_assignment_primary_role()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $primary_role$
DECLARE
  v_worker_role text;
BEGIN
  IF NEW.status <> 'ACTIVE' THEN
    RETURN NEW;
  END IF;
  SELECT worker.worker_role INTO v_worker_role
  FROM public.wos_workshop_workers worker
  WHERE worker.id = NEW.primary_worker_id
    AND worker.organization_id = NEW.organization_id;
  IF NOT FOUND OR v_worker_role <> 'MACHINE_OPERATOR' THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_PRIMARY_WORKER_ROLE_INVALID'
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$primary_role$;

REVOKE ALL ON FUNCTION public.wos_v1_enforce_assignment_primary_role()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS wos_assignment_primary_role_guard
  ON public.wos_production_assignments;
CREATE TRIGGER wos_assignment_primary_role_guard
BEFORE INSERT OR UPDATE OF primary_worker_id, organization_id, status
ON public.wos_production_assignments
FOR EACH ROW EXECUTE FUNCTION public.wos_v1_enforce_assignment_primary_role();

CREATE OR REPLACE FUNCTION public.wos_v1_prevent_primary_worker_role_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $worker_role$
BEGIN
  IF NEW.worker_role NOT IN (
    'MACHINE_OPERATOR',
    'PRODUCTION_WORKER',
    'TECHNICIAN',
    'TEMPORARY',
    'WORKSHOP_SUPERVISOR',
    'QC_SUPERVISOR',
    'QUALITY_INSPECTOR'
  ) THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_WORKER_ROLE_INVALID'
      USING ERRCODE = '23514';
  END IF;

  IF OLD.is_active = true
    AND NEW.is_active = false
    AND EXISTS (
      SELECT 1
      FROM public.wos_production_assignments assignment
      WHERE assignment.organization_id = NEW.organization_id
        AND assignment.status = 'ACTIVE'
        AND (
          assignment.primary_worker_id = NEW.id
          OR NEW.id = ANY(assignment.assistant_worker_ids)
        )
    )
  THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_WORKER_STILL_ASSIGNED'
      USING ERRCODE = '23514';
  END IF;

  IF NEW.worker_role IS DISTINCT FROM OLD.worker_role
    AND NEW.worker_role <> 'MACHINE_OPERATOR'
    AND EXISTS (
    SELECT 1
    FROM public.wos_production_assignments assignment
    WHERE assignment.organization_id = NEW.organization_id
      AND assignment.status = 'ACTIVE'
      AND assignment.primary_worker_id = NEW.id
  ) THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_PRIMARY_WORKER_ROLE_STILL_ASSIGNED'
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$worker_role$;

REVOKE ALL ON FUNCTION public.wos_v1_prevent_primary_worker_role_change()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS wos_worker_primary_role_guard
  ON public.wos_workshop_workers;
CREATE TRIGGER wos_worker_primary_role_guard
BEFORE UPDATE OF worker_role, is_active
ON public.wos_workshop_workers
FOR EACH ROW EXECUTE FUNCTION public.wos_v1_prevent_primary_worker_role_change();

COMMIT;

NOTIFY pgrst, 'reload schema';
