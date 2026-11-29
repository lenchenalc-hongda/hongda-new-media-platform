-- WOS workshop roster and production assignment.
--
-- Assignment changes are deliberately independent from
-- wos_production_orders.version. They never invalidate image proofs,
-- Baselines, Office/Workshop signoffs, or Manager release receipts.

BEGIN;

DO $guard$
BEGIN
  IF current_database() <> 'wos_prod_bootstrap_ci'
    AND current_database() !~ '^wos_v1_workshop_assignment_v[0-9]+_ci$'
    AND current_setting(
      'wos_v1.workshop_assignment_migration_authorized',
      true
    ) IS DISTINCT FROM 'yes'
  THEN
    RAISE EXCEPTION 'WOS_V1_WORKSHOP_ASSIGNMENT_NOT_AUTHORIZED';
  END IF;
  IF to_regclass('public.profiles') IS NULL
    OR to_regclass('public.wos_production_orders') IS NULL
    OR to_regprocedure('auth.uid()') IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_WORKSHOP_ASSIGNMENT_PREREQUISITE_MISSING';
  END IF;
END;
$guard$;

CREATE TABLE IF NOT EXISTS public.wos_workshop_workers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  employee_name text NOT NULL
    CHECK (length(btrim(employee_name)) BETWEEN 1 AND 80),
  employee_code text
    CHECK (employee_code IS NULL OR length(btrim(employee_code)) BETWEEN 1 AND 40),
  worker_role text NOT NULL
    CHECK (worker_role IN (
      'MACHINE_OPERATOR',
      'PRODUCTION_WORKER',
      'TECHNICIAN',
      'TEMPORARY'
    )),
  is_active boolean NOT NULL DEFAULT true,
  notes text
    CHECK (notes IS NULL OR length(notes) <= 500),
  created_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  updated_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE UNIQUE INDEX IF NOT EXISTS wos_workshop_workers_org_code_unique
  ON public.wos_workshop_workers (organization_id, lower(btrim(employee_code)))
  WHERE employee_code IS NOT NULL AND length(btrim(employee_code)) > 0;

CREATE INDEX IF NOT EXISTS wos_workshop_workers_org_active_name
  ON public.wos_workshop_workers (
    organization_id,
    is_active DESC,
    employee_name,
    id
  );

CREATE TABLE IF NOT EXISTS public.wos_workshop_worker_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  worker_id uuid NOT NULL REFERENCES public.wos_workshop_workers(id),
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  event_type text NOT NULL
    CHECK (event_type IN ('CREATED', 'UPDATED', 'DEACTIVATED', 'REACTIVATED')),
  old_values jsonb,
  new_values jsonb NOT NULL,
  request_fingerprint text NOT NULL,
  request_id uuid NOT NULL,
  result_json jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (organization_id, request_id)
);

CREATE TABLE IF NOT EXISTS public.wos_production_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  order_version integer NOT NULL CHECK (order_version > 0),
  version_label text NOT NULL
    CHECK (version_label ~ '^V[1-9][0-9]{0,20}$'),
  primary_worker_id uuid NOT NULL REFERENCES public.wos_workshop_workers(id),
  assistant_worker_ids uuid[] NOT NULL DEFAULT ARRAY[]::uuid[]
    CHECK (cardinality(assistant_worker_ids) <= 20),
  assignment_revision integer NOT NULL CHECK (assignment_revision > 0),
  status text NOT NULL
    CHECK (status IN ('ACTIVE', 'SUPERSEDED')),
  assigned_by_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  assigned_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  change_reason text
    CHECK (change_reason IS NULL OR length(change_reason) <= 500),
  request_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (NOT (primary_worker_id = ANY(assistant_worker_ids))),
  UNIQUE (organization_id, request_id),
  UNIQUE (order_id, order_version, assignment_revision)
);

CREATE UNIQUE INDEX IF NOT EXISTS wos_production_assignments_one_active
  ON public.wos_production_assignments (order_id)
  WHERE status = 'ACTIVE';

CREATE INDEX IF NOT EXISTS wos_production_assignments_org_order
  ON public.wos_production_assignments (
    organization_id,
    order_id,
    order_version DESC,
    assignment_revision DESC
  );

CREATE TABLE IF NOT EXISTS public.wos_production_assignment_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES public.organizations(id),
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  assignment_id uuid NOT NULL REFERENCES public.wos_production_assignments(id),
  order_version integer NOT NULL,
  version_label text NOT NULL,
  previous_primary_worker_id uuid REFERENCES public.wos_workshop_workers(id),
  new_primary_worker_id uuid NOT NULL REFERENCES public.wos_workshop_workers(id),
  previous_assistant_worker_ids uuid[] NOT NULL DEFAULT ARRAY[]::uuid[],
  new_assistant_worker_ids uuid[] NOT NULL DEFAULT ARRAY[]::uuid[],
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id),
  change_reason text
    CHECK (change_reason IS NULL OR length(change_reason) <= 500),
  request_fingerprint text NOT NULL,
  request_id uuid NOT NULL,
  result_json jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (organization_id, request_id)
);

CREATE INDEX IF NOT EXISTS wos_production_assignment_history_order
  ON public.wos_production_assignment_history (
    organization_id,
    order_id,
    created_at DESC
  );

ALTER TABLE public.wos_workshop_workers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_workshop_worker_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_production_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wos_production_assignment_history ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.wos_workshop_workers
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_workshop_worker_events
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_production_assignments
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.wos_production_assignment_history
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_reject_immutable_assignment_history()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $reject$
BEGIN
  RAISE EXCEPTION 'WOS_V1_ASSIGNMENT_HISTORY_IS_IMMUTABLE'
    USING ERRCODE = '42501';
END;
$reject$;

REVOKE ALL ON FUNCTION public.wos_v1_reject_immutable_assignment_history()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS wos_assignment_history_no_update
  ON public.wos_production_assignment_history;
CREATE TRIGGER wos_assignment_history_no_update
BEFORE UPDATE OR DELETE ON public.wos_production_assignment_history
FOR EACH ROW EXECUTE FUNCTION public.wos_v1_reject_immutable_assignment_history();

DROP TRIGGER IF EXISTS wos_worker_event_no_update
  ON public.wos_workshop_worker_events;
CREATE TRIGGER wos_worker_event_no_update
BEFORE UPDATE OR DELETE ON public.wos_workshop_worker_events
FOR EACH ROW EXECUTE FUNCTION public.wos_v1_reject_immutable_assignment_history();

CREATE OR REPLACE FUNCTION public.wos_v1_workshop_worker_json(
  p_worker_id uuid
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $worker$
  SELECT jsonb_build_object(
    'id', worker.id,
    'employeeName', worker.employee_name,
    'employeeCode', worker.employee_code,
    'workerRole', worker.worker_role,
    'isActive', worker.is_active,
    'notes', worker.notes
  )
  FROM public.wos_workshop_workers worker
  WHERE worker.id = p_worker_id;
$worker$;

REVOKE ALL ON FUNCTION public.wos_v1_workshop_worker_json(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_workshop_worker_array(
  p_worker_ids uuid[]
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $workers$
  SELECT COALESCE(
    jsonb_agg(
      public.wos_v1_workshop_worker_json(worker.id)
      ORDER BY worker.employee_name, worker.employee_code NULLS LAST, worker.id
    ),
    '[]'::jsonb
  )
  FROM public.wos_workshop_workers worker
  WHERE worker.id = ANY(COALESCE(p_worker_ids, ARRAY[]::uuid[]));
$workers$;

REVOKE ALL ON FUNCTION public.wos_v1_workshop_worker_array(uuid[])
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_workshop_profile_json(
  p_profile_id uuid
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $profile$
  SELECT jsonb_build_object(
    'id', profile.id,
    'fullName', profile.full_name,
    'role', profile.role
  )
  FROM public.profiles profile
  WHERE profile.id = p_profile_id;
$profile$;

REVOKE ALL ON FUNCTION public.wos_v1_workshop_profile_json(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_workshop_roster_list(
  p_search text DEFAULT NULL,
  p_include_inactive boolean DEFAULT true
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $roster$
DECLARE
  v_user_id uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_search text := NULLIF(btrim(COALESCE(p_search, '')), '');
  v_workers jsonb;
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
    RAISE EXCEPTION 'WOS_ASSIGNMENT_ROSTER_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  SELECT COALESCE(
    jsonb_agg(
      public.wos_v1_workshop_worker_json(worker.id)
      ORDER BY worker.is_active DESC, worker.employee_name, worker.id
    ),
    '[]'::jsonb
  )
  INTO v_workers
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND (p_include_inactive OR worker.is_active = true)
    AND (
      v_search IS NULL
      OR worker.employee_name ILIKE '%' || v_search || '%'
      OR COALESCE(worker.employee_code, '') ILIKE '%' || v_search || '%'
    );
  RETURN jsonb_build_object(
    'status', 'OK',
    'canManage', true,
    'workers', v_workers
  );
END;
$roster$;

REVOKE ALL ON FUNCTION public.wos_v1_workshop_roster_list(text, boolean)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_workshop_roster_list(text, boolean)
  TO authenticated;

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
      'MACHINE_OPERATOR', 'PRODUCTION_WORKER', 'TECHNICIAN', 'TEMPORARY'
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

CREATE OR REPLACE FUNCTION public.wos_v1_workshop_assignment_get(
  p_order_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $get_assignment$
DECLARE
  v_user_id uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_active public.wos_production_assignments%ROWTYPE;
  v_current jsonb;
  v_stale jsonb;
  v_history jsonb := '[]'::jsonb;
  v_workers jsonb := '[]'::jsonb;
  v_status text;
  v_can_edit boolean := false;
  v_can_manage boolean := false;
BEGIN
  IF v_user_id IS NULL OR p_order_id IS NULL THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_UNAUTHENTICATED' USING ERRCODE = '42501';
  END IF;
  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = v_user_id
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND OR v_profile.role NOT IN ('operator', 'admin', 'manager', 'sales') THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_READ_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  SELECT production_order.* INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_profile.org_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_ORDER_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  IF v_profile.role = 'sales'
    AND v_profile.id NOT IN (
      v_order.created_by_profile_id,
      v_order.sales_owner_profile_id
    )
  THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_ORDER_SCOPE_DENIED' USING ERRCODE = '42501';
  END IF;

  SELECT assignment.* INTO v_active
  FROM public.wos_production_assignments assignment
  WHERE assignment.organization_id = v_profile.org_id
    AND assignment.order_id = v_order.id
    AND assignment.status = 'ACTIVE'
  FOR SHARE;

  IF FOUND THEN
    IF v_active.order_version = v_order.version
      AND v_active.version_label = v_order.version_label
    THEN
      v_status := 'CURRENT';
      v_current := jsonb_build_object(
        'id', v_active.id,
        'orderVersion', v_active.order_version,
        'versionLabel', v_active.version_label,
        'primaryWorker', public.wos_v1_workshop_worker_json(v_active.primary_worker_id),
        'assistantWorkers', public.wos_v1_workshop_worker_array(v_active.assistant_worker_ids),
        'assignmentRevision', v_active.assignment_revision,
        'assignedAt', v_active.assigned_at,
        'assignedByProfileId', v_active.assigned_by_profile_id,
        'assignedByProfile',
          public.wos_v1_workshop_profile_json(v_active.assigned_by_profile_id),
        'changeReason', v_active.change_reason
      );
    ELSE
      v_status := 'REASSIGNMENT_REQUIRED';
      v_stale := jsonb_build_object(
        'id', v_active.id,
        'orderVersion', v_active.order_version,
        'versionLabel', v_active.version_label,
        'primaryWorker', public.wos_v1_workshop_worker_json(v_active.primary_worker_id),
        'assistantWorkers', public.wos_v1_workshop_worker_array(v_active.assistant_worker_ids),
        'assignmentRevision', v_active.assignment_revision,
        'assignedAt', v_active.assigned_at,
        'assignedByProfileId', v_active.assigned_by_profile_id,
        'assignedByProfile',
          public.wos_v1_workshop_profile_json(v_active.assigned_by_profile_id),
        'changeReason', v_active.change_reason
      );
    END IF;
  ELSE
    v_status := 'UNASSIGNED';
  END IF;

  v_can_manage := v_profile.role IN ('operator', 'admin', 'manager');
  v_can_edit := v_can_manage
    AND v_order.workflow_status IN (
      'WORKSHOP_REVIEW',
      'WAITING_MATERIAL',
      'READINESS_CHECK',
      'READY_TO_START'
    );

  IF v_can_manage THEN
    SELECT COALESCE(
      jsonb_agg(
        public.wos_v1_workshop_worker_json(worker.id)
        ORDER BY worker.is_active DESC, worker.employee_name, worker.id
      ),
      '[]'::jsonb
    )
    INTO v_workers
    FROM public.wos_workshop_workers worker
    WHERE worker.organization_id = v_profile.org_id;
  END IF;

  IF v_can_manage THEN
    SELECT COALESCE(
      jsonb_agg(
        jsonb_build_object(
          'id', history.id,
          'orderVersion', history.order_version,
          'versionLabel', history.version_label,
          'previousPrimaryWorker',
            public.wos_v1_workshop_worker_json(history.previous_primary_worker_id),
          'newPrimaryWorker',
            public.wos_v1_workshop_worker_json(history.new_primary_worker_id),
          'previousAssistantWorkers',
            public.wos_v1_workshop_worker_array(history.previous_assistant_worker_ids),
          'newAssistantWorkers',
            public.wos_v1_workshop_worker_array(history.new_assistant_worker_ids),
          'actorProfileId', history.actor_profile_id,
          'actorProfile',
            public.wos_v1_workshop_profile_json(history.actor_profile_id),
          'changeReason', history.change_reason,
          'requestId', history.request_id,
          'createdAt', history.created_at
        )
        ORDER BY history.created_at DESC
      ),
      '[]'::jsonb
    )
    INTO v_history
    FROM (
      SELECT assignment_history.*
      FROM public.wos_production_assignment_history assignment_history
      WHERE assignment_history.organization_id = v_profile.org_id
        AND assignment_history.order_id = v_order.id
      ORDER BY assignment_history.created_at DESC
      LIMIT 50
    ) history;
  END IF;

  RETURN jsonb_build_object(
    'status', v_status,
    'order', jsonb_build_object(
      'id', v_order.id,
      'orderNumber', v_order.order_number,
      'productName', v_order.product_name,
      'workflowStatus', v_order.workflow_status,
      'orderVersion', v_order.version,
      'versionLabel', v_order.version_label,
      'currentBatchQuantity', v_order.current_batch_quantity
    ),
    'assignment', v_current,
    'staleAssignment', v_stale,
    'workers', v_workers,
    'history', v_history,
    'canEdit', v_can_edit,
    'canManageRoster', v_can_manage,
    'canStart', false,
    'productionStarted', false
  );
END;
$get_assignment$;

REVOKE ALL ON FUNCTION public.wos_v1_workshop_assignment_get(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_workshop_assignment_get(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_workshop_assignment_save(
  p_order_id uuid,
  p_expected_order_version integer,
  p_expected_version_label text,
  p_expected_assignment_revision integer,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_change_reason text,
  p_request_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $save_assignment$
DECLARE
  v_user_id uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_current public.wos_production_assignments%ROWTYPE;
  v_previous_primary uuid;
  v_previous_assistants uuid[] := ARRAY[]::uuid[];
  v_assistants uuid[];
  v_reason text := NULLIF(btrim(COALESCE(p_change_reason, '')), '');
  v_next_revision integer;
  v_assignment public.wos_production_assignments%ROWTYPE;
  v_result jsonb;
  v_replay jsonb;
  v_replay_fingerprint text;
  v_replay_actor uuid;
  v_replay_order uuid;
  v_fingerprint text;
  v_expected_workers integer;
  v_matching_workers integer;
  v_assignment_status text;
BEGIN
  IF v_user_id IS NULL OR p_request_id IS NULL OR p_order_id IS NULL THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_UNAUTHENTICATED' USING ERRCODE = '42501';
  END IF;
  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = v_user_id
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND OR v_profile.role NOT IN ('operator', 'admin', 'manager') THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_WRITE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_expected_order_version IS NULL
    OR p_expected_order_version < 1
    OR p_expected_version_label IS NULL
    OR p_expected_version_label !~ '^V[1-9][0-9]{0,20}$'
    OR p_expected_assignment_revision IS NULL
    OR p_expected_assignment_revision < 0
    OR (p_change_reason IS NOT NULL AND length(btrim(p_change_reason)) > 500)
  THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_SAVE_INPUT_INVALID' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(
      'wos-workshop-assignment-request:' || p_request_id::text,
      0
    )
  );

  v_assistants := ARRAY(
    SELECT DISTINCT assistant_id
    FROM unnest(COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[]))
      AS assistant(assistant_id)
    ORDER BY assistant_id
  );
  IF cardinality(v_assistants) <> cardinality(
      COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[])
    )
    OR cardinality(v_assistants) > 20
    OR p_primary_worker_id IS NULL
    OR p_primary_worker_id = ANY(v_assistants)
  THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_WORKER_SELECTION_INVALID' USING ERRCODE = '22023';
  END IF;
  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'orderId', p_order_id,
    'expectedOrderVersion', p_expected_order_version,
    'expectedVersionLabel', p_expected_version_label,
    'expectedAssignmentRevision', p_expected_assignment_revision,
    'primaryWorkerId', p_primary_worker_id,
    'assistantWorkerIds', to_jsonb(v_assistants),
    'changeReason', v_reason
  )::text, 'UTF8')), 'hex');

  SELECT
    assignment_history.result_json,
    assignment_history.request_fingerprint,
    assignment_history.actor_profile_id,
    assignment_history.order_id
  INTO v_replay, v_replay_fingerprint, v_replay_actor, v_replay_order
  FROM public.wos_production_assignment_history assignment_history
  WHERE assignment_history.organization_id = v_profile.org_id
    AND assignment_history.request_id = p_request_id;
  IF FOUND THEN
    IF v_replay_actor <> v_profile.id
      OR v_replay_order <> p_order_id
      OR v_replay_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'WOS_ASSIGNMENT_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = 'PT409';
    END IF;
    RETURN jsonb_set(v_replay, '{status}', '"REPLAYED"'::jsonb, true);
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-workshop-assignment:' || p_order_id::text, 0)
  );
  SELECT production_order.* INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_profile.org_id
  FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_ORDER_NOT_FOUND' USING ERRCODE = '42501';
  END IF;
  IF v_order.version <> p_expected_order_version
    OR v_order.version_label <> p_expected_version_label
  THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_ORDER_VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;
  IF v_order.workflow_status NOT IN (
    'WORKSHOP_REVIEW',
    'WAITING_MATERIAL',
    'READINESS_CHECK',
    'READY_TO_START'
  ) THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_STATE_NOT_EDITABLE' USING ERRCODE = '42501';
  END IF;

  v_expected_workers := cardinality(v_assistants) + 1;
  SELECT count(*) INTO v_matching_workers
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.is_active = true
    AND (
      worker.id = p_primary_worker_id
      OR worker.id = ANY(v_assistants)
    );
  IF v_matching_workers <> v_expected_workers THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_WORKER_NOT_ACTIVE_OR_CROSS_ORG'
      USING ERRCODE = '42501';
  END IF;

  PERFORM 1
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.id = ANY(ARRAY[p_primary_worker_id] || v_assistants)
  ORDER BY worker.id
  FOR SHARE;

  SELECT count(*) INTO v_matching_workers
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = v_profile.org_id
    AND worker.is_active = true
    AND (
      worker.id = p_primary_worker_id
      OR worker.id = ANY(v_assistants)
    );
  IF v_matching_workers <> v_expected_workers THEN
    RAISE EXCEPTION 'WOS_ASSIGNMENT_WORKER_DEACTIVATED_CONCURRENTLY'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT assignment.* INTO v_current
  FROM public.wos_production_assignments assignment
  WHERE assignment.organization_id = v_profile.org_id
    AND assignment.order_id = v_order.id
    AND assignment.status = 'ACTIVE'
  FOR UPDATE;
  IF FOUND THEN
    IF p_expected_assignment_revision <> v_current.assignment_revision THEN
      RAISE EXCEPTION 'WOS_ASSIGNMENT_REVISION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    v_previous_primary := v_current.primary_worker_id;
    v_previous_assistants := v_current.assistant_worker_ids;
    IF v_current.order_version = v_order.version
      AND v_current.version_label = v_order.version_label
      AND v_current.primary_worker_id = p_primary_worker_id
      AND v_current.assistant_worker_ids = v_assistants
    THEN
      RETURN jsonb_build_object(
        'status', 'UNCHANGED',
        'assignmentId', v_current.id,
        'orderId', v_order.id,
        'orderVersion', v_order.version,
        'versionLabel', v_order.version_label,
        'assignmentRevision', v_current.assignment_revision,
        'productionStarted', false,
        'canStart', false
      );
    END IF;
    v_next_revision := CASE
      WHEN v_current.order_version = v_order.version
        AND v_current.version_label = v_order.version_label
      THEN v_current.assignment_revision + 1
      ELSE 1
    END;
    IF v_reason IS NULL OR length(v_reason) < 5 THEN
      RAISE EXCEPTION 'WOS_ASSIGNMENT_CHANGE_REASON_REQUIRED' USING ERRCODE = '22023';
    END IF;
    UPDATE public.wos_production_assignments
    SET status = 'SUPERSEDED',
        updated_at = clock_timestamp()
    WHERE id = v_current.id;
  ELSE
    IF p_expected_assignment_revision <> 0 THEN
      RAISE EXCEPTION 'WOS_ASSIGNMENT_REVISION_CONFLICT' USING ERRCODE = 'PT409';
    END IF;
    v_next_revision := 1;
  END IF;

  INSERT INTO public.wos_production_assignments (
    organization_id, order_id, order_version, version_label,
    primary_worker_id, assistant_worker_ids, assignment_revision,
    status, assigned_by_profile_id, change_reason, request_id
  ) VALUES (
    v_profile.org_id, v_order.id, v_order.version, v_order.version_label,
    p_primary_worker_id, v_assistants, v_next_revision,
    'ACTIVE', v_profile.id, v_reason, p_request_id
  )
  RETURNING * INTO v_assignment;

  v_result := jsonb_build_object(
    'status', 'SAVED',
    'assignmentId', v_assignment.id,
    'orderId', v_order.id,
    'orderVersion', v_order.version,
    'versionLabel', v_order.version_label,
    'assignmentRevision', v_assignment.assignment_revision,
    'primaryWorkerId', v_assignment.primary_worker_id,
    'assistantWorkerIds', v_assignment.assistant_worker_ids,
    'productionStarted', false,
    'canStart', false
  );
  INSERT INTO public.wos_production_assignment_history (
    organization_id, order_id, assignment_id, order_version, version_label,
    previous_primary_worker_id, new_primary_worker_id,
    previous_assistant_worker_ids, new_assistant_worker_ids,
    actor_profile_id, change_reason, request_id, result_json
    , request_fingerprint
  ) VALUES (
    v_profile.org_id, v_order.id, v_assignment.id,
    v_order.version, v_order.version_label,
    v_previous_primary, p_primary_worker_id,
    v_previous_assistants, v_assistants,
    v_profile.id, v_reason, p_request_id, v_result, v_fingerprint
  );
  RETURN v_result;
END;
$save_assignment$;

REVOKE ALL ON FUNCTION public.wos_v1_workshop_assignment_save(
  uuid, integer, text, integer, uuid, uuid[], text, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_workshop_assignment_save(
  uuid, integer, text, integer, uuid, uuid[], text, uuid
) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
