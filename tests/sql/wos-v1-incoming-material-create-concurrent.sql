\set ON_ERROR_STOP on

SELECT set_config(
  'request.jwt.claim.sub',
  '21000000-0000-4000-8000-000000000001',
  false
);
SELECT set_config('request.jwt.claim.role', 'authenticated', false);

BEGIN;
SELECT pg_sleep(0.25);
SELECT public.wos_create_production_order(
  :'request_id'::uuid,
  jsonb_build_object(
    'customerId', '30000000-0000-4000-8000-000000000001',
    'customerNameSnapshot', 'Synthetic Customer A',
    'manufacturingProjectId', project.id,
    'manufacturingVariantId', variant.id,
    'manufacturingSpecRevisionId', variant.current_spec_revision_id,
    'projectNameSnapshot', project.project_name,
    'productName', variant.product_name,
    'priority', 'MEDIUM',
    'isUrgent', false,
    'requestedQuantity', 90,
    'incomingMaterialQuantity', :'incoming_quantity'::integer,
    'incomingMaterialArrivalDate', '2026-12-01',
    'incomingMaterialArrivalStatus', 'EXPECTED',
    'filmQuantity', 3.5,
    'filmQuantityUnit', 'METER',
    'filmArrivalDate', '2026-12-02',
    'filmArrivalStatus', 'EXPECTED',
    'fixtureArrivalStatus', 'ARRIVED',
    'rollerRequired', false,
    'currentBatchQuantity', 90,
    'plannedShipDate', '2026-12-31',
    'splitDelivery', false,
    'followUpBatches', '[]'::jsonb,
    'productMaterial', 'Food-grade PP',
    'surfaceTreatment', 'Matte',
    'patternScope', 'FULL',
    'seamTolerance', '1 mm',
    'positionReference', '12 mm below rim',
    'customerAcceptanceStandard', 'Synthetic concurrent acceptance',
    'packagingMethod', 'OPP bag + carton',
    'cartonQuantity', 48,
    'labelMarkingRule', 'Synthetic concurrent label'
  )
) AS create_result
FROM public.wos_manufacturing_projects project
JOIN public.wos_manufacturing_product_variants variant
  ON variant.project_id = project.id
  AND variant.product_name = '海绵宝宝'
WHERE project.customer_id = '30000000-0000-4000-8000-000000000001'
  AND project.project_name = '牙刷 TB315'
LIMIT 1;
COMMIT;
