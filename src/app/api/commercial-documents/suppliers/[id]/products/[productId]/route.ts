import type { NextRequest } from 'next/server';
import { draftContext } from '@/lib/commercial-documents/cloud-drafts';
import { supplierManagementEnabled } from '@/lib/commercial-supplier-orders/availability';
import {
  parseProductPayload,
  supplierReply,
  supplierUuid,
  validSupplierFileObjectPath,
} from '@/lib/commercial-supplier-orders/server';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

type Context = { params: { id: string; productId: string } };

export async function GET(_request: NextRequest, { params }: Context) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  if (!supplierUuid(params.id) || !supplierUuid(params.productId)) {
    return supplierReply({ ok: false }, 400);
  }
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  const product = await ctx.db.from('commercial_supplier_products')
    .select('*')
    .eq('id', params.productId)
    .eq('org_id', ctx.profile.org_id)
    .eq('supplier_id', params.id)
    .maybeSingle();
  if (product.error) {
    return supplierReply({ ok: false, message: '产品读取失败' }, 503);
  }
  if (!product.data) return supplierReply({ ok: false, message: '产品不存在' }, 404);
  const [history, salesHistory, addons] = await Promise.all([
    ctx.db.from('commercial_supplier_product_price_history')
      .select('id,old_price_thousandths,new_price_thousandths,effective_at,changed_by_profile_id,change_note,created_at')
      .eq('org_id', ctx.profile.org_id)
      .eq('supplier_id', params.id)
      .eq('product_id', params.productId)
      .order('created_at', { ascending: false })
      .limit(100),
    ctx.db.from('commercial_supplier_product_sales_price_history')
      .select('id,currency,old_price_ten_thousandths,new_price_ten_thousandths,old_sales_price_enabled,new_sales_price_enabled,sales_price_version,changed_by_profile_id,change_note,effective_at,created_at')
      .eq('org_id', ctx.profile.org_id)
      .eq('supplier_id', params.id)
      .eq('product_id', params.productId)
      .order('created_at', { ascending: false })
      .limit(100),
    ctx.db.from('commercial_supplier_product_addons')
      .select('id,addon_product_id,quantity_mode,sort_order')
      .eq('org_id', ctx.profile.org_id)
      .eq('supplier_id', params.id)
      .eq('main_product_id', params.productId)
      .order('sort_order', { ascending: true }),
  ]);
  if (history.error || salesHistory.error || addons.error) {
    return supplierReply({ ok: false, message: '价格或附加项历史读取失败' }, 503);
  }
  return supplierReply({
    ok: true,
    product: product.data,
    priceHistory: history.data ?? [],
    salesPriceHistory: salesHistory.data ?? [],
    addons: addons.data ?? [],
    canManage: ['admin', 'manager'].includes(ctx.profile.role),
  });
}

export async function PATCH(request: NextRequest, { params }: Context) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  if (!supplierUuid(params.id) || !supplierUuid(params.productId)) {
    return supplierReply({ ok: false }, 400);
  }
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  if (!['admin', 'manager'].includes(ctx.profile.role)) {
    return supplierReply({ ok: false, message: '无供应商产品维护权限' }, 403);
  }
  if (Number(request.headers.get('content-length') || '0') > 150000) {
    return supplierReply({ ok: false, message: '产品请求内容过大' }, 413);
  }
  let payload: Record<string, unknown>;
  try {
    payload = await request.json() as Record<string, unknown>;
  } catch {
    return supplierReply({ ok: false, message: '请求格式无效' }, 400);
  }
  const requestId = String(payload.requestId ?? '');
  const expectedVersion = Number(payload.expectedVersion ?? 0);
  const product = parseProductPayload(payload.product);
  if (!supplierUuid(requestId)
    || !Number.isSafeInteger(expectedVersion)
    || expectedVersion < 1
    || !product
    || payload.changeNote !== undefined && typeof payload.changeNote !== 'string') {
    return supplierReply({ ok: false, message: '产品请求参数无效' }, 400);
  }
  if (product.imagePath
    && !validSupplierFileObjectPath(product.imagePath, ctx.profile.org_id)) {
    return supplierReply({ ok: false, message: '产品图片路径无效' }, 422);
  }
  const result = await ctx.db.rpc('commercial_supplier_save_product', {
    p_product_id: params.productId,
    p_supplier_id: params.id,
    p_expected_version: expectedVersion,
    p_request_id: requestId,
    p_product: product,
    p_change_note: String(payload.changeNote ?? ''),
  });
  if (result.error) {
    const conflict = result.error.message.includes('VERSION_CONFLICT')
      || result.error.message.includes('REQUEST_MISMATCH')
      || result.error.code === '23505';
    const noteRequired = result.error.message.includes('PRICE_CHANGE_NOTE_REQUIRED')
      || result.error.message.includes('SALES_PRICE_CHANGE_NOTE_REQUIRED');
    return supplierReply({
      ok: false,
      code: noteRequired
        ? 'PRICE_CHANGE_NOTE_REQUIRED'
        : conflict ? 'PRODUCT_CONFLICT' : 'PRODUCT_SAVE_FAILED',
      message: noteRequired
        ? '修改采购基准价或标准销售价必须填写价格变更说明'
        : conflict
          ? '产品已被其他页面更新或请求回执冲突'
          : '产品保存失败，数据库事务已回滚',
    }, noteRequired || conflict ? 409 : 503);
  }
  return supplierReply({ ok: true, result: result.data });
}
