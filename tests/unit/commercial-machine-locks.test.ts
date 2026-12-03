import assert from 'node:assert/strict';

process.env.SUPPLIER_MACHINE_LOCK_ENCRYPTION_KEY = Buffer
  .alloc(32, 7)
  .toString('base64');
process.env.SUPPLIER_MACHINE_LOCK_KEY_VERSION = 'qa-test-v1';

const crypto = await import('../../src/lib/commercial-supplier-orders/machine-lock-crypto');
const validation = await import('../../src/lib/commercial-supplier-orders/machine-locks');
const server = await import('../../src/lib/commercial-supplier-orders/machine-lock-server');

const password = '00123456';
const bindingId = '10000000-0000-4000-8000-000000000001';
const encrypted = crypto.encryptMachineLockPassword(password, bindingId, 1);

assert.match(encrypted.ciphertext, /^[A-Za-z0-9_-]+$/);
assert.match(encrypted.iv, /^[A-Za-z0-9_-]{16}$/);
assert.match(encrypted.tag, /^[A-Za-z0-9_-]{22}$/);
assert.match(encrypted.fingerprint, /^[0-9a-f]{64}$/);
assert.equal(
  crypto.openMachineLockPasswordToken(encrypted.token, {
    bindingId,
    sequence: 1,
  }).password,
  password,
);
assert.equal(
  crypto.decryptMachineLockEnvelope(encrypted, 1),
  password,
);

assert.throws(
  () => crypto.openMachineLockPasswordToken(encrypted.token, {
    bindingId: '10000000-0000-4000-8000-000000000002',
    sequence: 1,
  }),
  /MACHINE_LOCK_TOKEN_INVALID/,
);
assert.throws(
  () => crypto.openMachineLockPasswordToken(encrypted.token, {
    bindingId,
    sequence: 2,
  }),
  /MACHINE_LOCK_TOKEN_INVALID/,
);
assert.throws(
  () => crypto.openMachineLockPasswordToken(encrypted.token, {
    bindingId,
    sequence: 1,
    now: Date.now() + 31 * 60 * 1000,
  }),
  /MACHINE_LOCK_TOKEN_EXPIRED/,
);
assert.throws(
  () => crypto.decryptMachineLockEnvelope(
    { ...encrypted, tag: 'A'.repeat(22) },
    1,
  ),
  /MACHINE_LOCK_CIPHERTEXT_INVALID/,
);

for (let index = 0; index < 50; index += 1) {
  assert.match(crypto.generateMachineLockPassword(), /^\d{8}$/);
}
assert.equal(
  crypto.fingerprintMachineLockPassword('00000001'),
  crypto.fingerprintMachineLockPassword('00000001'),
);
assert.notEqual(
  crypto.fingerprintMachineLockPassword('00000001'),
  crypto.fingerprintMachineLockPassword('00000002'),
);

assert.deepEqual(validation.machineLockValidationErrors(false, []), []);
assert.deepEqual(validation.machineLockValidationErrors(true, [
  {
    sequence: 1,
    lockedAt: '2027-01-01T09:00',
    hasPassword: true,
    password: '00123456',
  },
  {
    sequence: 2,
    lockedAt: '2027-02-01T09:00',
    hasPassword: true,
    password: '00987654',
  },
]), []);
assert.ok(validation.machineLockValidationErrors(true, [
  {
    sequence: 1,
    lockedAt: '2027-02-01T09:00',
    hasPassword: true,
    password: '00123456',
  },
  {
    sequence: 2,
    lockedAt: '2027-01-01T09:00',
    hasPassword: true,
    password: '00987654',
  },
]).some(error => error.includes('晚于')));
assert.ok(validation.machineLockValidationErrors(true, [
  {
    sequence: 1,
    lockedAt: '2027-01-01T09:00',
    hasPassword: true,
    password: '00000001',
  },
  {
    sequence: 2,
    lockedAt: '2027-02-01T09:00',
    hasPassword: true,
    password: '00000001',
  },
]).some(error => error.includes('相同密码')));
assert.equal(
  validation.shanghaiInputToIso('2027-01-01T09:30'),
  '2027-01-01T01:30:00.000Z',
);
assert.equal(
  validation.isoToShanghaiInput('2027-01-01T01:30:00.000Z'),
  '2027-01-01T09:30',
);
assert(server.parseMachineLockSavePayload({
  machine: {
    clientDraftId: bindingId,
    supplierProductId: null,
    name: 'QA Machine',
    model: '',
    serialNo: '',
    purchaseOrderRef: '',
    notes: '',
    lockEnabled: true,
  },
  locks: [{
    id: '10000000-0000-4000-8000-000000000010',
    sequence: 1,
    lockedAt: '2027-01-01T01:30:00.000Z',
    note: '',
    passwordToken: null,
  }],
}));

console.log('COMMERCIAL_MACHINE_LOCK_UNIT=PASS');
