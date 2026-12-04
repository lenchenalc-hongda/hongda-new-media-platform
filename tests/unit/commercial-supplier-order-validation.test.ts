import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import {
  UUID_PATTERN, buildSupplierOrderPrintableSnapshot, formatSupplierMoney,
  lineAmountThousandths, supplierOrderFilePath, validateSupplierOrder, toThousandths,
} from '../../src/lib/commercial-supplier-orders/validation';
import {
  supplierManagementEnabled,
  supplierOrdersEnabled,
} from '../../src/lib/commercial-supplier-orders/availability';
import {
  MAX_SUPPLIER_SYSTEM_LOCKS,
  SUPPLIER_SYSTEM_LOCK_PASSWORD_PATTERN,
  formatShanghaiDateTime,
  isoToShanghaiDateTimeInput,
  shanghaiDateTimeInputToIso,
  supplierOrderHasSystemLockData,
  supplierOrderSystemLocks,
  supplierSystemLockEnabled,
} from '../../src/lib/commercial-supplier-orders/system-lock';

const valid = {
  order: { supplier: '外协花膜厂', deliveryDate: '2026-11-20', orderDate: '2026-10-31' },
  lines: [{ id: 1, category: '热转印花膜', name: '亮金花膜', spec: '', unit: '卷',
    quantity: '1.125', price: '100.005', note: '' }],
};
const good = validateSupplierOrder(valid);
assert.equal(good.ok, true);
if (good.ok) assert.equal(good.amountThousandths, 112506);
assert.equal(lineAmountThousandths('0.1','0.2'), BigInt(20));
assert.equal(lineAmountThousandths('1.125','100.005'), BigInt(112506));
assert.equal(toThousandths('1630'), BigInt(1630000));
assert.equal(lineAmountThousandths('1.1234','2'), null);
assert.equal(lineAmountThousandths('-1','3'), null);
assert.equal(lineAmountThousandths('0','3'), null);
assert.equal(lineAmountThousandths('1','0'), null);
assert.equal(formatSupplierMoney(112506), '112.506');
assert.equal(formatSupplierMoney(BigInt(1000)), '1.00');
assert.equal(formatSupplierMoney(BigInt(1005)), '1.005');
assert.equal(formatSupplierMoney(BigInt(123450)), '123.45');
assert.equal(formatSupplierMoney(BigInt(1234500)), '1,234.50');
assert.equal(formatSupplierMoney(BigInt(-1005)), '-1.005');

// HALF_UP is applied exactly once per line at 0.001 RMB precision.
assert.equal(lineAmountThousandths('0.003', '1.5'), BigInt(5));
assert.equal(lineAmountThousandths('0.003', '1.499'), BigInt(4));
assert.equal(lineAmountThousandths('1.005', '1.001'), BigInt(1006));
assert.equal(toThousandths('999999999999.999'), BigInt(999999999999999));
assert.equal(lineAmountThousandths('1.001', '0.999'), BigInt(1000));
assert.equal(formatSupplierMoney(BigInt(1000)), '1.00');
assert.equal(validateSupplierOrder({ ...valid, lines: [{ ...valid.lines[0], quantity: '1.0001' }] }).ok, false);
assert.equal(formatSupplierMoney(lineAmountThousandths('0.003', '1.5')!), '0.005');
assert.equal(validateSupplierOrder({ ...valid, order: {...valid.order, supplier:''} }).ok, false);
assert.equal(validateSupplierOrder({ ...valid, order: {...valid.order, deliveryDate:'2026-02-30'} }).ok, false);
assert.equal(validateSupplierOrder({ ...valid, lines: [{...valid.lines[0], price:'Infinity'}] }).ok, false);
assert.equal(validateSupplierOrder({ ...valid, lines: [{...valid.lines[0], price:'100.0055'}] }).ok, false);
assert.equal(validateSupplierOrder({ ...valid, lines: [{...valid.lines[0], quantity:'1000000000000', price:'1000000000000'}] }).ok, false);
const locked = {
  ...valid,
  order: {
    ...valid.order,
    supplierMode: 'REGISTERED',
    supplierId: 'a5634c50-2f18-4cf9-ab68-93e69ee1fa23',
    systemLockEnabled: 'true',
    systemLockTime: '2027-01-15T01:30:00.000Z',
    systemLockPassword: '00123456',
  },
};
assert.equal(validateSupplierOrder(locked).ok, true);
assert.equal(supplierSystemLockEnabled(locked.order), true);
assert.equal(MAX_SUPPLIER_SYSTEM_LOCKS, 3);
assert.equal(SUPPLIER_SYSTEM_LOCK_PASSWORD_PATTERN.test('00123456'), true);
assert.equal(validateSupplierOrder({
  ...locked,
  order: { ...locked.order, systemLockPassword: '1234567' },
}).ok, false);
assert.equal(validateSupplierOrder({
  ...locked,
  order: { ...locked.order, systemLockTime: '' },
}).ok, false);
assert.equal(validateSupplierOrder({
  ...locked,
  order: { ...locked.order, supplierMode: 'TEMPORARY' },
}).ok, false);
assert.equal(supplierOrderHasSystemLockData(locked.order), true);
assert.equal(supplierOrderHasSystemLockData({
  systemLockEnabled: 'false',
  systemLockTime: '',
  systemLockPassword: '00123456',
}), true);
assert.equal(supplierOrderHasSystemLockData({
  systemLockEnabled: 'false',
  systemLockTime: '',
  systemLockPassword: '',
}), false);
const multiLocked = {
  ...locked,
  systemLocks: [
    { lockTime: '2027-01-15T01:30:00.000Z', password: '00123456' },
    { lockTime: '2027-01-16T01:30:00.000Z', password: '00234567' },
    { lockTime: '2027-01-17T01:30:00.000Z', password: '00345678' },
  ],
};
assert.equal(validateSupplierOrder(multiLocked).ok, true);
assert.deepEqual(
  supplierOrderSystemLocks(multiLocked.order, multiLocked.systemLocks),
  multiLocked.systemLocks,
);
assert.equal(supplierOrderHasSystemLockData(
  { ...multiLocked.order, systemLockEnabled: 'false', systemLockTime: '', systemLockPassword: '' },
  multiLocked.systemLocks,
), true);
assert.equal(validateSupplierOrder({
  ...multiLocked,
  systemLocks: [...multiLocked.systemLocks, {
    lockTime: '2027-01-18T01:30:00.000Z',
    password: '00456789',
  }],
}).ok, false);
assert.equal(validateSupplierOrder({
  ...multiLocked,
  systemLocks: [multiLocked.systemLocks[0], multiLocked.systemLocks[0]],
}).ok, false);
assert.equal(validateSupplierOrder({
  ...multiLocked,
  systemLocks: [
    { ...multiLocked.systemLocks[0], lockTime: '2027-01-17T01:30:00.000Z' },
    { ...multiLocked.systemLocks[1], lockTime: '2027-01-16T01:30:00.000Z' },
  ],
}).ok, false);
assert.equal(validateSupplierOrder({
  ...multiLocked,
  order: { ...multiLocked.order, systemLockPassword: '99999999' },
}).ok, false);
assert.equal(validateSupplierOrder({
  ...locked,
  order: { ...locked.order, systemLockEnabled: 'false' },
}).ok, false);
assert.equal(shanghaiDateTimeInputToIso('2027-01-15T09:30'), '2027-01-15T01:30:00.000Z');
assert.equal(isoToShanghaiDateTimeInput('2027-01-15T01:30:00.000Z'), '2027-01-15T09:30');
assert.match(formatShanghaiDateTime('2027-01-15T01:30:00.000Z'), /2027.*01.*15.*09.*30/);
assert(UUID_PATTERN.test('a5634c50-2f18-4cf9-ab68-93e69ee1fa23'));
assert(!UUID_PATTERN.test('a5634c50-2f18-4cf9-ab68-93e69ee1fa23-not-uuid'));

const migration = readFileSync(new URL('../../supabase/migrations/20261031133000_commercial_supplier_order_rpc_hardening.sql', import.meta.url), 'utf8');
const draftsMigration = readFileSync(new URL('../../supabase/migrations/20261031110000_commercial_supplier_order_drafts.sql', import.meta.url), 'utf8');
const versionsMigration = readFileSync(new URL('../../supabase/migrations/20261031120000_commercial_supplier_order_versions.sql', import.meta.url), 'utf8');
const api = readFileSync(new URL('../../src/app/api/commercial-documents/production-orders/confirmed/route.ts', import.meta.url), 'utf8');
const detailApi = readFileSync(new URL('../../src/app/api/commercial-documents/production-orders/confirmed/[id]/route.ts', import.meta.url), 'utf8');
const draftsApi = readFileSync(new URL('../../src/app/api/commercial-documents/production-orders/drafts/route.ts', import.meta.url), 'utf8');
const draftDetailApi = readFileSync(new URL('../../src/app/api/commercial-documents/production-orders/drafts/[id]/route.ts', import.meta.url), 'utf8');
const editor = readFileSync(new URL('../../src/components/commercial-documents/SupplierProductionOrderWorkbench.tsx', import.meta.url), 'utf8');
const orderPreview = readFileSync(new URL('../../src/components/commercial-documents/SupplierOrderPreview.tsx', import.meta.url), 'utf8');
const management = readFileSync(new URL('../../src/components/commercial-documents/SupplierManagementWorkbench.tsx', import.meta.url), 'utf8');
const supplierApi = readFileSync(new URL('../../src/app/api/commercial-documents/suppliers/route.ts', import.meta.url), 'utf8');
const productApi = readFileSync(new URL('../../src/app/api/commercial-documents/suppliers/[id]/products/route.ts', import.meta.url), 'utf8');
const systemLockApi = readFileSync(new URL('../../src/app/api/commercial-documents/production-orders/system-lock-password/route.ts', import.meta.url), 'utf8');
const documentServer = readFileSync(new URL('../../src/lib/commercial-supplier-orders/document-server.ts', import.meta.url), 'utf8');
const permissionsMigration = readFileSync(new URL('../../supabase/migrations/20261203110000_commercial_supplier_order_lock_permissions.sql', import.meta.url), 'utf8');
const multiLockMigration = readFileSync(new URL('../../supabase/migrations/20261203120000_commercial_supplier_order_multi_locks.sql', import.meta.url), 'utf8');
const managementMigration = readFileSync(new URL('../../supabase/migrations/20261202190000_commercial_supplier_management_v1.sql', import.meta.url), 'utf8');
const foundationMigration = readFileSync(new URL('../../supabase/migrations/20261202170000_commercial_supplier_order_foundation.sql', import.meta.url), 'utf8');
const versionReadScopeMigration = readFileSync(new URL('../../supabase/migrations/20261202200000_commercial_supplier_version_read_scope.sql', import.meta.url), 'utf8');
const productionBaselineRunner = readFileSync(new URL('../../tests/sql/run-commercial-supplier-production-baseline-pg17.sh', import.meta.url), 'utf8');
assert(migration.includes('AMOUNT_MISMATCH'), 'RPC must check trusted amount');
assert(migration.includes('pg_advisory_xact_lock'), 'RPC idempotency retries must serialize');
assert(migration.includes('REQUEST_MISMATCH'), 'RPC must reject changed replay');
assert(migration.includes('SUPPLIER_ORDER_VERSION_IMMUTABLE'), 'Archived versions must be immutable');
assert(migration.includes('p_expected_version + 1'), 'Formal saves must append the next immutable version');
assert(migration.includes('v_order.latest_version <> p_expected_version'), 'Stale formal saves must conflict');
assert(versionsMigration.includes('unique(order_id,version)'), 'Order history must have one row per version');
assert(versionsMigration.includes('v_order.latest_version<>p_expected_version'), 'Formal writes must compare expected versions');
assert(api.includes('validateSupplierOrder'), 'Server endpoint must validate snapshots');
assert(api.includes("query = query.eq('owner_profile_id'"), 'Non-manager list must restrict owner');
assert(api.includes("rpc('commercial_supplier_order_issue'"),
  'Formal saves must use the transactional RPC that also archives the source draft');
assert(api.includes('expectedVersion'), 'Formal saves must require an expected version');
assert(api.includes('CONFIRMATION_UNAVAILABLE'), 'Formal saves must return a DB-confirmed snapshot');
assert(detailApi.includes('.order(\'version\',{ascending:false})'), 'History must return newest formal versions');
assert(draftsApi.includes('owner_profile_id:ctx.profile.id'), 'Draft creation must stamp the authenticated owner');
assert(draftsApi.includes('revision'), 'Draft creation response must expose its revision');
assert(draftDetailApi.includes('expectedRevision'), 'Draft updates must require a revision');
assert(draftDetailApi.includes(".eq('revision',rev)"), 'Draft updates must use compare-and-swap');
assert(draftDetailApi.includes('VERSION_CONFLICT') && draftDetailApi.includes('409'), 'Stale drafts must return a visible conflict');
assert(draftsMigration.includes('p.id=commercial_supplier_order_drafts.owner_profile_id'), 'Draft ownership must be enforced in RLS');
assert(draftsMigration.includes('supplier_drafts_update'), 'Draft revisions must be updated in place under ownership');
assert(versionsMigration.includes('p.id=commercial_supplier_orders.owner_profile_id'), 'Formal order reads must enforce owner or manager scope');
assert(versionsMigration.includes('revoke all on public.commercial_supplier_orders from public, anon, authenticated'),
  'Formal order writes must not be available as direct table mutations');
assert(editor.includes('xl:grid-cols-[minmax(0,0.95fr)_minmax(520px,1.05fr)]'), 'Editor stays left of preview on desktop');
const availability=readFileSync(new URL('../../src/lib/commercial-supplier-orders/availability.ts',import.meta.url),'utf8');
const supplierPage=readFileSync(new URL('../../src/app/commercial-documents/production-orders/page.tsx',import.meta.url),'utf8');
const supplierDraftApi=readFileSync(new URL('../../src/app/api/commercial-documents/production-orders/drafts/route.ts',import.meta.url),'utf8');
const supplierHistoryApi=readFileSync(new URL('../../src/app/api/commercial-documents/production-orders/confirmed/[id]/route.ts',import.meta.url),'utf8');
const nav=readFileSync(new URL('../../src/lib/constants/navigation.ts',import.meta.url),'utf8');
assert(availability.includes('SUPPLIER_ORDERS_PRODUCTION_APPROVED'));
assert(supplierPage.includes('supplierOrdersEnabled()'));
assert(api.includes('supplierOrdersEnabled()'));
assert(supplierDraftApi.includes('supplierOrdersEnabled()'));
assert(supplierHistoryApi.includes('supplierOrdersEnabled()'));
assert(nav.includes("NEXT_PUBLIC_FEATURE_SUPPLIER_ORDERS === 'true'"));
assert(editor.includes("setConfirmedId('')"), 'Opening a draft must not overwrite a previous confirmed order');
assert(editor.includes('versionHistory'), 'Historical snapshots must be selectable');
assert(editor.includes('buildSupplierOrderPrintableSnapshot'), 'Preview and print must share one frozen snapshot model');
assert(orderPreview.includes('buildSupplierOrderPrintableSnapshot') && orderPreview.includes('printable.lines.map'),
  'Printable historical data must render from the frozen snapshot model');
assert(editor.includes('供应商常用产品'));
assert(editor.includes('本次成交单价'));
assert(editor.includes('保存为供应商常用产品'));
assert(editor.includes('技术附件'));
assert(editor.includes('打印 / 保存为 PDF'),
  'Supplier workbench must expose the unified archive-before-print action');
assert(editor.includes('机器系统锁'));
assert(editor.includes('随机生成此锁密码'));
assert(editor.includes('systemLockEnabled'));
assert(editor.includes('systemLockPassword'));
assert(editor.includes('添加第二道锁'));
assert(editor.includes('添加第三道锁'));
assert(editor.includes('systemLocks'));
assert(!editor.includes('showSystemLockPassword'));
assert(editor.includes('type="text"'));
assert(editor.includes('第 {index + 1} 道系统锁'));
assert(editor.includes("equipmentSupplier && userRole !== 'operator'"),
  'Operator must not see the system-lock editor');
assert(editor.includes("canViewSystemLockPassword={userRole !== 'operator'}"),
  'Operator preview must mask system-lock passwords');
assert(orderPreview.includes('supplier-system-lock'));
assert(orderPreview.includes('systemLocks.map'));
assert(orderPreview.includes('formatShanghaiDateTime(lock.lockTime)'));
assert(orderPreview.includes('lock.password'));
assert(systemLockApi.includes('randomInt'));
assert(systemLockApi.includes("eq('org_id', ctx.profile.org_id)"));
assert(systemLockApi.includes("supplier.data.category !== '设备供应商'"));
assert(documentServer.includes("['admin', 'manager', 'operator', 'sales'].includes(ctx.profile.role)"),
  'Operator must retain ordinary production-order API access');
assert(supplierPage.includes("'admin','manager','operator','sales'"),
  'Operator must retain the ordinary supplier-order page');
assert(systemLockApi.includes("['admin', 'manager', 'sales'].includes(ctx.profile.role)"),
  'Operator must remain unable to generate system-lock passwords');
assert(permissionsMigration.includes('commercial_supplier_order_snapshot_has_lock_data'));
assert(permissionsMigration.includes('commercial_supplier_order_operator_safe'));
assert(permissionsMigration.includes('commercial_supplier_order_operator_draft_guard'));
assert(permissionsMigration.includes('commercial_supplier_order_operator_version_guard'));
assert(permissionsMigration.includes("p.role = 'operator'"));
assert(multiLockMigration.includes("jsonb_array_length(v_raw_locks) NOT BETWEEN 1 AND 3"));
assert(multiLockMigration.includes('SYSTEM_LOCK_TIMES_NOT_ASCENDING'));
assert(multiLockMigration.includes('SYSTEM_LOCK_COMPATIBILITY_MIRROR_MISMATCH'));
assert(multiLockMigration.includes("p_snapshot ? 'systemLocks'"));
assert(!existsSync(new URL('../../supabase/migrations/20261203100000_commercial_supplier_machine_locks.sql', import.meta.url)),
  'Superseded machine-lock migration must not remain in the final tree');
assert(!editor.includes('SUPPLIER_MACHINE_LOCK_ENCRYPTION_KEY'));
assert(orderPreview.includes('supplier-order-preview') && orderPreview.includes('supplier-order-table'),
  'Supplier order preview must use the dedicated compact print layout');
assert(orderPreview.includes('[4,25,17,14,20,20]'),
  'Supplier order preview columns must stay balanced in the side-by-side workspace');
assert(orderPreview.includes('数量 / 单位') && orderPreview.includes('单价 / 类型'),
  'Supplier order preview must combine cramped columns into readable pairs');
assert(editor.includes('min-width: 560px'),
  'Mobile preview must preserve a readable table width with contained horizontal scrolling');
assert(orderPreview.includes('暂无产品明细'),
  'Empty supplier orders must not render a bare oversized table header');
assert(!editor.includes('关联 CPC 客户（可选）'),
  'Supplier order editor must not expose the optional CPC customer association');
assert(!editor.includes('关联 CPC 项目（可选）'),
  'Supplier order editor must not expose the optional CPC project association');
assert(!orderPreview.includes('<strong>关联客户 / 项目：</strong>'),
  'Supplier order preview must not print the removed CPC association');
assert(editor.includes('attachSupplierPrintDocument'),
  'Printing must detach the A4 document from scroll and sticky layout ancestors');
assert(editor.includes('body > *:not(#supplier-print)'),
  'Print CSS must render only the detached supplier document');
assert(management.includes('供应商常用产品与价格库'));
assert(management.includes('修改采购基准价或标准销售价必须填写价格变更说明'));
assert(supplierApi.includes("rpc('commercial_supplier_save_supplier'"));
assert(productApi.includes("rpc('commercial_supplier_save_product'"));
assert(managementMigration.includes('commercial_suppliers'));
assert(managementMigration.includes('commercial_supplier_products'));
assert(managementMigration.includes('commercial_supplier_product_price_history'));
assert(managementMigration.includes('commercial_supplier_order_line_snapshots'));
assert(managementMigration.includes('FIXED_PRICE_MISMATCH'));
assert(managementMigration.includes('commercial-supplier-order-files'));
assert(foundationMigration.includes('20261202160000'),
  'Foundation migration must document its Production baseline');
assert(foundationMigration.includes('public.commercial_supplier_order_drafts'));
assert(foundationMigration.includes('public.commercial_supplier_orders'));
assert(foundationMigration.includes('public.commercial_supplier_order_versions'));
assert(foundationMigration.includes('SECURITY DEFINER'));
assert(foundationMigration.includes("SET search_path = ''"));
assert(foundationMigration.includes('pg_advisory_xact_lock'));
assert(foundationMigration.includes('AMOUNT_MISMATCH'));
assert(foundationMigration.includes('supplier_order_version_immutable'));
assert(!foundationMigration.includes("exists(select 1 from public.commercial_supplier_orders o\n   where o.id=commercial_supplier_order_versions.order_id"),
  'Foundation must not install the historical broad version-read policy');
assert(versionReadScopeMigration.includes('drop policy if exists supplier_order_versions_read'));
assert(versionReadScopeMigration.includes('p.id = o.owner_profile_id'));
assert(versionReadScopeMigration.includes("p.role in ('admin', 'manager')"));
assert(productionBaselineRunner.includes('20261202160000_commercial_delivery_draft_actions.sql'));
assert(productionBaselineRunner.includes('20261202170000_commercial_supplier_order_foundation.sql'));
assert(productionBaselineRunner.includes('commercial-supplier-foundation-verify.sql'));
assert(productionBaselineRunner.includes('20261202190000_commercial_supplier_management_v1.sql'));
assert(productionBaselineRunner.includes('20261202200000_commercial_supplier_version_read_scope.sql'));
assert(productionBaselineRunner.includes('commercial-supplier-production-baseline-verify.sql'));
assert.equal(
  supplierOrderFilePath(
    '71000000-0000-4000-8000-000000000001',
    'orders',
    '73000000-0000-4000-8000-000000000002',
    'sample drawing.pdf',
    'stable-nonce',
  ),
  'organizations/71000000-0000-4000-8000-000000000001/orders/73000000-0000-4000-8000-000000000002/stable-nonce-sample-drawing.pdf',
);

const v1 = {
  order: {
    ...valid.order,
    supplier: '历史供应商 V1',
    remarks: 'V1 冻结备注',
    systemLockEnabled: 'true',
    systemLockTime: '2027-01-15T01:30:00.000Z',
    systemLockPassword: '00123456',
  },
  lines: [{ ...valid.lines[0], quantity: '0.003', price: '1.5' }],
};
const v2 = {
  order: {
    ...valid.order,
    supplier: '当前供应商 V2',
    remarks: 'V2 当前备注',
    systemLockEnabled: 'true',
    systemLockTime: '2027-02-15T01:30:00.000Z',
    systemLockPassword: '00987654',
  },
  lines: [{ ...valid.lines[0], name: '新版花膜', quantity: '1.005', price: '1.001' }],
};
const printableV1 = buildSupplierOrderPrintableSnapshot(v1);
assert.deepEqual(printableV1.order, v1.order, 'Printable snapshot must preserve every order field');
assert.deepEqual(printableV1.lines[0].line, v1.lines[0], 'Printable snapshot must preserve every line field');
assert.equal(printableV1.lines[0].amountThousandths, BigInt(5));
assert.equal(printableV1.order.systemLockPassword, '00123456');
assert.equal(formatSupplierMoney(printableV1.totalThousandths), '0.005');
const printableV2 = buildSupplierOrderPrintableSnapshot(v2);
assert.notDeepEqual(printableV1, printableV2, 'Selecting V2 must not reuse V1 print content');
assert.equal(printableV2.lines[0].amountThousandths, BigInt(1006));
assert.equal(printableV2.order.systemLockPassword, '00987654');
assert.equal(formatSupplierMoney(printableV2.totalThousandths), '1.006');

const originalFeatureFlag = process.env.FEATURE_SUPPLIER_ORDERS;
const originalVercelEnvironment = process.env.VERCEL_ENV;
const originalProductionApproval = process.env.SUPPLIER_ORDERS_PRODUCTION_APPROVED;
try {
  delete process.env.FEATURE_SUPPLIER_ORDERS;
  delete process.env.VERCEL_ENV;
  delete process.env.SUPPLIER_ORDERS_PRODUCTION_APPROVED;
  assert.equal(supplierOrdersEnabled(), false, 'Server feature gate must default closed');
  process.env.FEATURE_SUPPLIER_ORDERS = 'true';
  assert.equal(supplierOrdersEnabled(), true);
  assert.equal(supplierManagementEnabled(), true);
  process.env.VERCEL_ENV = 'production';
  assert.equal(supplierOrdersEnabled(), false, 'Production must remain closed without explicit approval');
  process.env.SUPPLIER_ORDERS_PRODUCTION_APPROVED = 'true';
  assert.equal(supplierOrdersEnabled(), true);
  assert.equal(supplierManagementEnabled(), true);
} finally {
  if (originalFeatureFlag === undefined) delete process.env.FEATURE_SUPPLIER_ORDERS;
  else process.env.FEATURE_SUPPLIER_ORDERS = originalFeatureFlag;
  if (originalVercelEnvironment === undefined) delete process.env.VERCEL_ENV;
  else process.env.VERCEL_ENV = originalVercelEnvironment;
  if (originalProductionApproval === undefined) delete process.env.SUPPLIER_ORDERS_PRODUCTION_APPROVED;
  else process.env.SUPPLIER_ORDERS_PRODUCTION_APPROVED = originalProductionApproval;
}
console.log('commercial-supplier-order-validation.test.ts: PASS');
