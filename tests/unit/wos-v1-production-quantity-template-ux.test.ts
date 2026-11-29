import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  createEmptyProductionOrderDraft,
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
assert(migration.includes('incoming_material_quantity integer'));
assert(migration.includes("'NO_CHANGE'"));
assert(migration.includes('FOR UPDATE'));
assert(migration.includes('incomingMaterialQuantity'));
assert(migration.includes('WOS_INCOMING_MATERIAL_MIGRATION_NOT_AUTHORIZED'));
assert(migration.includes('wos_v1_new_order_quantities_guard'));
assert(migration.includes('wos_incoming_material_create_staging'));
assert(migration.includes('wos_office_no_change_receipts'));
assert(migration.includes('WOS_PRODUCTION_ORDER_DIRECT_WRITE_NOT_CONTAINED'));
assert(migration.includes('COALESCE(to_jsonb(v_incoming), \'null\'::jsonb)'));
assert(migration.includes('TO authenticated, service_role'));
assert(rollback.includes(
  'WOS_INCOMING_MATERIAL_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION',
));
assert(rollback.includes('wos_incoming_material_migration_snapshots'));
assert(rollback.includes('wos_office_no_change_receipts'));

console.log('wos-v1-production-quantity-template-ux.test.ts: PASS');
console.log('SPARE_RATE_FORMULA_AND_THRESHOLDS=PASS');
console.log('SPEC_NO_CHANGE_AND_TEMPLATE_SEPARATION=PASS');
