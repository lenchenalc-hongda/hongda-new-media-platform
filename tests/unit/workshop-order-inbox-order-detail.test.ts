import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  deliveryDateSummary,
  filmMaterialLabel,
  fixtureMaterialLabel,
  imageCategoryLabel,
  incomingMaterialLabel,
  isAllowedWosPrivateImagePath,
  currentStartRelease,
  materialGapLabels,
  materialOverallStatus,
  productionOrderTitle,
  productionQuantitySummary,
  rollerMaterialLabel,
  workflowStatusLabel,
  workshopMaterialSettled,
  type WosInboxDetail,
  type WosInboxOrder,
} from '../../src/lib/workshop-orders/production-order-presentation';

const baseOrder: WosInboxOrder = {
  id: '22222222-2222-4222-8222-222222222222',
  organization_id: '77777777-7777-4777-8777-777777777777',
  order_number: 'WOS-20261129-5D4ADC73FBDF',
  customer_name_snapshot: '厦门灵溪山茗韵茶叶有限公司',
  project_name_snapshot: '旧 CPC 销售项目',
  manufacturing_project_id: '33333333-3333-4333-8333-333333333333',
  manufacturing_project_name: 'AG铁片',
  product_name: '股份款',
  product_material: '马口铁金属',
  requested_quantity: 3500,
  incoming_material_quantity: 3600,
  incoming_material_arrival_date: '2026-12-01',
  incoming_material_arrival_status: 'ARRIVED',
  film_quantity: 28,
  film_quantity_unit: 'SHEET',
  film_arrival_date: '2026-12-02',
  film_arrival_status: 'EXPECTED',
  fixture_arrival_status: 'EXPECTED',
  fixture_expected_date: '2026-12-03',
  roller_required: true,
  roller_arrival_status: 'EXPECTED',
  roller_expected_date: '2026-12-04',
  current_batch_quantity: 3500,
  planned_ship_date: '2026-12-06',
  split_delivery: false,
  priority: 'MEDIUM',
  is_urgent: false,
  surface_treatment: '无',
  pattern_scope: '局部图案',
  seam_tolerance: '无',
  position_reference: '距生产日期 2mm',
  customer_acceptance_standard: '按签样验收',
  packaging_method: '叠装',
  carton_quantity: 1,
  label_marking_rule: '无',
  material_notes: '来料说明',
  film_spec_notes: '花膜说明',
  fixture_notes: '夹具说明',
  manufacturing_spec_revision_id: '44444444-4444-4444-8444-444444444444',
  version: 2,
  version_label: 'V1',
  workflow_status: 'SUBMITTED',
  created_at: '2026-11-29T13:57:35.216Z',
  submitted_at: '2026-11-29T13:58:08.482Z',
  updated_at: '2026-11-29T13:58:08.501Z',
  resource_summary: [],
  delivery_batches: [],
};

assert.equal(
  productionOrderTitle(baseOrder),
  'AG铁片 · 股份款',
  'WOS manufacturing project must be the primary title',
);
assert.equal(
  productionOrderTitle({
    manufacturing_project_name: null,
    product_name: '',
  }),
  '未关联加工项目 · 未填写产品名称',
);
assert.equal(workflowStatusLabel('SUBMITTED'), '待车间接单');
assert.equal(workflowStatusLabel('NEEDS_INFORMATION'), '待办公室补资料');
assert.equal(workflowStatusLabel('WAITING_MATERIAL'), '待物料齐套');
assert.equal(
  workflowStatusLabel('READY_TO_START'),
  '历史已放行未关联排程',
);
assert.equal(workflowStatusLabel('PRODUCTION_COMPLETED'), '生产已完成');
assert.equal(workflowStatusLabel('READY_FOR_SHIPMENT'), '待出货');
assert.equal(workflowStatusLabel('CLOSED'), '已关闭');

assert.deepEqual(productionQuantitySummary(baseOrder), {
  headline: '3500 件',
  supporting: '整单交付',
});
const splitOrder: WosInboxOrder = {
  ...baseOrder,
  split_delivery: true,
  requested_quantity: 10000,
  current_batch_quantity: 5000,
  delivery_batches: [
    {
      id: '55555555-5555-4555-8555-555555555555',
      batch_number: 2,
      batch_quantity: 5000,
      planned_ship_date: '2026-12-12',
      version_label: 'V1',
    },
    {
      id: '66666666-6666-4666-8666-666666666666',
      batch_number: 1,
      batch_quantity: 5000,
      planned_ship_date: '2026-12-06',
      version_label: 'V1',
    },
  ],
};
assert.deepEqual(productionQuantitySummary(splitOrder), {
  headline: '总数量 10000 件 · 共 2 批',
  supporting: '首批 5000 件',
});
assert.deepEqual(deliveryDateSummary(splitOrder), {
  headline: '2026-12-06',
  supporting: '最近批次交期 · 共 2 批',
});

assert.match(incomingMaterialLabel(baseOrder), /办公室报告已到位/);
assert.match(filmMaterialLabel(baseOrder), /预计 2026-12-02/);
assert.match(fixtureMaterialLabel(baseOrder), /预计 2026-12-03/);
assert.match(rollerMaterialLabel(baseOrder), /预计 2026-12-04/);
assert.equal(materialOverallStatus(baseOrder).label, '花膜待到位');

const legacyOrder: WosInboxOrder = {
  ...baseOrder,
  manufacturing_project_id: null,
  manufacturing_project_name: null,
  incoming_material_quantity: null,
  incoming_material_arrival_date: null,
  incoming_material_arrival_status: null,
  film_quantity: null,
  film_quantity_unit: null,
  film_arrival_date: null,
  film_arrival_status: null,
  fixture_arrival_status: null,
  fixture_expected_date: null,
  roller_required: false,
  roller_arrival_status: null,
  roller_expected_date: null,
  split_delivery: false,
  delivery_batches: [],
};
assert.equal(
  productionOrderTitle(legacyOrder),
  '未关联加工项目 · 股份款',
  'legacy CPC snapshot must not be used as WOS project name',
);
assert.equal(materialOverallStatus(legacyOrder).label, '物料计划待完善');
assert.match(incomingMaterialLabel(legacyOrder), /数量未记录/);
assert.match(filmMaterialLabel(legacyOrder), /办公室未登记/);

const resourceType = 'INCOMING_MATERIAL';
assert.equal(imageCategoryLabel('FILM_PATTERN'), '花膜图案');
assert.equal(imageCategoryLabel('OTHER'), '其他说明图片');
assert.equal(isAllowedWosPrivateImagePath(baseOrder, {
  id: '88888888-8888-4888-8888-888888888888',
  category: 'PRODUCT',
  version_label: 'V1',
  storage_bucket: 'wos-private',
  storage_path:
    `organizations/${baseOrder.organization_id}/wos/production-order/`
      + `${baseOrder.id}/images/product/versions/V1/`
      + '88888888-8888-4888-8888-888888888888/source.png',
}), true);
assert.equal(isAllowedWosPrivateImagePath(baseOrder, {
  id: '88888888-8888-4888-8888-888888888888',
  category: 'PRODUCT',
  version_label: 'V1',
  storage_bucket: 'public',
  storage_path:
    `organizations/${baseOrder.organization_id}/wos/production-order/`
      + `${baseOrder.id}/images/product/versions/V1/`
      + '88888888-8888-4888-8888-888888888888/source.png',
}), false);
assert.equal(isAllowedWosPrivateImagePath(baseOrder, {
  id: '88888888-8888-4888-8888-888888888888',
  category: 'SIGNED_SAMPLE',
  version_label: 'V1',
  storage_bucket: 'wos-private',
  storage_path:
    `organizations/${baseOrder.organization_id}/wos/production-order/`
      + `${baseOrder.id}/images/product/versions/V1/`
      + '88888888-8888-4888-8888-888888888888/source.png',
}), false, 'Storage path category must match the recorded image category');
const gaps = materialGapLabels(legacyOrder, []);
assert(gaps.includes('客户来料数量未记录'));
assert(gaps.includes('夹具状态未登记'));
assert(gaps.includes('客户来料待车间验收'));

const detailBase: WosInboxDetail = {
  order: baseOrder,
  blockers: [],
  returnReasons: [],
  images: [],
  deliveryBatches: [],
  resources: [{
    resource_type: resourceType,
    status: 'QUANTITY_VERIFIED',
    version_label: 'V1',
    quantity_expected: 3600,
    quantity_arrived: 3600,
    expected_at: '2026-12-01T00:00:00.000Z',
    arrived_at: '2026-12-01T00:00:00.000Z',
    confirmed_at: '2026-12-01T01:00:00.000Z',
    note: null,
  }],
  baselines: [],
  history: [],
  confirmations: [],
  currentPrivateProofState: 'UNVERIFIED',
  reviewReady: false,
  canStart: false,
};
assert.equal(workshopMaterialSettled(detailBase), false);
assert.equal(
  materialOverallStatus(baseOrder, detailBase.resources).label,
  '物料待车间确认',
);
assert.equal(
  materialOverallStatus(baseOrder, detailBase.resources, true).label,
  '车间已验收齐套',
);
const releasedHistory = [{
  previous_status: 'READINESS_CHECK',
  next_status: 'READY_TO_START',
  actor_profile_id: '99999999-9999-4999-8999-999999999999',
  actor_role: 'manager',
  reason_code: 'WOS_V1_START_RELEASE',
  note: 'Current release',
  created_at: '2026-12-02T01:00:00.000Z',
  metadata: { expectedVersion: 1, newVersion: 2 },
}];
assert.equal(currentStartRelease({
  order: baseOrder,
  history: releasedHistory,
})?.created_at, '2026-12-02T01:00:00.000Z');
assert.equal(currentStartRelease({
  order: { ...baseOrder, version: 3 },
  history: [
    ...releasedHistory,
    {
      previous_status: 'READY_TO_START',
      next_status: 'WAITING_MATERIAL',
      actor_profile_id: '99999999-9999-4999-8999-999999999999',
      actor_role: 'manager',
      reason_code: 'WOS_V1_M2_EVIDENCE_INVALIDATED',
      note: 'Proof changed',
      created_at: '2026-12-03T01:00:00.000Z',
      metadata: { expectedVersion: 2, newVersion: 3 },
    },
  ],
}), null, 'A release from an older order version must not remain current');

const inbox = readFileSync(
  'src/components/workshop-orders/ProductionWorkshopInbox.tsx',
  'utf8',
);
const detail = readFileSync(
  'src/components/workshop-orders/ProductionOrderDetailView.tsx',
  'utf8',
);
const handler = readFileSync(
  'src/lib/workshop-orders/production-app-handler.ts',
  'utf8',
);
const route = readFileSync(
  'src/app/workshop-orders/production/orders/[orderId]/page.tsx',
  'utf8',
);
const manufacturingRoute = readFileSync(
  'src/app/api/workshop-orders/v1/manufacturing-projects/route.ts',
  'utf8',
);
const projectLibrary = readFileSync(
  'src/components/workshop-orders/ManufacturingProjectLibrary.tsx',
  'utf8',
);

assert(inbox.includes('查看完整订单'));
assert(inbox.includes('?from=inbox'));
assert(inbox.includes('图片、签样与安全检查'));
assert(inbox.includes('ProductionAssignmentPanel'));
assert(inbox.includes('OperatorActions'));
assert(detail.includes('?view=detail&orderId='));
assert(detail.includes('fetchManufacturingOrderDetail'));
assert(detail.includes('createSignedUrl'));
assert(detail.includes('不展示底层文件路径'));
assert(detail.includes('未自动开工 · canStart=false'));
assert(!detail.includes('service_role'));
assert(handler.includes('manufacturing_project_name'));
assert(handler.includes("'wos_v1_manufacturing_order_list'"));
assert(handler.includes("queryRows(client, 'wos_production_order_batches'"));
assert(handler.includes("queryRows(client, 'wos_resource_readiness'"));
assert(!handler.includes("queryRows(client, 'wos_office_revisions'"));
assert(!handler.includes("queryRows(client, 'wos_v1_m2_receipts'"));
assert(!handler.includes("queryRows(client, 'wos_v1_start_releases'"));
assert(!handler.includes("from('wos_manufacturing_spec_revisions')"));
assert(handler.includes('row.order_id !== order.id'));
assert(handler.includes('row.version_label !== order.version_label'));
assert(handler.includes('if (!exactLookup)'));
assert(manufacturingRoute.includes('manufacturingSpecRevision'));
assert(manufacturingRoute.includes("'wos_v1_manufacturing_project_get'"));
assert(projectLibrary.includes('PRODUCTION_COMPLETED'));
assert(projectLibrary.includes('READY_FOR_SHIPMENT'));
assert(projectLibrary.includes('CLOSED'));
assert(!projectLibrary.includes('<option value="COMPLETED">'));
assert(route.includes("searchParams?.from === 'inbox'"));
assert(!route.includes('service_role'));

console.log('workshop-order-inbox-order-detail.test.ts: PASS');
console.log('WOS_INBOX_PRIMARY_PROJECT_AND_PRODUCT=PASS');
console.log('WOS_INBOX_SINGLE_AND_BATCH_DELIVERY=PASS');
console.log('WOS_INBOX_LEGACY_V11_FIELDS_COMPATIBLE=PASS');
console.log('WOS_ORDER_DETAIL_READONLY_CONTRACT=PASS');
console.log('WOS_ORDER_DETAIL_RLS_SERVER_READ=PASS');
