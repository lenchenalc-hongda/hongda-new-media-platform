\set ON_ERROR_STOP 1

DO $$
DECLARE
  workspace jsonb;
BEGIN
  IF (
    SELECT before_fingerprint
    FROM public.wos_formal_upgrade_evidence
    WHERE id = 1
  ) IS DISTINCT FROM public.wos_formal_upgrade_fingerprint()
  THEN
    RAISE EXCEPTION 'FORMAL_SCHEDULING_UPGRADE_CHANGED_BUSINESS_DATA';
  END IF;

  IF (
    SELECT workflow_status
    FROM public.wos_production_orders
    WHERE id = '33333333-3333-4333-8333-333333333333'
  ) <> 'READY_TO_START'
    OR (SELECT count(*) FROM public.wos_production_assignment_history) <> 0
    OR (SELECT count(*) FROM public.wos_v1_start_releases) <> 1
    OR (SELECT count(*) FROM public.wos_v1_m2_receipts) <> 1
    OR (SELECT count(*) FROM public.wos_reference_images) <> 4
  THEN
    RAISE EXCEPTION 'FORMAL_SCHEDULING_UPGRADE_RECORD_COUNT_INVALID';
  END IF;

  IF to_regclass('public.wos_v1_scheduling_write_gate') IS NULL
    OR to_regprocedure(
      'public.wos_v1_require_formal_scheduling_writes()'
    ) IS NULL
    OR NOT EXISTS (
      SELECT 1
      FROM pg_trigger
      WHERE tgname = 'wos_v1_assignment_active_worker_set_guard'
        AND NOT tgisinternal
    )
    OR NOT EXISTS (
      SELECT 1
      FROM pg_trigger
      WHERE tgname = 'wos_v1_block_unscheduled_start_release'
        AND NOT tgisinternal
    )
  THEN
    RAISE EXCEPTION 'FORMAL_SCHEDULING_UPGRADE_SCHEMA_INVALID';
  END IF;

  PERFORM set_config(
    'request.jwt.claim.sub',
    '80808080-8080-4080-8080-808080808080',
    false
  );
  workspace := public.wos_v1_production_order_workspace(
    'PENDING_START',
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    50
  );
  IF workspace->>'stage' <> 'PENDING_START'
    OR jsonb_array_length(workspace->'items') <> 1
    OR workspace#>>'{items,0,id}' <>
      '33333333-3333-4333-8333-333333333333'
  THEN
    RAISE EXCEPTION 'FORMAL_SCHEDULING_UPGRADE_STAGE_READ_FAILED: %',
      workspace;
  END IF;
END;
$$;

SELECT 'WOS_V1_FORMAL_SCHEDULING_UPGRADE_FROM_PR321_WITH_DATA=PASS';
