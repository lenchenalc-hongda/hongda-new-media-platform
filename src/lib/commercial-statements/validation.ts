export type StatementEntry = {
  id: string;
  date: string;
  reference: string;
  description: string;
  quantity: string;
  unit: string;
  price: string;
  receipt: string;
  remark: string;
};

export type StatementSnapshot = {
  customer: string;
  customerReferenceId?: string;
  contact: string;
  month: string;
  documentNo: string;
  issueDate: string;
  opening: string;
  notes: string;
  entries: StatementEntry[];
};

const ENTRY_KEYS: Array<keyof StatementEntry> = [
  'id',
  'date',
  'reference',
  'description',
  'quantity',
  'unit',
  'price',
  'receipt',
  'remark',
];

export function isStatementSnapshot(value: unknown): value is StatementSnapshot {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false;
  const row = value as Record<string, unknown>;
  if (!['customer','contact','month','documentNo','issueDate','opening','notes']
    .every(key => typeof row[key] === 'string')
    || (row.customerReferenceId !== undefined
      && typeof row.customerReferenceId !== 'string')
    || !Array.isArray(row.entries)
    || row.entries.length > 300) {
    return false;
  }
  return row.entries.every(entry => {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) return false;
    const line = entry as Record<string, unknown>;
    return ENTRY_KEYS.every(key =>
      typeof line[key] === 'string' && String(line[key]).length <= 3000);
  });
}

export function statementCents(value: string): number | null {
  const text = value.trim();
  if (!/^-?\d+(?:\.\d{1,2})?$/.test(text)) return null;
  const negative = text.startsWith('-');
  const [whole, fraction = ''] = text.replace('-', '').split('.');
  const cents = Number(whole) * 100 + Number(fraction.padEnd(2, '0'));
  return Number.isSafeInteger(cents) ? cents * (negative ? -1 : 1) : null;
}

export function statementEntryCents(entry: StatementEntry): number | null {
  if (!/^\d+(?:\.\d{1,4})?$/.test(entry.quantity.trim())) return null;
  const quantity = Number(entry.quantity);
  const price = statementCents(entry.price);
  if (!Number.isFinite(quantity) || quantity <= 0 || price === null || price < 0) {
    return null;
  }
  const amount = Math.round(quantity * price);
  return Number.isSafeInteger(amount) ? amount : null;
}

export function statementClosingCents(snapshot: StatementSnapshot): number | null {
  const opening = statementCents(snapshot.opening);
  if (opening === null) return null;
  let total = opening;
  for (const entry of snapshot.entries) {
    const billed = statementEntryCents(entry);
    const received = entry.receipt.trim() ? statementCents(entry.receipt) : 0;
    if (billed === null || received === null) return null;
    total += billed - received;
    if (!Number.isSafeInteger(total)) return null;
  }
  return total;
}

export function validateStatementForIssue(snapshot: unknown): string[] {
  if (!isStatementSnapshot(snapshot)) return ['对账单格式无效'];
  const errors: string[] = [];
  if (!snapshot.customer.trim()) errors.push('请填写客户全称');
  if (!/^\d{4}-\d{2}$/.test(snapshot.month)) errors.push('请选择有效对账月份');
  if (!snapshot.documentNo.trim()) errors.push('请填写对账单编号');
  if (!snapshot.issueDate) errors.push('请填写出单日期');
  if (snapshot.entries.length === 0) errors.push('请至少填写一条对账明细');
  snapshot.entries.forEach((entry, index) => {
    if (entry.date.slice(0, 7) !== snapshot.month) {
      errors.push(`第 ${index + 1} 行日期必须位于对账月份内`);
    }
    if (!entry.description.trim()) {
      errors.push(`请填写第 ${index + 1} 行项目名称`);
    }
    if (statementEntryCents(entry) === null) {
      errors.push(`第 ${index + 1} 行数量或单价无效`);
    }
    if (entry.receipt.trim()) {
      const receipt = statementCents(entry.receipt);
      if (receipt === null || receipt < 0) {
        errors.push(`第 ${index + 1} 行收款金额无效`);
      }
    }
  });
  if (statementCents(snapshot.opening) === null) {
    errors.push('期初余额格式无效');
  }
  return errors;
}
