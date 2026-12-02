import { NextResponse } from 'next/server';
import { UUID_PATTERN } from './validation';

export const SUPPLIER_FILE_BUCKET = 'commercial-supplier-order-files';
export const supplierPrivateHeaders = {
  'Cache-Control': 'private, no-store, max-age=0',
} as const;

export function supplierReply(
  body: Record<string, unknown>,
  status = 200,
): NextResponse {
  return NextResponse.json(body, {
    status,
    headers: supplierPrivateHeaders,
  });
}

export function supplierUuid(value: string): boolean {
  return UUID_PATTERN.test(value);
}

export function parseSupplierPayload(value: unknown): Record<string, unknown> | null {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const row = value as Record<string, unknown>;
  const stringFields = [
    'companyName','category','contactName','phone','address',
    'defaultPaymentTerms','defaultDeliveryTerms','notes','status',
  ] as const;
  if (stringFields.some(key =>
    row[key] !== undefined && typeof row[key] !== 'string')) return null;
  return row;
}

export function parseProductPayload(value: unknown): Record<string, unknown> | null {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const row = value as Record<string, unknown>;
  for (const key of [
    'name','category','specModel','materialProcess','unit','imagePath',
    'priceType','notes','status',
  ]) {
    if (row[key] !== undefined && typeof row[key] !== 'string') return null;
  }
  if (row.basePriceThousandths !== undefined
    && row.basePriceThousandths !== null
    && (!Number.isSafeInteger(row.basePriceThousandths)
      || Number(row.basePriceThousandths) < 0)) return null;
  if (row.salesPriceEnabled !== undefined
    && typeof row.salesPriceEnabled !== 'boolean') return null;
  if (row.salesPrices !== undefined) {
    if (!row.salesPrices || typeof row.salesPrices !== 'object'
      || Array.isArray(row.salesPrices)) return null;
    for (const [currency, price] of Object.entries(
      row.salesPrices as Record<string, unknown>,
    )) {
      if (!['CNY','USD','EUR'].includes(currency)) return null;
      if (price !== null && (!Number.isSafeInteger(price) || Number(price) < 0)) {
        return null;
      }
    }
  }
  if (row.addons !== undefined) {
    if (!Array.isArray(row.addons) || row.addons.length > 100) return null;
    for (const addon of row.addons) {
      if (!addon || typeof addon !== 'object' || Array.isArray(addon)) return null;
      const parsed = addon as Record<string, unknown>;
      if (typeof parsed.productId !== 'string'
        || !UUID_PATTERN.test(parsed.productId)
        || !['LINKED','INDEPENDENT'].includes(String(parsed.quantityMode))) {
        return null;
      }
    }
  }
  return row;
}

export function validSupplierFileObjectPath(
  value: unknown,
  orgId: string,
): value is string {
  if (typeof value !== 'string' || !value.trim() || value.length > 1000) return false;
  const parts = value.split('/');
  return parts.length >= 5
    && parts[0] === 'organizations'
    && parts[1] === orgId
    && (parts[2] === 'orders' || parts[2] === 'suppliers')
    && !parts.some(part => part === '..' || part === '.');
}
