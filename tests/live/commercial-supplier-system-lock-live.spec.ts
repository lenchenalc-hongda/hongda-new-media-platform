import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createClient } from '@supabase/supabase-js';
import type { SupplierOrderPayload } from '../../src/lib/commercial-supplier-orders/validation';

const PROJECT_REF = 'xulmpqaknlwqqculbsek';
const SUPABASE_URL = `https://${PROJECT_REF}.supabase.co`;
const ANON_KEY = process.env.QA_ANON_KEY || '';
const ORDER_NO = process.env.QA_SYSTEM_LOCK_ORDER_NO || 'HD-BP-2612-48A33A0D2B';
assert(ANON_KEY, 'QA_ANON_KEY_REQUIRED');

type Identity = { email: string; password: string };

function identity(service: string): Identity {
  const hex = execFileSync(
    'security',
    ['find-generic-password', '-s', service, '-w'],
    { encoding: 'utf8' },
  ).trim();
  return JSON.parse(Buffer.from(hex, 'hex').toString('utf8')) as Identity;
}

async function client(value?: Identity) {
  const supabase = createClient(SUPABASE_URL, ANON_KEY, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  });
  if (value) {
    const login = await supabase.auth.signInWithPassword(value);
    assert.ifError(login.error);
  }
  return supabase;
}

const admin = await client(identity('WOS_V1_QA_IDENTITY_OFFICE_ADMIN'));
const viewer = await client(identity('WOS_V1_QA_IDENTITY_VIEWER'));
const crossOrg = await client(identity('WOS_V1_QA_IDENTITY_CROSS_ORG_MANAGER'));
const anonymous = await client();

const order = await admin.from('commercial_supplier_orders')
  .select('id,order_no')
  .eq('order_no', ORDER_NO)
  .maybeSingle();
assert.ifError(order.error);
assert(order.data?.id, 'QA_SYSTEM_LOCK_ORDER_NOT_FOUND');

const adminVersions = await admin.from('commercial_supplier_order_versions')
  .select('version,snapshot')
  .eq('order_id', order.data.id)
  .order('version', { ascending: true });
assert.ifError(adminVersions.error);
assert.equal(adminVersions.data?.length, 3);
const snapshots = (adminVersions.data ?? []).map(
  row => row.snapshot as SupplierOrderPayload,
);
assert.equal(snapshots[0].order.systemLockPassword, '54490096');
assert.equal(snapshots[1].order.systemLockPassword, '54490096');
assert.equal(snapshots[2].order.systemLockPassword, '98222553');
assert.equal(snapshots[0].order.remarks || '', '');
assert.equal(snapshots[1].order.remarks, 'V2 normal field change');
assert.equal(snapshots[2].order.remarks, 'V2 normal field change');

const viewerDenied = await viewer.from('commercial_supplier_order_versions')
  .select('version,snapshot')
  .eq('order_id', order.data.id);
assert.ifError(viewerDenied.error);
assert.equal(viewerDenied.data?.length, 0, 'VIEWER_CAN_READ_SYSTEM_LOCK_VERSIONS');

const crossOrgDenied = await crossOrg.from('commercial_supplier_order_versions')
  .select('version,snapshot')
  .eq('order_id', order.data.id);
assert.ifError(crossOrgDenied.error);
assert.equal(crossOrgDenied.data?.length, 0, 'CROSS_ORG_CAN_READ_SYSTEM_LOCK_VERSIONS');

const anonymousRead = await anonymous.from('commercial_supplier_order_versions')
  .select('version,snapshot')
  .eq('order_id', order.data.id);
assert(anonymousRead.error, 'ANONYMOUS_CAN_READ_SYSTEM_LOCK_VERSIONS');

const equipmentSupplier = await admin.from('commercial_suppliers')
  .select('id,company_name,category,status')
  .eq('category', '设备供应商')
  .eq('status', 'active')
  .limit(1)
  .maybeSingle();
assert.ifError(equipmentSupplier.error);
assert(equipmentSupplier.data?.id, 'QA_EQUIPMENT_SUPPLIER_NOT_FOUND');

const multiLocks = [
  { lockTime: '2027-03-10T01:30:00.000Z', password: '01000001' },
  { lockTime: '2027-03-11T01:30:00.000Z', password: '01000002' },
  { lockTime: '2027-03-12T01:30:00.000Z', password: '01000003' },
];
const multiLockV1: SupplierOrderPayload = {
  order: {
    supplier: equipmentSupplier.data.company_name,
    supplierMode: 'REGISTERED',
    supplierId: equipmentSupplier.data.id,
    supplierCategory: '设备供应商',
    orderDate: '2026-12-03',
    deliveryDate: '2027-03-20',
    systemLockEnabled: 'true',
    systemLockTime: multiLocks[0].lockTime,
    systemLockPassword: multiLocks[0].password,
    remarks: 'QA multi-lock V1',
  },
  systemLocks: multiLocks,
  lines: [{
    id: 1,
    category: '其他费用',
    name: 'QA multi-lock item',
    spec: '',
    material: '',
    unit: '项',
    quantity: '1',
    price: '1',
    note: '',
    priceType: 'TEMPORARY',
    priceSource: 'MANUAL_TEMPORARY',
  }],
};
const v1Save = await admin.rpc('save_supplier_order_version', {
  p_request_id: 'f9000000-0000-4000-8000-000000000001',
  p_order_id: null,
  p_expected_version: 0,
  p_snapshot: multiLockV1,
  p_total_thousandths: 1000,
});
assert.ifError(v1Save.error);
const multiLockOrderId = Array.isArray(v1Save.data) && v1Save.data[0]
  ? String(v1Save.data[0].order_id ?? '')
  : '';
assert(multiLockOrderId, 'MULTI_LOCK_ORDER_CREATE_FAILED');

const multiLockV2: SupplierOrderPayload = {
  ...multiLockV1,
  order: { ...multiLockV1.order, remarks: 'QA multi-lock V2 normal revision' },
};
const v2Save = await admin.rpc('save_supplier_order_version', {
  p_request_id: 'f9000000-0000-4000-8000-000000000002',
  p_order_id: multiLockOrderId,
  p_expected_version: 1,
  p_snapshot: multiLockV2,
  p_total_thousandths: 1000,
});
assert.ifError(v2Save.error);

const multiLockHistory = await admin.from('commercial_supplier_order_versions')
  .select('version,snapshot')
  .eq('order_id', multiLockOrderId)
  .order('version', { ascending: true });
assert.ifError(multiLockHistory.error);
assert.equal(multiLockHistory.data?.length, 2);
const multiSnapshots = (multiLockHistory.data ?? []).map(
  row => row.snapshot as SupplierOrderPayload,
);
assert.deepEqual(multiSnapshots[0].systemLocks, multiLocks);
assert.deepEqual(multiSnapshots[1].systemLocks, multiLocks);
assert.equal(multiSnapshots[0].order.remarks, 'QA multi-lock V1');
assert.equal(multiSnapshots[1].order.remarks, 'QA multi-lock V2 normal revision');
assert.equal(multiSnapshots[0].order.systemLockPassword, '01000001');
assert.equal(multiSnapshots[1].order.systemLockPassword, '01000001');

const viewerMultiDenied = await viewer.from('commercial_supplier_order_versions')
  .select('version,snapshot')
  .eq('order_id', multiLockOrderId);
assert.ifError(viewerMultiDenied.error);
assert.equal(viewerMultiDenied.data?.length, 0);
const crossOrgMultiDenied = await crossOrg.from('commercial_supplier_order_versions')
  .select('version,snapshot')
  .eq('order_id', multiLockOrderId);
assert.ifError(crossOrgMultiDenied.error);
assert.equal(crossOrgMultiDenied.data?.length, 0);

console.log('SUPPLIER_SYSTEM_LOCK_ORDER_HISTORY=PASS');
console.log('SUPPLIER_SYSTEM_LOCK_NORMAL_REVISION_PASSWORD_UNCHANGED=PASS');
console.log('SUPPLIER_SYSTEM_LOCK_REGENERATED_VERSION=PASS');
console.log('SUPPLIER_SYSTEM_LOCK_VIEWER_CROSS_ORG_ANON_DENIED=PASS');
console.log('SUPPLIER_SYSTEM_LOCK_THREE_LOCKS=PASS');
console.log('SUPPLIER_SYSTEM_LOCK_MULTI_HISTORY_PRESERVED=PASS');
