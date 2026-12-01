-- WOS V1 normal workshop document review to material preparation.
-- Forward-only and non-destructive. Production requires the explicit gate
-- below and a separate owner authorization bound to this exact file.
BEGIN;

DO $guard$
DECLARE
  v_definition text;
BEGIN
  IF current_setting(
    'wos_v1.workshop_review_to_material_authorized',
    true
  ) IS DISTINCT FROM 'YES' THEN
    RAISE EXCEPTION
      'WOS_WORKSHOP_REVIEW_TO_MATERIAL_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;

  IF to_regclass('public.wos_production_orders') IS NULL
    OR to_regclass('public.wos_operator_action_receipts') IS NULL
    OR to_regclass('public.wos_workshop_inbox') IS NULL
    OR to_regclass('public.wos_submission_receipts') IS NULL
    OR to_regclass('public.wos_reference_images') IS NULL
    OR to_regprocedure(
      'public.wos_operator_order_action(uuid,integer,uuid,text,text)'
    ) IS NULL
  THEN
    RAISE EXCEPTION 'WOS_WORKSHOP_REVIEW_TO_MATERIAL_DEPENDENCIES_MISSING'
      USING ERRCODE = '55000';
  END IF;

  IF to_regclass(
    'public.wos_operator_review_documents_migration_snapshots'
  ) IS NOT NULL THEN
    RAISE EXCEPTION 'WOS_WORKSHOP_REVIEW_TO_MATERIAL_ALREADY_INSTALLED'
      USING ERRCODE = '55000';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint constraint_row
    WHERE constraint_row.conrelid =
        'public.wos_operator_action_receipts'::regclass
      AND constraint_row.conname =
        'wos_operator_action_receipts_action_check'
      AND constraint_row.contype = 'c'
  ) THEN
    RAISE EXCEPTION 'WOS_OPERATOR_ACTION_CONSTRAINT_MISSING'
      USING ERRCODE = '55000';
  END IF;

  SELECT pg_get_functiondef(function_row.oid)
  INTO v_definition
  FROM pg_catalog.pg_proc function_row
  WHERE function_row.oid =
    'public.wos_operator_order_action(uuid,integer,uuid,text,text)'::regprocedure;

  IF v_definition IS NULL
    OR v_definition NOT LIKE '%RETURN_FOR_INFORMATION%'
    OR v_definition NOT LIKE '%WORKSHOP_REVIEW%'
  THEN
    RAISE EXCEPTION 'WOS_OPERATOR_ACTION_DEFINITION_UNEXPECTED'
      USING ERRCODE = '55000';
  END IF;
END;
$guard$;

CREATE TABLE public.wos_operator_review_documents_migration_snapshots (
  object_name text PRIMARY KEY,
  definition text NOT NULL,
  owner_name text NOT NULL,
  captured_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

REVOKE ALL ON TABLE public.wos_operator_review_documents_migration_snapshots
  FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO public.wos_operator_review_documents_migration_snapshots (
  object_name,
  definition,
  owner_name
)
SELECT
  function_row.oid::regprocedure::text,
  pg_get_functiondef(function_row.oid),
  owner_row.rolname
FROM pg_catalog.pg_proc function_row
JOIN pg_catalog.pg_roles owner_row ON owner_row.oid = function_row.proowner
WHERE function_row.oid =
  'public.wos_operator_order_action(uuid,integer,uuid,text,text)'::regprocedure;

INSERT INTO public.wos_operator_review_documents_migration_snapshots (
  object_name,
  definition,
  owner_name
) VALUES (
  '__migration_guard__',
  'DATA_RETAINING_ROLLBACK_GUARD',
  current_user
);

ALTER TABLE public.wos_operator_action_receipts
  DROP CONSTRAINT wos_operator_action_receipts_action_check;
ALTER TABLE public.wos_operator_action_receipts
  ADD CONSTRAINT wos_operator_action_receipts_action_check
  CHECK (
    action IN (
      'ACCEPT',
      'REVIEW_DOCUMENTS',
      'RETURN_FOR_INFORMATION'
    )
  );

CREATE OR REPLACE FUNCTION public.wos_operator_order_action(
  p_order_id uuid,
  p_expected_version integer,
  p_request_id uuid,
  p_action text,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $operator$
DECLARE
  v_actor public.profiles%ROWTYPE;
  v_profile_count integer;
  v_order public.wos_production_orders%ROWTYPE;
  v_prior public.wos_operator_action_receipts%ROWTYPE;
  v_fingerprint text;
  v_next_status text;
  v_row_count integer;
  v_response jsonb;
  v_image_count integer;
  v_image_categories text[];
BEGIN
  IF auth.uid() IS NULL
    OR p_order_id IS NULL
    OR p_request_id IS NULL
    OR p_expected_version IS NULL
    OR p_expected_version < 2
    OR p_action NOT IN (
      'ACCEPT',
      'REVIEW_DOCUMENTS',
      'RETURN_FOR_INFORMATION'
    )
    OR p_reason IS NULL
    OR length(btrim(p_reason)) NOT BETWEEN 10 AND 500
  THEN
    RAISE EXCEPTION 'INVALID_INPUT' USING ERRCODE = '22023';
  END IF;

  SELECT count(*)::integer INTO v_profile_count
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'operator');
  IF v_profile_count <> 1 THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_actor
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'operator');

  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'orderId', p_order_id,
    'expectedVersion', p_expected_version,
    'requestId', p_request_id,
    'action', p_action,
    'reason', btrim(p_reason)
  )::text, 'UTF8')), 'hex');

  PERFORM pg_advisory_xact_lock(
    hashtextextended('wos-v1-order:' || p_order_id::text, 0)
  );

  SELECT * INTO v_order
  FROM public.wos_production_orders production_order
  WHERE production_order.id = p_order_id
    AND production_order.organization_id = v_actor.org_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_AUTHORIZED' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_prior
  FROM public.wos_operator_action_receipts receipt
  WHERE receipt.request_id = p_request_id;
  IF FOUND THEN
    IF v_prior.organization_id <> v_actor.org_id
      OR v_prior.order_id <> p_order_id
      OR v_prior.actor_profile_id <> v_actor.id
      OR v_prior.action <> p_action
      OR v_prior.expected_version <> p_expected_version
      OR v_prior.payload_fingerprint <> v_fingerprint
    THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = '23505';
    END IF;
    RETURN v_prior.response_json ||
      jsonb_build_object('status', 'REPLAYED');
  END IF;

  IF v_order.version <> p_expected_version THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.wos_workshop_inbox inbox
    JOIN public.wos_submission_receipts receipt
      ON receipt.id = inbox.submission_id
    WHERE inbox.order_id = p_order_id
      AND inbox.organization_id = v_actor.org_id
      AND receipt.order_id = p_order_id
      AND receipt.organization_id = v_actor.org_id
      AND inbox.workflow_status = 'SUBMITTED'
      AND receipt.source_revision = inbox.source_revision
      AND receipt.source_version_label = inbox.source_version_label
      AND (
        (
          v_order.workflow_status = 'SUBMITTED'
          AND inbox.source_revision + 1 = v_order.version
          AND inbox.source_version_label = v_order.version_label
        )
        OR (
          v_order.workflow_status <> 'SUBMITTED'
          AND inbox.source_revision + 1 < v_order.version
        )
      )
  ) THEN
    RAISE EXCEPTION 'SOURCE_RECEIPT_MISMATCH' USING ERRCODE = 'PT409';
  END IF;

  IF p_action = 'ACCEPT' THEN
    IF v_order.workflow_status <> 'SUBMITTED' THEN
      RAISE EXCEPTION 'INVALID_TRANSITION' USING ERRCODE = 'PT409';
    END IF;
    v_next_status := 'WORKSHOP_REVIEW';
  ELSIF p_action = 'REVIEW_DOCUMENTS' THEN
    IF v_order.workflow_status <> 'WORKSHOP_REVIEW' THEN
      RAISE EXCEPTION 'INVALID_TRANSITION' USING ERRCODE = 'PT409';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.wos_blockers blocker
      WHERE blocker.organization_id = v_actor.org_id
        AND blocker.entity_type = 'PRODUCTION_ORDER'
        AND blocker.entity_id = p_order_id
        AND blocker.blocker_code = 'P2_DOCUMENTS_INCOMPLETE'
        AND blocker.blocker_category = 'DOCUMENT'
        AND blocker.status = 'OPEN'
    ) THEN
      RAISE EXCEPTION 'DOCUMENT_BLOCKER_OPEN' USING ERRCODE = 'PT409';
    END IF;

    SELECT
      count(*)::integer,
      array_agg(DISTINCT image.category ORDER BY image.category)
    INTO v_image_count, v_image_categories
    FROM public.wos_reference_images image
    WHERE image.organization_id = v_actor.org_id
      AND image.entity_type = 'PRODUCTION_ORDER'
      AND image.entity_id = p_order_id
      AND image.version_label = v_order.version_label
      AND image.image_status = 'READY'
      AND image.superseded_at IS NULL
      AND image.storage_bucket = 'wos-private'
      AND NOT EXISTS (
        SELECT 1
        FROM public.wos_reference_images newer
        WHERE newer.supersedes_image_id = image.id
          AND newer.image_status = 'READY'
      );

    IF v_image_count <> 4
      OR v_image_categories IS DISTINCT FROM ARRAY[
        'CUSTOMER_APPROVED_SAMPLE',
        'FILM_PATTERN',
        'PRODUCT',
        'SIGNED_SAMPLE'
      ]::text[]
    THEN
      RAISE EXCEPTION 'CURRENT_VERSION_IMAGE_SET_MISMATCH'
        USING ERRCODE = 'PT409';
    END IF;

    v_next_status := 'WAITING_MATERIAL';
  ELSE
    IF v_order.workflow_status NOT IN ('SUBMITTED', 'WORKSHOP_REVIEW') THEN
      RAISE EXCEPTION 'INVALID_TRANSITION' USING ERRCODE = 'PT409';
    END IF;
    v_next_status := 'NEEDS_INFORMATION';
  END IF;

  UPDATE public.wos_production_orders
  SET workflow_status = v_next_status,
      version = version + 1,
      updated_at = clock_timestamp()
  WHERE id = p_order_id
    AND organization_id = v_actor.org_id
    AND version = p_expected_version
    AND workflow_status = v_order.workflow_status;
  GET DIAGNOSTICS v_row_count = ROW_COUNT;
  IF v_row_count <> 1 THEN
    RAISE EXCEPTION 'VERSION_CONFLICT' USING ERRCODE = 'PT409';
  END IF;

  IF p_action = 'RETURN_FOR_INFORMATION' THEN
    INSERT INTO public.wos_blockers (
      organization_id,
      entity_type,
      entity_id,
      blocker_code,
      blocker_category,
      description,
      status,
      opened_by_profile_id
    ) VALUES (
      v_actor.org_id,
      'PRODUCTION_ORDER',
      p_order_id,
      'P2_DOCUMENTS_INCOMPLETE',
      'DOCUMENT',
      btrim(p_reason),
      'OPEN',
      v_actor.id
    );
  END IF;

  INSERT INTO public.wos_status_history (
    organization_id,
    entity_type,
    entity_id,
    previous_status,
    next_status,
    actor_profile_id,
    actor_role,
    reason_code,
    note,
    metadata
  ) VALUES (
    v_actor.org_id,
    'PRODUCTION_ORDER',
    p_order_id,
    v_order.workflow_status,
    v_next_status,
    v_actor.id,
    v_actor.role,
    'P2_OPERATOR_' || p_action,
    btrim(p_reason),
    jsonb_build_object(
      'requestId', p_request_id,
      'expectedVersion', p_expected_version,
      'newVersion', p_expected_version + 1,
      'versionLabel', v_order.version_label,
      'canStart', false
    )
  );

  v_response := jsonb_build_object(
    'status', 'APPLIED',
    'orderId', p_order_id,
    'requestId', p_request_id,
    'expectedVersion', p_expected_version,
    'version', p_expected_version + 1,
    'versionLabel', v_order.version_label,
    'workflowStatus', v_next_status,
    'canStart', false
  );

  INSERT INTO public.wos_operator_action_receipts (
    request_id,
    organization_id,
    order_id,
    actor_profile_id,
    action,
    expected_version,
    payload_fingerprint,
    response_json
  ) VALUES (
    p_request_id,
    v_actor.org_id,
    p_order_id,
    v_actor.id,
    p_action,
    p_expected_version,
    v_fingerprint,
    v_response
  );

  RETURN v_response;
END;
$operator$;

COMMIT;

NOTIFY pgrst, 'reload schema';
