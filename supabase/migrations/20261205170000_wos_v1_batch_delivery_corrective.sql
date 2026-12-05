-- WOS V1 batch delivery corrective migration.
--
-- Preserves the installed 20261205160000 migration and closes the parent-state,
-- close/correction serialization, execution-eligibility, role, resource and
-- material-recovery gaps found by the independent audit.

BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN (
    'wos_v1_batch_delivery_production_ci',
    'wos_v1_batch_delivery_upgrade_ci',
    'wos_v1_batch_delivery_corrective_ci'
  )
    AND current_setting(
      'wos_v1.batch_delivery_corrective_authorized',
      true
    ) IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass('public.wos_production_tasks') IS NULL
    OR to_regclass('public.wos_task_runs') IS NULL
    OR to_regclass('public.wos_task_schedule_resources') IS NULL
    OR to_regclass('public.wos_v1_batch_delivery_receipts') IS NULL
    OR to_regprocedure('public.wos_v1_task_start(uuid,uuid,uuid,timestamptz,text)')
      IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_BATCH_DELIVERY_CORRECTIVE_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

ALTER TABLE public.wos_production_tasks
  ADD COLUMN IF NOT EXISTS execution_sealed boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS execution_sealed_at timestamptz,
  ADD COLUMN IF NOT EXISTS execution_sealed_reason text;

ALTER TABLE public.wos_task_releases
  ADD COLUMN IF NOT EXISTS release_kind text NOT NULL DEFAULT 'INITIAL'
    CHECK (release_kind IN ('INITIAL', 'RECOVERY'));

ALTER TABLE public.wos_task_runs
  ADD COLUMN IF NOT EXISTS resume_release_id uuid
    REFERENCES public.wos_task_releases(id),
  ADD COLUMN IF NOT EXISTS resume_schedule_revision_id uuid
    REFERENCES public.wos_task_schedule_revisions(id),
  ADD COLUMN IF NOT EXISTS actual_workers_held boolean NOT NULL DEFAULT false;

UPDATE public.wos_task_runs
SET actual_workers_held = CASE WHEN status = 'RUNNING' THEN true ELSE false END
WHERE actual_workers_held = false;

UPDATE public.wos_production_tasks task
SET material_digest = public.wos_v1_task_material_digest(task.id),
    updated_at = clock_timestamp()
WHERE task.material_ready = true
  AND task.material_digest IS NOT NULL
  AND task.material_digest
    IS DISTINCT FROM public.wos_v1_task_material_digest(task.id);

CREATE TABLE IF NOT EXISTS public.wos_v1_batch_corrective_ledger (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  action_code text NOT NULL,
  order_id uuid REFERENCES public.wos_production_orders(id),
  task_id uuid REFERENCES public.wos_production_tasks(id),
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE public.wos_v1_batch_corrective_ledger ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.wos_v1_batch_corrective_ledger
  FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS public.wos_v1_batch_recovery_exceptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  issue_code text NOT NULL,
  order_id uuid NOT NULL REFERENCES public.wos_production_orders(id),
  task_id uuid REFERENCES public.wos_production_tasks(id),
  run_id uuid REFERENCES public.wos_task_runs(id),
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  detected_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  resolved_at timestamptz,
  resolution_note text
);

ALTER TABLE public.wos_v1_batch_recovery_exceptions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.wos_v1_batch_recovery_exceptions
  FROM PUBLIC, anon, authenticated;

WITH sealed AS (
  UPDATE public.wos_production_tasks task
  SET execution_sealed = true,
      execution_sealed_at = clock_timestamp(),
      execution_sealed_reason =
        'PARENT_ORDER_' || production_order.workflow_status,
      updated_at = clock_timestamp()
  FROM public.wos_production_orders production_order
  WHERE production_order.id = task.order_id
    AND production_order.organization_id = task.organization_id
    AND production_order.workflow_status IN ('CLOSED', 'CANCELLED')
    AND task.execution_sealed = false
  RETURNING task.id, task.order_id, task.status, task.material_revision,
    task.schedule_revision
)
INSERT INTO public.wos_v1_batch_corrective_ledger (
  action_code,
  order_id,
  task_id,
  details
)
SELECT
  'SEAL_TERMINAL_PARENT_TASK',
  sealed.order_id,
  sealed.id,
  jsonb_build_object(
    'preservedTaskStatus', sealed.status,
    'materialRevision', sealed.material_revision,
    'scheduleRevision', sealed.schedule_revision
  )
FROM sealed;

INSERT INTO public.wos_v1_batch_recovery_exceptions (
  issue_code,
  order_id,
  task_id,
  run_id,
  details
)
SELECT
  'TERMINAL_PARENT_OPEN_RUN_PRESERVED',
  run.order_id,
  run.task_id,
  run.id,
  jsonb_build_object(
    'runStatus', run.status,
    'machineHeld', run.machine_held,
    'startedAt', run.started_at
  )
FROM public.wos_task_runs run
JOIN public.wos_production_orders production_order
  ON production_order.id = run.order_id
WHERE production_order.workflow_status IN ('CLOSED', 'CANCELLED')
  AND run.ended_at IS NULL
  AND NOT EXISTS (
    SELECT 1
    FROM public.wos_v1_batch_recovery_exceptions existing
    WHERE existing.issue_code = 'TERMINAL_PARENT_OPEN_RUN_PRESERVED'
      AND existing.run_id = run.id
  );

CREATE OR REPLACE FUNCTION public.wos_v1_batch_resource_key(
  p_organization_id uuid,
  p_resource_type text,
  p_resource_id uuid
) RETURNS text
LANGUAGE sql
IMMUTABLE
SECURITY DEFINER
SET search_path = ''
AS $resource_key$
  SELECT format(
    'wos-v1-schedule-resource:%s:%s:%s',
    p_organization_id,
    p_resource_type,
    p_resource_id
  )
$resource_key$;

REVOKE ALL ON FUNCTION public.wos_v1_batch_resource_key(uuid,text,uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_batch_lock_resources(
  p_organization_id uuid,
  p_machine_id uuid,
  p_worker_ids uuid[],
  p_require_active boolean DEFAULT true
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $lock_resources$
DECLARE
  v_worker_ids uuid[];
  v_worker_count integer;
  v_key text;
BEGIN
  SELECT COALESCE(array_agg(DISTINCT worker_id ORDER BY worker_id), ARRAY[]::uuid[])
  INTO v_worker_ids
  FROM unnest(COALESCE(p_worker_ids, ARRAY[]::uuid[])) worker(worker_id);

  IF p_machine_id IS NOT NULL THEN
    PERFORM 1
    FROM public.wos_production_machines machine
    WHERE machine.id = p_machine_id
      AND machine.organization_id = p_organization_id
      AND (p_require_active = false OR machine.is_active = true)
    FOR SHARE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'WOS_TASK_MACHINE_NOT_ACTIVE_OR_CROSS_ORG'
        USING ERRCODE = 'PT409';
    END IF;
  END IF;

  IF cardinality(v_worker_ids) > 0 THEN
    PERFORM 1
    FROM public.wos_workshop_workers worker
    WHERE worker.id = ANY(v_worker_ids)
      AND worker.organization_id = p_organization_id
      AND (p_require_active = false OR worker.is_active = true)
    ORDER BY worker.id
    FOR SHARE;
    GET DIAGNOSTICS v_worker_count = ROW_COUNT;
    IF v_worker_count <> cardinality(v_worker_ids) THEN
      RAISE EXCEPTION 'WOS_TASK_WORKER_NOT_ACTIVE_OR_CROSS_ORG'
        USING ERRCODE = 'PT409';
    END IF;
  END IF;

  FOR v_key IN
    SELECT DISTINCT key
    FROM (
      SELECT CASE
        WHEN p_machine_id IS NULL THEN NULL
        ELSE public.wos_v1_batch_resource_key(
          p_organization_id,
          'MACHINE',
          p_machine_id
        )
      END AS key
      UNION ALL
      SELECT public.wos_v1_batch_resource_key(
        p_organization_id,
        'WORKER',
        worker_id
      )
      FROM unnest(v_worker_ids) worker(worker_id)
    ) keys
    WHERE key IS NOT NULL
    ORDER BY key
  LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended(v_key, 0));
  END LOOP;
END;
$lock_resources$;

REVOKE ALL ON FUNCTION public.wos_v1_batch_lock_resources(
  uuid, uuid, uuid[], boolean
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_batch_order_for_update(
  p_order_id uuid,
  p_roles text[],
  p_allowed_statuses text[]
) RETURNS public.wos_production_orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $order_lock$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(p_roles);
  IF v_actor.id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_ORDER_FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-v1-schedule-order:' || p_order_id::text, 0)
  );
  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND
    OR v_order.workflow_status <> ALL(p_allowed_statuses)
  THEN
    RAISE EXCEPTION 'WOS_TASK_ORDER_NOT_WRITABLE'
      USING ERRCODE = 'PT409';
  END IF;
  RETURN v_order;
END;
$order_lock$;

REVOKE ALL ON FUNCTION public.wos_v1_batch_order_for_update(
  uuid, text[], text[]
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_batch_request_replay(
  p_request_id uuid
) RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $request_replay$
BEGIN
  IF p_request_id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_REQUEST_ID_REQUIRED'
      USING ERRCODE = '22023';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-v1-batch-request:' || p_request_id::text, 0)
  );
  RETURN EXISTS (
    SELECT 1
    FROM public.wos_v1_batch_delivery_receipts receipt
    WHERE receipt.request_id = p_request_id
  );
END;
$request_replay$;

REVOKE ALL ON FUNCTION public.wos_v1_batch_request_replay(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_batch_prepare_task_mutation(
  p_request_id uuid,
  p_task_id uuid,
  p_roles text[],
  p_allowed_order_statuses text[]
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $prepare_task$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_order_id uuid;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(p_roles);
  IF v_actor.id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  IF public.wos_v1_batch_request_replay(p_request_id) THEN
    RETURN jsonb_build_object('replay', true);
  END IF;

  SELECT task.order_id INTO v_order_id
  FROM public.wos_production_tasks task
  WHERE task.id = p_task_id
    AND task.organization_id = v_actor.org_id;
  IF v_order_id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_NOT_FOUND' USING ERRCODE = 'PT409';
  END IF;

  v_order := public.wos_v1_batch_order_for_update(
    v_order_id,
    p_roles,
    p_allowed_order_statuses
  );
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || p_task_id::text, 0)
  );
  SELECT * INTO v_task
  FROM public.wos_production_tasks task
  WHERE task.id = p_task_id
    AND task.organization_id = v_actor.org_id
    AND task.order_id = v_order.id
  FOR UPDATE;
  IF NOT FOUND OR v_task.execution_sealed THEN
    RAISE EXCEPTION 'WOS_TASK_EXECUTION_SEALED_OR_MISSING'
      USING ERRCODE = 'PT409';
  END IF;

  RETURN jsonb_build_object(
    'replay', false,
    'orderId', v_order.id,
    'taskId', v_task.id
  );
END;
$prepare_task$;

REVOKE ALL ON FUNCTION public.wos_v1_batch_prepare_task_mutation(
  uuid, uuid, text[], text[]
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_batch_prepare_order_mutation(
  p_request_id uuid,
  p_order_id uuid,
  p_roles text[],
  p_allowed_order_statuses text[]
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $prepare_order$
DECLARE
  v_order public.wos_production_orders%ROWTYPE;
BEGIN
  IF public.wos_v1_batch_request_replay(p_request_id) THEN
    RETURN jsonb_build_object('replay', true);
  END IF;
  v_order := public.wos_v1_batch_order_for_update(
    p_order_id,
    p_roles,
    p_allowed_order_statuses
  );
  RETURN jsonb_build_object(
    'replay', false,
    'orderId', v_order.id
  );
END;
$prepare_order$;

REVOKE ALL ON FUNCTION public.wos_v1_batch_prepare_order_mutation(
  uuid, uuid, text[], text[]
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_batch_resource_in_use(
  p_organization_id uuid,
  p_resource_type text,
  p_resource_id uuid
) RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $resource_in_use$
  SELECT
    EXISTS (
      SELECT 1
      FROM public.wos_production_schedule_resources resource
      WHERE resource.organization_id = p_organization_id
        AND resource.resource_type = p_resource_type
        AND resource.resource_id = p_resource_id
        AND resource.status = 'ACTIVE'
    )
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_schedule_resources resource
      WHERE resource.organization_id = p_organization_id
        AND resource.resource_type = p_resource_type
        AND resource.resource_id = p_resource_id
        AND resource.status = 'ACTIVE'
    )
    OR EXISTS (
      SELECT 1
      FROM public.wos_task_runs run
      WHERE run.organization_id = p_organization_id
        AND run.ended_at IS NULL
        AND (
          (
            p_resource_type = 'MACHINE'
            AND run.machine_id = p_resource_id
            AND run.machine_held = true
          )
          OR (
            p_resource_type = 'WORKER'
            AND run.actual_workers_held = true
            AND (
              run.primary_worker_id = p_resource_id
              OR p_resource_id = ANY(run.assistant_worker_ids)
            )
          )
        )
    )
$resource_in_use$;

REVOKE ALL ON FUNCTION public.wos_v1_batch_resource_in_use(uuid,text,uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_batch_resource_update_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $resource_update_guard$
DECLARE
  v_organization_id uuid;
  v_resource_type text;
  v_resource_id uuid;
  v_requires_guard boolean := false;
BEGIN
  IF TG_TABLE_NAME = 'wos_production_machines' THEN
    v_organization_id := NEW.organization_id;
    v_resource_type := 'MACHINE';
    v_resource_id := NEW.id;
    v_requires_guard := OLD.is_active IS DISTINCT FROM NEW.is_active
      OR OLD.configuration_revision IS DISTINCT FROM NEW.configuration_revision
      OR OLD.capacity_per_hour IS DISTINCT FROM NEW.capacity_per_hour;
  ELSIF TG_TABLE_NAME = 'wos_workshop_workers' THEN
    v_organization_id := NEW.organization_id;
    v_resource_type := 'WORKER';
    v_resource_id := NEW.id;
    v_requires_guard := OLD.is_active IS DISTINCT FROM NEW.is_active
      OR OLD.worker_role IS DISTINCT FROM NEW.worker_role;
  END IF;

  IF v_requires_guard THEN
    PERFORM pg_advisory_xact_lock(
      hashtextextended(
        public.wos_v1_batch_resource_key(
          v_organization_id,
          v_resource_type,
          v_resource_id
        ),
        0
      )
    );
    IF public.wos_v1_batch_resource_in_use(
      v_organization_id,
      v_resource_type,
      v_resource_id
    ) THEN
      RAISE EXCEPTION 'WOS_RESOURCE_IN_ACTIVE_USE'
        USING ERRCODE = 'PT409';
    END IF;
  END IF;
  RETURN NEW;
END;
$resource_update_guard$;

DROP TRIGGER IF EXISTS wos_batch_machine_resource_guard
  ON public.wos_production_machines;
CREATE TRIGGER wos_batch_machine_resource_guard
  BEFORE UPDATE ON public.wos_production_machines
  FOR EACH ROW EXECUTE FUNCTION public.wos_v1_batch_resource_update_guard();

DROP TRIGGER IF EXISTS wos_batch_worker_resource_guard
  ON public.wos_workshop_workers;
CREATE TRIGGER wos_batch_worker_resource_guard
  BEFORE UPDATE ON public.wos_workshop_workers
  FOR EACH ROW EXECUTE FUNCTION public.wos_v1_batch_resource_update_guard();

CREATE OR REPLACE FUNCTION public.wos_v1_batch_machine_window_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $machine_window_guard$
DECLARE
  v_row jsonb;
  v_machine_id uuid;
  v_organization_id uuid;
BEGIN
  v_row := CASE WHEN TG_OP = 'DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;
  v_machine_id := (v_row ->> 'machine_id')::uuid;
  SELECT machine.organization_id INTO v_organization_id
  FROM public.wos_production_machines machine
  WHERE machine.id = v_machine_id;
  IF v_organization_id IS NULL THEN
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended(
      public.wos_v1_batch_resource_key(
        v_organization_id,
        'MACHINE',
        v_machine_id
      ),
      0
    )
  );
  IF public.wos_v1_batch_resource_in_use(
    v_organization_id,
    'MACHINE',
    v_machine_id
  ) THEN
    RAISE EXCEPTION 'WOS_MACHINE_CONFIGURATION_IN_ACTIVE_USE'
      USING ERRCODE = 'PT409';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$machine_window_guard$;

DROP TRIGGER IF EXISTS wos_batch_machine_window_resource_guard
  ON public.wos_production_machine_windows;
CREATE TRIGGER wos_batch_machine_window_resource_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.wos_production_machine_windows
  FOR EACH ROW EXECUTE FUNCTION public.wos_v1_batch_machine_window_guard();

CREATE OR REPLACE FUNCTION public.wos_v1_batch_terminal_transition_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $terminal_transition_guard$
BEGIN
  IF OLD.workflow_status IN ('CLOSED', 'CANCELLED')
    AND NEW.workflow_status IS DISTINCT FROM OLD.workflow_status
  THEN
    RAISE EXCEPTION 'WOS_TERMINAL_ORDER_REOPEN_FORBIDDEN'
      USING ERRCODE = 'PT409';
  END IF;

  IF NEW.workflow_status IN ('CLOSED', 'CANCELLED')
    AND OLD.workflow_status NOT IN ('CLOSED', 'CANCELLED')
  THEN
    IF EXISTS (
      SELECT 1
      FROM public.wos_task_runs run
      WHERE run.order_id = NEW.id
        AND run.ended_at IS NULL
    ) OR EXISTS (
      SELECT 1
      FROM public.wos_task_insertions insertion
      WHERE insertion.order_id = NEW.id
        AND insertion.status IN ('SCHEDULED', 'ACTIVE')
    ) THEN
      RAISE EXCEPTION 'WOS_ORDER_TERMINAL_ACTIVE_EXECUTION_PRESENT'
        USING ERRCODE = 'PT409';
    END IF;
  END IF;

  IF NEW.workflow_status = 'CANCELLED'
    AND OLD.workflow_status NOT IN ('CLOSED', 'CANCELLED')
    AND (
      EXISTS (
        SELECT 1
        FROM public.wos_task_material_allocations allocation
        JOIN public.wos_production_tasks task ON task.id = allocation.task_id
        WHERE task.order_id = NEW.id
      )
      OR EXISTS (
        SELECT 1
        FROM public.wos_task_schedule_revisions schedule
        WHERE schedule.order_id = NEW.id
      )
      OR EXISTS (
        SELECT 1
        FROM public.wos_task_production_reports report
        WHERE report.order_id = NEW.id
      )
      OR EXISTS (
        SELECT 1
        FROM public.wos_task_shipments shipment
        WHERE shipment.order_id = NEW.id
      )
    )
  THEN
    RAISE EXCEPTION 'WOS_ORDER_CANCEL_HAS_EXECUTION_FACTS'
      USING ERRCODE = 'PT409';
  END IF;

  IF NEW.workflow_status = 'CLOSED'
    AND OLD.workflow_status NOT IN ('CLOSED', 'CANCELLED')
  THEN
    IF EXISTS (
      SELECT 1
      FROM public.wos_production_tasks task
      WHERE task.order_id = NEW.id
        AND task.status NOT IN ('COMPLETED', 'SHORT_CLOSED', 'CANCELLED')
    ) OR EXISTS (
      SELECT 1
      FROM public.wos_production_order_batches batch
      WHERE batch.order_id = NEW.id
        AND batch.version_label = NEW.version_label
        AND batch.batch_quantity > COALESCE((
          SELECT sum(
            item.quantity - COALESCE((
              SELECT sum(correction.quantity)
              FROM public.wos_task_shipment_corrections correction
              WHERE correction.shipment_item_id = item.id
            ), 0)
          )
          FROM public.wos_task_shipment_items item
          WHERE item.delivery_batch_id = batch.id
        ), 0)
    ) THEN
      RAISE EXCEPTION 'WOS_ORDER_CLOSE_WITH_UNFINISHED_OBLIGATIONS'
        USING ERRCODE = 'PT409';
    END IF;
  END IF;

  IF NEW.workflow_status IN ('CLOSED', 'CANCELLED')
    AND OLD.workflow_status NOT IN ('CLOSED', 'CANCELLED')
  THEN
    WITH sealed AS (
      UPDATE public.wos_production_tasks task
      SET execution_sealed = true,
          execution_sealed_at = clock_timestamp(),
          execution_sealed_reason =
            'PARENT_ORDER_' || NEW.workflow_status,
          updated_at = clock_timestamp()
      WHERE task.order_id = NEW.id
        AND task.organization_id = NEW.organization_id
        AND task.execution_sealed = false
      RETURNING task.id, task.order_id, task.status
    )
    INSERT INTO public.wos_v1_batch_corrective_ledger (
      action_code,
      order_id,
      task_id,
      details
    )
    SELECT
      'SEAL_TASK_ON_TERMINAL_TRANSITION',
      sealed.order_id,
      sealed.id,
      jsonb_build_object('preservedTaskStatus', sealed.status)
    FROM sealed;
  END IF;
  RETURN NEW;
END;
$terminal_transition_guard$;

DROP TRIGGER IF EXISTS wos_batch_terminal_transition_guard
  ON public.wos_production_orders;
CREATE TRIGGER wos_batch_terminal_transition_guard
  BEFORE UPDATE OF workflow_status ON public.wos_production_orders
  FOR EACH ROW EXECUTE FUNCTION public.wos_v1_batch_terminal_transition_guard();

CREATE OR REPLACE FUNCTION public.wos_v1_batch_terminal_child_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $terminal_child_guard$
DECLARE
  v_row jsonb;
  v_order_id uuid;
  v_task_id uuid;
  v_workflow_status text;
  v_execution_sealed boolean := false;
BEGIN
  v_row := CASE WHEN TG_OP = 'DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;

  IF v_row ? 'order_id' AND NULLIF(v_row ->> 'order_id', '') IS NOT NULL THEN
    v_order_id := (v_row ->> 'order_id')::uuid;
  ELSIF v_row ? 'task_id' AND NULLIF(v_row ->> 'task_id', '') IS NOT NULL THEN
    v_task_id := (v_row ->> 'task_id')::uuid;
  ELSIF TG_TABLE_NAME = 'wos_task_schedule_segments' THEN
    SELECT schedule.task_id, schedule.order_id
    INTO v_task_id, v_order_id
    FROM public.wos_task_schedule_revisions schedule
    WHERE schedule.id = (v_row ->> 'schedule_revision_id')::uuid;
  ELSIF TG_TABLE_NAME = 'wos_task_shipment_items' THEN
    SELECT shipment.order_id
    INTO v_order_id
    FROM public.wos_task_shipments shipment
    WHERE shipment.id = (v_row ->> 'shipment_id')::uuid;
  ELSIF TG_TABLE_NAME = 'wos_task_shipment_corrections' THEN
    SELECT shipment.order_id
    INTO v_order_id
    FROM public.wos_task_shipment_items item
    JOIN public.wos_task_shipments shipment ON shipment.id = item.shipment_id
    WHERE item.id = (v_row ->> 'shipment_item_id')::uuid;
  ELSIF v_row ? 'allocation_id'
    AND NULLIF(v_row ->> 'allocation_id', '') IS NOT NULL
  THEN
    SELECT allocation.task_id
    INTO v_task_id
    FROM public.wos_task_material_allocations allocation
    WHERE allocation.id = (v_row ->> 'allocation_id')::uuid;
  END IF;

  IF v_order_id IS NULL AND v_task_id IS NOT NULL THEN
    SELECT task.order_id, task.execution_sealed
    INTO v_order_id, v_execution_sealed
    FROM public.wos_production_tasks task
    WHERE task.id = v_task_id;
  END IF;
  IF v_order_id IS NULL THEN
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
  END IF;
  SELECT production_order.workflow_status
  INTO v_workflow_status
  FROM public.wos_production_orders production_order
  WHERE production_order.id = v_order_id;
  IF v_workflow_status IN ('CLOSED', 'CANCELLED') OR v_execution_sealed THEN
    RAISE EXCEPTION 'WOS_TERMINAL_ORDER_CHILD_WRITE_FORBIDDEN'
      USING ERRCODE = 'PT409';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$terminal_child_guard$;

DO $child_triggers$
DECLARE
  v_table text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'wos_production_tasks',
    'wos_task_delivery_links',
    'wos_task_material_requirements',
    'wos_task_material_arrivals',
    'wos_task_material_allocations',
    'wos_task_material_events',
    'wos_task_schedule_revisions',
    'wos_task_schedule_segments',
    'wos_task_schedule_resources',
    'wos_task_schedule_bindings',
    'wos_task_releases',
    'wos_task_runs',
    'wos_task_production_reports',
    'wos_task_short_closures',
    'wos_task_good_allocations',
    'wos_task_shipments',
    'wos_task_shipment_items',
    'wos_task_shipment_corrections',
    'wos_task_insertions',
    'wos_task_order_closures'
  ]::text[]
  LOOP
    EXECUTE format(
      'DROP TRIGGER IF EXISTS wos_batch_terminal_child_guard ON public.%I',
      v_table
    );
    EXECUTE format(
      'CREATE TRIGGER wos_batch_terminal_child_guard '
      || 'BEFORE INSERT OR UPDATE OR DELETE ON public.%I '
      || 'FOR EACH ROW EXECUTE FUNCTION public.wos_v1_batch_terminal_child_guard()',
      v_table
    );
  END LOOP;
END;
$child_triggers$;

CREATE OR REPLACE FUNCTION public.wos_v1_batch_allocate_run_number()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $run_number$
BEGIN
  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-task:' || NEW.task_id::text, 0)
  );
  SELECT COALESCE(max(run.run_number), 0) + 1
  INTO NEW.run_number
  FROM public.wos_task_runs run
  WHERE run.task_id = NEW.task_id;
  RETURN NEW;
END;
$run_number$;

DROP TRIGGER IF EXISTS wos_batch_allocate_run_number
  ON public.wos_task_runs;
CREATE TRIGGER wos_batch_allocate_run_number
  BEFORE INSERT ON public.wos_task_runs
  FOR EACH ROW EXECUTE FUNCTION public.wos_v1_batch_allocate_run_number();

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_plan_conflicts(
  p_organization_id uuid,
  p_order_id uuid,
  p_machine_id uuid,
  p_worker_ids uuid[],
  p_plan jsonb
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $plan_conflicts$
  WITH candidate AS (
    SELECT
      (segment.value ->> 'sequence')::integer AS sequence_no,
      (segment.value ->> 'scheduledStart')::timestamptz AS scheduled_start,
      (segment.value ->> 'scheduledEnd')::timestamptz AS scheduled_end
    FROM jsonb_array_elements(p_plan -> 'segments') segment
  ),
  conflicts AS (
    SELECT
      candidate.sequence_no,
      candidate.scheduled_start,
      candidate.scheduled_end,
      resource.resource_type,
      resource.resource_id,
      CASE resource.resource_type
        WHEN 'MACHINE' THEN COALESCE(machine.machine_name, resource.resource_id::text)
        ELSE COALESCE(worker.employee_name, resource.resource_id::text)
      END AS resource_label,
      other_order.order_number,
      NULL::integer AS revision
    FROM candidate
    JOIN public.wos_production_schedule_resources resource
      ON resource.organization_id = p_organization_id
      AND resource.status = 'ACTIVE'
      AND resource.order_id <> p_order_id
      AND resource.active_from < candidate.scheduled_end
      AND resource.active_to > candidate.scheduled_start
      AND (
        (resource.resource_type = 'MACHINE' AND resource.resource_id = p_machine_id)
        OR (
          resource.resource_type = 'WORKER'
          AND resource.resource_id = ANY(p_worker_ids)
        )
      )
    JOIN public.wos_production_schedule_revisions old_revision
      ON old_revision.id = resource.schedule_revision_id
    JOIN public.wos_production_orders other_order
      ON other_order.id = resource.order_id
    LEFT JOIN public.wos_production_machines machine
      ON resource.resource_type = 'MACHINE'
      AND machine.id = resource.resource_id
    LEFT JOIN public.wos_workshop_workers worker
      ON resource.resource_type = 'WORKER'
      AND worker.id = resource.resource_id

    UNION ALL

    SELECT
      candidate.sequence_no,
      candidate.scheduled_start,
      candidate.scheduled_end,
      resource.resource_type,
      resource.resource_id,
      CASE resource.resource_type
        WHEN 'MACHINE' THEN COALESCE(machine.machine_name, resource.resource_id::text)
        ELSE COALESCE(worker.employee_name, resource.resource_id::text)
      END,
      other_order.order_number,
      task_schedule.revision
    FROM candidate
    JOIN public.wos_task_schedule_resources resource
      ON resource.organization_id = p_organization_id
      AND resource.status = 'ACTIVE'
      AND resource.active_from < candidate.scheduled_end
      AND resource.active_to > candidate.scheduled_start
      AND (
        (resource.resource_type = 'MACHINE' AND resource.resource_id = p_machine_id)
        OR (
          resource.resource_type = 'WORKER'
          AND resource.resource_id = ANY(p_worker_ids)
        )
      )
    JOIN public.wos_task_schedule_revisions task_schedule
      ON task_schedule.id = resource.schedule_revision_id
    JOIN public.wos_production_tasks task
      ON task.id = resource.task_id
    JOIN public.wos_production_orders other_order
      ON other_order.id = task.order_id
    LEFT JOIN public.wos_production_machines machine
      ON resource.resource_type = 'MACHINE'
      AND machine.id = resource.resource_id
    LEFT JOIN public.wos_workshop_workers worker
      ON resource.resource_type = 'WORKER'
      AND worker.id = resource.resource_id

    UNION ALL

    SELECT
      candidate.sequence_no,
      candidate.scheduled_start,
      candidate.scheduled_end,
      'MACHINE'::text,
      run.machine_id,
      COALESCE(machine.machine_name, run.machine_id::text),
      other_order.order_number,
      0
    FROM candidate
    JOIN public.wos_task_runs run
      ON run.organization_id = p_organization_id
      AND run.ended_at IS NULL
      AND run.status = 'RUNNING'
      AND run.machine_held = true
      AND run.machine_id = p_machine_id
      AND run.started_at < candidate.scheduled_end
    JOIN public.wos_production_orders other_order
      ON other_order.id = run.order_id
    LEFT JOIN public.wos_production_machines machine
      ON machine.id = run.machine_id

    UNION ALL

    SELECT
      candidate.sequence_no,
      candidate.scheduled_start,
      candidate.scheduled_end,
      'WORKER'::text,
      actual.worker_id,
      COALESCE(worker.employee_name, actual.worker_id::text),
      other_order.order_number,
      0
    FROM candidate
    JOIN public.wos_task_runs run
      ON run.organization_id = p_organization_id
      AND run.ended_at IS NULL
      AND run.status = 'RUNNING'
      AND run.actual_workers_held = true
      AND run.started_at < candidate.scheduled_end
    CROSS JOIN LATERAL unnest(
      ARRAY[run.primary_worker_id] || run.assistant_worker_ids
    ) actual(worker_id)
    JOIN public.wos_production_orders other_order
      ON other_order.id = run.order_id
    LEFT JOIN public.wos_workshop_workers worker
      ON worker.id = actual.worker_id
    WHERE actual.worker_id = ANY(p_worker_ids)
  )
  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'sequence', conflict.sequence_no,
      'scheduledStart', conflict.scheduled_start,
      'scheduledEnd', conflict.scheduled_end,
      'resourceType', conflict.resource_type,
      'resourceId', conflict.resource_id,
      'resourceLabel', conflict.resource_label,
      'conflictingOrderNumber', conflict.order_number,
      'conflictingRevision', conflict.revision
    )
    ORDER BY
      conflict.sequence_no,
      conflict.scheduled_start,
      conflict.resource_type,
      conflict.resource_label,
      conflict.order_number
  ), '[]'::jsonb)
  FROM conflicts conflict
$plan_conflicts$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_plan_conflicts(
  uuid, uuid, uuid, uuid[], jsonb
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_schedule_conflicts(
  p_organization_id uuid,
  p_task_id uuid,
  p_machine_id uuid,
  p_worker_ids uuid[],
  p_plan jsonb,
  p_exclude_task_schedule_revision uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $task_conflicts$
  WITH candidate AS (
    SELECT
      (segment.value ->> 'sequence')::integer AS sequence_no,
      (segment.value ->> 'scheduledStart')::timestamptz AS scheduled_start,
      (segment.value ->> 'scheduledEnd')::timestamptz AS scheduled_end
    FROM jsonb_array_elements(p_plan -> 'segments') segment
  ),
  conflicts AS (
    SELECT
      candidate.sequence_no,
      candidate.scheduled_start,
      candidate.scheduled_end,
      resource.resource_type,
      resource.resource_id,
      resource.task_id AS conflicting_task_id,
      resource.schedule_revision_id
    FROM candidate
    JOIN public.wos_task_schedule_resources resource
      ON resource.organization_id = p_organization_id
      AND resource.status = 'ACTIVE'
      AND resource.task_id <> p_task_id
      AND (
        p_exclude_task_schedule_revision IS NULL
        OR resource.schedule_revision_id <> p_exclude_task_schedule_revision
      )
      AND resource.active_from < candidate.scheduled_end
      AND resource.active_to > candidate.scheduled_start
      AND (
        (resource.resource_type = 'MACHINE' AND resource.resource_id = p_machine_id)
        OR (
          resource.resource_type = 'WORKER'
          AND resource.resource_id = ANY(p_worker_ids)
        )
      )

    UNION ALL

    SELECT
      candidate.sequence_no,
      candidate.scheduled_start,
      candidate.scheduled_end,
      resource.resource_type,
      resource.resource_id,
      NULL::uuid AS conflicting_task_id,
      resource.schedule_revision_id
    FROM candidate
    JOIN public.wos_production_schedule_resources resource
      ON resource.organization_id = p_organization_id
      AND resource.status = 'ACTIVE'
      AND resource.active_from < candidate.scheduled_end
      AND resource.active_to > candidate.scheduled_start
      AND (
        (resource.resource_type = 'MACHINE' AND resource.resource_id = p_machine_id)
        OR (
          resource.resource_type = 'WORKER'
          AND resource.resource_id = ANY(p_worker_ids)
        )
      )
    JOIN public.wos_production_schedule_revisions old_revision
      ON old_revision.id = resource.schedule_revision_id

    UNION ALL

    SELECT
      candidate.sequence_no,
      candidate.scheduled_start,
      candidate.scheduled_end,
      'MACHINE'::text,
      run.machine_id,
      run.task_id,
      run.schedule_revision_id
    FROM candidate
    JOIN public.wos_task_runs run
      ON run.organization_id = p_organization_id
      AND run.ended_at IS NULL
      AND run.status = 'RUNNING'
      AND run.machine_held = true
      AND run.task_id <> p_task_id
      AND run.machine_id = p_machine_id
      AND run.started_at < candidate.scheduled_end

    UNION ALL

    SELECT
      candidate.sequence_no,
      candidate.scheduled_start,
      candidate.scheduled_end,
      'WORKER'::text,
      actual.worker_id,
      run.task_id,
      run.schedule_revision_id
    FROM candidate
    JOIN public.wos_task_runs run
      ON run.organization_id = p_organization_id
      AND run.ended_at IS NULL
      AND run.status = 'RUNNING'
      AND run.actual_workers_held = true
      AND run.task_id <> p_task_id
      AND run.started_at < candidate.scheduled_end
    CROSS JOIN LATERAL unnest(
      ARRAY[run.primary_worker_id] || run.assistant_worker_ids
    ) actual(worker_id)
    WHERE actual.worker_id = ANY(p_worker_ids)
  )
  SELECT COALESCE(jsonb_agg(to_jsonb(conflict) ORDER BY
    conflict.scheduled_start,
    conflict.resource_type,
    conflict.resource_id
  ), '[]'::jsonb)
  FROM conflicts conflict
$task_conflicts$;

REVOKE ALL ON FUNCTION public.wos_v1_task_schedule_conflicts(
  uuid, uuid, uuid, uuid[], jsonb, uuid
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_execution_eligibility(
  p_task_id uuid,
  p_release_id uuid DEFAULT NULL,
  p_run_id uuid DEFAULT NULL,
  p_insertion_id uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $execution_eligibility$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_order public.wos_production_orders%ROWTYPE;
  v_insertion public.wos_task_insertions%ROWTYPE;
  v_run public.wos_task_runs%ROWTYPE;
  v_root_run public.wos_task_runs%ROWTYPE;
  v_release public.wos_task_releases%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
  v_machine public.wos_production_machines%ROWTYPE;
  v_release_id uuid := p_release_id;
  v_workers uuid[];
  v_allowed_run_ids uuid[] := ARRAY[]::uuid[];
  v_material_ok boolean;
  v_resources_ok boolean;
  v_conflicts jsonb;
BEGIN
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['admin', 'manager', 'sales', 'operator']
  );
  IF v_actor.id IS NULL THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'EXECUTION_FORBIDDEN');
  END IF;

  SELECT * INTO v_task
  FROM public.wos_production_tasks task
  WHERE task.id = p_task_id
    AND task.organization_id = v_actor.org_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'TASK_NOT_FOUND');
  END IF;
  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = v_task.order_id
    AND production_order.organization_id = v_actor.org_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'ORDER_NOT_FOUND');
  END IF;
  IF v_order.workflow_status IN ('CLOSED', 'CANCELLED')
    OR v_task.execution_sealed
  THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'ORDER_TERMINAL');
  END IF;
  IF v_task.material_ready IS DISTINCT FROM true
    OR v_task.material_digest IS NULL
    OR v_task.spec_digest IS NULL
  THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'MATERIAL_NOT_READY');
  END IF;
  IF v_task.spec_digest IS DISTINCT FROM public.wos_v1_task_spec_digest(p_task_id)
  THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'SPEC_DIGEST_STALE');
  END IF;
  IF v_task.material_digest
    IS DISTINCT FROM public.wos_v1_task_material_digest(p_task_id)
  THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'MATERIAL_DIGEST_STALE');
  END IF;
  SELECT NOT EXISTS (
    SELECT 1
    FROM public.wos_task_material_requirements requirement
    WHERE requirement.task_id = p_task_id
      AND COALESCE((
        SELECT sum(
          allocation.allocated_quantity - allocation.returned_quantity
        )
        FROM public.wos_task_material_allocations allocation
        WHERE allocation.task_id = p_task_id
          AND allocation.resource_type = requirement.resource_type
          AND allocation.unit = requirement.unit
      ), 0) < requirement.required_quantity
  )
  INTO v_material_ok;
  IF v_material_ok IS DISTINCT FROM true THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'MATERIAL_COVERAGE_SHORT');
  END IF;

  IF p_insertion_id IS NOT NULL THEN
    SELECT * INTO v_insertion
    FROM public.wos_task_insertions insertion
    WHERE insertion.id = p_insertion_id
      AND insertion.organization_id = v_actor.org_id
      AND insertion.inserted_task_id = p_task_id
      AND insertion.status = 'SCHEDULED';
    IF NOT FOUND THEN
      RETURN jsonb_build_object('eligible', false, 'reason', 'INSERTION_NOT_SCHEDULED');
    END IF;
    SELECT * INTO v_root_run
    FROM public.wos_task_runs run
    WHERE run.id = v_insertion.root_run_id
      AND run.status = 'PAUSED'
      AND run.machine_held = true
      AND run.ended_at IS NULL;
    IF NOT FOUND THEN
      RETURN jsonb_build_object('eligible', false, 'reason', 'INSERTION_ROOT_NOT_HELD');
    END IF;
    SELECT * INTO v_run
    FROM public.wos_task_runs run
    WHERE run.id = v_insertion.inserted_run_id
      AND run.task_id = p_task_id
      AND run.status = 'PREPARED'
      AND run.ended_at IS NULL;
    IF NOT FOUND OR v_task.status <> 'RELEASED' THEN
      RETURN jsonb_build_object('eligible', false, 'reason', 'INSERTION_RUN_NOT_PREPARED');
    END IF;
    v_release_id := v_run.release_id;
    v_allowed_run_ids := ARRAY[v_root_run.id, v_run.id];
  ELSIF p_run_id IS NOT NULL THEN
    SELECT * INTO v_run
    FROM public.wos_task_runs run
    WHERE run.id = p_run_id
      AND run.task_id = p_task_id
      AND run.organization_id = v_actor.org_id
      AND run.status = 'PAUSED'
      AND run.ended_at IS NULL;
    IF NOT FOUND OR v_task.status <> 'PAUSED' THEN
      RETURN jsonb_build_object('eligible', false, 'reason', 'RUN_NOT_PAUSED');
    END IF;
    IF EXISTS (
      SELECT 1
      FROM public.wos_task_insertions insertion
      WHERE insertion.root_run_id = p_run_id
        AND insertion.status IN ('SCHEDULED', 'ACTIVE')
    ) THEN
      RETURN jsonb_build_object('eligible', false, 'reason', 'INSERTION_STILL_ACTIVE');
    END IF;
    v_release_id := COALESCE(v_run.resume_release_id, v_run.release_id);
    v_allowed_run_ids := ARRAY[v_run.id];
  ELSE
    IF v_task.status <> 'RELEASED' OR EXISTS (
      SELECT 1
      FROM public.wos_task_runs run
      WHERE run.task_id = p_task_id
        AND run.ended_at IS NULL
    ) THEN
      RETURN jsonb_build_object('eligible', false, 'reason', 'TASK_NOT_STARTABLE');
    END IF;
  END IF;

  SELECT * INTO v_release
  FROM public.wos_task_releases release
  WHERE release.id = v_release_id
    AND release.task_id = p_task_id
    AND release.organization_id = v_actor.org_id
    AND release.status = 'ACTIVE';
  IF NOT FOUND
    OR v_release.material_revision <> v_task.material_revision
    OR v_release.spec_digest IS DISTINCT FROM v_task.spec_digest
  THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'RELEASE_STALE');
  END IF;
  SELECT * INTO v_schedule
  FROM public.wos_task_schedule_revisions schedule
  WHERE schedule.id = v_release.schedule_revision_id
    AND schedule.task_id = p_task_id
    AND schedule.organization_id = v_actor.org_id
    AND schedule.status = 'CURRENT';
  IF NOT FOUND THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'SCHEDULE_STALE');
  END IF;
  SELECT * INTO v_machine
  FROM public.wos_production_machines machine
  WHERE machine.id = v_schedule.machine_id
    AND machine.organization_id = v_actor.org_id
    AND machine.is_active = true
    AND machine.configuration_revision
      = v_schedule.machine_configuration_revision;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'MACHINE_STALE');
  END IF;
  v_workers := ARRAY[v_schedule.primary_worker_id]
    || v_schedule.assistant_worker_ids;
  IF EXISTS (
    SELECT 1
    FROM unnest(v_workers) requested(worker_id)
    LEFT JOIN public.wos_workshop_workers worker
      ON worker.id = requested.worker_id
      AND worker.organization_id = v_actor.org_id
      AND worker.is_active = true
    WHERE worker.id IS NULL
  ) THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'WORKER_STALE');
  END IF;

  SELECT NOT EXISTS (
    SELECT 1
    FROM public.wos_task_schedule_segments segment
    WHERE segment.schedule_revision_id = v_schedule.id
      AND NOT EXISTS (
        SELECT 1
        FROM public.wos_task_schedule_resources resource
        WHERE resource.schedule_revision_id = v_schedule.id
          AND resource.segment_id = segment.id
          AND resource.resource_type = 'MACHINE'
          AND resource.resource_id = v_schedule.machine_id
          AND resource.status = 'ACTIVE'
      )
  )
  AND NOT EXISTS (
    SELECT 1
    FROM public.wos_task_schedule_segments segment
    CROSS JOIN unnest(v_workers) requested(worker_id)
    WHERE segment.schedule_revision_id = v_schedule.id
      AND NOT EXISTS (
        SELECT 1
        FROM public.wos_task_schedule_resources resource
        WHERE resource.schedule_revision_id = v_schedule.id
          AND resource.segment_id = segment.id
          AND resource.resource_type = 'WORKER'
          AND resource.resource_id = requested.worker_id
          AND resource.status = 'ACTIVE'
      )
  )
  INTO v_resources_ok;
  IF v_resources_ok IS DISTINCT FROM true THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'RESERVATION_STALE');
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.wos_task_runs run
    WHERE run.organization_id = v_actor.org_id
      AND run.ended_at IS NULL
      AND run.machine_held = true
      AND run.machine_id = v_schedule.machine_id
      AND run.id <> ALL(v_allowed_run_ids)
  ) OR EXISTS (
    SELECT 1
    FROM public.wos_task_runs run
    CROSS JOIN LATERAL unnest(
      ARRAY[run.primary_worker_id] || run.assistant_worker_ids
    ) actual(worker_id)
    WHERE run.organization_id = v_actor.org_id
      AND run.ended_at IS NULL
      AND run.actual_workers_held = true
      AND run.id <> ALL(v_allowed_run_ids)
      AND actual.worker_id = ANY(v_workers)
  ) THEN
    RETURN jsonb_build_object('eligible', false, 'reason', 'ACTUAL_RESOURCE_OCCUPIED');
  END IF;

  v_conflicts := public.wos_v1_task_schedule_conflicts(
    v_actor.org_id,
    p_task_id,
    v_schedule.machine_id,
    v_workers,
    v_schedule.plan_snapshot,
    v_schedule.id
  );
  IF jsonb_array_length(v_conflicts) > 0 THEN
    RETURN jsonb_build_object(
      'eligible', false,
      'reason', 'PLANNED_RESOURCE_CONFLICT',
      'conflicts', v_conflicts
    );
  END IF;

  RETURN jsonb_build_object(
    'eligible', true,
    'reason', NULL,
    'taskId', p_task_id,
    'releaseId', v_release.id,
    'scheduleRevisionId', v_schedule.id,
    'machineId', v_schedule.machine_id,
    'primaryWorkerId', v_schedule.primary_worker_id,
    'assistantWorkerIds', to_jsonb(v_schedule.assistant_worker_ids)
  );
END;
$execution_eligibility$;

REVOKE ALL ON FUNCTION public.wos_v1_task_execution_eligibility(
  uuid, uuid, uuid, uuid
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_batch_active_order_statuses()
RETURNS text[]
LANGUAGE sql
IMMUTABLE
SECURITY DEFINER
SET search_path = ''
AS $active_order_statuses$
  SELECT ARRAY[
    'SUBMITTED',
    'WORKSHOP_REVIEW',
    'NEEDS_INFORMATION',
    'WAITING_MATERIAL',
    'READINESS_CHECK',
    'READY_TO_SCHEDULE',
    'SCHEDULED',
    'READY_TO_START',
    'IN_PRODUCTION',
    'PAUSED',
    'BLOCKED',
    'PRODUCTION_COMPLETED',
    'READY_FOR_SHIPMENT'
  ]::text[]
$active_order_statuses$;

REVOKE ALL ON FUNCTION public.wos_v1_batch_active_order_statuses()
  FROM PUBLIC, anon, authenticated;

ALTER FUNCTION public.wos_v1_task_create(
  uuid, uuid, uuid, integer, uuid[], timestamptz, text
) RENAME TO wos_v1_task_create_legacy_1600;
ALTER FUNCTION public.wos_v1_task_material_receive(
  uuid, uuid, text, text, numeric, timestamptz, text
) RENAME TO wos_v1_task_material_receive_legacy_1600;
ALTER FUNCTION public.wos_v1_task_material_allocate(
  uuid, uuid, uuid, numeric, text
) RENAME TO wos_v1_task_material_allocate_legacy_1600;
ALTER FUNCTION public.wos_v1_task_material_event(
  uuid, uuid, text, numeric, text
) RENAME TO wos_v1_task_material_event_legacy_1600;
ALTER FUNCTION public.wos_v1_task_material_ready(
  uuid, uuid, boolean, text
) RENAME TO wos_v1_task_material_ready_legacy_1600;
ALTER FUNCTION public.wos_v1_task_schedule_preview(
  uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) RENAME TO wos_v1_task_schedule_preview_legacy_1600;
ALTER FUNCTION public.wos_v1_task_schedule_publish(
  uuid, uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) RENAME TO wos_v1_task_schedule_publish_legacy_1600;
ALTER FUNCTION public.wos_v1_task_start(
  uuid, uuid, uuid, timestamptz, text
) RENAME TO wos_v1_task_start_legacy_1600;
ALTER FUNCTION public.wos_v1_task_pause(
  uuid, uuid, uuid, timestamptz, text
) RENAME TO wos_v1_task_pause_legacy_1600;
ALTER FUNCTION public.wos_v1_task_resume(
  uuid, uuid, uuid, timestamptz, text
) RENAME TO wos_v1_task_resume_legacy_1600;
ALTER FUNCTION public.wos_v1_task_report(
  uuid, uuid, uuid, text, integer, integer, uuid, uuid, text, text, timestamptz
) RENAME TO wos_v1_task_report_legacy_1600;
ALTER FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) RENAME TO wos_v1_task_finish_legacy_1600;
ALTER FUNCTION public.wos_v1_task_goods_allocate(
  uuid, uuid, uuid, integer, text, timestamptz
) RENAME TO wos_v1_task_goods_allocate_legacy_1600;
ALTER FUNCTION public.wos_v1_task_ship(
  uuid, uuid, jsonb, timestamptz, uuid, text
) RENAME TO wos_v1_task_ship_legacy_1600;
ALTER FUNCTION public.wos_v1_task_shipment_correct(
  uuid, uuid, integer, text
) RENAME TO wos_v1_task_shipment_correct_legacy_1600;
ALTER FUNCTION public.wos_v1_task_insertion_prepare(
  uuid, uuid, uuid, uuid, text
) RENAME TO wos_v1_task_insertion_prepare_legacy_1600;
ALTER FUNCTION public.wos_v1_task_insertion_start(
  uuid, uuid, timestamptz
) RENAME TO wos_v1_task_insertion_start_legacy_1600;
ALTER FUNCTION public.wos_v1_task_insertion_cancel(
  uuid, uuid, text
) RENAME TO wos_v1_task_insertion_cancel_legacy_1600;
ALTER FUNCTION public.wos_v1_task_close_order(
  uuid, uuid, text
) RENAME TO wos_v1_task_close_order_legacy_1600;
ALTER FUNCTION public.wos_v1_task_split(
  uuid, uuid, jsonb, text
) RENAME TO wos_v1_task_split_legacy_1600;
ALTER FUNCTION public.wos_v1_task_merge(
  uuid, uuid[], text
) RENAME TO wos_v1_task_merge_legacy_1600;
ALTER FUNCTION public.wos_v1_task_order_read(
  uuid
) RENAME TO wos_v1_task_order_read_legacy_1600;

REVOKE ALL ON FUNCTION public.wos_v1_task_create_legacy_1600(
  uuid, uuid, uuid, integer, uuid[], timestamptz, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_material_receive_legacy_1600(
  uuid, uuid, text, text, numeric, timestamptz, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_material_allocate_legacy_1600(
  uuid, uuid, uuid, numeric, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_material_event_legacy_1600(
  uuid, uuid, text, numeric, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_material_ready_legacy_1600(
  uuid, uuid, boolean, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_schedule_preview_legacy_1600(
  uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_schedule_publish_legacy_1600(
  uuid, uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_start_legacy_1600(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_pause_legacy_1600(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_resume_legacy_1600(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_report_legacy_1600(
  uuid, uuid, uuid, text, integer, integer, uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_finish_legacy_1600(
  uuid, uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_goods_allocate_legacy_1600(
  uuid, uuid, uuid, integer, text, timestamptz
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_ship_legacy_1600(
  uuid, uuid, jsonb, timestamptz, uuid, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_shipment_correct_legacy_1600(
  uuid, uuid, integer, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_insertion_prepare_legacy_1600(
  uuid, uuid, uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_insertion_start_legacy_1600(
  uuid, uuid, timestamptz
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_insertion_cancel_legacy_1600(
  uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_close_order_legacy_1600(
  uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_split_legacy_1600(
  uuid, uuid, jsonb, text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_merge_legacy_1600(
  uuid, uuid[], text
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_task_order_read_legacy_1600(
  uuid
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_create(
  p_task_id uuid,
  p_request_id uuid,
  p_order_id uuid,
  p_target_quantity integer,
  p_delivery_batch_ids uuid[],
  p_requested_start timestamptz,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_create_wrapper$
DECLARE
  v_prepare jsonb;
BEGIN
  v_prepare := public.wos_v1_batch_prepare_order_mutation(
    p_request_id,
    p_order_id,
    ARRAY['admin', 'manager'],
    public.wos_v1_batch_active_order_statuses()
  );
  RETURN public.wos_v1_task_create_legacy_1600(
    p_task_id,
    p_request_id,
    p_order_id,
    p_target_quantity,
    p_delivery_batch_ids,
    p_requested_start,
    p_note
  );
END;
$task_create_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_create(
  uuid, uuid, uuid, integer, uuid[], timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_create(
  uuid, uuid, uuid, integer, uuid[], timestamptz, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_material_receive(
  p_request_id uuid,
  p_task_id uuid,
  p_resource_type text,
  p_unit text,
  p_quantity numeric,
  p_arrived_at timestamptz,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $material_receive_wrapper$
BEGIN
  PERFORM public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  RETURN public.wos_v1_task_material_receive_legacy_1600(
    p_request_id,
    p_task_id,
    p_resource_type,
    p_unit,
    p_quantity,
    p_arrived_at,
    p_note
  );
END;
$material_receive_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_material_receive(
  uuid, uuid, text, text, numeric, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_material_receive(
  uuid, uuid, text, text, numeric, timestamptz, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_material_allocate(
  p_request_id uuid,
  p_task_id uuid,
  p_arrival_id uuid,
  p_quantity numeric,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $material_allocate_wrapper$
BEGIN
  PERFORM public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  RETURN public.wos_v1_task_material_allocate_legacy_1600(
    p_request_id,
    p_task_id,
    p_arrival_id,
    p_quantity,
    p_note
  );
END;
$material_allocate_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_material_allocate(
  uuid, uuid, uuid, numeric, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_material_allocate(
  uuid, uuid, uuid, numeric, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_material_event(
  p_request_id uuid,
  p_allocation_id uuid,
  p_event_type text,
  p_quantity numeric,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $material_event_wrapper$
DECLARE
  v_prepare jsonb;
  v_task_id uuid;
  v_task public.wos_production_tasks%ROWTYPE;
  v_snapshot public.wos_production_tasks%ROWTYPE;
  v_result jsonb;
  v_short boolean;
BEGIN
  SELECT allocation.task_id INTO v_task_id
  FROM public.wos_task_material_allocations allocation
  WHERE allocation.id = p_allocation_id;
  IF v_task_id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_MATERIAL_ALLOCATION_NOT_FOUND'
      USING ERRCODE = 'PT409';
  END IF;
  v_prepare := public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    v_task_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  IF COALESCE((v_prepare ->> 'replay')::boolean, false) THEN
    RETURN public.wos_v1_task_material_event_legacy_1600(
      p_request_id, p_allocation_id, p_event_type, p_quantity, p_reason
    );
  END IF;

  SELECT * INTO v_snapshot
  FROM public.wos_production_tasks
  WHERE id = v_task_id
  FOR UPDATE;
  v_result := public.wos_v1_task_material_event_legacy_1600(
    p_request_id, p_allocation_id, p_event_type, p_quantity, p_reason
  );
  IF p_event_type = 'CONSUME' THEN
    UPDATE public.wos_production_tasks
    SET material_revision = v_snapshot.material_revision,
        material_ready = v_snapshot.material_ready,
        updated_at = clock_timestamp()
    WHERE id = v_task_id;
    UPDATE public.wos_production_tasks
    SET material_digest = public.wos_v1_task_material_digest(v_task_id)
    WHERE id = v_task_id;
  ELSE
    SELECT EXISTS (
      SELECT 1
      FROM public.wos_task_material_requirements requirement
      WHERE requirement.task_id = v_task_id
        AND COALESCE((
          SELECT sum(
            allocation.allocated_quantity - allocation.returned_quantity
          )
          FROM public.wos_task_material_allocations allocation
          WHERE allocation.task_id = v_task_id
            AND allocation.resource_type = requirement.resource_type
        ), 0) < requirement.required_quantity
    )
    INTO v_short;
    IF v_short THEN
      UPDATE public.wos_production_tasks
      SET material_ready = false,
          material_digest = NULL,
          status = CASE
            WHEN status = 'PAUSED' THEN status
            ELSE 'WAITING_MATERIAL'
          END,
          updated_at = clock_timestamp()
      WHERE id = v_task_id;
      UPDATE public.wos_task_releases
      SET status = 'REVOKED',
          revoked_at = clock_timestamp()
      WHERE task_id = v_task_id
        AND status = 'ACTIVE';
    ELSE
      UPDATE public.wos_production_tasks
      SET material_revision = v_snapshot.material_revision,
          material_ready = v_snapshot.material_ready,
          updated_at = clock_timestamp()
      WHERE id = v_task_id;
      UPDATE public.wos_production_tasks
      SET material_digest = public.wos_v1_task_material_digest(v_task_id)
      WHERE id = v_task_id;
    END IF;
  END IF;
  RETURN v_result;
END;
$material_event_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_material_event(
  uuid, uuid, text, numeric, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_material_event(
  uuid, uuid, text, numeric, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_material_ready(
  p_request_id uuid,
  p_task_id uuid,
  p_physical_check_attested boolean,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $material_ready_wrapper$
DECLARE
  v_prepare jsonb;
  v_task public.wos_production_tasks%ROWTYPE;
  v_result jsonb;
  v_consumed_before jsonb;
BEGIN
  v_prepare := public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  IF COALESCE((v_prepare ->> 'replay')::boolean, false) THEN
    RETURN public.wos_v1_task_material_ready_legacy_1600(
      p_request_id, p_task_id, p_physical_check_attested, p_note
    );
  END IF;
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
  FOR UPDATE;
  SELECT COALESCE(jsonb_object_agg(
    allocation.id::text,
    allocation.consumed_quantity
  ), '{}'::jsonb)
  INTO v_consumed_before
  FROM public.wos_task_material_allocations allocation
  WHERE allocation.task_id = p_task_id;
  UPDATE public.wos_task_material_allocations
  SET consumed_quantity = 0,
      updated_at = clock_timestamp()
  WHERE task_id = p_task_id
    AND consumed_quantity > 0;
  IF v_task.status = 'PAUSED' THEN
    UPDATE public.wos_production_tasks
    SET status = 'WAITING_MATERIAL',
        updated_at = clock_timestamp()
    WHERE id = p_task_id;
    v_result := public.wos_v1_task_material_ready_legacy_1600(
      p_request_id, p_task_id, p_physical_check_attested, p_note
    );
    UPDATE public.wos_task_material_allocations allocation
    SET consumed_quantity =
      COALESCE((v_consumed_before ->> allocation.id::text)::numeric, 0),
      updated_at = clock_timestamp()
    WHERE allocation.task_id = p_task_id;
    UPDATE public.wos_production_tasks
    SET material_digest = public.wos_v1_task_material_digest(p_task_id),
        updated_at = clock_timestamp()
    WHERE id = p_task_id;
    UPDATE public.wos_production_tasks
    SET status = 'PAUSED',
        updated_at = clock_timestamp()
    WHERE id = p_task_id;
    RETURN v_result || jsonb_build_object('taskStatus', 'PAUSED');
  END IF;
  v_result := public.wos_v1_task_material_ready_legacy_1600(
    p_request_id, p_task_id, p_physical_check_attested, p_note
  );
  UPDATE public.wos_task_material_allocations allocation
  SET consumed_quantity =
    COALESCE((v_consumed_before ->> allocation.id::text)::numeric, 0),
    updated_at = clock_timestamp()
  WHERE allocation.task_id = p_task_id;
  UPDATE public.wos_production_tasks
  SET material_digest = public.wos_v1_task_material_digest(p_task_id),
      updated_at = clock_timestamp()
  WHERE id = p_task_id;
  RETURN v_result;
END;
$material_ready_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_material_ready(
  uuid, uuid, boolean, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_material_ready(
  uuid, uuid, boolean, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_schedule_preview(
  p_request_id uuid,
  p_task_id uuid,
  p_machine_id uuid,
  p_expected_machine_configuration_revision integer,
  p_requested_start timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $schedule_preview_wrapper$
DECLARE
  v_prepare jsonb;
  v_task public.wos_production_tasks%ROWTYPE;
  v_result jsonb;
BEGIN
  v_prepare := public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  IF COALESCE((v_prepare ->> 'replay')::boolean, false) THEN
    RETURN public.wos_v1_task_schedule_preview_legacy_1600(
      p_request_id,
      p_task_id,
      p_machine_id,
      p_expected_machine_configuration_revision,
      p_requested_start,
      p_primary_worker_id,
      p_assistant_worker_ids,
      p_note
    );
  END IF;
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
  FOR UPDATE;
  IF v_task.status = 'PAUSED' THEN
    UPDATE public.wos_production_tasks
    SET status = 'SCHEDULED',
        updated_at = clock_timestamp()
    WHERE id = p_task_id;
    v_result := public.wos_v1_task_schedule_preview_legacy_1600(
      p_request_id,
      p_task_id,
      p_machine_id,
      p_expected_machine_configuration_revision,
      p_requested_start,
      p_primary_worker_id,
      p_assistant_worker_ids,
      p_note
    );
    UPDATE public.wos_production_tasks
    SET status = 'PAUSED',
        updated_at = clock_timestamp()
    WHERE id = p_task_id;
    RETURN v_result || jsonb_build_object('taskStatus', 'PAUSED');
  END IF;
  RETURN public.wos_v1_task_schedule_preview_legacy_1600(
    p_request_id,
    p_task_id,
    p_machine_id,
    p_expected_machine_configuration_revision,
    p_requested_start,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_note
  );
END;
$schedule_preview_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_schedule_preview(
  uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_schedule_preview(
  uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_schedule_publish(
  p_request_id uuid,
  p_preview_request_id uuid,
  p_task_id uuid,
  p_machine_id uuid,
  p_expected_machine_configuration_revision integer,
  p_requested_start timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $schedule_publish_wrapper$
DECLARE
  v_prepare jsonb;
  v_task public.wos_production_tasks%ROWTYPE;
  v_result jsonb;
BEGIN
  v_prepare := public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  IF COALESCE((v_prepare ->> 'replay')::boolean, false) THEN
    RETURN public.wos_v1_task_schedule_publish_legacy_1600(
      p_request_id,
      p_preview_request_id,
      p_task_id,
      p_machine_id,
      p_expected_machine_configuration_revision,
      p_requested_start,
      p_primary_worker_id,
      p_assistant_worker_ids,
      p_note
    );
  END IF;
  PERFORM public.wos_v1_batch_lock_resources(
    (
      SELECT task.organization_id
      FROM public.wos_production_tasks task
      WHERE task.id = p_task_id
    ),
    p_machine_id,
    ARRAY[p_primary_worker_id] || COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[]),
    true
  );
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
  FOR UPDATE;
  IF v_task.status = 'PAUSED' THEN
    UPDATE public.wos_production_tasks
    SET status = 'SCHEDULED',
        updated_at = clock_timestamp()
    WHERE id = p_task_id;
    v_result := public.wos_v1_task_schedule_publish_legacy_1600(
      p_request_id,
      p_preview_request_id,
      p_task_id,
      p_machine_id,
      p_expected_machine_configuration_revision,
      p_requested_start,
      p_primary_worker_id,
      p_assistant_worker_ids,
      p_note
    );
    UPDATE public.wos_production_tasks
    SET status = 'PAUSED',
        updated_at = clock_timestamp()
    WHERE id = p_task_id;
    RETURN v_result || jsonb_build_object(
      'status', 'RECOVERY_SCHEDULED',
      'taskStatus', 'PAUSED'
    );
  END IF;
  RETURN public.wos_v1_task_schedule_publish_legacy_1600(
    p_request_id,
    p_preview_request_id,
    p_task_id,
    p_machine_id,
    p_expected_machine_configuration_revision,
    p_requested_start,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_note
  );
END;
$schedule_publish_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_schedule_publish(
  uuid, uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_schedule_publish(
  uuid, uuid, uuid, uuid, integer, timestamptz, uuid, uuid[], text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_release(
  p_request_id uuid,
  p_task_id uuid,
  p_schedule_revision_id uuid,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_release_wrapper$
DECLARE
  v_prepare jsonb;
  v_actor public.profiles%ROWTYPE;
  v_task public.wos_production_tasks%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
  v_run public.wos_task_runs%ROWTYPE;
  v_prior public.wos_v1_batch_delivery_receipts%ROWTYPE;
  v_payload jsonb;
  v_hash text;
  v_release public.wos_task_releases%ROWTYPE;
  v_release_kind text;
  v_resources_ok boolean;
  v_response jsonb;
BEGIN
  v_prepare := public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  IF COALESCE((v_prepare ->> 'replay')::boolean, false) THEN
    SELECT receipt.* INTO v_prior
    FROM public.wos_v1_batch_delivery_receipts receipt
    WHERE receipt.request_id = p_request_id;
    IF v_prior.operation = 'RELEASE_TASK' THEN
      RETURN v_prior.response_json
        || jsonb_build_object('status', 'REPLAYED');
    END IF;
    RAISE EXCEPTION 'WOS_TASK_IDEMPOTENCY_CONFLICT'
      USING ERRCODE = '23505';
  END IF;
  IF p_schedule_revision_id IS NULL
    OR p_note IS NULL
    OR length(btrim(p_note)) NOT BETWEEN 5 AND 500
  THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(ARRAY['manager', 'admin']);
  IF v_actor.id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_task
  FROM public.wos_production_tasks
  WHERE id = p_task_id
  FOR UPDATE;
  SELECT * INTO v_schedule
  FROM public.wos_task_schedule_revisions schedule
  WHERE schedule.id = p_schedule_revision_id
    AND schedule.task_id = p_task_id
    AND schedule.organization_id = v_actor.org_id
    AND schedule.status = 'CURRENT'
  FOR UPDATE;
  IF NOT FOUND
    OR v_task.material_ready IS DISTINCT FROM true
    OR v_task.material_digest IS NULL
    OR v_task.spec_digest IS NULL
    OR v_task.spec_digest
      IS DISTINCT FROM public.wos_v1_task_spec_digest(p_task_id)
    OR v_task.material_digest
      IS DISTINCT FROM public.wos_v1_task_material_digest(p_task_id)
  THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_PRECONDITION_FAILED'
      USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.wos_task_releases release
    WHERE release.task_id = p_task_id
      AND release.status = 'ACTIVE'
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_ALREADY_ACTIVE'
      USING ERRCODE = 'PT409';
  END IF;

  IF v_task.status = 'PAUSED' THEN
    SELECT * INTO v_run
    FROM public.wos_task_runs run
    WHERE run.task_id = p_task_id
      AND run.status = 'PAUSED'
      AND run.ended_at IS NULL
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'WOS_TASK_RELEASE_RUN_NOT_PAUSED'
        USING ERRCODE = 'PT409';
    END IF;
  ELSIF v_task.status NOT IN ('MATERIAL_READY', 'SCHEDULED') THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_PRECONDITION_FAILED'
      USING ERRCODE = 'PT409';
  END IF;

  PERFORM public.wos_v1_batch_lock_resources(
    v_actor.org_id,
    v_schedule.machine_id,
    ARRAY[v_schedule.primary_worker_id] || v_schedule.assistant_worker_ids,
    true
  );
  SELECT NOT EXISTS (
    SELECT 1
    FROM public.wos_task_schedule_segments segment
    WHERE segment.schedule_revision_id = v_schedule.id
      AND NOT EXISTS (
        SELECT 1
        FROM public.wos_task_schedule_resources resource
        WHERE resource.schedule_revision_id = v_schedule.id
          AND resource.segment_id = segment.id
          AND resource.resource_type = 'MACHINE'
          AND resource.resource_id = v_schedule.machine_id
          AND resource.status = 'ACTIVE'
      )
  )
  AND NOT EXISTS (
    SELECT 1
    FROM public.wos_task_schedule_segments segment
    CROSS JOIN unnest(
      ARRAY[v_schedule.primary_worker_id] || v_schedule.assistant_worker_ids
    ) requested(worker_id)
    WHERE segment.schedule_revision_id = v_schedule.id
      AND NOT EXISTS (
        SELECT 1
        FROM public.wos_task_schedule_resources resource
        WHERE resource.schedule_revision_id = v_schedule.id
          AND resource.segment_id = segment.id
          AND resource.resource_type = 'WORKER'
          AND resource.resource_id = requested.worker_id
          AND resource.status = 'ACTIVE'
      )
  )
  INTO v_resources_ok;
  IF v_resources_ok IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'WOS_TASK_RECOVERY_SCHEDULE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;
  IF jsonb_array_length(public.wos_v1_task_schedule_conflicts(
    v_actor.org_id,
    p_task_id,
    v_schedule.machine_id,
    ARRAY[v_schedule.primary_worker_id] || v_schedule.assistant_worker_ids,
    v_schedule.plan_snapshot,
    v_schedule.id
  )) > 0 THEN
    RAISE EXCEPTION 'WOS_TASK_RECOVERY_SCHEDULE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  v_release_kind := CASE
    WHEN EXISTS (
      SELECT 1 FROM public.wos_task_releases release
      WHERE release.task_id = p_task_id
    ) THEN 'RECOVERY'
    ELSE 'INITIAL'
  END;
  INSERT INTO public.wos_task_releases (
    organization_id,
    order_id,
    task_id,
    schedule_revision_id,
    machine_id,
    primary_worker_id,
    assistant_worker_ids,
    material_revision,
    spec_digest,
    status,
    release_kind,
    released_by_profile_id,
    note
  ) VALUES (
    v_actor.org_id,
    v_task.order_id,
    p_task_id,
    v_schedule.id,
    v_schedule.machine_id,
    v_schedule.primary_worker_id,
    v_schedule.assistant_worker_ids,
    v_task.material_revision,
    v_task.spec_digest,
    'ACTIVE',
    v_release_kind,
    v_actor.id,
    btrim(p_note)
  ) RETURNING * INTO v_release;

  IF v_task.status = 'PAUSED' THEN
    UPDATE public.wos_task_runs
    SET resume_release_id = v_release.id,
        resume_schedule_revision_id = v_schedule.id,
        updated_at = clock_timestamp()
    WHERE id = v_run.id;
  ELSE
    UPDATE public.wos_production_tasks
    SET status = 'RELEASED',
        row_version = row_version + 1,
        updated_at = clock_timestamp()
    WHERE id = p_task_id;
  END IF;

  v_payload := jsonb_build_object(
    'taskId', p_task_id,
    'scheduleRevisionId', p_schedule_revision_id,
    'note', btrim(p_note)
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'RELEASE_TASK',
    p_task_id,
    v_payload
  );
  v_response := jsonb_build_object(
    'status', CASE
      WHEN v_task.status = 'PAUSED' THEN 'RECOVERY_AUTHORIZED'
      ELSE 'RELEASED'
    END,
    'releaseId', v_release.id,
    'releaseKind', v_release.release_kind,
    'taskId', p_task_id,
    'scheduleRevisionId', v_schedule.id,
    'machineId', v_schedule.machine_id,
    'primaryWorkerId', v_schedule.primary_worker_id,
    'canStart', v_task.status <> 'PAUSED',
    'canResume', v_task.status = 'PAUSED',
    'productionStarted', false
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'RELEASE_TASK',
    p_task_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$task_release_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_release(
  uuid, uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_release(
  uuid, uuid, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_start(
  p_request_id uuid,
  p_task_id uuid,
  p_release_id uuid,
  p_started_at timestamptz,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_start_wrapper$
DECLARE
  v_prepare jsonb;
  v_release public.wos_task_releases%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
  v_eligibility jsonb;
  v_result jsonb;
BEGIN
  v_prepare := public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  IF COALESCE((v_prepare ->> 'replay')::boolean, false) THEN
    RETURN public.wos_v1_task_start_legacy_1600(
      p_request_id, p_task_id, p_release_id, p_started_at, p_note
    );
  END IF;
  SELECT * INTO v_release
  FROM public.wos_task_releases release
  WHERE release.id = p_release_id
    AND release.task_id = p_task_id
    AND release.status = 'ACTIVE';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_RELEASE_STALE' USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_schedule
  FROM public.wos_task_schedule_revisions schedule
  WHERE schedule.id = v_release.schedule_revision_id
    AND schedule.task_id = p_task_id
    AND schedule.status = 'CURRENT';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_SCHEDULE_STALE' USING ERRCODE = 'PT409';
  END IF;
  PERFORM public.wos_v1_batch_lock_resources(
    v_release.organization_id,
    v_schedule.machine_id,
    ARRAY[v_schedule.primary_worker_id] || v_schedule.assistant_worker_ids,
    true
  );
  v_eligibility := public.wos_v1_task_execution_eligibility(
    p_task_id,
    p_release_id,
    NULL,
    NULL
  );
  IF COALESCE((v_eligibility ->> 'eligible')::boolean, false) IS NOT TRUE THEN
    RAISE EXCEPTION 'WOS_TASK_START_ELIGIBILITY_FAILED:%',
      COALESCE(v_eligibility ->> 'reason', 'UNKNOWN')
      USING ERRCODE = 'PT409';
  END IF;
  v_result := public.wos_v1_task_start_legacy_1600(
    p_request_id, p_task_id, p_release_id, p_started_at, p_note
  );
  UPDATE public.wos_task_runs
  SET actual_workers_held = true,
      updated_at = clock_timestamp()
  WHERE task_id = p_task_id
    AND ended_at IS NULL
    AND status = 'RUNNING';
  RETURN v_result;
END;
$task_start_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_start(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_start(
  uuid, uuid, uuid, timestamptz, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_pause(
  p_request_id uuid,
  p_task_id uuid,
  p_run_id uuid,
  p_paused_at timestamptz,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_pause_wrapper$
DECLARE
  v_prepare jsonb;
  v_run public.wos_task_runs%ROWTYPE;
  v_result jsonb;
BEGIN
  v_prepare := public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  IF COALESCE((v_prepare ->> 'replay')::boolean, false) THEN
    RETURN public.wos_v1_task_pause_legacy_1600(
      p_request_id, p_task_id, p_run_id, p_paused_at, p_reason
    );
  END IF;
  SELECT * INTO v_run
  FROM public.wos_task_runs run
  WHERE run.id = p_run_id
    AND run.task_id = p_task_id
    AND run.status = 'RUNNING'
    AND run.ended_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_RUN_NOT_RUNNING' USING ERRCODE = 'PT409';
  END IF;
  PERFORM public.wos_v1_batch_lock_resources(
    v_run.organization_id,
    v_run.machine_id,
    ARRAY[v_run.primary_worker_id] || v_run.assistant_worker_ids,
    false
  );
  v_result := public.wos_v1_task_pause_legacy_1600(
    p_request_id, p_task_id, p_run_id, p_paused_at, p_reason
  );
  UPDATE public.wos_task_runs
  SET actual_workers_held = false,
      updated_at = clock_timestamp()
  WHERE id = p_run_id;
  RETURN v_result || jsonb_build_object('actualWorkersHeld', false);
END;
$task_pause_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_pause(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_pause(
  uuid, uuid, uuid, timestamptz, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_resume(
  p_request_id uuid,
  p_task_id uuid,
  p_run_id uuid,
  p_resumed_at timestamptz,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_resume_wrapper$
DECLARE
  v_prepare jsonb;
  v_run public.wos_task_runs%ROWTYPE;
  v_release public.wos_task_releases%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
  v_original_release_id uuid;
  v_eligibility jsonb;
  v_result jsonb;
BEGIN
  v_prepare := public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  IF COALESCE((v_prepare ->> 'replay')::boolean, false) THEN
    RETURN public.wos_v1_task_resume_legacy_1600(
      p_request_id, p_task_id, p_run_id, p_resumed_at, p_note
    );
  END IF;
  SELECT * INTO v_run
  FROM public.wos_task_runs run
  WHERE run.id = p_run_id
    AND run.task_id = p_task_id
    AND run.status = 'PAUSED'
    AND run.ended_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_RUN_NOT_PAUSED' USING ERRCODE = 'PT409';
  END IF;
  SELECT release.* INTO v_release
  FROM public.wos_task_releases release
  WHERE release.task_id = p_task_id
    AND release.status = 'ACTIVE'
    AND release.id IN (v_run.resume_release_id, v_run.release_id)
  ORDER BY (release.id = v_run.resume_release_id) DESC
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_RESUME_RELEASE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_schedule
  FROM public.wos_task_schedule_revisions schedule
  WHERE schedule.id = v_release.schedule_revision_id
    AND schedule.task_id = p_task_id
    AND schedule.status = 'CURRENT';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_RESUME_SCHEDULE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;
  PERFORM public.wos_v1_batch_lock_resources(
    v_run.organization_id,
    v_schedule.machine_id,
    ARRAY[v_schedule.primary_worker_id] || v_schedule.assistant_worker_ids,
    true
  );
  v_eligibility := public.wos_v1_task_execution_eligibility(
    p_task_id,
    v_release.id,
    p_run_id,
    NULL
  );
  IF COALESCE((v_eligibility ->> 'eligible')::boolean, false) IS NOT TRUE THEN
    RAISE EXCEPTION 'WOS_TASK_RESUME_ELIGIBILITY_FAILED:%',
      COALESCE(v_eligibility ->> 'reason', 'UNKNOWN')
      USING ERRCODE = 'PT409';
  END IF;

  v_original_release_id := v_run.release_id;
  UPDATE public.wos_task_runs
  SET release_id = v_release.id,
      resume_release_id = v_release.id,
      resume_schedule_revision_id = v_schedule.id,
      updated_at = clock_timestamp()
  WHERE id = p_run_id;
  v_result := public.wos_v1_task_resume_legacy_1600(
    p_request_id, p_task_id, p_run_id, p_resumed_at, p_note
  );
  UPDATE public.wos_task_runs
  SET release_id = v_original_release_id,
      resume_release_id = v_release.id,
      resume_schedule_revision_id = v_schedule.id,
      actual_workers_held = true,
      updated_at = clock_timestamp()
  WHERE id = p_run_id;
  RETURN v_result || jsonb_build_object(
    'releaseKind', v_release.release_kind,
    'actualWorkersHeld', true
  );
END;
$task_resume_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_resume(
  uuid, uuid, uuid, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_resume(
  uuid, uuid, uuid, timestamptz, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_report(
  p_request_id uuid,
  p_task_id uuid,
  p_run_id uuid,
  p_report_kind text,
  p_good_delta integer,
  p_defect_delta integer,
  p_actual_worker_id uuid,
  p_corrects_report_id uuid,
  p_reason text,
  p_note text,
  p_recorded_at timestamptz
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_report_wrapper$
BEGIN
  PERFORM public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  RETURN public.wos_v1_task_report_legacy_1600(
    p_request_id,
    p_task_id,
    p_run_id,
    p_report_kind,
    p_good_delta,
    p_defect_delta,
    p_actual_worker_id,
    p_corrects_report_id,
    p_reason,
    p_note,
    p_recorded_at
  );
END;
$task_report_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_report(
  uuid, uuid, uuid, text, integer, integer, uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_report(
  uuid, uuid, uuid, text, integer, integer, uuid, uuid, text, text, timestamptz
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_finish(
  p_request_id uuid,
  p_task_id uuid,
  p_run_id uuid,
  p_finish_mode text,
  p_reason text,
  p_finished_at timestamptz
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_finish_wrapper$
DECLARE
  v_run public.wos_task_runs%ROWTYPE;
BEGIN
  PERFORM public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  SELECT * INTO v_run
  FROM public.wos_task_runs run
  WHERE run.id = p_run_id
    AND run.task_id = p_task_id
    AND run.ended_at IS NULL;
  IF FOUND THEN
    PERFORM public.wos_v1_batch_lock_resources(
      v_run.organization_id,
      v_run.machine_id,
      ARRAY[v_run.primary_worker_id] || v_run.assistant_worker_ids,
      false
    );
  END IF;
  RETURN public.wos_v1_task_finish_legacy_1600(
    p_request_id,
    p_task_id,
    p_run_id,
    p_finish_mode,
    p_reason,
    p_finished_at
  );
END;
$task_finish_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_finish(
  uuid, uuid, uuid, text, text, timestamptz
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_goods_allocate(
  p_request_id uuid,
  p_task_id uuid,
  p_delivery_batch_id uuid,
  p_quantity integer,
  p_note text,
  p_allocated_at timestamptz
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $goods_allocate_wrapper$
BEGIN
  PERFORM public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_task_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  RETURN public.wos_v1_task_goods_allocate_legacy_1600(
    p_request_id,
    p_task_id,
    p_delivery_batch_id,
    p_quantity,
    p_note,
    p_allocated_at
  );
END;
$goods_allocate_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_goods_allocate(
  uuid, uuid, uuid, integer, text, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_goods_allocate(
  uuid, uuid, uuid, integer, text, timestamptz
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_ship(
  p_request_id uuid,
  p_order_id uuid,
  p_items jsonb,
  p_shipped_at timestamptz,
  p_delivery_document_id uuid,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_ship_wrapper$
BEGIN
  PERFORM public.wos_v1_batch_prepare_order_mutation(
    p_request_id,
    p_order_id,
    ARRAY['operator', 'manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  RETURN public.wos_v1_task_ship_legacy_1600(
    p_request_id,
    p_order_id,
    p_items,
    p_shipped_at,
    p_delivery_document_id,
    p_note
  );
END;
$task_ship_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_ship(
  uuid, uuid, jsonb, timestamptz, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_ship(
  uuid, uuid, jsonb, timestamptz, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_shipment_correct(
  p_request_id uuid,
  p_shipment_item_id uuid,
  p_quantity integer,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $shipment_correct_wrapper$
DECLARE
  v_order_id uuid;
  v_replay boolean;
BEGIN
  v_replay := public.wos_v1_batch_request_replay(p_request_id);
  IF v_replay THEN
    RETURN public.wos_v1_task_shipment_correct_legacy_1600(
      p_request_id, p_shipment_item_id, p_quantity, p_reason
    );
  END IF;
  SELECT shipment.order_id INTO v_order_id
  FROM public.wos_task_shipment_items item
  JOIN public.wos_task_shipments shipment ON shipment.id = item.shipment_id
  WHERE item.id = p_shipment_item_id;
  IF v_order_id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_SHIPMENT_ITEM_NOT_FOUND'
      USING ERRCODE = 'PT409';
  END IF;
  PERFORM public.wos_v1_batch_order_for_update(
    v_order_id,
    ARRAY['manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  RETURN public.wos_v1_task_shipment_correct_legacy_1600(
    p_request_id, p_shipment_item_id, p_quantity, p_reason
  );
END;
$shipment_correct_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_shipment_correct(
  uuid, uuid, integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_shipment_correct(
  uuid, uuid, integer, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_insertion_prepare(
  p_request_id uuid,
  p_root_task_id uuid,
  p_root_run_id uuid,
  p_inserted_task_id uuid,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $insertion_prepare_wrapper$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_replay boolean;
  v_order_ids uuid[];
  v_order_id uuid;
  v_release public.wos_task_releases%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
  v_root_run public.wos_task_runs%ROWTYPE;
BEGIN
  v_replay := public.wos_v1_batch_request_replay(p_request_id);
  IF v_replay THEN
    RETURN public.wos_v1_task_insertion_prepare_legacy_1600(
      p_request_id, p_root_task_id, p_root_run_id, p_inserted_task_id, p_note
    );
  END IF;
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(ARRAY['manager', 'admin']);
  IF v_actor.id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  SELECT array_agg(DISTINCT task.order_id ORDER BY task.order_id)
  INTO v_order_ids
  FROM public.wos_production_tasks task
  WHERE task.id = ANY(ARRAY[p_root_task_id, p_inserted_task_id])
    AND task.organization_id = v_actor.org_id;
  IF cardinality(v_order_ids) <> (
    SELECT count(DISTINCT task.order_id)
    FROM public.wos_production_tasks task
    WHERE task.id = ANY(ARRAY[p_root_task_id, p_inserted_task_id])
      AND task.organization_id = v_actor.org_id
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_TASKS_NOT_FOUND'
      USING ERRCODE = 'PT409';
  END IF;
  FOREACH v_order_id IN ARRAY v_order_ids
  LOOP
    PERFORM public.wos_v1_batch_order_for_update(
      v_order_id,
      ARRAY['manager', 'admin'],
      public.wos_v1_batch_active_order_statuses()
    );
  END LOOP;
  PERFORM 1
  FROM public.wos_production_tasks task
  WHERE task.id = ANY(ARRAY[p_root_task_id, p_inserted_task_id])
    AND task.organization_id = v_actor.org_id
  ORDER BY task.id
  FOR UPDATE;
  IF EXISTS (
    SELECT 1
    FROM public.wos_production_tasks task
    WHERE task.id = ANY(ARRAY[p_root_task_id, p_inserted_task_id])
      AND task.execution_sealed
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_EXECUTION_SEALED_OR_MISSING'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_root_run
  FROM public.wos_task_runs run
  WHERE run.id = p_root_run_id
    AND run.task_id = p_root_task_id
    AND run.status = 'PAUSED'
    AND run.machine_held = true
    AND run.ended_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_ROOT_NOT_PAUSED'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT release.* INTO v_release
  FROM public.wos_task_releases release
  WHERE release.task_id = p_inserted_task_id
    AND release.organization_id = v_actor.org_id
    AND release.status = 'ACTIVE';
  IF FOUND THEN
    SELECT * INTO v_schedule
    FROM public.wos_task_schedule_revisions schedule
    WHERE schedule.id = v_release.schedule_revision_id
      AND schedule.status = 'CURRENT';
    IF FOUND THEN
      PERFORM public.wos_v1_batch_lock_resources(
        v_actor.org_id,
        v_root_run.machine_id,
        ARRAY[v_schedule.primary_worker_id]
          || v_schedule.assistant_worker_ids,
        true
      );
    END IF;
  END IF;
  RETURN public.wos_v1_task_insertion_prepare_legacy_1600(
    p_request_id, p_root_task_id, p_root_run_id, p_inserted_task_id, p_note
  );
END;
$insertion_prepare_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_insertion_prepare(
  uuid, uuid, uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_insertion_prepare(
  uuid, uuid, uuid, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_insertion_start(
  p_request_id uuid,
  p_insertion_id uuid,
  p_started_at timestamptz
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $insertion_start_wrapper$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_replay boolean;
  v_insertion public.wos_task_insertions%ROWTYPE;
  v_root_task public.wos_production_tasks%ROWTYPE;
  v_inserted_task public.wos_production_tasks%ROWTYPE;
  v_root_run public.wos_task_runs%ROWTYPE;
  v_inserted_run public.wos_task_runs%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
  v_order_id uuid;
  v_eligibility jsonb;
  v_result jsonb;
BEGIN
  v_replay := public.wos_v1_batch_request_replay(p_request_id);
  IF v_replay THEN
    RETURN public.wos_v1_task_insertion_start_legacy_1600(
      p_request_id, p_insertion_id, p_started_at
    );
  END IF;
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(ARRAY['operator', 'manager', 'admin']);
  IF v_actor.id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_insertion
  FROM public.wos_task_insertions insertion
  WHERE insertion.id = p_insertion_id
    AND insertion.organization_id = v_actor.org_id
    AND insertion.status = 'SCHEDULED';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_NOT_SCHEDULED'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_root_task
  FROM public.wos_production_tasks task
  WHERE task.id = v_insertion.root_task_id
    AND task.organization_id = v_actor.org_id;
  SELECT * INTO v_inserted_task
  FROM public.wos_production_tasks task
  WHERE task.id = v_insertion.inserted_task_id
    AND task.organization_id = v_actor.org_id;
  FOR v_order_id IN
    SELECT DISTINCT task.order_id
    FROM public.wos_production_tasks task
    WHERE task.id = ANY(ARRAY[v_root_task.id, v_inserted_task.id])
    ORDER BY task.order_id
  LOOP
    PERFORM public.wos_v1_batch_order_for_update(
      v_order_id,
      ARRAY['operator', 'manager', 'admin'],
      public.wos_v1_batch_active_order_statuses()
    );
  END LOOP;
  PERFORM 1
  FROM public.wos_production_tasks task
  WHERE task.id = ANY(ARRAY[v_root_task.id, v_inserted_task.id])
  ORDER BY task.id
  FOR UPDATE;
  IF EXISTS (
    SELECT 1
    FROM public.wos_production_tasks task
    WHERE task.id = ANY(ARRAY[v_root_task.id, v_inserted_task.id])
      AND task.execution_sealed
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_EXECUTION_SEALED_OR_MISSING'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_root_run
  FROM public.wos_task_runs run
  WHERE run.id = v_insertion.root_run_id
    AND run.status = 'PAUSED'
    AND run.machine_held = true
    AND run.ended_at IS NULL
  FOR UPDATE;
  SELECT * INTO v_inserted_run
  FROM public.wos_task_runs run
  WHERE run.id = v_insertion.inserted_run_id
    AND run.task_id = v_inserted_task.id
    AND run.status = 'PREPARED'
    AND run.ended_at IS NULL
  FOR UPDATE;
  IF v_root_run.id IS NULL OR v_inserted_run.id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_PREPARED_STATE_STALE'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_schedule
  FROM public.wos_task_schedule_revisions schedule
  WHERE schedule.id = v_inserted_run.schedule_revision_id
    AND schedule.status = 'CURRENT';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_SCHEDULE_STALE'
      USING ERRCODE = 'PT409';
  END IF;
  PERFORM public.wos_v1_batch_lock_resources(
    v_actor.org_id,
    v_insertion.machine_id,
    ARRAY[v_schedule.primary_worker_id] || v_schedule.assistant_worker_ids,
    true
  );
  v_eligibility := public.wos_v1_task_execution_eligibility(
    v_inserted_task.id,
    v_inserted_run.release_id,
    NULL,
    p_insertion_id
  );
  IF COALESCE((v_eligibility ->> 'eligible')::boolean, false) IS NOT TRUE THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_START_ELIGIBILITY_FAILED:%',
      COALESCE(v_eligibility ->> 'reason', 'UNKNOWN')
      USING ERRCODE = 'PT409';
  END IF;
  v_result := public.wos_v1_task_insertion_start_legacy_1600(
    p_request_id, p_insertion_id, p_started_at
  );
  UPDATE public.wos_task_runs
  SET actual_workers_held = true,
      updated_at = clock_timestamp()
  WHERE id = v_inserted_run.id;
  RETURN v_result || jsonb_build_object('actualWorkersHeld', true);
END;
$insertion_start_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_insertion_start(
  uuid, uuid, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_insertion_start(
  uuid, uuid, timestamptz
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_insertion_cancel(
  p_request_id uuid,
  p_insertion_id uuid,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $insertion_cancel_wrapper$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_replay boolean;
  v_insertion public.wos_task_insertions%ROWTYPE;
  v_root_run public.wos_task_runs%ROWTYPE;
  v_inserted_run public.wos_task_runs%ROWTYPE;
  v_inserted_task public.wos_production_tasks%ROWTYPE;
  v_schedule public.wos_task_schedule_revisions%ROWTYPE;
  v_order_id uuid;
  v_payload jsonb;
  v_hash text;
  v_response jsonb;
BEGIN
  v_replay := public.wos_v1_batch_request_replay(p_request_id);
  IF v_replay THEN
    RETURN public.wos_v1_task_insertion_cancel_legacy_1600(
      p_request_id, p_insertion_id, p_reason
    );
  END IF;
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(ARRAY['manager', 'admin']);
  IF v_actor.id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF p_insertion_id IS NULL OR p_reason IS NULL
    OR length(btrim(p_reason)) NOT BETWEEN 5 AND 500
  THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_CANCEL_INVALID'
      USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_insertion
  FROM public.wos_task_insertions insertion
  WHERE insertion.id = p_insertion_id
    AND insertion.organization_id = v_actor.org_id
    AND insertion.status = 'SCHEDULED';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_CANNOT_CANCEL_AFTER_START'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_inserted_task
  FROM public.wos_production_tasks task
  WHERE task.id = v_insertion.inserted_task_id;
  FOR v_order_id IN
    SELECT DISTINCT task.order_id
    FROM public.wos_production_tasks task
    WHERE task.id = ANY(ARRAY[v_insertion.root_task_id, v_insertion.inserted_task_id])
    ORDER BY task.order_id
  LOOP
    PERFORM public.wos_v1_batch_order_for_update(
      v_order_id,
      ARRAY['manager', 'admin'],
      public.wos_v1_batch_active_order_statuses()
    );
  END LOOP;
  PERFORM 1
  FROM public.wos_production_tasks task
  WHERE task.id = ANY(ARRAY[v_insertion.root_task_id, v_insertion.inserted_task_id])
  ORDER BY task.id
  FOR UPDATE;
  SELECT * INTO v_root_run
  FROM public.wos_task_runs run
  WHERE run.id = v_insertion.root_run_id
    AND run.status = 'PAUSED'
    AND run.machine_held = true
    AND run.ended_at IS NULL
  FOR UPDATE;
  SELECT * INTO v_inserted_run
  FROM public.wos_task_runs run
  WHERE run.id = v_insertion.inserted_run_id
    AND run.status = 'PREPARED'
    AND run.ended_at IS NULL
  FOR UPDATE;
  IF v_root_run.id IS NULL OR v_inserted_run.id IS NULL THEN
    RAISE EXCEPTION 'WOS_TASK_INSERTION_CANCEL_STATE_STALE'
      USING ERRCODE = 'PT409';
  END IF;
  SELECT * INTO v_schedule
  FROM public.wos_task_schedule_revisions schedule
  WHERE schedule.id = v_inserted_run.schedule_revision_id
  FOR UPDATE;
  PERFORM public.wos_v1_batch_lock_resources(
    v_actor.org_id,
    v_insertion.machine_id,
    ARRAY[v_schedule.primary_worker_id] || v_schedule.assistant_worker_ids,
    false
  );

  UPDATE public.wos_task_insertions
  SET status = 'CANCELLED',
      cancelled_at = clock_timestamp(),
      cancel_reason = btrim(p_reason)
  WHERE id = p_insertion_id;
  UPDATE public.wos_task_runs
  SET status = 'ENDED',
      machine_held = false,
      actual_workers_held = false,
      ended_at = clock_timestamp(),
      ended_by_profile_id = v_actor.id,
      updated_at = clock_timestamp()
  WHERE id = v_inserted_run.id;
  UPDATE public.wos_task_releases
  SET status = 'REVOKED',
      revoked_at = clock_timestamp()
  WHERE id = v_inserted_run.release_id
    AND status = 'ACTIVE';
  IF v_schedule.id IS NOT NULL AND v_schedule.status = 'CURRENT' THEN
    UPDATE public.wos_task_schedule_revisions
    SET status = 'CANCELLED',
        cancelled_at = clock_timestamp(),
        cancel_reason = 'INSERTION_CANCELLED: ' || btrim(p_reason)
    WHERE id = v_schedule.id;
  END IF;
  UPDATE public.wos_task_schedule_resources
  SET status = 'RELEASED',
      released_at = clock_timestamp()
  WHERE task_id = v_insertion.inserted_task_id
    AND schedule_revision_id = v_inserted_run.schedule_revision_id
    AND status = 'ACTIVE';
  UPDATE public.wos_production_tasks
  SET status = CASE
        WHEN material_ready = true THEN 'MATERIAL_READY'
        ELSE 'WAITING_MATERIAL'
      END,
      row_version = row_version + 1,
      updated_at = clock_timestamp()
  WHERE id = v_insertion.inserted_task_id;

  v_payload := jsonb_build_object(
    'insertionId', p_insertion_id,
    'reason', btrim(p_reason)
  );
  v_hash := public.wos_v1_batch_fingerprint(
    'CANCEL_INSERTION',
    p_insertion_id,
    v_payload
  );
  v_response := jsonb_build_object(
    'status', 'INSERTION_CANCELLED',
    'insertionId', p_insertion_id,
    'rootTaskId', v_insertion.root_task_id,
    'rootRunId', v_insertion.root_run_id,
    'rootMachineStillHeld', true,
    'insertedTaskStatus', CASE
      WHEN v_inserted_task.material_ready = true THEN 'MATERIAL_READY'
      ELSE 'WAITING_MATERIAL'
    END,
    'insertedRunEnded', true,
    'cancelledScheduleRevisionId', v_schedule.id
  );
  INSERT INTO public.wos_v1_batch_delivery_receipts (
    request_id,
    organization_id,
    operation,
    aggregate_id,
    actor_profile_id,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    'CANCEL_INSERTION',
    p_insertion_id,
    v_actor.id,
    v_hash,
    v_response
  );
  RETURN v_response;
END;
$insertion_cancel_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_insertion_cancel(
  uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_insertion_cancel(
  uuid, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_close_order(
  p_request_id uuid,
  p_order_id uuid,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_close_order_wrapper$
BEGIN
  PERFORM public.wos_v1_batch_prepare_order_mutation(
    p_request_id,
    p_order_id,
    ARRAY['manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  RETURN public.wos_v1_task_close_order_legacy_1600(
    p_request_id, p_order_id, p_note
  );
END;
$task_close_order_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_close_order(
  uuid, uuid, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_close_order(
  uuid, uuid, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_split(
  p_request_id uuid,
  p_source_task_id uuid,
  p_target_quantities jsonb,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_split_wrapper$
DECLARE
  v_prepare jsonb;
BEGIN
  v_prepare := public.wos_v1_batch_prepare_task_mutation(
    p_request_id,
    p_source_task_id,
    ARRAY['manager', 'admin'],
    public.wos_v1_batch_active_order_statuses()
  );
  IF COALESCE((v_prepare ->> 'replay')::boolean, false) = false
    AND EXISTS (
      SELECT 1
      FROM public.wos_task_material_allocations allocation
      WHERE allocation.task_id = p_source_task_id
    )
  THEN
    RAISE EXCEPTION 'WOS_TASK_RESTRUCTURE_REQUIRES_UNALLOCATED_MATERIAL'
      USING ERRCODE = 'PT409';
  END IF;
  RETURN public.wos_v1_task_split_legacy_1600(
    p_request_id, p_source_task_id, p_target_quantities, p_note
  );
END;
$task_split_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_split(
  uuid, uuid, jsonb, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_split(
  uuid, uuid, jsonb, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_merge(
  p_request_id uuid,
  p_source_task_ids uuid[],
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_merge_wrapper$
DECLARE
  v_replay boolean;
  v_order_id uuid;
BEGIN
  v_replay := public.wos_v1_batch_request_replay(p_request_id);
  IF v_replay THEN
    RETURN public.wos_v1_task_merge_legacy_1600(
      p_request_id, p_source_task_ids, p_note
    );
  END IF;
  IF p_source_task_ids IS NULL
    OR cardinality(p_source_task_ids) < 2
    OR cardinality(p_source_task_ids) > 20
  THEN
    RAISE EXCEPTION 'WOS_TASK_MERGE_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;
  FOR v_order_id IN
    SELECT DISTINCT task.order_id
    FROM public.wos_production_tasks task
    WHERE task.id = ANY(p_source_task_ids)
    ORDER BY task.order_id
  LOOP
    PERFORM public.wos_v1_batch_order_for_update(
      v_order_id,
      ARRAY['manager', 'admin'],
      public.wos_v1_batch_active_order_statuses()
    );
  END LOOP;
  PERFORM 1
  FROM public.wos_production_tasks task
  WHERE task.id = ANY(p_source_task_ids)
  ORDER BY task.id
  FOR UPDATE;
  IF EXISTS (
    SELECT 1
    FROM public.wos_production_tasks task
    WHERE task.id = ANY(p_source_task_ids)
      AND task.execution_sealed
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_EXECUTION_SEALED_OR_MISSING'
      USING ERRCODE = 'PT409';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.wos_task_material_allocations allocation
    WHERE allocation.task_id = ANY(p_source_task_ids)
  ) THEN
    RAISE EXCEPTION 'WOS_TASK_RESTRUCTURE_REQUIRES_UNALLOCATED_MATERIAL'
      USING ERRCODE = 'PT409';
  END IF;
  RETURN public.wos_v1_task_merge_legacy_1600(
    p_request_id, p_source_task_ids, p_note
  );
END;
$task_merge_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_merge(
  uuid, uuid[], text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_merge(
  uuid, uuid[], text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_task_order_read(
  p_order_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $task_order_read_wrapper$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_result jsonb;
  v_task jsonb;
  v_tasks jsonb := '[]'::jsonb;
  v_task_id uuid;
  v_task_status text;
  v_material_ready boolean;
  v_execution_sealed boolean;
  v_release_id uuid;
  v_run_id uuid;
  v_candidate_release_id uuid;
  v_eligibility jsonb;
  v_can_start boolean := false;
  v_can_resume boolean := false;
  v_terminal boolean;
  v_capabilities jsonb;
BEGIN
  v_result := public.wos_v1_task_order_read_legacy_1600(p_order_id);
  SELECT * INTO v_actor
  FROM public.wos_v1_batch_actor(
    ARRAY['admin', 'manager', 'sales', 'operator']
  );
  v_terminal := COALESCE(v_result #>> '{order,workflowStatus}', '')
    IN ('CLOSED', 'CANCELLED');

  FOR v_task IN
    SELECT value
    FROM jsonb_array_elements(COALESCE(v_result -> 'tasks', '[]'::jsonb))
  LOOP
    v_task_id := (v_task ->> 'id')::uuid;
    v_task_status := v_task ->> 'status';
    v_material_ready := COALESCE((v_task ->> 'materialReady')::boolean, false);
    SELECT task.execution_sealed
    INTO v_execution_sealed
    FROM public.wos_production_tasks task
    WHERE task.id = v_task_id;
    SELECT release.id
    INTO v_release_id
    FROM public.wos_task_releases release
    WHERE release.task_id = v_task_id
      AND release.status = 'ACTIVE'
    LIMIT 1;
    SELECT run.id
    INTO v_run_id
    FROM public.wos_task_runs run
    WHERE run.task_id = v_task_id
      AND run.ended_at IS NULL
    LIMIT 1;
    v_candidate_release_id := NULL;
    v_eligibility := NULL;
    IF v_task_status = 'PAUSED' AND v_run_id IS NOT NULL THEN
      SELECT release.id
      INTO v_candidate_release_id
      FROM public.wos_task_runs run
      JOIN public.wos_task_releases release
        ON release.task_id = run.task_id
        AND release.status = 'ACTIVE'
        AND release.id IN (run.resume_release_id, run.release_id)
      WHERE run.id = v_run_id
      ORDER BY (release.id = run.resume_release_id) DESC
      LIMIT 1;
    END IF;
    v_can_start := false;
    v_can_resume := false;
    IF NOT v_terminal AND v_execution_sealed IS NOT TRUE THEN
      IF v_task_status = 'RELEASED' AND v_release_id IS NOT NULL THEN
        v_eligibility := public.wos_v1_task_execution_eligibility(
          v_task_id, v_release_id, NULL, NULL
        );
        v_can_start := COALESCE(
          (v_eligibility ->> 'eligible')::boolean,
          false
        );
      ELSIF v_task_status = 'PAUSED' AND v_run_id IS NOT NULL THEN
        v_eligibility := public.wos_v1_task_execution_eligibility(
          v_task_id, v_candidate_release_id, v_run_id, NULL
        );
        v_can_resume := COALESCE(
          (v_eligibility ->> 'eligible')::boolean,
          false
        );
      END IF;
    END IF;
    v_tasks := v_tasks || jsonb_build_array(
      v_task || jsonb_build_object(
        'executionSealed', COALESCE(v_execution_sealed, false),
        'canStart', v_can_start,
        'canResume', v_can_resume,
        'canManageMaterial',
          NOT v_terminal
          AND v_execution_sealed IS NOT TRUE
          AND v_actor.role IN ('manager', 'admin')
          AND v_task_status NOT IN ('COMPLETED', 'SHORT_CLOSED', 'CANCELLED'),
        'canSchedule',
          NOT v_terminal
          AND v_execution_sealed IS NOT TRUE
          AND v_actor.role IN ('operator', 'manager', 'admin')
          AND v_material_ready
          AND v_task_status IN ('MATERIAL_READY', 'SCHEDULED', 'PAUSED'),
        'canRelease',
          NOT v_terminal
          AND v_execution_sealed IS NOT TRUE
          AND v_actor.role IN ('manager', 'admin')
          AND v_material_ready
          AND v_task_status IN ('MATERIAL_READY', 'SCHEDULED', 'PAUSED'),
        'canPrepareInsertion',
          NOT v_terminal
          AND v_execution_sealed IS NOT TRUE
          AND v_actor.role IN ('manager', 'admin')
          AND v_task_status IN ('RELEASED', 'SCHEDULED'),
        'eligibilityReason',
          CASE
            WHEN v_eligibility IS NULL THEN NULL
            ELSE v_eligibility ->> 'reason'
          END
      )
    );
  END LOOP;

  v_capabilities := COALESCE(v_result -> 'capabilities', '{}'::jsonb);
  IF v_terminal THEN
    v_capabilities := v_capabilities || jsonb_build_object(
      'canManageTasks', false,
      'canRelease', false,
      'canExecute', false,
      'canShortClose', false,
      'canShip', false,
      'canCloseOrder', false
    );
  END IF;
  RETURN v_result
    || jsonb_build_object('tasks', v_tasks)
    || jsonb_build_object('capabilities', v_capabilities);
END;
$task_order_read_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_task_order_read(
  uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_task_order_read(
  uuid
) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';

