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

console.log('SUPPLIER_SYSTEM_LOCK_ORDER_HISTORY=PASS');
console.log('SUPPLIER_SYSTEM_LOCK_NORMAL_REVISION_PASSWORD_UNCHANGED=PASS');
console.log('SUPPLIER_SYSTEM_LOCK_REGENERATED_VERSION=PASS');
console.log('SUPPLIER_SYSTEM_LOCK_VIEWER_CROSS_ORG_ANON_DENIED=PASS');
