export const SUPPLIER_SYSTEM_LOCK_PASSWORD_PATTERN = /^\d{8}$/;
export const MAX_SUPPLIER_SYSTEM_LOCKS = 3;

export type SupplierSystemLock = {
  lockTime: string;
  password: string;
};

export function supplierSystemLockEnabled(
  order: Record<string, string | undefined>,
): boolean {
  return order.systemLockEnabled === 'true';
}

/**
 * New snapshots store 1-3 locks in systemLocks[]. Older immutable snapshots
 * only contain the original single-lock fields, so those remain the fallback.
 */
export function supplierOrderSystemLocks(
  order: Record<string, string | undefined>,
  rawLocks: unknown,
): SupplierSystemLock[] {
  if (Array.isArray(rawLocks) && rawLocks.length > 0) {
    return rawLocks.map(raw => {
      if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
        return { lockTime: '', password: '' };
      }
      const lock = raw as Record<string, unknown>;
      return {
        lockTime: typeof lock.lockTime === 'string' ? lock.lockTime : '',
        password: typeof lock.password === 'string' ? lock.password : '',
      };
    });
  }
  if (!supplierSystemLockEnabled(order)) return [];
  return [{
    lockTime: String(order.systemLockTime ?? ''),
    password: String(order.systemLockPassword ?? ''),
  }];
}

export function supplierOrderHasSystemLockData(
  order: Record<string, string | undefined>,
  rawLocks?: unknown,
): boolean {
  if (supplierSystemLockEnabled(order)) return true;
  if (rawLocks !== undefined) {
    if (!Array.isArray(rawLocks)) return true;
    if (rawLocks.length > 0) return true;
  }
  if (String(order.systemLockTime ?? '').trim()) return true;
  if (String(order.systemLockPassword ?? '').trim()) return true;
  return Object.entries(order).some(([key, value]) =>
    /systemlock/i.test(key)
    && !['systemLockEnabled', 'systemLockTime', 'systemLockPassword'].includes(key)
    && String(value ?? '').trim().length > 0);
}

export function shanghaiDateTimeInputToIso(value: string): string | null {
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2})?$/.test(value)) return null;
  const normalized = value.length === 16 ? `${value}:00` : value;
  const timestamp = Date.parse(`${normalized}+08:00`);
  if (!Number.isFinite(timestamp)) return null;
  return new Date(timestamp).toISOString();
}

export function isoToShanghaiDateTimeInput(value: string | null | undefined): string {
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

export function formatShanghaiDateTime(value: string | null | undefined): string {
  if (!value) return '—';
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return '—';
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
