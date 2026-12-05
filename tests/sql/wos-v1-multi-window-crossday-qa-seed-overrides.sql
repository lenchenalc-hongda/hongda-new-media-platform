\set ON_ERROR_STOP 1

BEGIN;

UPDATE public.wos_production_orders
SET requested_quantity = 3500,
    incoming_material_quantity = 3500,
    current_batch_quantity = 3500,
    planned_ship_date =
      (clock_timestamp() AT TIME ZONE 'Asia/Shanghai')::date + 30
WHERE id IN (
  :'order_a_id'::uuid,
  :'order_b_id'::uuid
);

SELECT jsonb_build_object(
  'status', 'QUANTITY_OVERRIDDEN',
  'quantityA', (
    SELECT requested_quantity
    FROM public.wos_production_orders
    WHERE id = :'order_a_id'::uuid
  ),
  'quantityB', (
    SELECT requested_quantity
    FROM public.wos_production_orders
    WHERE id = :'order_b_id'::uuid
  )
);

COMMIT;
