-- Extend the WOS workshop roster with the owner-confirmed production roles.
--
-- This migration does not modify orders, proofs, baselines, M2 signoffs or
-- start-release receipts. It only broadens the worker role catalog and
-- enforces MACHINE_OPERATOR eligibility for an active primary assignment.

BEGIN;

DO $guard$
BEGIN
  IF current_database() <> 'wos_prod_bootstrap_ci'
    AND current_database() !~ '^wos_v1_worker_roles_v[0-9]+_ci$'
    AND current_setting(
      'wos_v1.workshop_worker_roles_migration_authorized',
      true
    ) IS DISTINCT FROM 'yes'
  THEN
    RAISE EXCEPTION 'WOS_V1_WORKSHOP_WORKER_ROLES_NOT_AUTHORIZED';
  END IF;
  IF to_regclass('public.wos_workshop_workers') IS NULL
    OR to_regclass('public.wos_production_assignments') IS NULL
    OR to_regprocedure(
      'public.wos_v1_workshop_worker_save(uuid,text,text,text,boolean,text,uuid)'
    ) IS NULL
    OR NOT EXISTS (
      SELECT 1
      FROM pg_constraint
      WHERE conrelid = 'public.wos_workshop_workers'::regclass
        AND conname = 'wos_workshop_workers_worker_role_check'
    )
  THEN
    RAISE EXCEPTION 'WOS_V1_WORKSHOP_WORKER_ROLES_PREREQUISITE_MISSING';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.wos_production_assignments assignment
    JOIN public.wos_workshop_workers worker
      ON worker.id = assignment.primary_worker_id
    WHERE assignment.status = 'ACTIVE'
      AND worker.worker_role <> 'MACHINE_OPERATOR'
  ) THEN
    RAISE EXCEPTION 'WOS_V1_WORKSHOP_WORKER_ROLES_EXISTING_INVALID_PRIMARY';
  END IF;
END;
$guard$;

ALTER TABLE public.wos_workshop_workers
  DROP CONSTRAINT IF EXISTS wos_workshop_workers_worker_role_check;

ALTER TABLE public.wos_workshop_workers
  ADD CONSTRAINT wos_workshop_workers_worker_role_check
  CHECK (worker_role IN (
    'MACHINE_OPERATOR',
    'PRODUCTION_WORKER',
    'TECHNICIAN',
    'TEMPORARY',
    'WORKSHOP_SUPERVISOR',
    'QC_SUPERVISOR',
    'QUALITY_INSPECTOR'
  )) NOT VALID;

ALTER TABLE public.wos_workshop_workers
  VALIDATE CONSTRAINT wos_workshop_workers_worker_role_check;

CREATE OR REPLACE FUNCTION public.wos_v1_workshop_worker_save(
  p_worker_id uuid,
  p_employee_name text,
  p_employee_code text,
  p_worker_role text,
  p_is_active boolean,
  p_notes text,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $save_worker$
DECLARE
  v_user_id uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_worker public.wos_workshop_workers%ROWTYPE;
  v_before jsonb;
  v_after jsonb;
  v_result jsonb;
  v_replay jsonb;
  v_replay_fingerprint text;
  v_replay_actor uuid;
  v_name text := btrim(COALESCE(p_employee_name, ''));
  v_code text := NULLIF(btrim(COALESCE(p_employee_code, '')), '');
  v_notes text := NULLIF(btrim(COALESCE(p_notes, '')), '');
  v_fingerprint text;
  v_event text;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_UNAUTHENTICATED' USING ERRCODE = '42501';
  END IF;
  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = v_user_id
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND OR v_profile.role NOT IN ('operator', 'admin', 'manager') THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_ROSTER_WRITE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL
    OR length(v_name) NOT BETWEEN 1 AND 80
    OR (v_code IS NOT NULL AND length(v_code) > 40)
    OR p_worker_role NOT IN (
      'MACHINE_OPERATOR',
      'PRODUCTION_WORKER',
      'TECHNICIAN',
      'TEMPORARY',
      'WORKSHOP_SUPERVISOR',
      'QC_SUPERVISOR',
      'QUALITY_INSPECTOR'
    )
    OR p_is_active IS NULL
    OR (v_notes IS NOT NULL AND length(v_notes) > 500)
  THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_WORKER_INVALID' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-workshop-worker-request:' || p_request_id::text, 0)
  );

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'workerId', p_worker_id,
    'employeeName', v_name,
    'employeeCode', v_code,
    'workerRole', p_worker_role,
    'isActive', p_is_active,
    'notes', v_notes
  )::text, 'UTF8')), 'hex');

  SELECT event.result_json, event.request_fingerprint, event.actor_profile_id
  INTO v_replay, v_replay_fingerprint, v_replay_actor
  FROM public.wos_workshop_worker_events event
  WHERE event.organization_id = v_profile.org_id
    AND event.request_id = p_request_id;
  IF FOUND THEN
    IF v_replay_actor <> v_profile.id
      OR v_replay_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'WOS_ASSIGNMENT_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = 'PT409';
    END IF;
    RETURN jsonb_set(v_replay, '{status}', '"REPLAYED"'::jsonb, true);
  END IF;

  IF p_worker_id IS NULL THEN
    INSERT INTO public.wos_workshop_workers (
      organization_id, employee_name, employee_code, worker_role,
      is_active, notes, created_by_profile_id, updated_by_profile_id
    ) VALUES (
      v_profile.org_id, v_name, v_code, p_worker_role,
      p_is_active, v_notes, v_profile.id, v_profile.id
    )
    RETURNING * INTO v_worker;
    v_event := CASE WHEN v_worker.is_active THEN 'CREATED' ELSE 'DEACTIVATED' END;
  ELSE
    SELECT worker.* INTO v_worker
    FROM public.wos_workshop_workers worker
    WHERE worker.id = p_worker_id
      AND worker.organization_id = v_profile.org_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'WOS_ASSIGNMENT_WORKER_NOT_FOUND' USING ERRCODE = '42501';
    END IF;
    v_before := public.wos_v1_workshop_worker_json(v_worker.id);
    IF v_worker.is_active = true AND p_is_active = false
      AND EXISTS (
        SELECT 1
        FROM public.wos_production_assignments assignment
        WHERE assignment.organization_id = v_profile.org_id
          AND assignment.status = 'ACTIVE'
          AND (
            assignment.primary_worker_id = v_worker.id
            OR v_worker.id = ANY(assignment.assistant_worker_ids)
          )
      )
    THEN
      RAISE EXCEPTION 'WOS_ASSIGNMENT_WORKER_STILL_ASSIGNED' USING ERRCODE = '23514';
    END IF;
    UPDATE public.wos_workshop_workers
    SET employee_name = v_name,
        employee_code = v_code,
        worker_role = p_worker_role,
        is_active = p_is_active,
        notes = v_notes,
        updated_by_profile_id = v_profile.id,
        updated_at = clock_timestamp()
    WHERE id = v_worker.id
    RETURNING * INTO v_worker;
    v_event := CASE
      WHEN v_before->>'isActive' = 'true' AND v_worker.is_active = false THEN 'DEACTIVATED'
      WHEN v_before->>'isActive' = 'false' AND v_worker.is_active = true THEN 'REACTIVATED'
      ELSE 'UPDATED'
    END;
  END IF;

  v_after := public.wos_v1_workshop_worker_json(v_worker.id);
  v_result := jsonb_build_object(
    'status', 'SAVED',
    'worker', v_after,
    'canStart', false
  );
  INSERT INTO public.wos_workshop_worker_events (
    organization_id, worker_id, actor_profile_id, event_type,
    old_values, new_values, request_fingerprint, request_id, result_json
  ) VALUES (
    v_profile.org_id, v_worker.id, v_profile.id, v_event,
    v_before, v_after, v_fingerprint, p_request_id, v_result
  );
  RETURN v_result;
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_EMPLOYEE_CODE_CONFLICT' USING ERRCODE = '23505';
END;
$save_worker$;

REVOKE ALL ON FUNCTION public.wos_v1_workshop_worker_save(
  uuid, text, text, text, boolean, text, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_workshop_worker_save(
  uuid, text, text, text, boolean, text, uuid
) TO authenticated;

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
  IF NEW.worker_role IS NOT DISTINCT FROM OLD.worker_role
    OR NEW.worker_role = 'MACHINE_OPERATOR'
  THEN
    RETURN NEW;
  END IF;
  IF EXISTS (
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
BEFORE UPDATE OF worker_role
ON public.wos_workshop_workers
FOR EACH ROW EXECUTE FUNCTION public.wos_v1_prevent_primary_worker_role_change();

COMMIT;

NOTIFY pgrst, 'reload schema';
