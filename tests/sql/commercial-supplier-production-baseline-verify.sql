\set ON_ERROR_STOP on

DO $sentinel$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.organizations
    WHERE id = '74000000-0000-4000-8000-000000000001'
      AND name = 'Production Baseline Sentinel Org'
  ) THEN
    RAISE EXCEPTION 'PRODUCTION_BASELINE_ORGANIZATION_CHANGED';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.profiles
    WHERE id = '76000000-0000-4000-8000-000000000001'
      AND email = 'production-baseline-sentinel@example.test'
      AND role = 'viewer'
      AND is_active
  ) THEN
    RAISE EXCEPTION 'PRODUCTION_BASELINE_PROFILE_CHANGED';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.site_data
    WHERE key = 'pr308-production-baseline-sentinel'
      AND data = '{"version":1,"unchanged":true}'::jsonb
  ) THEN
    RAISE EXCEPTION 'PRODUCTION_BASELINE_SITE_DATA_CHANGED';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.commercial_delivery_notes
    WHERE id = '77000000-0000-4000-8000-000000000001'
      AND document_no = 'HD-DN-2612-000099'
      AND latest_version = 0
      AND status = 'ISSUED'
  ) THEN
    RAISE EXCEPTION 'PRODUCTION_BASELINE_DELIVERY_NOTE_CHANGED';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.commercial_delivery_note_versions
    WHERE id = '78000000-0000-4000-8000-000000000001'
      AND note_id = '77000000-0000-4000-8000-000000000001'
      AND snapshot = '{"sentinel":true}'::jsonb
  ) THEN
    RAISE EXCEPTION 'PRODUCTION_BASELINE_DELIVERY_VERSION_CHANGED';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.commercial_supplier_orders o
    JOIN public.commercial_supplier_order_versions v
      ON v.order_id = o.id AND v.org_id = o.org_id
    WHERE o.owner_profile_id = '76000000-0000-4000-8000-000000000002'
      AND o.latest_version = 1
      AND o.supplier_mode = 'TEMPORARY'
      AND v.version = 1
      AND v.snapshot #>> '{order,supplier}' = 'Foundation Sentinel Supplier'
  ) THEN
    RAISE EXCEPTION 'SUPPLIER_FOUNDATION_ORDER_CHANGED';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.commercial_supplier_order_versions v
    JOIN public.commercial_supplier_orders o
      ON o.id = v.order_id AND o.org_id = v.org_id
    WHERE o.owner_profile_id = '76000000-0000-4000-8000-000000000002'
      AND v.version = 1
      AND v.total_thousandths = 100000
      AND v.snapshot->'lines'->0->>'price' = '100'
  ) THEN
    RAISE EXCEPTION 'SUPPLIER_FOUNDATION_VERSION_CHANGED';
  END IF;
END;
$sentinel$;

SELECT 'COMMERCIAL_SUPPLIER_PRODUCTION_BASELINE_DATA_PRESERVED=PASS'
  AS check_name;
