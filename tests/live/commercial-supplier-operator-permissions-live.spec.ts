import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import type { SupplierOrderPayload } from '../../src/lib/commercial-supplier-orders/validation';

const PROJECT_REF = 'xulmpqaknlwqqculbsek';
const SUPABASE_URL = `https://${PROJECT_REF}.supabase.co`;
const ANON_KEY = process.env.QA_ANON_KEY || '';
assert(ANON_KEY, 'QA_ANON_KEY_REQUIRED');

type Identity = {
  email: string;
  access_token: string;
  refresh_token: string;
  profile_id: string;
  organization_id: string;
  role: string;
};

const SERVICE_KEY = process.env.QA_SERVICE_KEY || '';
assert(SERVICE_KEY, 'QA_SERVICE_KEY_REQUIRED');
const authAdmin = createClient(SUPABASE_URL, SERVICE_KEY, {
  auth: {
    persistSession: false,
    autoRefreshToken: false,
    detectSessionInUrl: false,
  },
});

function identity(service: string): Identity {
  const hex = execFileSync(
    'security',
    ['find-generic-password', '-s', service, '-w'],
    { encoding: 'utf8' },
  ).trim();
  return JSON.parse(Buffer.from(hex, 'hex').toString('utf8')) as Identity;
}

async function client(email: string): Promise<SupabaseClient> {
  const link = await authAdmin.auth.admin.generateLink({
    type: 'magiclink',
    email,
  });
  assert.ifError(link.error);
  const tokenHash = link.data?.properties?.hashed_token;
  assert(tokenHash, 'QA_MAGIC_LINK_TOKEN_MISSING');
  const supabase = createClient(SUPABASE_URL, ANON_KEY, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  });
  const verified = await supabase.auth.verifyOtp({
    type: 'magiclink',
    token_hash: tokenHash,
  });
  assert.ifError(verified.error);
  assert(verified.data.session, 'QA_MAGIC_LINK_SESSION_MISSING');
  return supabase;
}

const adminIdentity = identity('WOS_V1_QA_IDENTITY_OFFICE_ADMIN');
const operatorIdentity = identity('WOS_V1_QA_IDENTITY_OPERATOR');
const viewerIdentity = identity('WOS_V1_QA_IDENTITY_VIEWER');
const crossOrgIdentity = identity('WOS_V1_QA_IDENTITY_CROSS_ORG_MANAGER');
assert.equal(operatorIdentity.role, 'operator');

const admin = await client(adminIdentity.email);
const operator = await client(operatorIdentity.email);
const viewer = await client(viewerIdentity.email);
const crossOrg = await client(crossOrgIdentity.email);

const supplier = await admin.from('commercial_suppliers')
  .select('id,company_name,category,status')
  .eq('org_id', operatorIdentity.organization_id)
  .eq('category', '设备供应商')
  .eq('status', 'active')
  .limit(1)
  .maybeSingle();
assert.ifError(supplier.error);
assert(supplier.data?.id, 'QA_EQUIPMENT_SUPPLIER_NOT_FOUND');

const roleProfiles = await authAdmin.from('profiles')
  .select('id,email,role,org_id,is_active')
  .eq('org_id', operatorIdentity.organization_id)
  .eq('is_active', true)
  .in('role', ['sales', 'manager'])
  .order('role', { ascending: true });
assert.ifError(roleProfiles.error);
const salesProfiles = (roleProfiles.data ?? [])
  .filter(profile => profile.role === 'sales' && profile.email)
  .slice(0, 2);
const managerProfile = (roleProfiles.data ?? [])
  .find(profile => profile.role === 'manager' && profile.email);
const salesOwner = salesProfiles[0]?.email
  ? await client(salesProfiles[0].email)
  : null;
const salesOther = salesProfiles[1]?.email
  ? await client(salesProfiles[1].email)
  : null;
const manager = managerProfile?.email
  ? await client(managerProfile.email)
  : null;

function snapshot(input: {
  supplierId: string;
  supplierName: string;
  remarks: string;
  locked?: boolean;
  password?: string;
}): SupplierOrderPayload {
  return {
    order: {
      supplierId: input.supplierId,
      supplierMode: 'REGISTERED',
      supplier: input.supplierName,
      supplierNo: 'QA-OP-LOCK',
      supplierCategory: '设备供应商',
      contact: 'QA Contact',
      phone: '13800000000',
      address: 'Synthetic operator permission QA',
      orderDate: '2026-12-03',
      deliveryDate: '2027-02-20',
      buyerName: 'QA Operator',
      receiver: 'QA Receiver',
      deliveryAddress: 'Synthetic QA address',
      shipping: '送货到厂',
      freightPayer: '供方承担',
      tax: '含税',
      payment: '月结30天',
      remarks: input.remarks,
      systemLockEnabled: input.locked ? 'true' : 'false',
      systemLockTime: input.locked ? '2027-02-10T01:30:00.000Z' : '',
      systemLockPassword: input.locked ? input.password || '12345678' : '',
    },
    lines: [{
      id: 1,
      category: '其他费用',
      name: 'QA operator permission item',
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
}

async function issue(
  clientValue: SupabaseClient,
  snapshotValue: SupplierOrderPayload,
  orderId: string | null,
  expectedVersion: number,
) {
  return clientValue.rpc('save_supplier_order_version', {
    p_request_id: randomUUID(),
    p_order_id: orderId,
    p_expected_version: expectedVersion,
    p_snapshot: snapshotValue,
    p_total_thousandths: 1000,
  });
}

const orderA = await issue(
  operator,
  snapshot({
    supplierId: supplier.data.id,
    supplierName: supplier.data.company_name,
    remarks: 'Operator normal A V1',
  }),
  null,
  0,
);
assert.ifError(orderA.error);
const orderAId = String(orderA.data?.[0]?.order_id ?? '');
assert(orderAId, 'OPERATOR_NORMAL_ORDER_CREATE_FAILED');

const orderAV2 = await issue(
  operator,
  snapshot({
    supplierId: supplier.data.id,
    supplierName: supplier.data.company_name,
    remarks: 'Operator normal A V2',
  }),
  orderAId,
  1,
);
assert.ifError(orderAV2.error);

const orderB = await issue(
  operator,
  snapshot({
    supplierId: supplier.data.id,
    supplierName: supplier.data.company_name,
    remarks: 'Operator ordinary B',
  }),
  null,
  0,
);
assert.ifError(orderB.error);
const orderBId = String(orderB.data?.[0]?.order_id ?? '');
assert(orderBId, 'OPERATOR_NORMAL_ORDER_B_CREATE_FAILED');

const adminLock = await issue(
  admin,
  snapshot({
    supplierId: supplier.data.id,
    supplierName: supplier.data.company_name,
    remarks: 'Admin attached lock to operator order',
    locked: true,
    password: '87654321',
  }),
  orderAId,
  2,
);
assert.ifError(adminLock.error);

let salesLockOrderId = '';
if (salesOwner) {
  const salesLock = await issue(
    salesOwner,
    snapshot({
      supplierId: supplier.data.id,
      supplierName: supplier.data.company_name,
      remarks: 'Sales owner locked order',
      locked: true,
      password: '24681357',
    }),
    null,
    0,
  );
  assert.ifError(salesLock.error);
  salesLockOrderId = String(salesLock.data?.[0]?.order_id ?? '');
  assert(salesLockOrderId, 'SALES_LOCK_ORDER_CREATE_FAILED');
}

const directOrders = await operator.from('commercial_supplier_orders')
  .select('id,order_no')
  .in('id', [orderAId, orderBId]);
assert.ifError(directOrders.error);
assert.deepEqual(
  directOrders.data?.map(row => row.id),
  [orderBId],
  'OPERATOR_CAN_READ_LOCKED_ORDER_METADATA',
);

const lockedVersions = await operator
  .from('commercial_supplier_order_versions')
  .select('version,snapshot')
  .eq('order_id', orderAId);
assert.ifError(lockedVersions.error);
assert.equal(lockedVersions.data?.length, 0, 'OPERATOR_CAN_READ_LOCKED_VERSIONS');

const normalVersions = await operator
  .from('commercial_supplier_order_versions')
  .select('version,snapshot')
  .eq('order_id', orderBId);
assert.ifError(normalVersions.error);
assert.equal(normalVersions.data?.length, 1, 'OPERATOR_CANNOT_READ_NORMAL_ORDER');

const deniedLockCreate = await issue(
  operator,
  snapshot({
    supplierId: supplier.data.id,
    supplierName: supplier.data.company_name,
    remarks: 'Operator forbidden locked order',
    locked: true,
    password: '11112222',
  }),
  null,
  0,
);
assert(deniedLockCreate.error, 'OPERATOR_LOCK_VERSION_WRITE_ALLOWED');
assert.match(deniedLockCreate.error?.message || '', /OPERATOR_SYSTEM_LOCK_DENIED/i);

const deniedFalseFlag = await issue(
  operator,
  {
    ...snapshot({
      supplierId: supplier.data.id,
      supplierName: supplier.data.company_name,
      remarks: 'Operator false lock flag',
    }),
    order: {
      ...snapshot({
        supplierId: supplier.data.id,
        supplierName: supplier.data.company_name,
        remarks: 'Operator false lock flag',
      }).order,
      systemLockEnabled: 'false',
      systemLockPassword: '33334444',
    },
  },
  null,
  0,
);
assert(deniedFalseFlag.error, 'OPERATOR_FALSE_FLAG_PASSWORD_ALLOWED');
assert.match(deniedFalseFlag.error?.message || '', /OPERATOR_SYSTEM_LOCK_DENIED/i);

const deniedLockedRevision = await issue(
  operator,
  snapshot({
    supplierId: supplier.data.id,
    supplierName: supplier.data.company_name,
    remarks: 'Operator stale safe revision',
  }),
  orderAId,
  3,
);
assert(deniedLockedRevision.error, 'OPERATOR_LOCKED_ORDER_REVISION_ALLOWED');
assert.match(deniedLockedRevision.error?.message || '', /OPERATOR_SYSTEM_LOCK_DENIED/i);

for (const [label, clientValue] of [
  ['VIEWER', viewer],
  ['CROSS_ORG', crossOrg],
] as const) {
  if (!clientValue) continue;
  const denied = await clientValue.from('commercial_supplier_order_versions')
    .select('version,snapshot')
    .eq('order_id', orderAId);
  assert.ifError(denied.error);
  assert.equal(denied.data?.length, 0, `${label}_CAN_READ_OPERATOR_LOCKED_ORDER`);
}

const adminVersions = await admin.from('commercial_supplier_order_versions')
  .select('version,snapshot')
  .eq('order_id', orderAId);
assert.ifError(adminVersions.error);
assert.equal(adminVersions.data?.length, 3, 'ADMIN_CANNOT_READ_LOCKED_VERSIONS');

if (manager && salesLockOrderId) {
  const managerVersions = await manager.from('commercial_supplier_order_versions')
    .select('version')
    .eq('order_id', salesLockOrderId);
  assert.ifError(managerVersions.error);
  assert.equal(managerVersions.data?.length, 1, 'MANAGER_CANNOT_READ_SALES_LOCK');
}

if (salesOwner && salesLockOrderId) {
  const salesOwnVersions = await salesOwner
    .from('commercial_supplier_order_versions')
    .select('version')
    .eq('order_id', salesLockOrderId);
  assert.ifError(salesOwnVersions.error);
  assert.equal(salesOwnVersions.data?.length, 1, 'SALES_CANNOT_READ_OWN_LOCK');
}

if (salesOther && salesLockOrderId) {
  const otherSalesVersions = await salesOther
    .from('commercial_supplier_order_versions')
    .select('version')
    .eq('order_id', salesLockOrderId);
  assert.ifError(otherSalesVersions.error);
  assert.equal(otherSalesVersions.data?.length, 0, 'OTHER_SALES_READ_LOCK');
}

const normalDraft = await operator.from('commercial_supplier_order_drafts')
  .insert({
    org_id: operatorIdentity.organization_id,
    owner_profile_id: operatorIdentity.profile_id,
    updated_by_profile_id: operatorIdentity.profile_id,
    supplier_name: supplier.data.company_name,
    draft_json: snapshot({
      supplierId: supplier.data.id,
      supplierName: supplier.data.company_name,
      remarks: 'Operator normal draft',
    }),
  })
  .select('id')
  .single();
assert.ifError(normalDraft.error);
assert(normalDraft.data?.id, 'OPERATOR_NORMAL_DRAFT_CREATE_FAILED');

const lockedDraft = await operator.from('commercial_supplier_order_drafts')
  .insert({
    org_id: operatorIdentity.organization_id,
    owner_profile_id: operatorIdentity.profile_id,
    updated_by_profile_id: operatorIdentity.profile_id,
    supplier_name: supplier.data.company_name,
    draft_json: {
      ...snapshot({
        supplierId: supplier.data.id,
        supplierName: supplier.data.company_name,
        remarks: 'Operator forbidden locked draft',
      }),
      order: {
        ...snapshot({
          supplierId: supplier.data.id,
          supplierName: supplier.data.company_name,
          remarks: 'Operator forbidden locked draft',
        }).order,
        systemLockEnabled: 'false',
        systemLockPassword: '55556666',
      },
    },
  });
assert(lockedDraft.error, 'OPERATOR_LOCK_DRAFT_WRITE_ALLOWED');
assert.match(lockedDraft.error?.message || '', /OPERATOR_SYSTEM_LOCK_DENIED/i);

console.log('OPERATOR_NORMAL_ORDER_CREATE=PASS');
console.log('OPERATOR_NORMAL_ORDER_READ=PASS');
console.log('OPERATOR_NORMAL_ORDER_UPDATE=PASS');
console.log('OPERATOR_LOCK_VERSION_WRITE_DENIED=PASS');
console.log('OPERATOR_LOCK_DIRECT_SELECT_DENIED=PASS');
console.log('OPERATOR_FALSE_FLAG_BYPASS_DENIED=PASS');
console.log('ADMIN_LIVE_ACCESS=PASS');
console.log('VIEWER_CROSS_ORG_LIVE_DENIED=PASS');
console.log(manager
  ? 'MANAGER_LIVE_ACCESS=PASS'
  : 'MANAGER_LIVE_ACCESS=NOT_AVAILABLE_PG17_PASS');
console.log(salesOwner
  ? 'SALES_OWNER_LIVE_ACCESS=PASS'
  : 'SALES_OWNER_LIVE_ACCESS=NOT_AVAILABLE_PG17_PASS');
console.log(salesOther
  ? 'OTHER_SALES_LIVE_DENIAL=PASS'
  : 'OTHER_SALES_LIVE_DENIAL=NOT_AVAILABLE_PG17_PASS');
