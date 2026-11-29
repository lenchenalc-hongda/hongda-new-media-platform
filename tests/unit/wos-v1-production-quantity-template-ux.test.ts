import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  buildProductionDeliveryPlan,
  createEmptyProductionOrderDraft,
  PRODUCTION_ORDER_ENTRY_SECTIONS,
  validateProductionOrderDraft,
} from '../../src/lib/workshop-orders/office-entry';
import {
  calculateProductionSpareRate,
  SPARE_RATE_CRITICAL_MESSAGE,
  SPARE_RATE_NORMAL_MESSAGE,
  SPARE_RATE_SHORTFALL_MESSAGE,
  SPARE_RATE_WARNING_MESSAGE,
} from '../../src/lib/workshop-orders/production-quantity';
import {
  MANUFACTURING_PROJECT_STATUSES,
  manufacturingProjectOperationSchema,
  wosManufacturingStatusLabel,
  wosVariantSpecRevision,
} from '../../src/lib/workshop-orders/manufacturing-projects';

const cases = [
  { order: 3500, incoming: 3605, rate: '3.00', status: 'NORMAL' },
  { order: 3500, incoming: 3580, rate: '2.29', status: 'WARNING' },
  { order: 3500, incoming: 3550, rate: '1.43', status: 'CRITICAL' },
  { order: 3500, incoming: 3500, rate: '0.00', status: 'CRITICAL' },
  { order: 3500, incoming: 3400, rate: '-2.86', status: 'CRITICAL' },
  { order: 2000, incoming: 2030, rate: '1.50', status: 'WARNING' },
  { order: 2000, incoming: 2060, rate: '3.00', status: 'NORMAL' },
] as const;

for (const row of cases) {
  const result = calculateProductionSpareRate(row.order, row.incoming);
  assert(result);
  assert.equal(result.ratePercent, row.rate, `${row.order}/${row.incoming} rate`);
  assert.equal(result.status, row.status, `${row.order}/${row.incoming} status`);
  assert.equal(SPARE_RATE_NORMAL_MESSAGE, '备品率达到 3% 常规参考值。');
  assert.equal(SPARE_RATE_WARNING_MESSAGE, '低于正常备品值，请谨慎开工。');
  assert.equal(
    SPARE_RATE_CRITICAL_MESSAGE,
    '严重低于常规备品值，请与客户&主管确认项目实际情况。',
  );
  assert.equal(SPARE_RATE_SHORTFALL_MESSAGE, '来料数量少于订单需求，存在数量缺口。');
}

assert.equal(
  calculateProductionSpareRate(3500, 3400)?.spareQuantity,
  -100,
);
assert.equal(calculateProductionSpareRate(3500, 3400)?.shortfall, true);
assert.equal(calculateProductionSpareRate(null, 100), null);
assert.equal(calculateProductionSpareRate(0, 100), null);
assert.equal(calculateProductionSpareRate(100, -1), null);
assert.equal(calculateProductionSpareRate(100, 1.5), null);

const quantityBoundary = calculateProductionSpareRate(100000, 102999);
assert(quantityBoundary);
assert.equal(quantityBoundary.ratePercent, '3.00');
assert.equal(quantityBoundary.status, 'WARNING');
assert.equal(quantityBoundary.roundedBoundaryAmbiguous, true);

const draft = {
  ...createEmptyProductionOrderDraft(),
  customerName: 'Synthetic Customer',
  projectName: 'Synthetic Project',
  productName: 'Synthetic Cup',
  requestedQuantity: '3500',
  incomingMaterialQuantity: '3580',
  incomingMaterialArrivalDate: '2026-11-28',
  incomingMaterialArrivalStatus: 'EXPECTED',
  filmQuantity: '8.5',
  filmQuantityUnit: 'METER',
  filmArrivalDate: '2026-11-29',
  filmArrivalStatus: 'EXPECTED',
  fixtureArrivalStatus: 'ARRIVED',
  rollerRequired: false,
  currentBatchQuantity: '9999',
  plannedShipDate: '2026-12-01',
  productMaterial: 'PP',
  surfaceTreatment: 'None',
  patternScope: 'FULL',
  seamTolerance: '1 mm',
  positionReference: '12 mm',
  customerAcceptanceStandard: 'Synthetic',
  packagingMethod: 'Carton',
  cartonQuantity: '48',
  labelMarkingRule: 'Synthetic label',
};
const validation = validateProductionOrderDraft(draft);
assert.equal(validation.ok, true);
assert.equal(validation.normalized.requestedQuantity, 3500);
assert.equal(validation.normalized.incomingMaterialQuantity, 3580);
assert.equal(validation.normalized.currentBatchQuantity, 3500);
assert.equal(validateProductionOrderDraft({
  ...draft,
  incomingMaterialQuantity: '-1',
}).ok, false);
assert.deepEqual(
  PRODUCTION_ORDER_ENTRY_SECTIONS.map(section => section.title),
  ['01 基本信息', '02 数量与交付', '03 来料情况', '04 生产细节', '05 包装与标识'],
);

const multiBatch = buildProductionDeliveryPlan({
  requestedQuantity: 10000,
  splitDelivery: true,
  firstBatchDate: '2026-12-05',
  followUpBatches: [
    { quantity: '3000', plannedShipDate: '2026-12-08' },
    { quantity: '2000', plannedShipDate: '2026-12-12' },
  ],
});
assert(multiBatch.ok);
assert.equal(multiBatch.firstBatchQuantity, 5000);
assert.deepEqual(multiBatch.batches.map(batch => batch.quantity), [5000, 3000, 2000]);
assert.equal(buildProductionDeliveryPlan({
  requestedQuantity: 10000,
  splitDelivery: true,
  firstBatchDate: '2026-12-05',
  followUpBatches: [
    { quantity: '3000', plannedShipDate: '2026-12-08' },
    { quantity: '2000', plannedShipDate: '2026-12-07' },
  ],
}).ok, false);

for (const status of MANUFACTURING_PROJECT_STATUSES) {
  assert(wosManufacturingStatusLabel(status).length > 0);
}
assert.equal(wosManufacturingStatusLabel('DRAFT'), '待确认');
assert.equal(wosManufacturingStatusLabel('CONFIRMED'), '已确认');
assert.equal(wosManufacturingStatusLabel('SUPERSEDED'), '已被新版替代');
assert.equal(wosVariantSpecRevision([
  { variantId: 'variant-a', revisionNumber: 4 },
  { variantId: 'variant-b', revisionNumber: 2 },
  { variantId: 'variant-a', revisionNumber: 5 },
], 'variant-b'), 2);

const specOperation = {
  action: 'SAVE_SPEC',
  requestId: '60000000-0000-4000-8000-000000000001',
  variantId: '40000000-0000-4000-8000-000000000001',
  expectedRevision: 2,
  confirm: true,
  productMaterial: 'PP',
  surfaceTreatment: null,
  patternScope: null,
  seamTolerance: null,
  positionReference: null,
  customerAcceptanceStandard: null,
  packagingMethod: null,
  cartonQuantity: 48,
  labelMarkingRule: null,
  materialNotes: null,
  filmSpecNotes: null,
  fixtureNotes: null,
  changeReason: '更新长期包装标准',
};
assert.equal(manufacturingProjectOperationSchema.safeParse(specOperation).success, true);
assert.equal(manufacturingProjectOperationSchema.safeParse({
  ...specOperation,
  requestedQuantity: 3500,
}).success, false);

const form = readFileSync(
  'src/components/workshop-orders/ProductionOrderForm.tsx',
  'utf8',
);
const notice = readFileSync(
  'src/components/workshop-orders/ProductionSpareRateNotice.tsx',
  'utf8',
);
const quantitySource = readFileSync(
  'src/lib/workshop-orders/production-quantity.ts',
  'utf8',
);
const selector = readFileSync(
  'src/components/workshop-orders/ProductionManufacturingSelector.tsx',
  'utf8',
);
const longTermPanel = readFileSync(
  'src/components/workshop-orders/ProductionLongTermSpecPanel.tsx',
  'utf8',
);
const officeWorkflow = readFileSync(
  'src/components/workshop-orders/ProductionOfficeWorkflow.tsx',
  'utf8',
);
const appClient = readFileSync(
  'src/lib/workshop-orders/production-app-client.ts',
  'utf8',
);
const migration = readFileSync(
  'supabase/migrations/20261129200000_wos_v1_incoming_material_and_spec_ux.sql',
  'utf8',
);
const rollback = readFileSync(
  'docs/workshop-order-system/production-readiness/sql/'
    + 'WOS_V1_INCOMING_MATERIAL_AND_SPEC_UX_ROLLBACK_NOT_AUTHORIZED.sql',
  'utf8',
);

assert(form.includes('incomingMaterialQuantity'));
assert(notice.includes('result.message'));
assert(quantitySource.includes('备品率达到 3% 常规参考值。'));
assert(quantitySource.includes('低于正常备品值，请谨慎开工。'));
assert(quantitySource.includes('严重低于常规备品值，请与客户&主管确认项目实际情况。'));
assert(selector.includes('当前引用：'));
assert(selector.includes('本次订单资料已调整，长期模板保持'));
assert(selector.includes('重新载入标准规格'));
assert(selector.includes('更新产品标准规格'));
assert(selector.includes('确认并保存首版产品规格'));
assert(selector.includes('暂无关联生产订单'));
assert(!selector.includes('保存本次资料为新规格版本'));
assert(longTermPanel.includes('06 历史生产规格复用'));
assert(longTermPanel.includes('bindCurrentOrder'));
assert(longTermPanel.includes('本次订单原有引用不会被自动改写'));
assert(form.includes('handleLongTermSpecRevisionCreated'));
assert(form.includes('if (binding.variant?.currentSpec)'));
assert(officeWorkflow.includes('07 正式订单图片与原子提交'));
assert(officeWorkflow.includes('recoverImagesFromDetail'));
assert(officeWorkflow.includes('deliveryBatchesMatchDraft'));
assert(officeWorkflow.includes('createSignedUrl'));
assert(officeWorkflow.includes('registered: true'));
assert(officeWorkflow.includes('requestId: extra.requestId'));
assert(officeWorkflow.includes('RECOVERED_IMAGE_REPLACEMENT_REMOVE_FAILED'));
assert(officeWorkflow.includes('CURRENT_IMAGE_RECOVERY_DOWNLOAD_FAILED'));
assert(officeWorkflow.includes('uploadAndVerifyWosV1Image'));
assert(appClient.includes('ADDITIONAL_IMAGE_REGISTRATION_UNCONFIRMED'));
assert(appClient.includes('sha256File(existing.data)'));
assert(!appClient.includes('storage.remove([storagePath])'));
assert(migration.includes('incoming_material_quantity integer'));
assert(migration.includes("'NO_CHANGE'"));
assert(migration.includes('FOR UPDATE'));
assert(migration.includes('incomingMaterialQuantity'));
assert(migration.includes('WOS_INCOMING_MATERIAL_MIGRATION_NOT_AUTHORIZED'));
assert(migration.includes('wos_v1_new_order_quantities_guard'));
assert(migration.includes('wos_incoming_material_create_staging'));
assert(migration.includes('wos_office_no_change_receipts'));
assert(migration.includes('WOS_PRODUCTION_ORDER_DIRECT_WRITE_NOT_CONTAINED'));
assert(migration.includes("'deliveryBatches', v_delivery_batches"));
assert(migration.includes('wos_production_order_batches'));
assert(migration.includes('wos_v1_register_additional_image'));
assert(migration.includes('wos_v1_remove_draft_image'));
assert(migration.includes('TO authenticated, service_role'));
assert(migration.includes('wos_production_order_batches'));
assert(migration.includes('wos_v1_normalize_delivery_batches'));
assert(migration.includes("'incomingMaterialArrivalStatus'"));
assert(migration.includes("'filmQuantityUnit'"));
assert(migration.includes("'fixtureArrivalStatus'"));
assert(migration.includes("'rollerRequired'"));
assert(migration.includes('wos_v1_additional_image_insert'));
assert(migration.includes('wos_v1_draft_image_delete'));
assert(migration.includes('wos_v1_register_additional_image'));
assert(migration.includes('wos_v1_remove_draft_image'));
assert(migration.includes('wos_v1_order_batch_readable'));
assert(migration.includes("profile.role <> 'sales'"));
assert(migration.includes('production_order.created_by_profile_id'));
assert(migration.includes('production_order.sales_owner_profile_id'));
assert(migration.includes('wos_additional_image_receipts'));
assert(migration.includes('ADDITIONAL_IMAGE_LIMIT_REACHED'));
assert(migration.includes('WOS_REFERENCE_IMAGE_DIRECT_WRITE_NOT_CONTAINED'));
assert(rollback.includes(
  'WOS_INCOMING_MATERIAL_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION',
));
assert(rollback.includes('wos_incoming_material_migration_snapshots'));
assert(rollback.includes('wos_office_no_change_receipts'));
assert(rollback.includes('DROP POLICY wos_production_order_batches_select_same_org'));
assert(rollback.includes('DROP FUNCTION public.wos_v1_order_batch_readable'));
assert(rollback.includes('DROP TABLE public.wos_additional_image_receipts'));

console.log('wos-v1-production-quantity-template-ux.test.ts: PASS');
console.log('SPARE_RATE_FORMULA_AND_THRESHOLDS=PASS');
console.log('SPEC_NO_CHANGE_AND_TEMPLATE_SEPARATION=PASS');
