BEGIN;

CREATE TABLE IF NOT EXISTS
  public.wos_v1_scheduling_request_bindings (
    request_id uuid PRIMARY KEY,
    organization_id uuid NOT NULL,
    operation text NOT NULL
      CHECK (operation IN ('PUBLISH_SCHEDULE', 'RESCHEDULE_SCHEDULE')),
    expected_configuration_revision integer NOT NULL
      CHECK (expected_configuration_revision > 0),
    payload_fingerprint text NOT NULL
      CHECK (payload_fingerprint ~ '^[a-f0-9]{64}$'),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp()
  );

ALTER TABLE public.wos_v1_scheduling_request_bindings
  ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.wos_v1_scheduling_request_bindings
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_publish_internal_v3(
  p_operation text,
  p_order_id uuid,
  p_expected_version integer,
  p_expected_schedule_revision integer,
  p_request_id uuid,
  p_machine_id uuid,
  p_expected_configuration_revision integer,
  p_requested_start timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $publish_v3$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_machine public.wos_production_machines%ROWTYPE;
  v_assistants uuid[];
  v_note text := NULLIF(btrim(COALESCE(p_note, '')), '');
  v_fingerprint text;
  v_binding public.wos_v1_scheduling_request_bindings%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL
    OR p_operation NOT IN ('PUBLISH_SCHEDULE', 'RESCHEDULE_SCHEDULE')
    OR p_order_id IS NULL
    OR p_request_id IS NULL
    OR p_machine_id IS NULL
    OR p_expected_configuration_revision IS NULL
    OR p_expected_configuration_revision < 1
    OR p_requested_start IS NULL
    OR p_primary_worker_id IS NULL
    OR p_planned_quantity IS NULL
    OR p_planned_quantity <= 0
    OR p_expected_version IS NULL
    OR p_expected_version NOT BETWEEN 1 AND 2147483646
    OR (v_note IS NOT NULL AND length(v_note) > 500)
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PUBLISH_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND OR v_profile.role NOT IN ('admin', 'manager', 'operator') THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PUBLISH_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;

  SELECT ARRAY(
    SELECT DISTINCT unnest(
      COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[])
    )
    ORDER BY 1
  ) INTO v_assistants;

  IF cardinality(v_assistants) <> cardinality(
      COALESCE(p_assistant_worker_ids, ARRAY[]::uuid[])
    )
    OR cardinality(v_assistants) > 20
    OR p_primary_worker_id = ANY(v_assistants)
    OR (
      p_operation = 'PUBLISH_SCHEDULE'
      AND p_expected_schedule_revision IS NOT NULL
    )
    OR (
      p_operation = 'RESCHEDULE_SCHEDULE'
      AND (
        p_expected_schedule_revision IS NULL
        OR p_expected_schedule_revision < 1
        OR v_note IS NULL
        OR length(v_note) < 5
      )
    )
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PUBLISH_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'operation', p_operation,
    'orderId', p_order_id,
    'expectedVersion', p_expected_version,
    'expectedScheduleRevision', p_expected_schedule_revision,
    'machineId', p_machine_id,
    'expectedConfigurationRevision', p_expected_configuration_revision,
    'requestedStart', p_requested_start,
    'primaryWorkerId', p_primary_worker_id,
    'assistantWorkerIds', to_jsonb(v_assistants),
    'plannedQuantity', p_planned_quantity,
    'note', v_note
  )::text, 'UTF8')), 'hex');

  PERFORM pg_advisory_xact_lock(
    hashtextextended(
      'wos-v1-schedule-request:' || p_request_id::text,
      0
    )
  );

  SELECT * INTO v_binding
  FROM public.wos_v1_scheduling_request_bindings binding
  WHERE binding.request_id = p_request_id;
  IF FOUND THEN
    IF v_binding.organization_id <> v_profile.org_id
      OR v_binding.operation <> p_operation
      OR v_binding.expected_configuration_revision
        <> p_expected_configuration_revision
      OR v_binding.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'WOS_V1_SCHEDULING_IDEMPOTENCY_CONFLICT'
        USING ERRCODE = 'PT409';
    END IF;
    RETURN public.wos_v1_schedule_publish_internal_v2(
      p_operation,
      p_order_id,
      p_expected_version,
      p_expected_schedule_revision,
      p_request_id,
      p_machine_id,
      p_requested_start,
      p_primary_worker_id,
      p_assistant_worker_ids,
      p_planned_quantity,
      p_note
    );
  END IF;

  -- A receipt created before this follow-up is still replayed by the v2
  -- transaction, including its original payload-fingerprint checks.
  IF EXISTS (
    SELECT 1
    FROM public.wos_v1_scheduling_receipts receipt
    WHERE receipt.request_id = p_request_id
  ) THEN
    RETURN public.wos_v1_schedule_publish_internal_v2(
      p_operation,
      p_order_id,
      p_expected_version,
      p_expected_schedule_revision,
      p_request_id,
      p_machine_id,
      p_requested_start,
      p_primary_worker_id,
      p_assistant_worker_ids,
      p_planned_quantity,
      p_note
    );
  END IF;

  -- The row lock keeps capacity and work windows fixed from this check through
  -- the v2 planning/write transaction. A concurrent machine save either wins
  -- first (stale preview) or waits until this complete schedule commits.
  SELECT * INTO v_machine
  FROM public.wos_production_machines machine
  WHERE machine.id = p_machine_id
    AND machine.organization_id = v_profile.org_id
  FOR SHARE;
  IF NOT FOUND OR v_machine.is_active IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;
  IF v_machine.configuration_revision
    <> p_expected_configuration_revision
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PREVIEW_STALE'
      USING ERRCODE = 'PT409';
  END IF;

  INSERT INTO public.wos_v1_scheduling_request_bindings (
    request_id,
    organization_id,
    operation,
    expected_configuration_revision,
    payload_fingerprint
  ) VALUES (
    p_request_id,
    v_profile.org_id,
    p_operation,
    p_expected_configuration_revision,
    v_fingerprint
  );

  RETURN public.wos_v1_schedule_publish_internal_v2(
    p_operation,
    p_order_id,
    p_expected_version,
    p_expected_schedule_revision,
    p_request_id,
    p_machine_id,
    p_requested_start,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_planned_quantity,
    p_note
  );
END;
$publish_v3$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_publish_internal_v3(
  text, uuid, integer, integer, uuid, uuid, integer, timestamptz, uuid,
  uuid[], integer, text
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_publish_schedule_revision_v3(
  p_order_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_machine_id uuid,
  p_expected_configuration_revision integer,
  p_requested_start timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer,
  p_note text DEFAULT NULL
) RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $publish_wrapper_v3$
  SELECT public.wos_v1_schedule_publish_internal_v3(
    'PUBLISH_SCHEDULE',
    p_order_id,
    p_expected_version,
    NULL,
    p_request_id,
    p_machine_id,
    p_expected_configuration_revision,
    p_requested_start,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_planned_quantity,
    p_note
  );
$publish_wrapper_v3$;

REVOKE ALL ON FUNCTION public.wos_v1_publish_schedule_revision_v3(
  uuid, integer, uuid, uuid, integer, timestamptz, uuid, uuid[], integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_publish_schedule_revision_v3(
  uuid, integer, uuid, uuid, integer, timestamptz, uuid, uuid[], integer, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_reschedule_schedule_revision_v3(
  p_order_id uuid,
  p_expected_version integer,
  p_expected_schedule_revision integer,
  p_request_id uuid,
  p_machine_id uuid,
  p_expected_configuration_revision integer,
  p_requested_start timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer,
  p_note text
) RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $reschedule_wrapper_v3$
  SELECT public.wos_v1_schedule_publish_internal_v3(
    'RESCHEDULE_SCHEDULE',
    p_order_id,
    p_expected_version,
    p_expected_schedule_revision,
    p_request_id,
    p_machine_id,
    p_expected_configuration_revision,
    p_requested_start,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_planned_quantity,
    p_note
  );
$reschedule_wrapper_v3$;

REVOKE ALL ON FUNCTION public.wos_v1_reschedule_schedule_revision_v3(
  uuid, integer, integer, uuid, uuid, integer, timestamptz, uuid, uuid[],
  integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_reschedule_schedule_revision_v3(
  uuid, integer, integer, uuid, uuid, integer, timestamptz, uuid, uuid[],
  integer, text
) TO authenticated;

-- Mixed-version clients must move to v3. The v2 signatures cannot carry the
-- preview's configuration revision and therefore must not remain callable.
REVOKE EXECUTE ON FUNCTION public.wos_v1_publish_schedule_revision_v2(
  uuid, integer, uuid, uuid, timestamptz, uuid, uuid[], integer, text
) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.wos_v1_reschedule_schedule_revision_v2(
  uuid, integer, integer, uuid, uuid, timestamptz, uuid, uuid[], integer, text
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_schedule_assert_legacy_interval(
  p_machine_id uuid,
  p_requested_start timestamptz,
  p_scheduled_end timestamptz,
  p_planned_quantity integer
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $legacy_interval$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_machine public.wos_production_machines%ROWTYPE;
  v_plan jsonb;
  v_window_count integer;
  v_weekday_count integer;
BEGIN
  IF auth.uid() IS NULL
    OR p_machine_id IS NULL
    OR p_requested_start IS NULL
    OR p_scheduled_end IS NULL
    OR p_planned_quantity IS NULL
    OR p_planned_quantity <= 0
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PUBLISH_INPUT_INVALID'
      USING ERRCODE = '22023';
  END IF;

  SELECT profile.* INTO v_profile
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
  LIMIT 1;
  IF NOT FOUND OR v_profile.role NOT IN ('admin', 'manager', 'operator') THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PUBLISH_FORBIDDEN'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_machine
  FROM public.wos_production_machines machine
  WHERE machine.id = p_machine_id
    AND machine.organization_id = v_profile.org_id
  FOR SHARE;
  IF NOT FOUND OR v_machine.is_active IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  SELECT
    count(*)::integer,
    count(DISTINCT schedule_window.weekday)::integer
  INTO v_window_count, v_weekday_count
  FROM public.wos_production_machine_windows schedule_window
  WHERE schedule_window.organization_id = v_profile.org_id
    AND schedule_window.machine_id = p_machine_id;
  IF v_window_count = 0 THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_WORK_WINDOWS_MISSING'
      USING ERRCODE = 'PT409';
  END IF;
  IF v_window_count <> v_weekday_count THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_MACHINE_VERSIONED_RPC_REQUIRED'
      USING ERRCODE = 'PT409';
  END IF;

  v_plan := public.wos_v1_schedule_plan(
    v_profile.org_id,
    p_machine_id,
    p_requested_start,
    p_planned_quantity
  );
  IF p_scheduled_end <= p_requested_start
    OR (v_plan ->> 'scheduledEnd')::timestamptz > p_scheduled_end
  THEN
    RAISE EXCEPTION 'WOS_V1_SCHEDULE_PLAN_END_MISMATCH'
      USING ERRCODE = 'PT409';
  END IF;
END;
$legacy_interval$;

REVOKE ALL ON FUNCTION public.wos_v1_schedule_assert_legacy_interval(
  uuid, timestamptz, timestamptz, integer
) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_publish_schedule_revision(
  p_order_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_machine_id uuid,
  p_scheduled_start timestamptz,
  p_scheduled_end timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer,
  p_note text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $legacy_publish_wrapper$
BEGIN
  PERFORM public.wos_v1_schedule_assert_legacy_interval(
    p_machine_id,
    p_scheduled_start,
    p_scheduled_end,
    p_planned_quantity
  );
  RETURN public.wos_v1_schedule_publish_internal_v2(
    'PUBLISH_SCHEDULE',
    p_order_id,
    p_expected_version,
    NULL,
    p_request_id,
    p_machine_id,
    p_scheduled_start,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_planned_quantity,
    p_note
  );
END;
$legacy_publish_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_publish_schedule_revision(
  uuid, integer, uuid, uuid, timestamptz, timestamptz, uuid, uuid[],
  integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_publish_schedule_revision(
  uuid, integer, uuid, uuid, timestamptz, timestamptz, uuid, uuid[],
  integer, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_reschedule_schedule_revision(
  p_order_id uuid,
  p_expected_version integer,
  p_expected_schedule_revision integer,
  p_request_id uuid,
  p_machine_id uuid,
  p_scheduled_start timestamptz,
  p_scheduled_end timestamptz,
  p_primary_worker_id uuid,
  p_assistant_worker_ids uuid[],
  p_planned_quantity integer,
  p_note text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $legacy_reschedule_wrapper$
BEGIN
  PERFORM public.wos_v1_schedule_assert_legacy_interval(
    p_machine_id,
    p_scheduled_start,
    p_scheduled_end,
    p_planned_quantity
  );
  RETURN public.wos_v1_schedule_publish_internal_v2(
    'RESCHEDULE_SCHEDULE',
    p_order_id,
    p_expected_version,
    p_expected_schedule_revision,
    p_request_id,
    p_machine_id,
    p_scheduled_start,
    p_primary_worker_id,
    p_assistant_worker_ids,
    p_planned_quantity,
    p_note
  );
END;
$legacy_reschedule_wrapper$;

REVOKE ALL ON FUNCTION public.wos_v1_reschedule_schedule_revision(
  uuid, integer, integer, uuid, uuid, timestamptz, timestamptz, uuid,
  uuid[], integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_reschedule_schedule_revision(
  uuid, integer, integer, uuid, uuid, timestamptz, timestamptz, uuid,
  uuid[], integer, text
) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
