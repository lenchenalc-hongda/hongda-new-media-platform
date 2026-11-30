import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  isWosManufacturingSelectionConsistent,
  manufacturingProjectOperationSchema,
  manufacturingSpecFormValues,
  sanitizeManufacturingSearchQuery,
  type WosManufacturingProjectSelection,
} from '../../src/lib/workshop-orders/manufacturing-projects';
import {
  parseWosV1AppRequest,
} from '../../src/lib/workshop-orders/production-app-contract';

const ids = {
  customer: '10000000-0000-4000-8000-000000000001',
  project: '20000000-0000-4000-8000-000000000001',
  owner: '30000000-0000-4000-8000-000000000001',
  variant: '40000000-0000-4000-8000-000000000001',
  spec: '50000000-0000-4000-8000-000000000001',
  request: '60000000-0000-4000-8000-000000000001',
} as const;

const selection: WosManufacturingProjectSelection = {
  customerId: ids.customer,
  customerName: 'Synthetic Customer',
  projectId: ids.project,
  projectName: '牙刷 TB315',
  projectOwnerProfileId: ids.owner,
  variantId: ids.variant,
  variantName: '海绵宝宝',
  specRevisionId: ids.spec,
  specRevisionNumber: 3,
  template: {
    id: ids.spec,
    variantId: ids.variant,
    revisionNumber: 3,
    status: 'CONFIRMED',
    productMaterial: 'Food-grade PP',
    surfaceTreatment: 'Matte',
    patternScope: 'Full wrap',
    seamTolerance: '1 mm',
    positionReference: '12 mm below rim',
    customerAcceptanceStandard: 'Synthetic acceptance',
    packagingMethod: 'OPP bag + carton',
    cartonQuantity: 48,
    labelMarkingRule: 'Synthetic label',
    materialNotes: 'Material note',
    filmSpecNotes: 'Film note',
    fixtureNotes: 'Fixture note',
    changeReason: 'Synthetic confirmed revision',
    confirmedAt: '2026-11-29T00:00:00.000Z',
    createdAt: '2026-11-29T00:00:00.000Z',
  },
};

assert.equal(sanitizeManufacturingSearchQuery('  牙刷%TB315_  '), '牙刷TB315');
assert.equal(sanitizeManufacturingSearchQuery('a'.repeat(100)).length, 80);
assert.equal(isWosManufacturingSelectionConsistent(selection), true);
assert.equal(isWosManufacturingSelectionConsistent({
  ...selection,
  projectId: 'not-a-uuid',
}), false);
assert.equal(isWosManufacturingSelectionConsistent({
  ...selection,
  template: null,
}), false);
assert.equal(isWosManufacturingSelectionConsistent({
  ...selection,
  template: { ...selection.template!, status: 'DRAFT' },
}), false);

assert.deepEqual(manufacturingSpecFormValues(selection.template), {
  productMaterial: 'Food-grade PP',
  surfaceTreatment: 'Matte',
  patternScope: 'Full wrap',
  seamTolerance: '1 mm',
  positionReference: '12 mm below rim',
  customerAcceptanceStandard: 'Synthetic acceptance',
  packagingMethod: 'OPP bag + carton',
  cartonQuantity: '48',
  labelMarkingRule: 'Synthetic label',
  materialNotes: 'Material note',
  filmSpecNotes: 'Film note',
  fixtureNotes: 'Fixture note',
});

assert.equal(manufacturingProjectOperationSchema.safeParse({
  action: 'SAVE_PROJECT',
  requestId: ids.request,
  projectId: null,
  customerId: ids.customer,
  projectName: '牙刷 TB315',
  projectCode: 'TB315',
  processingType: '热转印',
  ownerProfileId: null,
  status: 'CONFIRMED',
  description: null,
  sourceKind: 'MANUAL',
  sourceReference: null,
  verificationStatus: 'VERIFIED',
  expectedRevision: 0,
  changeReason: '新建确认项目',
}).success, true);

assert.equal(manufacturingProjectOperationSchema.safeParse({
  action: 'SAVE_SPEC',
  requestId: ids.request,
  variantId: ids.variant,
  expectedRevision: 0,
  confirm: true,
  productMaterial: 'Food-grade PP',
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
  changeReason: '确认初始生产规格',
}).success, true);

assert(parseWosV1AppRequest({
  operation: 'CREATE_ORDER',
  requestId: ids.request,
  payload: {
    orderNumber: 'WOS-MFG-001',
    customerId: ids.customer,
    customerNameSnapshot: selection.customerName,
    projectNameSnapshot: selection.projectName,
    manufacturingProjectId: selection.projectId,
    manufacturingVariantId: selection.variantId,
    manufacturingSpecRevisionId: selection.specRevisionId,
    productName: selection.variantName,
    priority: 'MEDIUM',
    requestedQuantity: 100,
    incomingMaterialQuantity: 102,
    incomingMaterialArrivalDate: '2026-12-01',
    incomingMaterialArrivalStatus: 'EXPECTED',
    filmQuantity: 3.5,
    filmQuantityUnit: 'METER',
    filmArrivalDate: '2026-12-02',
    filmArrivalStatus: 'EXPECTED',
    fixtureArrivalStatus: 'ARRIVED',
    rollerRequired: false,
    currentBatchQuantity: 100,
    plannedShipDate: '2026-12-06',
    splitDelivery: false,
    productMaterial: 'Food-grade PP',
  },
}));

assert.equal(parseWosV1AppRequest({
  operation: 'CREATE_ORDER',
  requestId: ids.request,
  payload: {
    orderNumber: 'WOS-MFG-AMBIGUOUS',
    customerId: ids.customer,
    customerNameSnapshot: selection.customerName,
    projectId: '70000000-0000-4000-8000-000000000001',
    projectNameSnapshot: selection.projectName,
    manufacturingProjectId: selection.projectId,
    manufacturingVariantId: selection.variantId,
    manufacturingSpecRevisionId: selection.specRevisionId,
    productName: selection.variantName,
    priority: 'MEDIUM',
    requestedQuantity: 100,
    incomingMaterialQuantity: 102,
    incomingMaterialArrivalDate: '2026-12-01',
    incomingMaterialArrivalStatus: 'EXPECTED',
    filmQuantity: 3.5,
    filmQuantityUnit: 'METER',
    filmArrivalDate: '2026-12-02',
    filmArrivalStatus: 'EXPECTED',
    fixtureArrivalStatus: 'ARRIVED',
    rollerRequired: false,
    currentBatchQuantity: 100,
    plannedShipDate: '2026-12-06',
    splitDelivery: false,
    productMaterial: 'Food-grade PP',
  },
}), null);

const migration = readFileSync(
  'supabase/migrations/20261129170000_wos_manufacturing_project_library.sql',
  'utf8',
);
const rollback = readFileSync(
  'docs/workshop-order-system/production-readiness/sql/WOS_V1_MANUFACTURING_PROJECT_LIBRARY_ROLLBACK_NOT_AUTHORIZED.sql',
  'utf8',
);
const selector = readFileSync(
  'src/components/workshop-orders/ProductionManufacturingSelector.tsx',
  'utf8',
);
const detail = readFileSync(
  'src/components/workshop-orders/ManufacturingProjectDetailView.tsx',
  'utf8',
);
const orderDetail = readFileSync(
  'src/components/workshop-orders/ManufacturingOrderOverviewDetail.tsx',
  'utf8',
);
const library = readFileSync(
  'src/components/workshop-orders/ManufacturingProjectLibrary.tsx',
  'utf8',
);
const apiRoute = readFileSync(
  'src/app/api/workshop-orders/v1/manufacturing-projects/route.ts',
  'utf8',
);
const runner = readFileSync(
  'tests/sql/run-wos-v1-manufacturing-project-library-pg17.sh',
  'utf8',
);

for (const marker of [
  'wos_manufacturing_projects',
  'wos_manufacturing_product_variants',
  'wos_manufacturing_spec_revisions',
  'wos_manufacturing_project_events',
  'manufacturing_project_id',
  'manufacturing_variant_id',
  'manufacturing_spec_revision_id',
  'REVOKE ALL ON TABLE public.wos_manufacturing_projects',
  'GRANT EXECUTE ON FUNCTION public.wos_v1_manufacturing_project_list',
  'CREATE OR REPLACE FUNCTION public.wos_create_production_order',
  "v_project_id := NULL;",
  'MANUFACTURING_PROJECT_LINK_DENIED',
  'MANUFACTURING_VARIANT_LINK_DENIED',
  'MANUFACTURING_SPEC_LINK_DENIED',
  'wos_v1_reject_immutable_manufacturing_event',
  'wos_v1_manufacturing_order_list',
  'wos_v1_manufacturing_order_get',
  'cpc_can_read_customer_reference',
]) {
  assert(migration.includes(marker), 'manufacturing migration missing ' + marker);
}
assert(!migration.includes('wos_manufacturing_customers'));
assert(!migration.includes('CREATE TABLE public.wos_manufacturing_customer'));

for (const marker of [
  'WOS_V1_MANUFACTURING_PROJECTS_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION',
  'wos_manufacturing_migration_snapshots',
  'EXECUTE v_snapshot.definition',
  'DROP COLUMN IF EXISTS manufacturing_project_id',
  "NOTIFY pgrst, 'reload schema'",
]) {
  assert(rollback.includes(marker), 'manufacturing rollback missing ' + marker);
}

for (const marker of [
  'CPC 客户搜索结果',
  '搜索项目名称、编码或款式',
  '+ 新建项目',
  '+ 新建款式',
  '当前引用：',
  '重新载入标准规格',
  '更新产品标准规格',
  '确认并保存首版产品规格',
  '暂无关联生产订单',
  '无需先建立 CPC 销售项目',
  'onPointerDown',
  'Escape',
]) {
  assert(selector.includes(marker), 'manufacturing selector missing ' + marker);
}

assert(detail.includes('用此款式重新下单'));
assert(detail.includes('历史生产订单'));
assert(detail.includes('规格版本与变更记录'));
assert(library.includes('加工项目总览'));
assert(library.includes('加工订单总览'));
assert(library.includes('下单日期从'));
assert(library.includes('业务员'));
assert(orderDetail.includes('实际完工时间'));
assert(orderDetail.includes('尚未记录'));
assert(apiRoute.includes("view === 'orders'"));
assert(apiRoute.includes("view === 'order-detail'"));
assert(apiRoute.includes('wos_v1_manufacturing_order_list'));
assert(apiRoute.includes('wos_v1_manufacturing_order_get'));
assert(runner.includes('WOS_V1_MANUFACTURING_DATA_RETAINING_ROLLBACK=PASS'));
assert(runner.includes('WOS_V1_MANUFACTURING_ROLLBACK_REINSTALL=PASS'));

console.log('workshop-order-manufacturing-projects.test.ts: PASS');
