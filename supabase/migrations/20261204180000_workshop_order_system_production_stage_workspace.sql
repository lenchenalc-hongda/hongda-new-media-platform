-- Read-only production-order workspace.
-- This migration does not change workflow status, business data, RLS policies,
-- grants on base tables, or any write path.

BEGIN;

CREATE OR REPLACE FUNCTION public.wos_v1_production_stage_key(
  p_status text,
  p_origin_status text DEFAULT NULL
) RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $stage_key$
  SELECT CASE
    WHEN p_status = 'SUBMITTED' THEN 'PENDING_ACCEPTANCE'
    WHEN p_status = 'WORKSHOP_REVIEW' THEN 'DOCUMENT_REVIEW'
    WHEN p_status IN ('WAITING_MATERIAL', 'READINESS_CHECK')
      THEN 'MATERIAL_PREPARATION'
    WHEN p_status = 'READY_TO_SCHEDULE' THEN 'PENDING_SCHEDULING'
    WHEN p_status IN ('SCHEDULED', 'READY_TO_START') THEN 'PENDING_START'
    WHEN p_status IN ('IN_PRODUCTION', 'PAUSED') THEN 'PRODUCTION'
    WHEN p_status IN ('PRODUCTION_COMPLETED', 'READY_FOR_SHIPMENT')
      THEN 'PENDING_SHIPMENT'
    WHEN p_status = 'CLOSED' THEN 'COMPLETED'
    WHEN p_status = 'DRAFT' THEN 'DRAFT'
    WHEN p_status = 'CANCELLED' THEN 'CANCELLED'
    WHEN p_status IN ('NEEDS_INFORMATION', 'BLOCKED') THEN
      CASE
        WHEN p_origin_status = 'SUBMITTED' THEN 'PENDING_ACCEPTANCE'
        WHEN p_origin_status = 'WORKSHOP_REVIEW' THEN 'DOCUMENT_REVIEW'
        WHEN p_origin_status IN ('WAITING_MATERIAL', 'READINESS_CHECK')
          THEN 'MATERIAL_PREPARATION'
        WHEN p_origin_status = 'READY_TO_SCHEDULE'
          THEN 'PENDING_SCHEDULING'
        WHEN p_origin_status IN ('SCHEDULED', 'READY_TO_START')
          THEN 'PENDING_START'
        WHEN p_origin_status IN ('IN_PRODUCTION', 'PAUSED')
          THEN 'PRODUCTION'
        WHEN p_origin_status IN (
          'PRODUCTION_COMPLETED',
          'READY_FOR_SHIPMENT'
        ) THEN 'PENDING_SHIPMENT'
        ELSE 'UNKNOWN'
      END
    ELSE 'UNKNOWN'
  END;
$stage_key$;

REVOKE ALL ON FUNCTION public.wos_v1_production_stage_key(text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_production_stage_key(text, text)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_production_stage_origins(
  p_order_ids uuid[]
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $stage_origins$
DECLARE
  v_profile_id uuid;
  v_org_id uuid;
  v_role text;
  v_result jsonb;
BEGIN
  IF p_order_ids IS NULL OR cardinality(p_order_ids) = 0 THEN
    RETURN '{}'::jsonb;
  END IF;
  IF cardinality(p_order_ids) > 200 THEN
    RAISE EXCEPTION 'TOO_MANY_ORDER_IDS' USING ERRCODE = '22023';
  END IF;

  SELECT profile.id, profile.org_id, profile.role
  INTO v_profile_id, v_org_id, v_role
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  LIMIT 1;

  IF v_profile_id IS NULL OR v_org_id IS NULL THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  WITH requested AS (
    SELECT DISTINCT unnest(p_order_ids) AS order_id
  ),
  scoped AS (
    SELECT production_order.id, production_order.workflow_status
    FROM public.wos_production_orders production_order
    JOIN requested ON requested.order_id = production_order.id
    WHERE production_order.organization_id = v_org_id
      AND production_order.workflow_status IN (
        'NEEDS_INFORMATION',
        'BLOCKED'
      )
      AND (
        v_role <> 'sales'
        OR production_order.created_by_profile_id = v_profile_id
        OR production_order.sales_owner_profile_id = v_profile_id
      )
  ),
  latest_origin AS (
    SELECT DISTINCT ON (history.entity_id)
      history.entity_id,
      history.previous_status
    FROM public.wos_status_history history
    JOIN scoped ON scoped.id = history.entity_id
    WHERE history.organization_id = v_org_id
      AND history.entity_type = 'PRODUCTION_ORDER'
      AND history.next_status = scoped.workflow_status
      AND NULLIF(btrim(history.previous_status), '') IS NOT NULL
    ORDER BY history.entity_id, history.created_at DESC, history.id DESC
  )
  SELECT COALESCE(
    jsonb_object_agg(
      latest_origin.entity_id::text,
      latest_origin.previous_status
    ),
    '{}'::jsonb
  )
  INTO v_result
  FROM latest_origin;

  RETURN v_result;
END;
$stage_origins$;

REVOKE ALL ON FUNCTION public.wos_v1_production_stage_origins(uuid[])
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_production_stage_origins(uuid[])
  TO authenticated;

CREATE OR REPLACE FUNCTION public.wos_v1_production_order_workspace(
  p_stage text DEFAULT 'ALL',
  p_query text DEFAULT NULL,
  p_date_from date DEFAULT NULL,
  p_date_to date DEFAULT NULL,
  p_owner_query text DEFAULT NULL,
  p_cursor_updated_at timestamptz DEFAULT NULL,
  p_cursor_id uuid DEFAULT NULL,
  p_limit integer DEFAULT 50
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $workspace$
DECLARE
  v_profile_id uuid;
  v_org_id uuid;
  v_role text;
  v_query text;
  v_owner_query text;
  v_result jsonb;
BEGIN
  IF p_stage IS NULL OR p_stage NOT IN (
    'ALL',
    'PENDING_ACCEPTANCE',
    'DOCUMENT_REVIEW',
    'MATERIAL_PREPARATION',
    'PENDING_SCHEDULING',
    'PENDING_START',
    'PRODUCTION',
    'PENDING_SHIPMENT',
    'COMPLETED',
    'CANCELLED'
  ) THEN
    RAISE EXCEPTION 'INVALID_STAGE_FILTER' USING ERRCODE = '22023';
  END IF;
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100 THEN
    RAISE EXCEPTION 'INVALID_PAGE_LIMIT' USING ERRCODE = '22023';
  END IF;
  IF (p_cursor_updated_at IS NULL) <> (p_cursor_id IS NULL) THEN
    RAISE EXCEPTION 'INVALID_PAGE_CURSOR' USING ERRCODE = '22023';
  END IF;
  IF p_date_from IS NOT NULL
    AND p_date_to IS NOT NULL
    AND p_date_from > p_date_to THEN
    RAISE EXCEPTION 'INVALID_DATE_RANGE' USING ERRCODE = '22023';
  END IF;

  v_query := NULLIF(left(btrim(COALESCE(p_query, '')), 80), '');
  v_owner_query := NULLIF(
    left(btrim(COALESCE(p_owner_query, '')), 80),
    ''
  );

  SELECT profile.id, profile.org_id, profile.role
  INTO v_profile_id, v_org_id, v_role
  FROM public.profiles profile
  WHERE profile.user_id = auth.uid()
    AND profile.is_active = true
    AND profile.role IN ('admin', 'manager', 'sales', 'operator')
  LIMIT 1;

  IF v_profile_id IS NULL OR v_org_id IS NULL THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = '42501';
  END IF;
  IF v_owner_query IS NOT NULL
    AND v_role NOT IN ('admin', 'manager') THEN
    RAISE EXCEPTION 'OWNER_FILTER_FORBIDDEN' USING ERRCODE = '42501';
  END IF;

  WITH filtered AS (
    SELECT
      production_order.*,
      CASE
        WHEN production_order.workflow_status IN (
          'NEEDS_INFORMATION',
          'BLOCKED'
        ) THEN (
          SELECT history.previous_status
          FROM public.wos_status_history history
          WHERE history.organization_id = production_order.organization_id
            AND history.entity_type = 'PRODUCTION_ORDER'
            AND history.entity_id = production_order.id
            AND history.next_status = production_order.workflow_status
            AND NULLIF(btrim(history.previous_status), '') IS NOT NULL
          ORDER BY history.created_at DESC, history.id DESC
          LIMIT 1
        )
        ELSE NULL
      END AS origin_status
    FROM public.wos_production_orders production_order
    LEFT JOIN public.profiles sales_owner
      ON sales_owner.id = production_order.sales_owner_profile_id
      AND sales_owner.org_id = production_order.organization_id
    WHERE production_order.organization_id = v_org_id
      AND (
        v_role <> 'sales'
        OR production_order.created_by_profile_id = v_profile_id
        OR production_order.sales_owner_profile_id = v_profile_id
      )
      AND (
        p_date_from IS NULL
        OR production_order.planned_ship_date >= p_date_from
      )
      AND (
        p_date_to IS NULL
        OR production_order.planned_ship_date <= p_date_to
      )
      AND (
        v_query IS NULL
        OR production_order.order_number ILIKE '%' || v_query || '%'
        OR production_order.customer_name_snapshot ILIKE '%' || v_query || '%'
        OR production_order.project_name_snapshot ILIKE '%' || v_query || '%'
        OR production_order.product_name ILIKE '%' || v_query || '%'
      )
      AND (
        v_owner_query IS NULL
        OR sales_owner.full_name ILIKE '%' || v_owner_query || '%'
      )
  ),
  classified AS (
    SELECT
      filtered.*,
      public.wos_v1_production_stage_key(
        filtered.workflow_status,
        filtered.origin_status
      ) AS stage_key
    FROM filtered
  ),
  eligible AS (
    SELECT classified.*
    FROM classified
    WHERE (
      p_stage = 'ALL'
      AND classified.workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
    ) OR (
      p_stage = 'COMPLETED'
      AND classified.workflow_status = 'CLOSED'
    ) OR (
      p_stage = 'CANCELLED'
      AND classified.workflow_status = 'CANCELLED'
    ) OR (
      p_stage NOT IN ('ALL', 'COMPLETED', 'CANCELLED')
      AND classified.workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
      AND classified.stage_key = p_stage
    )
  ),
  counted AS (
    SELECT jsonb_build_object(
      'ALL',
        count(*) FILTER (
          WHERE workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
        ),
      'PENDING_ACCEPTANCE',
        count(*) FILTER (
          WHERE workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
            AND stage_key = 'PENDING_ACCEPTANCE'
        ),
      'DOCUMENT_REVIEW',
        count(*) FILTER (
          WHERE workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
            AND stage_key = 'DOCUMENT_REVIEW'
        ),
      'MATERIAL_PREPARATION',
        count(*) FILTER (
          WHERE workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
            AND stage_key = 'MATERIAL_PREPARATION'
        ),
      'PENDING_SCHEDULING',
        count(*) FILTER (
          WHERE workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
            AND stage_key = 'PENDING_SCHEDULING'
        ),
      'PENDING_START',
        count(*) FILTER (
          WHERE workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
            AND stage_key = 'PENDING_START'
        ),
      'PRODUCTION',
        count(*) FILTER (
          WHERE workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
            AND stage_key = 'PRODUCTION'
        ),
      'PENDING_SHIPMENT',
        count(*) FILTER (
          WHERE workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
            AND stage_key = 'PENDING_SHIPMENT'
        ),
      'COMPLETED',
        count(*) FILTER (WHERE workflow_status = 'CLOSED'),
      'CANCELLED',
        count(*) FILTER (WHERE workflow_status = 'CANCELLED'),
      'UNKNOWN',
        count(*) FILTER (
          WHERE workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
            AND stage_key = 'UNKNOWN'
        )
    ) AS counts,
    count(*) FILTER (
      WHERE workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')
        AND stage_key = 'UNKNOWN'
    ) AS unknown_stage_count
    FROM classified
  ),
  page_window AS (
    SELECT
      eligible.*,
      row_number() OVER (
        ORDER BY eligible.updated_at DESC, eligible.id DESC
      ) AS page_row_number
    FROM eligible
    WHERE (
      p_cursor_updated_at IS NULL
      OR eligible.updated_at < p_cursor_updated_at
      OR (
        eligible.updated_at = p_cursor_updated_at
        AND eligible.id < p_cursor_id
      )
    )
    ORDER BY eligible.updated_at DESC, eligible.id DESC
    LIMIT p_limit + 1
  ),
  page_items AS (
    SELECT page_window.*
    FROM page_window
    WHERE page_window.page_row_number <= p_limit
  ),
  page_state AS (
    SELECT
      COALESCE(
        (SELECT jsonb_agg(
          to_jsonb(page_items)
            - 'page_row_number'
          ORDER BY page_items.updated_at DESC, page_items.id DESC
        ) FROM page_items),
        '[]'::jsonb
      ) AS items,
      EXISTS (
        SELECT 1 FROM page_window WHERE page_row_number > p_limit
      ) AS has_more,
      CASE
        WHEN EXISTS (
          SELECT 1 FROM page_window WHERE page_row_number > p_limit
        ) THEN (
          SELECT page_items.updated_at::text || '|' || page_items.id::text
          FROM page_items
          WHERE page_items.page_row_number = p_limit
        )
        ELSE NULL
      END AS next_cursor,
      (SELECT count(*) FROM eligible) AS total
  )
  SELECT jsonb_build_object(
    'stage', p_stage,
    'items', page_state.items,
    'nextCursor', page_state.next_cursor,
    'total', page_state.total,
    'counts', counted.counts,
    'unknownStageCount', counted.unknown_stage_count
  )
  INTO v_result
  FROM page_state, counted;

  RETURN v_result;
END;
$workspace$;

REVOKE ALL ON FUNCTION public.wos_v1_production_order_workspace(
  text, text, date, date, text, timestamptz, uuid, integer
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_production_order_workspace(
  text, text, date, date, text, timestamptz, uuid, integer
) TO authenticated;

COMMENT ON FUNCTION public.wos_v1_production_order_workspace(
  text, text, date, date, text, timestamptz, uuid, integer
) IS
  'Read-only WOS production-order stage workspace. RLS remains authoritative.';

COMMIT;
