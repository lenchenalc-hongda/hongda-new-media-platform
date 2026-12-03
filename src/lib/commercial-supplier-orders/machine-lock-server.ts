import { supplierReply, supplierUuid } from './server';
import { openMachineLockPasswordToken } from './machine-lock-crypto';

const MACHINE_FIELDS = [
  'name',
  'model',
  'serialNo',
  'purchaseOrderRef',
  'notes',
  'supplierProductId',
  'clientDraftId',
] as const;

type ParsedMachineLockSave = {
  machine: Record<string, unknown>;
  locks: Array<Record<string, unknown>>;
  preservedOrEncryptedLockCount: number;
};

export function machineLockErrorReply(error: {
  code?: string;
  message?: string;
}) {
  const message = error.message ?? '';
  const code = error.code ?? '';
  if (code === '42501' || message.includes('NOT_AUTHORIZED')) {
    return supplierReply({ ok: false, code: 'FORBIDDEN', message: '无权操作该机器系统锁' }, 403);
  }
  if (code === 'PT409' || message.includes('VERSION_CONFLICT')) {
    return supplierReply({
      ok: false,
      code: 'VERSION_CONFLICT',
      message: '机器锁配置已被其他人更新，请刷新后重试',
    }, 409);
  }
  if (code === '23505'
    || message.includes('REQUEST_MISMATCH')
    || message.includes('PASSWORD_DUPLICATE')) {
    return supplierReply({
      ok: false,
      code: 'MACHINE_LOCK_CONFLICT',
      message: message.includes('PASSWORD_DUPLICATE')
        ? '同一台机器的系统锁不能使用相同密码，请重新生成'
        : '请求已重复或与机器锁记录冲突，请刷新后重试',
    }, 409);
  }
  if (code === '22023'
    || message.includes('INVALID_')
    || message.includes('PASSWORD_REQUIRED')
    || message.includes('EQUIPMENT_SUPPLIER_REQUIRED')) {
    return supplierReply({
      ok: false,
      code: 'INVALID_MACHINE_LOCK',
      message: message.includes('EQUIPMENT_SUPPLIER_REQUIRED')
        ? '只有启用的设备供应商可以维护机器系统锁'
        : message.includes('PASSWORD_REQUIRED')
          ? '每一道已启用的系统锁都必须生成密码'
          : '机器系统锁配置格式或时间顺序无效',
    }, 422);
  }
  return supplierReply({
    ok: false,
    code: 'MACHINE_LOCK_FAILED',
    message: '机器系统锁操作失败，数据库事务已回滚',
  }, 503);
}

export function parseMachineLockSavePayload(
  value: unknown,
): ParsedMachineLockSave | null {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const payload = value as Record<string, unknown>;
  const machine = payload.machine;
  const locks = payload.locks;
  if (!machine || typeof machine !== 'object' || Array.isArray(machine)
    || !Array.isArray(locks) || locks.length > 3) {
    return null;
  }
  const parsedMachine = machine as Record<string, unknown>;
  if (typeof parsedMachine.lockEnabled !== 'boolean') return null;
  for (const field of MACHINE_FIELDS) {
    if (parsedMachine[field] === undefined
      || parsedMachine[field] === null && field === 'supplierProductId') {
      continue;
    }
    if (typeof parsedMachine[field] !== 'string') {
      return null;
    }
  }
  if (!String(parsedMachine.name ?? '').trim()
    || String(parsedMachine.name ?? '').length > 300
    || String(parsedMachine.model ?? '').length > 300
    || String(parsedMachine.serialNo ?? '').length > 200
    || String(parsedMachine.purchaseOrderRef ?? '').length > 200
    || String(parsedMachine.notes ?? '').length > 3000) {
    return null;
  }
  const productId = String(parsedMachine.supplierProductId ?? '');
  if (productId && !supplierUuid(productId)) return null;
  const clientDraftId = String(parsedMachine.clientDraftId ?? '');
  if (clientDraftId && !supplierUuid(clientDraftId)) return null;
  if (!parsedMachine.lockEnabled && locks.length > 0) return null;
  if (parsedMachine.lockEnabled && locks.length === 0) return null;

  let previous = 0;
  let encryptedOrPreservedCount = 0;
  const parsedLocks: Array<Record<string, unknown>> = [];
  for (let index = 0; index < locks.length; index += 1) {
    const lock = locks[index];
    if (!lock || typeof lock !== 'object' || Array.isArray(lock)) return null;
    const row = lock as Record<string, unknown>;
    const sequence = Number(row.sequence);
    const lockedAt = String(row.lockedAt ?? '');
    const note = String(row.note ?? '');
    const lockId = String(row.id ?? '');
    const token = row.passwordToken;
    if (!Number.isSafeInteger(sequence) || sequence !== index + 1
      || !lockedAt || lockedAt.length > 80
      || note.length > 1000
      || (lockId && !supplierUuid(lockId))
      || (token !== undefined && token !== null && typeof token !== 'string')) {
      return null;
    }
    const timestamp = Date.parse(lockedAt);
    if (!Number.isFinite(timestamp) || timestamp <= previous) return null;
    previous = timestamp;
    if (token) {
      encryptedOrPreservedCount += 1;
    } else if (lockId) {
      encryptedOrPreservedCount += 1;
    } else {
      return null;
    }
    parsedLocks.push({
      id: lockId || null,
      sequence,
      lockedAt,
      note,
      passwordToken: token || null,
    });
  }
  return {
    machine: parsedMachine,
    locks: parsedLocks,
    preservedOrEncryptedLockCount: encryptedOrPreservedCount,
  };
}

export function machineLockBindingId(
  machineId: string | null,
  machine: Record<string, unknown>,
): string | null {
  if (machineId && supplierUuid(machineId)) return machineId;
  const draftId = String(machine.clientDraftId ?? '');
  return supplierUuid(draftId) ? draftId : null;
}

export function encryptedLockPayload(
  locks: Array<Record<string, unknown>>,
  bindingId: string,
): Array<Record<string, unknown>> {
  return locks.map(lock => {
    const token = lock.passwordToken;
    if (!token) {
      return {
        ...lock,
        passwordEnvelope: null,
      };
    }
    const opened = openMachineLockPasswordToken(token, {
      bindingId,
      sequence: Number(lock.sequence),
    });
    return {
      id: lock.id,
      sequence: lock.sequence,
      lockedAt: lock.lockedAt,
      note: lock.note,
      passwordEnvelope: opened.envelope,
    };
  });
}
