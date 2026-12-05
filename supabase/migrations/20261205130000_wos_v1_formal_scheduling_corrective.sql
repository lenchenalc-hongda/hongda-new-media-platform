-- WOS formal scheduling V1 corrective migration.
--
-- Preserves the installed scheduling migration and adds:
-- 1. independent acceptance cancellation metadata;
-- 2. an atomic active-worker-set guard shared by assignment and publish;
-- 3. a database write gate for data-retaining stop-write operations.

BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN (
    'wos_prod_bootstrap_ci',
    'wos_v1_formal_scheduling_fresh_ci',
    'wos_v1_formal_scheduling_upgrade_ci'
  )
    AND current_setting(
      'wos_v1.formal_scheduling_corrective_authorized',
      true
    ) IS DISTINCT FROM 'YES'
  THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_CORRECTIVE_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass('public.wos_v1_scheduling_acceptances') IS NULL
    OR to_regclass('public.wos_production_schedule_revisions') IS NULL
    OR to_regclass('public.wos_v1_scheduling_receipts') IS NULL
    OR to_regclass('public.wos_production_assignments') IS NULL
    OR to_regprocedure(
      'public.wos_v1_invalidate_current_schedule(uuid,uuid,uuid,text)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'WOS_V1_FORMAL_SCHEDULING_CORRECTIVE_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

ALTER TABLE public.wos_v1_scheduling_acceptances
  ADD COLUMN IF NOT EXISTS cancel_reason text
    CHECK (cancel_reason IS NULL OR length(cancel_reason) <= 500),
  ADD COLUMN IF NOT EXISTS cancelled_by_profile_id uuid
    REFERENCES public.profiles(id);

CREATE TABLE IF NOT EXISTS public.wos_v1_scheduling_write_gate (
  gate_name text PRIMARY KEY
    CHECK (gate_name = 'FORMAL_SCHEDULING_V1'),
  enabled boolean NOT NULL,
  updated_by_profile_id uuid REFERENCES public.profiles(id),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

INSERT INTO public.wos_v1_scheduling_write_gate (
  gate_name,
  enabled
) VALUES (
  'FORMAL_SCHEDULING_V1',
  true
)
ON CONFLICT (gate_name) DO NOTHING;

ALTER TABLE public.wos_v1_scheduling_write_gate ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.wos_v1_scheduling_write_gate
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_require_formal_scheduling_writes()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $gate$
DECLARE
  v_enabled boolean;
BEGIN
  SELECT gate.enabled
  INTO v_enabled
  FROM public.wos_v1_scheduling_write_gate gate
  WHERE gate.gate_name = 'FORMAL_SCHEDULING_V1'
  FOR SHARE;

  IF v_enabled IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULING_WRITES_STOPPED'
      USING ERRCODE = 'PT409';
  END IF;
END;
$gate$;

REVOKE ALL ON FUNCTION public.wos_v1_require_formal_scheduling_writes()
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_receipt_write_gate()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $receipt_gate$
BEGIN
  PERFORM public.wos_v1_require_formal_scheduling_writes();
  RETURN NEW;
END;
$receipt_gate$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_receipt_write_gate()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS wos_v1_schedule_receipt_write_gate
  ON public.wos_v1_scheduling_receipts;
CREATE TRIGGER wos_v1_schedule_receipt_write_gate
BEFORE INSERT
ON public.wos_v1_scheduling_receipts
FOR EACH ROW
EXECUTE FUNCTION public.wos_v1_schedule_receipt_write_gate();

CREATE OR REPLACE FUNCTION public.wos_v1_assignment_active_worker_set_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $assignment_workers$
DECLARE
  v_worker_ids uuid[];
  v_active_count integer;
BEGIN
  IF NEW.status <> 'ACTIVE' THEN
    RETURN NEW;
  END IF;

  PERFORM public.wos_v1_require_formal_scheduling_writes();

  SELECT ARRAY(
    SELECT worker_id
    FROM unnest(
      ARRAY[NEW.primary_worker_id]
      || COALESCE(NEW.assistant_worker_ids, ARRAY[]::uuid[])
    ) selected(worker_id)
    ORDER BY worker_id
  ) INTO v_worker_ids;

  IF cardinality(v_worker_ids) > 21
    OR cardinality(v_worker_ids) <> (
      SELECT count(DISTINCT worker_id)
      FROM unnest(v_worker_ids) selected(worker_id)
    )
    OR NEW.primary_worker_id = ANY(
      COALESCE(NEW.assistant_worker_ids, ARRAY[]::uuid[])
    )
  THEN
    RAISE EXCEPTION 'WOS_V1_ASSIGNMENT_WORKER_SELECTION_INVALID'
      USING ERRCODE = '22023';
  END IF;

  -- Lock the complete candidate set in one deterministic order before
  -- validating active membership. A concurrent deactivation either commits
  -- first and is observed here, or waits and sees the new ACTIVE assignment.
  PERFORM worker.id
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = NEW.organization_id
    AND worker.id = ANY(v_worker_ids)
  ORDER BY worker.id
  FOR SHARE;

  SELECT count(*)
  INTO v_active_count
  FROM public.wos_workshop_workers worker
  WHERE worker.organization_id = NEW.organization_id
    AND worker.is_active = true
    AND worker.id = ANY(v_worker_ids);

  IF v_active_count <> cardinality(v_worker_ids) THEN
    RAISE EXCEPTION 'WOS_V1_ASSIGNMENT_WORKER_NOT_ACTIVE_OR_CROSS_ORG'
      USING ERRCODE = 'PT409';
  END IF;

  RETURN NEW;
END;
$assignment_workers$;

REVOKE ALL ON FUNCTION public.wos_v1_assignment_active_worker_set_guard()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS wos_v1_assignment_active_worker_set_guard
  ON public.wos_production_assignments;
CREATE TRIGGER wos_v1_assignment_active_worker_set_guard
BEFORE INSERT OR UPDATE OF primary_worker_id, assistant_worker_ids, status
ON public.wos_production_assignments
FOR EACH ROW
EXECUTE FUNCTION public.wos_v1_assignment_active_worker_set_guard();

CREATE OR REPLACE FUNCTION public.wos_v1_invalidate_current_schedule(
  p_order_id uuid,
  p_organization_id uuid,
  p_actor_profile_id uuid,
  p_reason text
) RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $invalidate_schedule$
DECLARE
  v_revision public.wos_production_schedule_revisions%ROWTYPE;
  v_reason text := left(COALESCE(NULLIF(btrim(p_reason), ''), 'Schedule invalidated.'), 500);
BEGIN
  SELECT * INTO v_revision
  FROM public.wos_production_schedule_revisions revision
  WHERE revision.organization_id = p_organization_id
    AND revision.order_id = p_order_id
    AND revision.status = 'CURRENT'
  FOR UPDATE;

  IF NOT FOUND THEN
    UPDATE public.wos_v1_scheduling_acceptances acceptance
    SET status = 'CANCELLED',
        cancelled_at = clock_timestamp(),
        cancelled_by_profile_id = p_actor_profile_id,
        cancel_reason = v_reason
    WHERE acceptance.organization_id = p_organization_id
      AND acceptance.order_id = p_order_id
      AND acceptance.status = 'CURRENT';
    RETURN NULL;
  END IF;

  UPDATE public.wos_production_schedule_resources resource
  SET status = 'RELEASED',
      released_at = clock_timestamp()
  WHERE resource.organization_id = p_organization_id
    AND resource.schedule_revision_id = v_revision.id
    AND resource.status = 'ACTIVE';

  UPDATE public.wos_production_schedule_revisions
  SET status = 'CANCELLED',
      cancelled_at = clock_timestamp(),
      cancel_reason = v_reason
  WHERE id = v_revision.id
    AND status = 'CURRENT';

  UPDATE public.wos_v1_scheduling_acceptances acceptance
  SET status = 'CANCELLED',
      cancelled_at = clock_timestamp(),
      cancelled_by_profile_id = p_actor_profile_id,
      cancel_reason = v_reason
  WHERE acceptance.organization_id = p_organization_id
    AND acceptance.order_id = p_order_id
    AND acceptance.status = 'CURRENT';

  RETURN v_revision.id;
END;
$invalidate_schedule$;

REVOKE ALL ON FUNCTION public.wos_v1_invalidate_current_schedule(
  uuid, uuid, uuid, text
) FROM PUBLIC, anon, authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
