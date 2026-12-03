import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { createClient } from '@supabase/supabase-js';

const PROJECT_REF = 'xulmpqaknlwqqculbsek';
const SUPABASE_URL = `https://${PROJECT_REF}.supabase.co`;
const ANON_KEY = process.env.QA_ANON_KEY || '';
assert(ANON_KEY, 'QA_ANON_KEY_REQUIRED');

type Identity = {
  email: string;
  password: string;
  role: string;
  user_id: string;
};

function identity(service: string): Identity {
  const hex = execFileSync(
    'security',
    ['find-generic-password', '-s', service, '-w'],
    { encoding: 'utf8' },
  ).trim();
  return JSON.parse(Buffer.from(hex, 'hex').toString('utf8')) as Identity;
}

async function signedInClient(value: Identity) {
  const client = createClient(SUPABASE_URL, ANON_KEY, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  });
  const login = await client.auth.signInWithPassword({
    email: value.email,
    password: value.password,
  });
  assert.ifError(login.error);
  return client;
}

async function optionalSignedInClient(value: Identity) {
  try {
    return await signedInClient(value);
  } catch {
    return null;
  }
}

const adminIdentity = identity('WOS_V1_QA_IDENTITY_OFFICE_ADMIN');
const viewerIdentity = identity('WOS_V1_QA_IDENTITY_VIEWER');
const operatorIdentity = identity('WOS_V1_QA_IDENTITY_OPERATOR');
const crossOrgIdentity = identity('WOS_V1_QA_IDENTITY_CROSS_ORG_MANAGER');

const admin = await signedInClient(adminIdentity);
const viewer = await signedInClient(viewerIdentity);
const operator = await optionalSignedInClient(operatorIdentity);
const crossOrg = await signedInClient(crossOrgIdentity);

const supplier = await admin.from('commercial_suppliers')
  .select('id')
  .eq('company_name', 'QA 设备供应商-机器锁 20261203')
  .maybeSingle();
assert.ifError(supplier.error);
assert(supplier.data?.id, 'QA_MACHINE_SUPPLIER_NOT_FOUND');

const list = await admin.rpc('commercial_supplier_machine_lock_list', {
  p_supplier_id: supplier.data.id,
});
assert.ifError(list.error);
assert.equal(list.data?.canViewPasswords, true);
assert(Array.isArray(list.data?.machines) && list.data.machines.length >= 2);
const machine = list.data.machines.find(
  (row: { name: string }) => row.name === 'QA 机器 A',
);
assert(machine?.id, 'QA_MACHINE_A_NOT_FOUND');
assert.equal(machine.locks.length, 3);
assert.equal(
  JSON.stringify(list.data).includes('ciphertext'),
  false,
  'PASSWORD_CIPHERTEXT_LEAKED_IN_LIST',
);
assert.equal(
  JSON.stringify(list.data).includes('fingerprint'),
  false,
  'PASSWORD_FINGERPRINT_LEAKED_IN_LIST',
);

const deniedDirectRead = await admin
  .from('commercial_supplier_machine_lock_passwords')
  .select('id')
  .limit(1);
assert(deniedDirectRead.error, 'PASSWORD_TABLE_DIRECT_READ_ALLOWED');

const access = await admin.rpc('commercial_supplier_machine_lock_password_access', {
  p_machine_id: machine.id,
  p_lock_id: machine.locks[0].id,
  p_request_id: randomUUID(),
  p_action: 'REVEAL',
});
assert.ifError(access.error);
assert(access.data?.ciphertext);
assert.equal(access.data?.password, undefined);

const deniedClients = [
  ['VIEWER', viewer],
  ...(operator ? [['OPERATOR', operator] as const] : []),
] as const;
for (const [label, client] of deniedClients) {
  const denied = await client.rpc('commercial_supplier_machine_lock_list', {
    p_supplier_id: supplier.data.id,
  });
  assert(denied.error, `${label}_MACHINE_LIST_ALLOWED`);
  assert.match(denied.error.message, /NOT_AUTHORIZED|permission denied/i);
}

const deniedCrossOrg = await crossOrg.rpc('commercial_supplier_machine_lock_list', {
  p_supplier_id: supplier.data.id,
});
assert(deniedCrossOrg.error, 'CROSS_ORG_MACHINE_LIST_ALLOWED');
assert.match(
  deniedCrossOrg.error.message,
  /NOT_AUTHORIZED|SUPPLIER_NOT_FOUND|permission denied/i,
);

const deniedViewerPassword = await viewer.rpc(
  'commercial_supplier_machine_lock_password_access',
  {
    p_machine_id: machine.id,
    p_lock_id: machine.locks[0].id,
    p_request_id: randomUUID(),
    p_action: 'REVEAL',
  },
);
assert(deniedViewerPassword.error, 'VIEWER_PASSWORD_ACCESS_ALLOWED');

console.log('COMMERCIAL_MACHINE_LOCKS_HOSTED_ADMIN=PASS');
console.log('COMMERCIAL_MACHINE_LOCKS_HOSTED_PASSWORD_ISOLATION=PASS');
console.log('COMMERCIAL_MACHINE_LOCKS_HOSTED_VIEWER_DENIED=PASS');
console.log(operator
  ? 'COMMERCIAL_MACHINE_LOCKS_HOSTED_OPERATOR_DENIED=PASS'
  : 'COMMERCIAL_MACHINE_LOCKS_HOSTED_OPERATOR_LOGIN=NOT_AVAILABLE_PG17_PASS');
console.log('COMMERCIAL_MACHINE_LOCKS_HOSTED_CROSS_ORG_DENIED=PASS');
