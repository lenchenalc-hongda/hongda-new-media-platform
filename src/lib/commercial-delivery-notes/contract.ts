export type DeliveryLanguage = 'zh' | 'en';
export type DeliveryCurrency = 'CNY' | 'USD' | 'EUR';
export type DeliveryMethod = 'company' | 'pickup' | 'express' | 'logistics' | 'other';

export interface DeliveryItem {
  id: string;
  name: string;
  specification: string;
  material: string;
  customerPartNo: string;
  batch: string;
  quantity: string;
  unit: string;
  unitPrice: string;
  note: string;
  photoPath?: string;
}

export interface DeliveryLogistics {
  method: DeliveryMethod;
  carrier: string;
  trackingNo: string;
  plateNo: string;
  driver: string;
  packaging: string;
  packageCount: string;
  expectedArrivalDate: string;
  specialRequirements: string;
  notes: string;
}

export interface DeliveryNoteSnapshot {
  kind: 'delivery_note';
  templateVersion?: 'delivery_note_v2';
  language: DeliveryLanguage;
  documentNo: string;
  date: string;
  salespersonName: string;
  customerReferenceId: string;
  customerName: string;
  customerOrderNo: string;
  quotationNo: string;
  cpcProjectId: string;
  projectName: string;
  shipToCompany: string;
  contactName: string;
  phone: string;
  deliveryAddress: string;
  notes: string;
  showAmounts: boolean;
  currency: DeliveryCurrency;
  items: DeliveryItem[];
  logistics: DeliveryLogistics;
}

export interface DeliveryDraftSummary {
  id: string;
  owner_profile_id: string;
  revision: number;
  language: DeliveryLanguage;
  customer_name: string;
  project_name: string;
  source_note_id: string | null;
  source_note_version: number | null;
  updated_at: string;
}

export type DeliveryNoteStatus =
  | 'ISSUED'
  | 'RECEIPT_RECORDED'
  | 'VOID'
  | 'RETURNED_TO_DRAFT'
  | 'DELETED';

export interface DeliveryNoteSummary {
  id: string;
  owner_profile_id: string;
  document_no: string;
  status: DeliveryNoteStatus;
  latest_version: number;
  customer_name: string;
  project_name: string;
  updated_at: string;
}

export interface DeliveryNoteVersion {
  id: string;
  version: number;
  snapshot: DeliveryNoteSnapshot;
  issued_at: string;
  issued_by_profile_id: string;
}

export const DELIVERY_DOCUMENT_NO_MAX_LENGTH = 80;

export const DELIVERY_UNITS = [
  'pcs', '个', '套', '台', '卷', '张', '米', 'm²', '箱',
] as const;

export const DELIVERY_METHOD_LABELS: Record<DeliveryMethod, { zh: string; en: string }> = {
  company: { zh: '公司送货', en: 'Company delivery' },
  pickup: { zh: '客户自提', en: 'Customer pickup' },
  express: { zh: '快递', en: 'Express' },
  logistics: { zh: '物流', en: 'Logistics' },
  other: { zh: '其他', en: 'Other' },
};

export function localDeliveryDate(): string {
  const now = new Date();
  return [
    String(now.getFullYear()).padStart(4, '0'),
    String(now.getMonth() + 1).padStart(2, '0'),
    String(now.getDate()).padStart(2, '0'),
  ].join('-');
}

export function newDeliveryItem(id: string): DeliveryItem {
  return {
    id,
    name: '',
    specification: '',
    material: '',
    customerPartNo: '',
    batch: '',
    quantity: '1',
    unit: 'pcs',
    unitPrice: '',
    note: '',
  };
}

export function createDeliveryDocumentNo(
  randomSource = crypto.randomUUID(),
  now = new Date(),
): string {
  const period = [
    String(now.getFullYear()).slice(-2),
    String(now.getMonth() + 1).padStart(2, '0'),
  ].join('');
  const token = randomSource.replace(/[^a-z0-9]/gi, '').slice(0, 8).toUpperCase();
  return 'HD-DN-' + period + '-' + (token || 'UNASSIGNED');
}

export function normalizeDeliveryDocumentNo(value: string): string {
  return value.trim();
}

export function isValidDeliveryDocumentNo(value: string): boolean {
  const normalized = normalizeDeliveryDocumentNo(value);
  return normalized.length >= 1
    && normalized.length <= DELIVERY_DOCUMENT_NO_MAX_LENGTH
    && !/[\u0000-\u001f\u007f]/.test(normalized);
}

export function initialDeliveryNote(
  salespersonName: string,
  documentNo = '',
): DeliveryNoteSnapshot {
  return {
    kind: 'delivery_note',
    templateVersion: 'delivery_note_v2',
    language: 'zh',
    documentNo,
    date: localDeliveryDate(),
    salespersonName,
    customerReferenceId: '',
    customerName: '',
    customerOrderNo: '',
    quotationNo: '',
    cpcProjectId: '',
    projectName: '',
    shipToCompany: '',
    contactName: '',
    phone: '',
    deliveryAddress: '',
    notes: '',
    showAmounts: false,
    currency: 'CNY',
    items: [newDeliveryItem(crypto.randomUUID())],
    logistics: {
      method: 'company',
      carrier: '',
      trackingNo: '',
      plateNo: '',
      driver: '',
      packaging: '',
      packageCount: '',
      expectedArrivalDate: '',
      specialRequirements: '',
      notes: '',
    },
  };
}

export function deliveryPhotoPath(
  orgId: string,
  profileId: string,
  itemId: string,
  objectNonce = crypto.randomUUID(),
): string {
  return [
    'organizations',
    orgId,
    profileId,
    objectNonce,
    itemId + '.jpg',
  ].join('/');
}

export function isDeliveryNoteSnapshot(value: unknown): value is DeliveryNoteSnapshot {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false;
  const row = value as Record<string, unknown>;
  if (row.kind !== 'delivery_note'
    || (row.templateVersion !== undefined
      && row.templateVersion !== 'delivery_note_v2')
    || (row.language !== 'zh' && row.language !== 'en')
    || typeof row.documentNo !== 'string'
    || typeof row.date !== 'string'
    || typeof row.salespersonName !== 'string'
    || typeof row.customerReferenceId !== 'string'
    || typeof row.customerName !== 'string'
    || typeof row.customerOrderNo !== 'string'
    || typeof row.quotationNo !== 'string'
    || typeof row.cpcProjectId !== 'string'
    || typeof row.projectName !== 'string'
    || typeof row.shipToCompany !== 'string'
    || typeof row.contactName !== 'string'
    || typeof row.phone !== 'string'
    || typeof row.deliveryAddress !== 'string'
    || typeof row.notes !== 'string'
    || typeof row.showAmounts !== 'boolean'
    || (row.currency !== 'CNY' && row.currency !== 'USD' && row.currency !== 'EUR')
    || !Array.isArray(row.items)
    || row.items.length < 1
    || row.items.length > 100
    || !row.logistics
    || typeof row.logistics !== 'object'
    || Array.isArray(row.logistics)) {
    return false;
  }

  const logistics = row.logistics as Record<string, unknown>;
  if (!['company', 'pickup', 'express', 'logistics', 'other']
    .includes(String(logistics.method))
    || ![
      'carrier',
      'trackingNo',
      'plateNo',
      'driver',
      'packaging',
      'packageCount',
      'expectedArrivalDate',
      'specialRequirements',
      'notes',
    ].every(key => typeof logistics[key] === 'string')) {
    return false;
  }

  return row.items.every(item => {
    if (!item || typeof item !== 'object' || Array.isArray(item)) return false;
    const line = item as Record<string, unknown>;
    return typeof line.id === 'string'
      && typeof line.name === 'string'
      && typeof line.specification === 'string'
      && typeof line.material === 'string'
      && typeof line.customerPartNo === 'string'
      && typeof line.batch === 'string'
      && typeof line.quantity === 'string'
      && typeof line.unit === 'string'
      && typeof line.unitPrice === 'string'
      && typeof line.note === 'string'
      && (line.photoPath === undefined || typeof line.photoPath === 'string');
  });
}

export function deliveryQuantityMilli(value: string): number | null {
  const text = value.trim();
  if (!/^\d{1,9}(?:\.\d{1,3})?$/.test(text)) return null;
  const [whole, fraction = ''] = text.split('.');
  const result = Number(whole) * 1000 + Number(fraction.padEnd(3, '0'));
  return Number.isSafeInteger(result) && result > 0 ? result : null;
}

export function deliveryUnitPriceTenThousandths(value: string): number | null {
  const text = value.trim();
  if (!/^\d{1,11}(?:\.\d{1,4})?$/.test(text)) return null;
  const [whole, fraction = ''] = text.split('.');
  const result = Number(whole) * 10000 + Number(fraction.padEnd(4, '0'));
  return Number.isSafeInteger(result) ? result : null;
}

export function deliveryLineAmountThousandths(item: DeliveryItem): number | null {
  const quantity = deliveryQuantityMilli(item.quantity);
  const price = deliveryUnitPriceTenThousandths(item.unitPrice);
  if (quantity === null || price === null) return null;
  const amount = (BigInt(quantity) * BigInt(price) + BigInt(5000)) / BigInt(10000);
  return amount <= BigInt(Number.MAX_SAFE_INTEGER) ? Number(amount) : null;
}

export function deliveryTotalThousandths(snapshot: DeliveryNoteSnapshot): number | null {
  if (!snapshot.showAmounts) return null;
  let total = 0;
  for (const item of snapshot.items) {
    const amount = deliveryLineAmountThousandths(item);
    if (amount === null || !Number.isSafeInteger(total + amount)) return null;
    total += amount;
  }
  return total;
}

export function formatDeliveryMoney(amountThousandths: number, currency: string): string {
  if (!Number.isSafeInteger(amountThousandths)) return '—';
  const absolute = BigInt(Math.abs(amountThousandths));
  const whole = absolute / BigInt(1000);
  const fraction = String(absolute % BigInt(1000)).padStart(3, '0');
  const decimals = fraction.endsWith('0') ? fraction.slice(0, 2) : fraction;
  const prefix = new Intl.NumberFormat('zh-CN', {
    style: 'currency',
    currency,
    minimumFractionDigits: 0,
    maximumFractionDigits: 0,
  }).format(whole);
  return (amountThousandths < 0 ? '-' : '') + prefix + '.' + decimals;
}

export function deliveryQuantitySummaries(
  items: readonly DeliveryItem[],
): Array<{ unit: string; quantity: string }> {
  const totals = new Map<string, number>();
  const precision = new Map<string, number>();
  for (const item of items) {
    const quantity = deliveryQuantityMilli(item.quantity);
    if (quantity === null) continue;
    const unit = item.unit.trim() || 'pcs';
    const decimals = item.quantity.includes('.')
      ? item.quantity.split('.')[1].length
      : 0;
    totals.set(unit, (totals.get(unit) ?? 0) + quantity);
    precision.set(unit, Math.max(precision.get(unit) ?? 0, decimals));
  }
  return Array.from(totals, ([unit, milli]) => {
    const digits = precision.get(unit) ?? 0;
    const whole = Math.floor(milli / 1000);
    const fraction = String(milli % 1000).padStart(3, '0').slice(0, digits);
    return { unit, quantity: digits > 0 ? whole + '.' + fraction : String(whole) };
  });
}

export function validateDeliveryNote(snapshot: DeliveryNoteSnapshot): string[] {
  const errors: string[] = [];
  if (!isValidDeliveryDocumentNo(snapshot.documentNo)) {
    errors.push(`请填写 1 至 ${DELIVERY_DOCUMENT_NO_MAX_LENGTH} 个字符的有效送货单编号`);
  }
  if (!snapshot.items.some(item => item.name.trim())) {
    errors.push('请至少填写一条产品名称');
  }
  if (!snapshot.customerName.trim()) errors.push('请填写客户名称');
  if (!snapshot.salespersonName.trim()) errors.push('缺少当前登录业务负责人');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(snapshot.date)) errors.push('请填写正确的送货日期');
  if (!snapshot.deliveryAddress.trim()) errors.push('请填写送货地址');
  for (const [index, item] of snapshot.items.entries()) {
    if (!item.name.trim()) errors.push(`第 ${index + 1} 行缺少产品名称`);
    if (deliveryQuantityMilli(item.quantity) === null) {
      errors.push(`第 ${index + 1} 行数量必须大于零且最多三位小数`);
    }
    if (!item.unit.trim()) errors.push(`第 ${index + 1} 行缺少数量单位`);
    if (snapshot.showAmounts && deliveryUnitPriceTenThousandths(item.unitPrice) === null) {
      errors.push(`第 ${index + 1} 行单价最多四位小数`);
    }
  }
  if (snapshot.showAmounts && deliveryTotalThousandths(snapshot) === null) {
    errors.push('金额计算失败，请核对数量与单价');
  }
  return errors;
}

export function shouldIssueBeforeDeliveryPrint({
  noteId,
  noteVersion,
  revising,
  unsaved,
  noteStatus,
}: {
  noteId: string;
  noteVersion: number;
  revising: boolean;
  unsaved: boolean;
  noteStatus: string;
}): boolean {
  return !(
    noteId
    && noteVersion > 0
    && !revising
    && !unsaved
    && ['ISSUED', 'RECEIPT_RECORDED', 'VOID'].includes(noteStatus)
  );
}

export function deliveryNoteFingerprint(snapshot: DeliveryNoteSnapshot): string {
  return JSON.stringify(snapshot);
}
