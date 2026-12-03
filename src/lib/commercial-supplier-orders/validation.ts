/**
 * Supplier production orders use thousandths of a yuan, matching commercial quotations.
 * Integer/BigInt arithmetic prevents binary floating-point drift when saving versions.
 */
import {
  MAX_SUPPLIER_SYSTEM_LOCKS,
  SUPPLIER_SYSTEM_LOCK_PASSWORD_PATTERN,
  supplierOrderHasSystemLockData,
  supplierOrderSystemLocks,
  supplierSystemLockEnabled,
  type SupplierSystemLock,
} from './system-lock';

export interface SupplierOrderLine {
  id: number;
  category: string;
  name: string;
  spec: string;
  unit: string;
  quantity: string;
  price: string;
  note: string;
  supplierProductId?: string;
  productNo?: string;
  material?: string;
  priceType?: 'FIXED' | 'NEGOTIATED' | 'TEMPORARY';
  priceSource?: string;
  photoPath?: string;
}
export interface SupplierOrderAttachment {
  path: string;
  name: string;
  mimeType: string;
}
export interface SupplierOrderPayload {
  order: Record<string, string>;
  systemLocks?: SupplierSystemLock[];
  sourceOrderId?: string;
  sourceOrderVersion?: number;
  sourceOrderNo?: string;
  lines: SupplierOrderLine[];
  attachments?: SupplierOrderAttachment[];
}
export interface SupplierOrderPrintableLine {
  line: SupplierOrderLine;
  amountThousandths: bigint;
}
export interface SupplierOrderPrintableSnapshot {
  order: Record<string, string>;
  lines: SupplierOrderPrintableLine[];
  totalThousandths: bigint;
}

export const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
export const INITIAL_SUPPLIER_PRODUCT_CHANGE_NOTE = '创建供应商常用产品';
const DECIMAL = /^\d{1,12}(?:\.\d{1,3})?$/;
const MAX_SAFE_MILLI = BigInt(Number.MAX_SAFE_INTEGER);

export function initialProductChangeNote(value: unknown): string {
  return typeof value === 'string' && value.trim()
    ? value.trim()
    : INITIAL_SUPPLIER_PRODUCT_CHANGE_NOTE;
}

export function toThousandths(text: string): bigint | null {
  if (!DECIMAL.test(text)) return null;
  const [whole, fraction = ''] = text.split('.');
  return BigInt(whole) * BigInt(1000) + BigInt((fraction + '000').slice(0, 3));
}

export function lineAmountThousandths(quantity: string, price: string): bigint | null {
  const q = toThousandths(quantity);
  const p = toThousandths(price);
  if (q === null || p === null || q <= BigInt(0) || p <= BigInt(0)) return null;
  return (q * p + BigInt(500)) / BigInt(1000); // HALF_UP to 0.001 yuan, per line
}

/**
 * Format integer thousandths without converting the monetary value to a binary
 * floating-point number. Trailing precision follows the quotation convention:
 * at least two decimal places and at most three.
 */
export function formatSupplierMoney(thousandths: number | bigint): string {
  let value: bigint;
  try {
    value = typeof thousandths === 'bigint' ? thousandths : BigInt(thousandths);
  } catch {
    return '0.00';
  }
  const negative = value < BigInt(0);
  const absolute = negative ? -value : value;
  const whole = absolute / BigInt(1000);
  const remainder = Number(absolute % BigInt(1000));
  const fraction = remainder === 0
    ? '00'
    : remainder % 10 === 0
      ? String(remainder / 10).padStart(2, '0')
      : String(remainder).padStart(3, '0');
  return `${negative ? '-' : ''}${whole.toLocaleString('zh-CN')}.${fraction}`;
}

/**
 * Freeze the exact snapshot that both the normal preview and print view render.
 * Amounts are calculated per line with integer thousandths so historical output
 * cannot drift from the archived formal-order calculation.
 */
export function buildSupplierOrderPrintableSnapshot(snapshot: SupplierOrderPayload): SupplierOrderPrintableSnapshot {
  let totalThousandths = BigInt(0);
  const lines = snapshot.lines.map(line => {
    const amountThousandths = lineAmountThousandths(line.quantity, line.price) ?? BigInt(0);
    totalThousandths += amountThousandths;
    return { line: { ...line }, amountThousandths };
  });
  return {
    order: { ...snapshot.order },
    lines,
    totalThousandths,
  };
}

export type SupplierOrderValidation =
  | { ok: true; snapshot: SupplierOrderPayload; amountThousandths: number }
  | { ok: false; message: string };

export function validateSupplierOrder(snapshot: unknown): SupplierOrderValidation {
  if (!snapshot || typeof snapshot !== 'object' || Array.isArray(snapshot)) {
    return { ok: false, message: '布产单内容无效' };
  }
  let serialized = '';
  try { serialized = JSON.stringify(snapshot); } catch { return { ok: false, message: '布产单内容无效' }; }
  if (serialized.length > 80000) return { ok: false, message: '单据内容超过容量限制' };
  const object = snapshot as Record<string, unknown>;
  if (!object.order || typeof object.order !== 'object' || Array.isArray(object.order) ||
      !Array.isArray(object.lines) || object.lines.length < 1 || object.lines.length > 100) {
    return { ok: false, message: '请输入至少一项生产明细（最多100项）' };
  }
  const order = object.order as Record<string, unknown>;
  if (typeof order.supplier !== 'string' || !order.supplier.trim() || order.supplier.length > 300) {
    return { ok: false, message: '供应商名称不能为空' };
  }
  if (typeof order.deliveryDate !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(order.deliveryDate) ||
      Number.isNaN(Date.parse(order.deliveryDate)) ||
      new Date(order.deliveryDate).toISOString().slice(0, 10) !== order.deliveryDate) {
    return { ok: false, message: '请选择有效的交货日期' };
  }
  for (const value of Object.values(order)) {
    if (typeof value !== 'string' || value.length > 3000) {
      return { ok: false, message: '单据字段格式无效' };
    }
  }
  const lockEnabledValue = order.systemLockEnabled;
  if (lockEnabledValue !== undefined
    && !['', 'true', 'false'].includes(String(lockEnabledValue))) {
    return { ok: false, message: '系统锁开关格式无效' };
  }
  const typedOrder = order as Record<string, string | undefined>;
  const rawLocks = object.systemLocks;
  const hasLockData = supplierOrderHasSystemLockData(typedOrder, rawLocks);
  if (!hasLockData) {
    // Ordinary orders may omit all lock fields entirely.
  } else if (!supplierSystemLockEnabled(typedOrder)) {
    return { ok: false, message: '未启用系统锁时不能填写锁定时间或密码' };
  } else {
    if (order.supplierMode !== 'REGISTERED') {
      return { ok: false, message: '系统锁仅适用于已建档设备供应商' };
    }
    if (rawLocks !== undefined && (!Array.isArray(rawLocks)
      || rawLocks.length < 1
      || rawLocks.length > MAX_SUPPLIER_SYSTEM_LOCKS)) {
      return { ok: false, message: '系统锁必须包含 1 至 3 道锁' };
    }
    const locks = supplierOrderSystemLocks(typedOrder, rawLocks);
    if (locks.length < 1 || locks.length > MAX_SUPPLIER_SYSTEM_LOCKS) {
      return { ok: false, message: '系统锁必须包含 1 至 3 道锁' };
    }
    let previousTime = Number.NEGATIVE_INFINITY;
    for (const [index, lock] of locks.entries()) {
      const parsedTime = Date.parse(lock.lockTime);
      if (!lock.lockTime || Number.isNaN(parsedTime)) {
        return { ok: false, message: `第 ${index + 1} 道锁必须填写有效锁定时间` };
      }
      if (parsedTime <= previousTime) {
        return { ok: false, message: '系统锁时间必须按第 1 至第 3 道依次递增' };
      }
      if (!SUPPLIER_SYSTEM_LOCK_PASSWORD_PATTERN.test(lock.password)) {
        return { ok: false, message: `第 ${index + 1} 道锁必须生成 8 位数字密码` };
      }
      previousTime = parsedTime;
    }
    if (rawLocks !== undefined
      && (String(order.systemLockTime ?? '') !== locks[0].lockTime
        || String(order.systemLockPassword ?? '') !== locks[0].password)) {
      return { ok: false, message: '第一道锁与系统锁兼容字段不一致' };
    }
  }
  let total = BigInt(0);
  for (const raw of object.lines) {
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
      return { ok: false, message: '生产明细格式无效' };
    }
    const line = raw as Record<string, unknown>;
    if (typeof line.id !== 'number' || !Number.isSafeInteger(line.id) || line.id < 0 ||
        ['category', 'name', 'spec', 'unit', 'quantity', 'price', 'note'].some(key =>
          typeof line[key] !== 'string' || (line[key] as string).length > 3000
        ) || !(line.name as string).trim() || !(line.unit as string).trim()) {
      return { ok: false, message: '请核对生产明细内容、名称和单位' };
    }
    for (const key of [
      'supplierProductId','productNo','material','priceType','priceSource','photoPath',
    ]) {
      if (line[key] !== undefined
        && (typeof line[key] !== 'string' || (line[key] as string).length > 3000)) {
        return { ok: false, message: '生产明细扩展字段格式无效' };
      }
    }
    if (line.priceType !== undefined
      && !['FIXED','NEGOTIATED','TEMPORARY'].includes(String(line.priceType))) {
      return { ok: false, message: '产品价格类型无效' };
    }
    if (line.supplierProductId
      && !UUID_PATTERN.test(String(line.supplierProductId))) {
      return { ok: false, message: '供应商产品引用无效' };
    }
    const value = lineAmountThousandths(line.quantity as string, line.price as string);
    if (value === null) {
      return { ok: false, message: '数量必须大于0，单价不能为负，最多支持三位小数' };
    }
    total += value;
    if (total > MAX_SAFE_MILLI) {
      return { ok: false, message: '订单金额超过安全计算范围' };
    }
  }
  if (object.attachments !== undefined) {
    if (!Array.isArray(object.attachments) || object.attachments.length > 10) {
      return { ok: false, message: '技术附件最多10个' };
    }
    for (const raw of object.attachments) {
      if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
        return { ok: false, message: '技术附件格式无效' };
      }
      const attachment = raw as Record<string, unknown>;
      if (typeof attachment.path !== 'string'
        || !attachment.path.trim()
        || attachment.path.length > 1000
        || typeof attachment.name !== 'string'
        || attachment.name.length > 300
        || typeof attachment.mimeType !== 'string'
        || attachment.mimeType.length > 100) {
        return { ok: false, message: '技术附件信息不完整' };
      }
    }
  }
  return { ok: true, snapshot: snapshot as SupplierOrderPayload, amountThousandths: Number(total) };
}

export function supplierOrderFilePath(
  orgId: string,
  folder: 'orders' | 'suppliers',
  ownerOrSupplierId: string,
  fileName: string,
  objectNonce = crypto.randomUUID(),
): string {
  const safeName = fileName
    .replace(/[^a-zA-Z0-9._-]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(-120) || 'attachment';
  return [
    'organizations',
    orgId,
    folder,
    ownerOrSupplierId,
    objectNonce + '-' + safeName,
  ].join('/');
}
