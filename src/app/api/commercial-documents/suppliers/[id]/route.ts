import type { NextRequest } from 'next/server';
import { draftContext } from '@/lib/commercial-documents/cloud-drafts';
import { supplierManagementEnabled } from '@/lib/commercial-supplier-orders/availability';
import {
  parseSupplierPayload,
  supplierReply,
  supplierUuid,
} from '@/lib/commercial-supplier-orders/server';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

type Context = { params: { id: string } };
type SupplierProductDetailRow = {
  id: string;
  product_no: string;
  name: string;
  category: string;
  spec_model: string;
  material_process: string;
  unit: string;
  image_path: string | null;
  price_type: string;
  base_price_thousandths: number | null;
  notes: string;
  status: string;
  version: number;
  updated_at: string;
  standard_sales_price_cny_ten_thousandths?: number | null;
  standard_sales_price_usd_ten_thousandths?: number | null;
  standard_sales_price_eur_ten_thousandths?: number | null;
};

export async function GET(_request: NextRequest, { params }: Context) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  if (!supplierUuid(params.id)) return supplierReply({ ok: false }, 400);
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  const canManage = ['admin', 'manager'].includes(ctx.profile.role);
  const [supplier, products, orders, history] = await Promise.all([
    ctx.db.from('commercial_suppliers')
      .select('*')
      .eq('id', params.id)
      .eq('org_id', ctx.profile.org_id)
      .maybeSingle(),
    canManage
      ? ctx.db.from('commercial_supplier_products')
        .select('id,product_no,name,category,spec_model,material_process,unit,image_path,price_type,base_price_thousandths,notes,status,version,updated_at,sales_price_enabled,standard_sales_price_cny_ten_thousandths,standard_sales_price_usd_ten_thousandths,standard_sales_price_eur_ten_thousandths,sales_price_version,sales_price_updated_at')
        .eq('org_id', ctx.profile.org_id)
        .eq('supplier_id', params.id)
        .order('updated_at', { ascending: false })
        .limit(200)
      : ctx.db.rpc('commercial_supplier_order_product_options', {
        p_supplier_id: params.id,
      }),
    ctx.db.from('commercial_supplier_orders')
      .select('id,order_no,latest_version,supplier_mode,created_at,owner_profile_id')
      .eq('org_id', ctx.profile.org_id)
      .eq('supplier_id', params.id)
      .order('created_at', { ascending: false })
      .limit(100),
    canManage
      ? ctx.db.from('commercial_supplier_product_price_history')
        .select('id,product_id,supplier_id,old_price_thousandths,new_price_thousandths,effective_at,changed_by_profile_id,change_note,created_at')
        .eq('org_id', ctx.profile.org_id)
        .eq('supplier_id', params.id)
        .order('created_at', { ascending: false })
        .limit(200)
      : Promise.resolve({ data: [], error: null }),
  ]);
  if (supplier.error) {
    return supplierReply({ ok: false, message: '供应商读取失败' }, 503);
  }
  if (!supplier.data) {
    return supplierReply({ ok: false, message: '供应商不存在' }, 404);
  }
  if (products.error || orders.error || history.error) {
    return supplierReply({ ok: false, message: '供应商关联资料读取失败' }, 503);
  }
  const productRows = (products.data ?? []) as SupplierProductDetailRow[];
  const productIds = productRows.map(row => row.id);
  const [salesHistory, addons] = canManage
    ? await Promise.all([
      ctx.db.from('commercial_supplier_product_sales_price_history')
        .select('id,product_id,supplier_id,currency,old_price_ten_thousandths,new_price_ten_thousandths,old_sales_price_enabled,new_sales_price_enabled,sales_price_version,changed_by_profile_id,change_note,effective_at,created_at')
        .eq('org_id', ctx.profile.org_id)
        .eq('supplier_id', params.id)
        .order('created_at', { ascending: false })
        .limit(300),
      productIds.length > 0
        ? ctx.db.from('commercial_supplier_product_addons')
          .select('id,main_product_id,addon_product_id,quantity_mode,sort_order')
          .eq('org_id', ctx.profile.org_id)
          .eq('supplier_id', params.id)
          .in('main_product_id', productIds)
          .order('sort_order', { ascending: true })
        : Promise.resolve({ data: [], error: null }),
    ])
    : [{ data: [], error: null }, { data: [], error: null }];
  if (salesHistory.error || addons.error) {
    return supplierReply({ ok: false, message: '产品销售价或附加项读取失败' }, 503);
  }
  const addonsByProduct = new Map<string, Array<Record<string, unknown>>>();
  for (const addon of addons.data ?? []) {
    const rows = addonsByProduct.get(addon.main_product_id) ?? [];
    rows.push(addon);
    addonsByProduct.set(addon.main_product_id, rows);
  }
  const mappedProducts = productRows.map(product => canManage
    ? {
      ...product,
      salesPrices: {
        CNY: product.standard_sales_price_cny_ten_thousandths,
        USD: product.standard_sales_price_usd_ten_thousandths,
        EUR: product.standard_sales_price_eur_ten_thousandths,
      },
      addons: addonsByProduct.get(product.id) ?? [],
    }
    : { ...product, addons: [] });
  return supplierReply({
    ok: true,
    supplier: supplier.data,
    products: mappedProducts,
    orders: orders.data ?? [],
    priceHistory: canManage ? history.data ?? [] : [],
    salesPriceHistory: canManage ? salesHistory.data ?? [] : [],
    canManage,
  });
}

export async function PATCH(request: NextRequest, { params }: Context) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  if (!supplierUuid(params.id)) return supplierReply({ ok: false }, 400);
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  if (!['admin', 'manager'].includes(ctx.profile.role)) {
    return supplierReply({ ok: false, message: '无供应商档案维护权限' }, 403);
  }
  let payload: Record<string, unknown>;
  try {
    payload = await request.json() as Record<string, unknown>;
  } catch {
    return supplierReply({ ok: false, message: '请求格式无效' }, 400);
  }
  const requestId = String(payload.requestId ?? '');
  const expectedVersion = Number(payload.expectedVersion ?? 0);
  const supplier = parseSupplierPayload(payload.supplier);
  if (!supplierUuid(requestId)
    || !Number.isSafeInteger(expectedVersion)
    || expectedVersion < 1
    || !supplier) {
    return supplierReply({ ok: false, message: '供应商请求参数无效' }, 400);
  }
  const result = await ctx.db.rpc('commercial_supplier_save_supplier', {
    p_supplier_id: params.id,
    p_expected_version: expectedVersion,
    p_request_id: requestId,
    p_supplier: supplier,
  });
  if (result.error) {
    const conflict = result.error.message.includes('VERSION_CONFLICT')
      || result.error.message.includes('REQUEST_MISMATCH')
      || result.error.code === '23505';
    return supplierReply({
      ok: false,
      code: conflict ? 'SUPPLIER_CONFLICT' : 'SUPPLIER_SAVE_FAILED',
      message: conflict
        ? '供应商已被其他页面更新或名称重复'
        : '供应商保存失败，数据库事务已回滚',
    }, conflict ? 409 : 503);
  }
  return supplierReply({ ok: true, result: result.data });
}
