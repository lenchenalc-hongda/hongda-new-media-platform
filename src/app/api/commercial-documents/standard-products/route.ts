import type { NextRequest } from 'next/server';
import { draftContext } from '@/lib/commercial-documents/cloud-drafts';
import { supplierManagementEnabled } from '@/lib/commercial-supplier-orders/availability';
import { supplierReply, supplierUuid } from '@/lib/commercial-supplier-orders/server';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

type CatalogPriceRow = {
  product_id: string;
  sales_price_enabled: boolean;
  sales_price_ten_thousandths: number | null;
  sales_price_version: number;
};

export async function GET(request: NextRequest) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '标准产品库尚未开放' }, 503);
  }
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  const query = (request.nextUrl.searchParams.get('q') ?? '')
    .trim().slice(0, 80);
  const currency = request.nextUrl.searchParams.get('currency') ?? 'CNY';
  if (!['CNY','USD','EUR'].includes(currency)) {
    return supplierReply({ ok: false, message: '币种无效' }, 422);
  }
  const idsParam = request.nextUrl.searchParams.get('ids') ?? '';
  if (idsParam) {
    const ids = [...new Set(idsParam.split(',').map(value => value.trim()).filter(Boolean))];
    if (ids.length === 0 || ids.length > 100 || ids.some(id => !supplierUuid(id))) {
      return supplierReply({ ok: false, message: '产品编号列表无效' }, 422);
    }
    const rows = await ctx.db.rpc('commercial_supplier_catalog_prices', {
      p_product_ids: ids,
      p_currency: currency,
    });
    if (rows.error) {
      return supplierReply({ ok: false, message: '标准销售价读取失败' }, 503);
    }
    return supplierReply({
      ok: true,
      prices: (rows.data ?? []).map((row: CatalogPriceRow) => ({
        productId: row.product_id,
        currency,
        salesPriceEnabled: row.sales_price_enabled === true,
        salesPriceTenThousandths: row.sales_price_ten_thousandths,
        salesPriceVersion: Number(row.sales_price_version ?? 0),
      })),
    });
  }
  const result = await ctx.db.rpc('commercial_supplier_catalog_search', {
    p_query: query,
    p_currency: currency,
  });
  if (result.error) {
    return supplierReply({ ok: false, message: '标准产品库读取失败' }, 503);
  }
  const products = (Array.isArray(result.data) ? result.data : []).map(row => ({
    id: String(row.product_id),
    supplierId: String(row.supplier_id),
    supplierName: String(row.supplier_name ?? ''),
    productNo: String(row.product_no ?? ''),
    name: String(row.product_name ?? ''),
    category: String(row.category ?? ''),
    specModel: String(row.spec_model ?? ''),
    materialProcess: String(row.material_process ?? ''),
    unit: String(row.unit ?? ''),
    notes: String(row.notes ?? ''),
    salesPriceEnabled: row.sales_price_enabled === true,
    salesPriceTenThousandths: row.sales_price_ten_thousandths === null
      || row.sales_price_ten_thousandths === undefined
      ? null
      : Number(row.sales_price_ten_thousandths),
    salesPriceVersion: Number(row.sales_price_version ?? 0),
    hasImage: row.has_image === true,
    addons: Array.isArray(row.addons) ? row.addons.map((addon: Record<string, unknown>) => ({
      productId: String(addon.productId ?? ''),
      productNo: String(addon.productNo ?? ''),
      name: String(addon.name ?? ''),
      specModel: String(addon.specModel ?? ''),
      materialProcess: String(addon.materialProcess ?? ''),
      unit: String(addon.unit ?? ''),
      notes: String(addon.notes ?? ''),
      quantityMode: addon.quantityMode === 'INDEPENDENT' ? 'INDEPENDENT' : 'LINKED',
      salesPriceEnabled: addon.salesPriceEnabled === true,
      salesPriceTenThousandths: addon.salesPriceTenThousandths === null
        || addon.salesPriceTenThousandths === undefined
        ? null
        : Number(addon.salesPriceTenThousandths),
      salesPriceVersion: Number(addon.salesPriceVersion ?? 0),
    })) : [],
    currency,
  }));
  return supplierReply({ ok: true, products });
}
