import type { NextRequest } from 'next/server';
import { draftContext } from '@/lib/commercial-documents/cloud-drafts';
import { supplierManagementEnabled } from '@/lib/commercial-supplier-orders/availability';
import {
  parseProductPayload,
  supplierReply,
  supplierUuid,
  validSupplierFileObjectPath,
} from '@/lib/commercial-supplier-orders/server';
import { initialProductChangeNote } from '@/lib/commercial-supplier-orders/validation';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

type Context = { params: { id: string } };
type ProductOptionRow = {
  id: string;
  status: string;
  product_no: string;
  name: string;
  spec_model: string;
  category: string;
};

export async function GET(request: NextRequest, { params }: Context) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  if (!supplierUuid(params.id)) return supplierReply({ ok: false }, 400);
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  const search = (request.nextUrl.searchParams.get('search') ?? '')
    .trim().slice(0, 80).replace(/[%_,().\\]/g, '');
  const status = request.nextUrl.searchParams.get('status') ?? '';
  const products = await ctx.db.rpc('commercial_supplier_order_product_options', {
    p_supplier_id: params.id,
  });
  if (products.error) {
    return supplierReply({ ok: false, message: '供应商产品读取失败' }, 503);
  }
  const normalizedSearch = search.toLocaleLowerCase('zh-CN');
  const rows = (products.data ?? []).filter((row: ProductOptionRow) =>
    (status !== 'active' && status !== 'inactive' || row.status === status)
    && (!normalizedSearch
      || [row.product_no, row.name, row.spec_model, row.category]
        .some(value => String(value ?? '').toLocaleLowerCase('zh-CN')
          .includes(normalizedSearch))));
  const ids = rows.map((row: ProductOptionRow) => row.id);
  const latest = ids.length > 0
    ? await ctx.db.from('commercial_supplier_order_line_snapshots')
      .select('supplier_product_id,unit_price_thousandths,created_at')
      .eq('org_id', ctx.profile.org_id)
      .in('supplier_product_id', ids)
      .order('created_at', { ascending: false })
      .limit(1000)
    : { data: [], error: null };
  if (latest.error) {
    return supplierReply({ ok: false, message: '最近采购价读取失败' }, 503);
  }
  const lastPrices = new Map<string, number>();
  for (const row of latest.data ?? []) {
    if (row.supplier_product_id && !lastPrices.has(row.supplier_product_id)) {
      lastPrices.set(row.supplier_product_id, Number(row.unit_price_thousandths));
    }
  }
  return supplierReply({
    ok: true,
    products: rows.map((row: ProductOptionRow) => ({
      ...row,
      last_purchase_price_thousandths: lastPrices.get(row.id) ?? null,
    })),
  });
}

export async function POST(request: NextRequest, { params }: Context) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  if (!supplierUuid(params.id)) return supplierReply({ ok: false }, 400);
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
  const product = parseProductPayload(payload.product);
  if (!supplierUuid(requestId) || !product
    || payload.changeNote !== undefined && typeof payload.changeNote !== 'string') {
    return supplierReply({ ok: false, message: '产品请求参数无效' }, 400);
  }
  if (product.imagePath
    && !validSupplierFileObjectPath(product.imagePath, ctx.profile.org_id)) {
    return supplierReply({ ok: false, message: '产品图片路径无效' }, 422);
  }
  const result = await ctx.db.rpc('commercial_supplier_save_product', {
    p_product_id: null,
    p_supplier_id: params.id,
    p_expected_version: 0,
    p_request_id: requestId,
    p_product: product,
    p_change_note: initialProductChangeNote(payload.changeNote),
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
          ? '产品已被其他页面更新、编号重复或请求回执冲突'
          : '产品保存失败，数据库事务已回滚',
    }, noteRequired || conflict ? 409 : 503);
  }
  return supplierReply({ ok: true, result: result.data }, 201);
}
