export const MACHINE_LOCK_PASSWORD_PATTERN = /^\d{8}$/;
export const MAX_MACHINE_LOCKS = 3;

export type SupplierMachineLock = {
  id: string;
  sequence: number;
  lockedAt: string;
  note: string;
  status: 'active' | 'disabled';
  version: number;
  hasPassword: boolean;
  passwordVersion: number | null;
};

export type SupplierMachine = {
  id: string;
  supplierId: string;
  supplierProductId: string | null;
  machineNo: string;
  name: string;
  model: string;
  serialNo: string;
  purchaseOrderRef: string;
  notes: string;
  lockEnabled: boolean;
  version: number;
  createdAt: string;
  updatedAt: string;
  locks: SupplierMachineLock[];
  passwordHistoryCount: number;
};

export type SupplierMachineAuditEvent = {
  id: string;
  machineId: string | null;
  lockId: string | null;
  action: string;
  actorProfileId: string;
  actorName: string;
  metadata: Record<string, unknown>;
  createdAt: string;
};

export type PasswordEnvelope = {
  ciphertext: string;
  iv: string;
  tag: string;
  keyVersion: string;
  fingerprint: string;
};

export type LockDraft = {
  id: string;
  sequence: number;
  lockedAt: string;
  note: string;
  saved: boolean;
  passwordToken: string;
  visiblePassword: string;
};

export function isoToShanghaiInput(value: string | null | undefined): string {
  if (!value) return '';
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return '';
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Shanghai',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hourCycle: 'h23',
  }).formatToParts(date);
  const get = (type: Intl.DateTimeFormatPartTypes) =>
    parts.find(part => part.type === type)?.value ?? '';
  return `${get('year')}-${get('month')}-${get('day')}T${get('hour')}:${get('minute')}`;
}

export function shanghaiInputToIso(value: string): string | null {
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2})?$/.test(value)) return null;
  const normalized = value.length === 16 ? `${value}:00` : value;
  const date = new Date(`${normalized}+08:00`);
  return Number.isNaN(date.getTime()) ? null : date.toISOString();
}

export function lockedAtShanghai(value: string): string {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return '时间无效';
  return new Intl.DateTimeFormat('zh-CN', {
    timeZone: 'Asia/Shanghai',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hourCycle: 'h23',
  }).format(date);
}

export function machineLockValidationErrors(
  lockEnabled: boolean,
  locks: Array<{
    sequence: number;
    lockedAt: string;
    hasPassword: boolean;
    password?: string;
  }>,
): string[] {
  const errors: string[] = [];
  if (!lockEnabled) return errors;
  if (locks.length < 1 || locks.length > MAX_MACHINE_LOCKS) {
    errors.push('系统锁数量必须为 1 至 3 道');
    return errors;
  }
  let previous = 0;
  const passwords = new Set<string>();
  for (let index = 0; index < locks.length; index += 1) {
    const lock = locks[index];
    const expectedSequence = index + 1;
    if (lock.sequence !== expectedSequence) {
      errors.push(`第 ${expectedSequence} 道系统锁顺序无效`);
    }
    const timestamp = shanghaiInputToIso(lock.lockedAt);
    if (!timestamp) {
      errors.push(`请填写第 ${expectedSequence} 道系统锁的锁定时间`);
      continue;
    }
    const time = Date.parse(timestamp);
    if (previous > 0 && time <= previous) {
      errors.push('后一道系统锁时间必须晚于前一道');
    }
    previous = time;
    if (!lock.hasPassword) {
      errors.push(`请为第 ${expectedSequence} 道系统锁生成密码`);
    }
    if (lock.password) {
      if (!MACHINE_LOCK_PASSWORD_PATTERN.test(lock.password)) {
        errors.push(`第 ${expectedSequence} 道系统锁密码必须是 8 位数字`);
      }
      if (passwords.has(lock.password)) {
        errors.push('同一台机器的各道系统锁不能使用相同密码');
      }
      passwords.add(lock.password);
    }
  }
  return [...new Set(errors)];
}

export function safeMachineName(name: string, model: string): string {
  const trimmedName = name.trim();
  const trimmedModel = model.trim();
  if (!trimmedModel || trimmedModel === trimmedName) return trimmedName;
  return `${trimmedName} / ${trimmedModel}`;
}
