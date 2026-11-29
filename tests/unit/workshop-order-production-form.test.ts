import assert from 'node:assert/strict';
import fs from 'node:fs';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import ProductionOrderForm from '../../src/components/workshop-orders/ProductionOrderForm';
import {
  PRODUCTION_ORDER_ENTRY_FIELD_KEYS,
  PRODUCTION_ORDER_ENTRY_FIELDS,
  PRODUCTION_ORDER_ENTRY_SECTIONS,
  PRODUCTION_ORDER_REQUIRED_FIELD_KEYS,
  createEmptyProductionOrderDraft,
  evaluateProductionOrderCompleteness,
  getProductionOrderEntryFieldLabel,
  validateProductionOrderDraft,
  type ProductionOrderDraft,
} from '../../src/lib/workshop-orders/office-entry';
import { productionOrderCreateSchema } from '../../src/lib/workshop-orders/schemas';
import { WOS_FIXTURE_IDS } from '../../src/lib/workshop-orders/fixtures';

function completeDraft(
  overrides: Partial<ProductionOrderDraft> = {},
): ProductionOrderDraft {
  return {
    ...createEmptyProductionOrderDraft(),
    customerName: '宏达测试客户',
    projectName: '2026 圣诞杯大货',
    orderNumber: 'PO-2026-1001',
    productName: '双层 PP 杯',
    priority: 'HIGH',
    isUrgent: true,
    versionLabel: 'V3',
    requestedQuantity: '12000',
    incomingMaterialQuantity: '12360',
    incomingMaterialArrivalDate: '2026-11-10',
    incomingMaterialArrivalStatus: 'EXPECTED',
    filmQuantity: '42.5',
    filmQuantityUnit: 'METER',
    filmArrivalDate: '2026-11-12',
    filmArrivalStatus: 'EXPECTED',
    fixtureArrivalStatus: 'ARRIVED',
    fixtureExpectedDate: '',
    rollerRequired: false,
    rollerArrivalStatus: '',
    rollerExpectedDate: '',
    currentBatchQuantity: '12000',
    plannedShipDate: '2026-11-15',
    splitDelivery: false,
    followUpBatchPlan: '',
    followUpBatches: [],
    productMaterial: '食品级 PP',
    surfaceTreatment: '外表面哑光',
    patternScope: 'FULL',
    seamTolerance: '接缝限距 ≤ 1.0mm',
    positionReference: '距杯口 12mm 起印，底部避开 3mm',
    customerAcceptanceStandard: '按 V3 签样验收，色差 ΔE ≤ 2.0，无露底、无重影',
    materialNotes: '食品接触材料批次需随货附检验报告',
    filmSpecNotes: '花膜宽度 420mm，按确认版距生产',
    fixtureNotes: '使用 3 号专用夹具',
    packagingMethod: '单只 OPP 袋 + 五层瓦楞外箱',
    cartonQuantity: '48',
    labelMarkingRule: '外箱唛头标注订单号、版本、数量、批次；杯底喷码版本号',
    ...overrides,
  };
}

const expectedKeys = [
  'customerName',
  'projectName',
  'orderNumber',
  'productName',
  'priority',
  'isUrgent',
  'versionLabel',
  'requestedQuantity',
  'currentBatchQuantity',
  'plannedShipDate',
  'splitDelivery',
  'followUpBatchPlan',
  'incomingMaterialQuantity',
  'incomingMaterialArrivalDate',
  'incomingMaterialArrivalStatus',
  'filmQuantity',
  'filmQuantityUnit',
  'filmArrivalDate',
  'filmArrivalStatus',
  'fixtureArrivalStatus',
  'fixtureExpectedDate',
  'rollerRequired',
  'rollerArrivalStatus',
  'rollerExpectedDate',
  'productMaterial',
  'surfaceTreatment',
  'patternScope',
  'positionReference',
  'customerAcceptanceStandard',
  'materialNotes',
  'filmSpecNotes',
  'fixtureNotes',
  'packagingMethod',
  'cartonQuantity',
  'labelMarkingRule',
] as const;

assert.deepEqual(
  [...PRODUCTION_ORDER_ENTRY_FIELD_KEYS],
  [...expectedKeys],
  'office entry model covers the locked Phase 2 production-order fields',
);
assert.deepEqual(
  PRODUCTION_ORDER_ENTRY_SECTIONS.map((section) => section.title),
  ['01 基本信息', '02 数量与交付', '03 来料情况', '04 生产细节', '05 包装与标识'],
);
assert.equal(getProductionOrderEntryFieldLabel('labelMarkingRule'), '唛头/标签规则');
assert.equal(getProductionOrderEntryFieldLabel('customerAcceptanceStandard'), '客户验收标准');

const forbiddenProfileKeys = [
  'profileId',
  'organizationId',
  'customerId',
  'projectId',
  'salesOwnerProfileId',
  'projectOwnerProfileId',
  'createdByProfileId',
];
for (const forbiddenKey of forbiddenProfileKeys) {
  assert(
    !(PRODUCTION_ORDER_ENTRY_FIELD_KEYS as readonly string[]).includes(forbiddenKey),
    `office entry must not expose ${forbiddenKey}`,
  );
}

const emptyValidation = validateProductionOrderDraft(
  createEmptyProductionOrderDraft(),
);
assert.equal(emptyValidation.ok, false);
assert.equal(emptyValidation.completedRequiredCount, 1);
assert(!PRODUCTION_ORDER_REQUIRED_FIELD_KEYS.includes('orderNumber'));
assert(!PRODUCTION_ORDER_REQUIRED_FIELD_KEYS.includes('versionLabel'));
assert.equal(createEmptyProductionOrderDraft().versionLabel, 'V1');
assert.equal(
  emptyValidation.requiredFieldCount,
  PRODUCTION_ORDER_REQUIRED_FIELD_KEYS.length,
);
for (const key of PRODUCTION_ORDER_REQUIRED_FIELD_KEYS) {
  if (key === 'priority') continue;
  assert(
    emptyValidation.missingRequired.includes(key),
    `empty draft reports missing ${key}`,
  );
  assert(emptyValidation.fieldErrors[key], `empty draft explains missing ${key}`);
}
assert.equal(emptyValidation.fieldErrors.customerName, '请填写客户名称');
assert.equal(emptyValidation.fieldErrors.patternScope, '请选择图案范围');
assert(!emptyValidation.missingRequired.includes('followUpBatchPlan'));

const complete = validateProductionOrderDraft(completeDraft());
assert.equal(complete.ok, true);
assert.equal(complete.completenessPercent, 100);
assert.equal(complete.completedRequiredCount, complete.requiredFieldCount);
assert.deepEqual(complete.fieldErrors, {});
assert.deepEqual(complete.missingRequired, []);
assert.equal(complete.normalized.requestedQuantity, 12000);
assert.equal(complete.normalized.incomingMaterialQuantity, 12360);
assert.equal(complete.normalized.currentBatchQuantity, 12000);
assert.equal(complete.normalized.cartonQuantity, 48);
assert.equal(complete.normalized.priority, 'HIGH');
assert.equal(complete.normalized.patternScope, 'FULL');
assert.equal(complete.normalized.isUrgent, true);
const optionalPackaging = validateProductionOrderDraft(completeDraft({
  cartonQuantity: '',
  labelMarkingRule: '',
}));
assert.equal(optionalPackaging.ok, true);
assert.equal(optionalPackaging.normalized.cartonQuantity, null);
assert.equal(optionalPackaging.normalized.labelMarkingRule, null);
assert.equal(
  PRODUCTION_ORDER_ENTRY_FIELDS.find(field =>
    field.key === 'cartonQuantity')?.required,
  false,
);
assert.equal(
  PRODUCTION_ORDER_ENTRY_FIELDS.find(field =>
    field.key === 'labelMarkingRule')?.required,
  false,
);
assert.equal(
  validateProductionOrderDraft(completeDraft({
    orderNumber: '',
    versionLabel: '',
  })).ok,
  true,
  'formal identity and business version are assigned by the database',
);
assert.equal(complete.normalized.splitDelivery, false);
assert.equal(
  complete.normalized.customerAcceptanceStandard,
  '按 V3 签样验收，色差 ΔE ≤ 2.0，无露底、无重影',
);
assert.equal(complete.normalized.materialNotes, '食品接触材料批次需随货附检验报告');
assert.equal(complete.normalized.filmSpecNotes, '花膜宽度 420mm，按确认版距生产');
assert.equal(complete.normalized.fixtureNotes, '使用 3 号专用夹具');

const withoutBatch = validateProductionOrderDraft(
  completeDraft({ customerName: '   ' }),
);
assert.equal(withoutBatch.ok, false);
assert(withoutBatch.missingRequired.includes('customerName'));
assert.equal(withoutBatch.fieldErrors.customerName, '请填写客户名称');
assert(withoutBatch.completenessPercent < 100);

const invalidQuantities = validateProductionOrderDraft(
  completeDraft({
    requestedQuantity: '0',
    incomingMaterialQuantity: '-1',
    cartonQuantity: '0',
  }),
);
assert.equal(invalidQuantities.ok, false);
assert.equal(
  invalidQuantities.fieldErrors.requestedQuantity,
  '订单数量（件）必须是正整数',
);
assert.equal(
  invalidQuantities.fieldErrors.incomingMaterialQuantity,
  '来料数量必须是非负整数',
);
assert.equal(invalidQuantities.fieldErrors.cartonQuantity, '装箱量必须是正整数');

const invalidDate = validateProductionOrderDraft(
  completeDraft({ plannedShipDate: '2026-02-30' }),
);
assert.equal(invalidDate.ok, false);
assert(
  invalidDate.fieldErrors.plannedShipDate?.includes('计划出货日期必须是有效日期'),
);

const invalidOptions = validateProductionOrderDraft(
  completeDraft({ priority: 'RUSH', patternScope: 'SPOT' }),
);
assert.equal(invalidOptions.ok, false);
assert.equal(invalidOptions.fieldErrors.priority, '请选择有效的优先级');
assert.equal(invalidOptions.fieldErrors.patternScope, '请选择有效的图案范围');

const materialConditions = validateProductionOrderDraft(completeDraft({
  fixtureArrivalStatus: 'EXPECTED',
  fixtureExpectedDate: '',
  rollerRequired: true,
  rollerArrivalStatus: 'EXPECTED',
  rollerExpectedDate: '',
}));
assert.equal(materialConditions.ok, false);
assert.equal(
  materialConditions.fieldErrors.fixtureExpectedDate,
  '预计到位的夹具必须填写预计到位日期',
);
assert.equal(
  materialConditions.fieldErrors.rollerExpectedDate,
  '预计到位的胶轮必须填写预计到位日期',
);
assert.equal(validateProductionOrderDraft(completeDraft({
  rollerRequired: false,
  rollerArrivalStatus: 'ARRIVED',
  rollerExpectedDate: '2026-11-14',
})).ok, true);

const splitWithoutPlan = validateProductionOrderDraft(
  completeDraft({ splitDelivery: true, followUpBatches: [] }),
);
assert.equal(splitWithoutPlan.ok, false);
assert.equal(
  splitWithoutPlan.fieldErrors.deliveryBatches,
  '开启分批交付后至少需要第二批',
);
assert.equal(
  splitWithoutPlan.requiredFieldCount,
  complete.requiredFieldCount,
);

const singleDeliveryWithoutPlan = validateProductionOrderDraft(
  completeDraft({ splitDelivery: false, followUpBatchPlan: '' }),
);
assert.equal(singleDeliveryWithoutPlan.ok, true);

const multiBatch = validateProductionOrderDraft(completeDraft({
  requestedQuantity: '10000',
  incomingMaterialQuantity: '10300',
  currentBatchQuantity: '',
  splitDelivery: true,
  followUpBatches: [
    { quantity: '3000', plannedShipDate: '2026-11-18' },
    { quantity: '2000', plannedShipDate: '2026-11-22' },
  ],
}));
assert.equal(multiBatch.ok, true);
assert.equal(multiBatch.normalized.firstBatchQuantity, 5000);
assert.equal(multiBatch.normalized.currentBatchQuantity, 5000);
assert.deepEqual(
  multiBatch.normalized.deliveryBatches.map(batch => batch.quantity),
  [5000, 3000, 2000],
);
assert.equal(validateProductionOrderDraft(completeDraft({
  splitDelivery: true,
  followUpBatches: [
    { quantity: '12000', plannedShipDate: '2026-11-18' },
  ],
})).ok, false);
assert.equal(validateProductionOrderDraft(completeDraft({
  splitDelivery: true,
  followUpBatches: [
    { quantity: '1000', plannedShipDate: '2026-11-18' },
    { quantity: '1000', plannedShipDate: '2026-11-17' },
  ],
})).ok, false);

const completeness = evaluateProductionOrderCompleteness(completeDraft());
assert.deepEqual(completeness, {
  requiredFieldCount: complete.requiredFieldCount,
  completedRequiredCount: complete.completedRequiredCount,
  completenessPercent: 100,
  missingRequired: [],
});

const normalized = complete.normalized;
const schemaRecord = productionOrderCreateSchema.parse({
  organizationId: WOS_FIXTURE_IDS.organizationId,
  customerId: null,
  customerNameSnapshot: normalized.customerName,
  projectId: null,
  projectNameSnapshot: normalized.projectName,
  orderNumber: normalized.orderNumber,
  productName: normalized.productName,
  salesOwnerProfileId: WOS_FIXTURE_IDS.salesProfileId,
  projectOwnerProfileId: WOS_FIXTURE_IDS.projectOwnerProfileId,
  priority: normalized.priority,
  isUrgent: normalized.isUrgent,
  versionLabel: normalized.versionLabel,
  requestedQuantity: normalized.requestedQuantity,
  incomingMaterialQuantity: normalized.incomingMaterialQuantity,
  incomingMaterialArrivalDate: normalized.incomingMaterialArrivalDate,
  incomingMaterialArrivalStatus: normalized.incomingMaterialArrivalStatus,
  filmQuantity: normalized.filmQuantity,
  filmQuantityUnit: normalized.filmQuantityUnit,
  filmArrivalDate: normalized.filmArrivalDate,
  filmArrivalStatus: normalized.filmArrivalStatus,
  fixtureArrivalStatus: normalized.fixtureArrivalStatus,
  fixtureExpectedDate: normalized.fixtureExpectedDate,
  rollerRequired: normalized.rollerRequired,
  rollerArrivalStatus: normalized.rollerArrivalStatus,
  rollerExpectedDate: normalized.rollerExpectedDate,
  currentBatchQuantity: normalized.currentBatchQuantity,
  plannedShipDate: normalized.plannedShipDate,
  splitDelivery: normalized.splitDelivery,
  followUpBatches: normalized.followUpBatches,
  productMaterial: normalized.productMaterial,
  surfaceTreatment: normalized.surfaceTreatment,
  patternScope: normalized.patternScope,
  positionReference: normalized.positionReference,
  customerAcceptanceStandard: normalized.customerAcceptanceStandard,
  materialNotes: normalized.materialNotes,
  filmSpecNotes: normalized.filmSpecNotes,
  fixtureNotes: normalized.fixtureNotes,
  packagingMethod: normalized.packagingMethod,
  cartonQuantity: normalized.cartonQuantity,
  labelMarkingRule: normalized.labelMarkingRule,
  createdByProfileId: WOS_FIXTURE_IDS.projectOwnerProfileId,
});
assert.equal(schemaRecord.customerNameSnapshot, '宏达测试客户');
assert.equal(schemaRecord.requestedQuantity, 12000);
assert.equal(schemaRecord.incomingMaterialQuantity, 12360);
assert.equal(schemaRecord.currentBatchQuantity, 12000);
assert.equal(schemaRecord.patternScope, 'FULL');
assert.equal(productionOrderCreateSchema.safeParse({
  ...schemaRecord,
  seamTolerance: 'legacy seam must not enter new-order contract',
}).success, false);

assert.deepEqual(
  validateProductionOrderDraft(completeDraft()),
  validateProductionOrderDraft({ ...completeDraft() }),
  'office entry validation is deterministic',
);

const markup = renderToStaticMarkup(
  React.createElement(ProductionOrderForm),
);
for (const marker of [
  '基本信息', '数量与交付', '来料情况', '生产细节', '包装与标识',
  '总生产数量（件）', '计划出货日期', '客户来料', '花膜',
  '夹具', '胶轮', '产品材质', '包装方式',
]) assert(markup.includes(marker), `form renders ${marker}`);
assert(!markup.includes('接缝限距'));
assert(markup.includes('检查资料完整性'));
assert(markup.includes('本地资料完整性'));
assert(markup.includes('不会保存草稿'));
assert(markup.includes('不会向数据库提交生产单'));
assert(!markup.includes('提交成功'));
for (const forbiddenKey of forbiddenProfileKeys) {
  assert(!markup.includes(forbiddenKey), `rendered form omits ${forbiddenKey}`);
}
const productionMarkup = renderToStaticMarkup(
  React.createElement(ProductionOrderForm, {
    productionLive: true,
    productionWritesEnabled: false,
  }),
);
assert(productionMarkup.includes('创建订单时由系统自动生成'));
assert(productionMarkup.includes('生产资料或图稿实际变更后，系统自动升级版本'));
assert(!productionMarkup.includes('id="orderNumber"'));
assert(!productionMarkup.includes('id="versionLabel"'));
const specPanelIndex = productionMarkup.indexOf('06 历史生产规格复用');
const imageSubmitIndex = productionMarkup.indexOf('07 正式订单图片与原子提交');
assert(specPanelIndex >= 0, 'production form renders section 06');
assert(imageSubmitIndex >= 0, 'production form renders section 07');
assert(specPanelIndex < imageSubmitIndex, 'sections 06 and 07 are ordered');

const pageSource = fs.readFileSync(
  'src/app/workshop-orders/production/new/page.tsx',
  'utf8',
);
const componentSource = fs.readFileSync(
  'src/components/workshop-orders/ProductionOrderForm.tsx',
  'utf8',
);
const modelSource = fs.readFileSync(
  'src/lib/workshop-orders/office-entry.ts',
  'utf8',
);

assert(pageSource.includes('ProductionOrderForm'));
const productionOrderFormIndex = pageSource.indexOf('<ProductionOrderForm');
const productionOfficeOrdersIndex = pageSource.indexOf('<ProductionOfficeOrders');
assert(productionOrderFormIndex >= 0, 'Production order form JSX must be present.');
assert(productionOfficeOrdersIndex >= 0, 'Historical office order list JSX must be present.');
assert(
  productionOrderFormIndex < productionOfficeOrdersIndex,
  'The create form must appear before the historical office order list.',
);
assert(pageSource.includes('生产下单'));
assert(componentSource.includes('validateProductionOrderDraft'));
assert(componentSource.includes('检查资料完整性'));

for (const [label, source] of [
  ['page', pageSource],
  ['component', componentSource],
  ['office entry model', modelSource],
] as const) {
  for (const forbiddenPattern of [
    /\blocalStorage\b/,
    /\bsessionStorage\b/,
    /\bindexedDB\b/,
    /from\s+['"][^'"]*supabase|require\(['"][^'"]*supabase|supabase\s*\./i,
    /\bfetch\s*\(/,
    /\bDate\.now\b/,
  ]) {
    assert(
      !forbiddenPattern.test(source),
      `${label} must not use ${forbiddenPattern}`,
    );
  }
}

console.log('workshop-order-production-form.test.ts: PASS');
