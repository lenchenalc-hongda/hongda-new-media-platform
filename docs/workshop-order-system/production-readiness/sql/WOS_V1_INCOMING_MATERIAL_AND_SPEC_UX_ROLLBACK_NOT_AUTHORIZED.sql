BEGIN;

DO $guard$
DECLARE
  v_definition text;
  v_has_incoming boolean;
  v_snapshot_count integer;
BEGIN
  IF current_setting(
    'wos_v1.incoming_material_rollback_authorized',
    true
  ) IS DISTINCT FROM 'YES' THEN
    RAISE EXCEPTION 'WOS_INCOMING_MATERIAL_ROLLBACK_NOT_AUTHORIZED'
      USING ERRCODE = '42501';
  END IF;
  IF to_regclass('public.wos_incoming_material_migration_snapshots') IS NULL THEN
    RAISE EXCEPTION 'WOS_INCOMING_MATERIAL_ROLLBACK_SNAPSHOT_MISSING'
      USING ERRCODE = '55000';
  END IF;

  SELECT count(*) INTO v_snapshot_count
  FROM public.wos_incoming_material_migration_snapshots
  WHERE migration_id = '20261129200000_wos_v1_incoming_material_and_spec_ux';
  IF v_snapshot_count <> 8 THEN
    RAISE EXCEPTION 'WOS_INCOMING_MATERIAL_ROLLBACK_SNAPSHOT_INCOMPLETE'
      USING ERRCODE = '55000';
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.wos_production_orders
    WHERE incoming_material_quantity IS NOT NULL
  ) INTO v_has_incoming;
  IF v_has_incoming THEN
    RAISE EXCEPTION
      'WOS_INCOMING_MATERIAL_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION'
      USING ERRCODE = '55000';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.wos_production_orders
    WHERE incoming_material_arrival_status IS NOT NULL
      OR film_quantity IS NOT NULL
      OR fixture_arrival_status IS NOT NULL
      OR roller_required = true
  ) OR EXISTS (
    SELECT 1 FROM public.wos_production_order_batches
  ) THEN
    RAISE EXCEPTION
      'WOS_V1_1_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION'
      USING ERRCODE = '55000';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.wos_office_no_change_receipts
  ) THEN
    RAISE EXCEPTION
      'WOS_INCOMING_MATERIAL_ROLLBACK_NO_CHANGE_RECEIPTS_REQUIRE_DECISION'
      USING ERRCODE = '55000';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.wos_additional_image_receipts
  ) THEN
    RAISE EXCEPTION
      'WOS_ADDITIONAL_IMAGE_RECEIPTS_REQUIRE_DATA_RETENTION_DECISION'
      USING ERRCODE = '55000';
  END IF;

  SELECT function_definition INTO v_definition
  FROM public.wos_incoming_material_migration_snapshots
  WHERE migration_id = '20261129200000_wos_v1_incoming_material_and_spec_ux'
    AND function_identity =
      'public.wos_office_save_correction(uuid,integer,uuid,jsonb,text,boolean)';
  IF v_definition IS NULL THEN
    RAISE EXCEPTION 'WOS_INCOMING_MATERIAL_CORRECTION_SNAPSHOT_MISSING'
      USING ERRCODE = '55000';
  END IF;
  EXECUTE v_definition;

  SELECT function_definition INTO v_definition
  FROM public.wos_incoming_material_migration_snapshots
  WHERE migration_id = '20261129200000_wos_v1_incoming_material_and_spec_ux'
    AND function_identity =
      'public.wos_office_save_correction(uuid,integer,uuid,jsonb,text)';
  EXECUTE v_definition;

  SELECT function_definition INTO v_definition
  FROM public.wos_incoming_material_migration_snapshots
  WHERE migration_id = '20261129200000_wos_v1_incoming_material_and_spec_ux'
    AND function_identity = 'public.wos_v1_m2_spec_digest(uuid)';
  EXECUTE v_definition;
END;
$guard$;

DROP FUNCTION public.wos_create_production_order(uuid,jsonb);
ALTER FUNCTION public.wos_create_production_order_pre_incoming(uuid,jsonb)
  RENAME TO wos_create_production_order;

DROP FUNCTION public.wos_v1_manufacturing_spec_save(
  uuid, integer, boolean, text, text, text, text, text, text, text,
  integer, text, text, text, text, text, uuid
);
ALTER FUNCTION public.wos_v1_manufacturing_spec_save_pre_no_change(
  uuid, integer, boolean, text, text, text, text, text, text, text,
  integer, text, text, text, text, text, uuid
) RENAME TO wos_v1_manufacturing_spec_save;

DROP FUNCTION public.wos_v1_manufacturing_order_list(
  uuid, uuid, text, text, date, date, text, integer, integer
);
ALTER FUNCTION public.wos_v1_manufacturing_order_list_pre_incoming(
  uuid, uuid, text, text, date, date, text, integer, integer
) RENAME TO wos_v1_manufacturing_order_list;

DROP FUNCTION public.wos_v1_manufacturing_order_get(uuid);
ALTER FUNCTION public.wos_v1_manufacturing_order_get_pre_incoming(uuid)
  RENAME TO wos_v1_manufacturing_order_get;

DROP FUNCTION public.wos_v1_manufacturing_project_get(uuid);
ALTER FUNCTION public.wos_v1_manufacturing_project_get_pre_incoming(uuid)
  RENAME TO wos_v1_manufacturing_project_get;

DROP TRIGGER wos_v1_new_order_quantities_guard
  ON public.wos_production_orders;
DROP FUNCTION public.wos_v1_validate_new_order_quantities();
DROP TABLE public.wos_incoming_material_create_staging;

DROP POLICY IF EXISTS wos_v1_additional_image_insert ON storage.objects;
DROP POLICY IF EXISTS wos_v1_draft_image_delete ON storage.objects;

DROP FUNCTION public.wos_v1_remove_draft_image(uuid, uuid, uuid);
DROP FUNCTION public.wos_v1_register_additional_image(
  uuid, uuid, uuid, text, text, text, bigint, text
);
DROP FUNCTION public.wos_v1_delivery_batches_json(uuid, uuid, text);
DROP FUNCTION public.wos_v1_write_delivery_batches(
  uuid, uuid, text, uuid, uuid, jsonb
);
DROP POLICY wos_production_order_batches_select_same_org
  ON public.wos_production_order_batches;
DROP FUNCTION public.wos_v1_order_batch_readable(uuid, uuid);
DROP TABLE public.wos_production_order_batches;
DROP FUNCTION public.wos_v1_normalize_delivery_batches(
  integer, boolean, date, jsonb
);
DROP FUNCTION public.wos_v1_reject_batch_mutation();

ALTER TABLE public.wos_production_orders
  DROP CONSTRAINT wos_production_orders_incoming_material_quantity_check,
  DROP CONSTRAINT wos_production_orders_material_arrival_check,
  DROP CONSTRAINT wos_production_orders_film_arrival_check,
  DROP CONSTRAINT wos_production_orders_fixture_arrival_check,
  DROP CONSTRAINT wos_production_orders_roller_arrival_check;
ALTER TABLE public.wos_production_orders
  DROP COLUMN incoming_material_quantity,
  DROP COLUMN incoming_material_arrival_date,
  DROP COLUMN incoming_material_arrival_status,
  DROP COLUMN film_quantity,
  DROP COLUMN film_quantity_unit,
  DROP COLUMN film_arrival_date,
  DROP COLUMN film_arrival_status,
  DROP COLUMN fixture_arrival_status,
  DROP COLUMN fixture_expected_date,
  DROP COLUMN roller_required,
  DROP COLUMN roller_arrival_status,
  DROP COLUMN roller_expected_date;

DROP TABLE public.wos_office_no_change_receipts;
DROP TABLE public.wos_additional_image_receipts;
DROP TABLE public.wos_incoming_material_migration_snapshots;

DROP POLICY IF EXISTS wos_reference_images_insert_same_org
  ON public.wos_reference_images;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE
  ON public.wos_reference_images
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.wos_reference_images TO authenticated;

REVOKE ALL ON FUNCTION public.wos_create_production_order(uuid,jsonb)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_create_production_order(uuid,jsonb)
  TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.wos_office_save_correction(
  uuid,integer,uuid,jsonb,text,boolean
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_office_save_correction(
  uuid,integer,uuid,jsonb,text,boolean
) TO authenticated;
REVOKE ALL ON FUNCTION public.wos_office_save_correction(
  uuid,integer,uuid,jsonb,text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_office_save_correction(
  uuid,integer,uuid,jsonb,text
) TO authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_spec_save(
  uuid, integer, boolean, text, text, text, text, text, text, text,
  integer, text, text, text, text, text, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_spec_save(
  uuid, integer, boolean, text, text, text, text, text, text, text,
  integer, text, text, text, text, text, uuid
) TO authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_order_list(
  uuid, uuid, text, text, date, date, text, integer, integer
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_order_list(
  uuid, uuid, text, text, date, date, text, integer, integer
) TO authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_order_get(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_order_get(uuid)
  TO authenticated;
REVOKE ALL ON FUNCTION public.wos_v1_manufacturing_project_get(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_project_get(uuid)
  TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
