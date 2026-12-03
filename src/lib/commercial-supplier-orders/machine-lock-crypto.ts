import {
  createCipheriv,
  createDecipheriv,
  createHmac,
  randomBytes,
  randomInt,
  timingSafeEqual,
} from 'node:crypto';
import {
  MACHINE_LOCK_PASSWORD_PATTERN,
  type PasswordEnvelope,
} from './machine-locks';

const TOKEN_VERSION = 1;
const TOKEN_TTL_MS = 30 * 60 * 1000;

type PasswordTokenPayload = {
  v: 1;
  bindingId: string;
  sequence: number;
  issuedAt: string;
  envelope: PasswordEnvelope;
};

type EncryptedTokenContent = {
  bindingId: string;
  sequence: number;
  issuedAt: string;
  password: string;
};

function encryptionKey(): Buffer {
  const raw = process.env.SUPPLIER_MACHINE_LOCK_ENCRYPTION_KEY;
  if (!raw) throw new Error('MACHINE_LOCK_ENCRYPTION_KEY_MISSING');
  let key: Buffer;
  try {
    key = Buffer.from(raw, 'base64');
  } catch {
    throw new Error('MACHINE_LOCK_ENCRYPTION_KEY_INVALID');
  }
  if (key.length !== 32) throw new Error('MACHINE_LOCK_ENCRYPTION_KEY_INVALID');
  return key;
}

function keyVersion(): string {
  const value = process.env.SUPPLIER_MACHINE_LOCK_KEY_VERSION?.trim();
  if (!value || value.length > 50) {
    throw new Error('MACHINE_LOCK_KEY_VERSION_MISSING');
  }
  return value;
}

function aad(sequence: number): Buffer {
  return Buffer.from(`supplier-machine-lock:v${TOKEN_VERSION}:${sequence}`, 'utf8');
}

export function fingerprintMachineLockPassword(password: string): string {
  return createHmac('sha256', encryptionKey())
    .update(`supplier-machine-lock-password:v1:${password}`, 'utf8')
    .digest('hex');
}

export function generateMachineLockPassword(
  forbiddenFingerprints: ReadonlySet<string> = new Set(),
): string {
  for (let attempt = 0; attempt < 100; attempt += 1) {
    const candidate = randomInt(0, 100_000_000).toString().padStart(8, '0');
    if (!forbiddenFingerprints.has(fingerprintMachineLockPassword(candidate))) {
      return candidate;
    }
  }
  throw new Error('MACHINE_LOCK_PASSWORD_GENERATION_FAILED');
}

export function encryptMachineLockPassword(
  password: string,
  bindingId: string,
  sequence: number,
): PasswordEnvelope & { token: string } {
  if (!MACHINE_LOCK_PASSWORD_PATTERN.test(password)) {
    throw new Error('MACHINE_LOCK_PASSWORD_INVALID');
  }
  if (!bindingId || sequence < 1 || sequence > 3) {
    throw new Error('MACHINE_LOCK_TOKEN_BINDING_INVALID');
  }
  const issuedAt = new Date().toISOString();
  const content: EncryptedTokenContent = {
    bindingId,
    sequence,
    issuedAt,
    password,
  };
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', encryptionKey(), iv);
  cipher.setAAD(aad(sequence));
  const ciphertext = Buffer.concat([
    cipher.update(JSON.stringify(content), 'utf8'),
    cipher.final(),
  ]);
  const envelope: PasswordEnvelope = {
    ciphertext: ciphertext.toString('base64url'),
    iv: iv.toString('base64url'),
    tag: cipher.getAuthTag().toString('base64url'),
    keyVersion: keyVersion(),
    fingerprint: fingerprintMachineLockPassword(password),
  };
  const payload: PasswordTokenPayload = {
    v: TOKEN_VERSION,
    bindingId,
    sequence,
    issuedAt,
    envelope,
  };
  return {
    ...envelope,
    token: Buffer.from(JSON.stringify(payload), 'utf8').toString('base64url'),
  };
}

export function openMachineLockPasswordToken(
  token: unknown,
  expected: {
    bindingId: string;
    sequence: number;
    now?: number;
    maxAgeMs?: number;
  },
): { password: string; envelope: PasswordEnvelope } {
  if (typeof token !== 'string' || !token || token.length > 5000) {
    throw new Error('MACHINE_LOCK_TOKEN_INVALID');
  }
  let payload: PasswordTokenPayload;
  try {
    payload = JSON.parse(
      Buffer.from(token, 'base64url').toString('utf8'),
    ) as PasswordTokenPayload;
  } catch {
    throw new Error('MACHINE_LOCK_TOKEN_INVALID');
  }
  if (payload?.v !== TOKEN_VERSION
    || payload.bindingId !== expected.bindingId
    || payload.sequence !== expected.sequence
    || !payload.envelope) {
    throw new Error('MACHINE_LOCK_TOKEN_INVALID');
  }
  const issuedAt = Date.parse(payload.issuedAt);
  const now = expected.now ?? Date.now();
  const maxAgeMs = expected.maxAgeMs ?? TOKEN_TTL_MS;
  if (!Number.isFinite(issuedAt)
    || issuedAt > now + 60_000
    || now - issuedAt > maxAgeMs) {
    throw new Error('MACHINE_LOCK_TOKEN_EXPIRED');
  }
  const iv = Buffer.from(payload.envelope.iv, 'base64url');
  const tag = Buffer.from(payload.envelope.tag, 'base64url');
  if (iv.length !== 12 || tag.length !== 16) {
    throw new Error('MACHINE_LOCK_TOKEN_INVALID');
  }
  try {
    const decipher = createDecipheriv('aes-256-gcm', encryptionKey(), iv);
    decipher.setAAD(aad(payload.sequence));
    decipher.setAuthTag(tag);
    const plaintext = Buffer.concat([
      decipher.update(Buffer.from(payload.envelope.ciphertext, 'base64url')),
      decipher.final(),
    ]).toString('utf8');
    const content = JSON.parse(plaintext) as EncryptedTokenContent;
    if (content.bindingId !== expected.bindingId
      || content.sequence !== expected.sequence
      || content.issuedAt !== payload.issuedAt
      || !MACHINE_LOCK_PASSWORD_PATTERN.test(content.password)) {
      throw new Error('MACHINE_LOCK_TOKEN_INVALID');
    }
    const fingerprint = fingerprintMachineLockPassword(content.password);
    const supplied = Buffer.from(payload.envelope.fingerprint, 'hex');
    const computed = Buffer.from(fingerprint, 'hex');
    if (supplied.length !== computed.length
      || !timingSafeEqual(supplied, computed)
      || payload.envelope.keyVersion !== keyVersion()) {
      throw new Error('MACHINE_LOCK_TOKEN_INVALID');
    }
    return {
      password: content.password,
      envelope: {
        ...payload.envelope,
        fingerprint,
      },
    };
  } catch (error) {
    if (error instanceof Error && error.message.startsWith('MACHINE_LOCK_TOKEN')) {
      throw error;
    }
    throw new Error('MACHINE_LOCK_TOKEN_INVALID');
  }
}

export function decryptMachineLockEnvelope(
  envelope: Pick<PasswordEnvelope, 'ciphertext' | 'iv' | 'tag' | 'keyVersion'>,
  sequence: number,
): string {
  if (envelope.keyVersion !== keyVersion()) {
    throw new Error('MACHINE_LOCK_KEY_VERSION_MISMATCH');
  }
  const iv = Buffer.from(envelope.iv, 'base64url');
  const tag = Buffer.from(envelope.tag, 'base64url');
  if (iv.length !== 12 || tag.length !== 16) {
    throw new Error('MACHINE_LOCK_CIPHERTEXT_INVALID');
  }
  try {
    const decipher = createDecipheriv('aes-256-gcm', encryptionKey(), iv);
    decipher.setAAD(aad(sequence));
    decipher.setAuthTag(tag);
    const plaintext = Buffer.concat([
      decipher.update(Buffer.from(envelope.ciphertext, 'base64url')),
      decipher.final(),
    ]).toString('utf8');
    const content = JSON.parse(plaintext) as EncryptedTokenContent;
    if (content.sequence !== sequence
      || !MACHINE_LOCK_PASSWORD_PATTERN.test(content.password)) {
      throw new Error('MACHINE_LOCK_CIPHERTEXT_INVALID');
    }
    return content.password;
  } catch (error) {
    if (error instanceof Error && error.message.startsWith('MACHINE_LOCK_')) {
      throw error;
    }
    throw new Error('MACHINE_LOCK_CIPHERTEXT_INVALID');
  }
}
