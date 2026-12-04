import { NextRequest, NextResponse } from 'next/server';
import { privateHeaders } from '@/lib/commercial-documents/cloud-drafts';
import { UUID_PATTERN, validateSupplierOrder } from '@/lib/commercial-supplier-orders/validation';
import { supplierOrdersEnabled } from '@/lib/commercial-supplier-orders/availability';
import {
  supplierOrderDocumentContext,
  validateSystemLockSupplier,
} from '@/lib/commercial-supplier-orders/document-server';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const reply = (body: Record<string, unknown>, status = 200) =>
  NextResponse.json(body, { status, headers: privateHeaders });

export async function GET() {
  if (!supplierOrdersEnabled()) return reply({ok:false,message:'功能尚未开放'},503);
  const ctx = await supplierOrderDocumentContext();
  if (!ctx) return reply({ ok: false, message: '未授权' }, 403);

  let query = ctx.db.from('commercial_supplier_orders')
    .select('id,order_no,latest_version,created_at,owner_profile_id,supplier_id,supplier_mode,status')
    .eq('org_id', ctx.profile.org_id).eq('status','ISSUED')
    .order('created_at', { ascending: false })
    .limit(80);
  if (!['admin', 'manager'].includes(ctx.profile.role)) {
    query = query.eq('owner_profile_id', ctx.profile.id);
  }
  const { data, error } = await query;
  if (error) return reply({ ok: false, message: '查询正式布产单失败' }, 503);
  return reply({ ok: true, orders: data ?? [] });
}

export async function POST(request: NextRequest) {
  if (!supplierOrdersEnabled()) return reply({ok:false,message:'功能尚未开放'},503);
  const ctx = await supplierOrderDocumentContext();
  if (!ctx) return reply({ ok: false, message: '无权保存' }, 403);
  let payload: unknown;
  try { payload = await request.json(); } catch {
    return reply({ ok: false, message: '请求格式错误' }, 400);
  }
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
    return reply({ ok: false, message: '请求格式错误' }, 400);
  }
  const body = payload as Record<string, unknown>;
  const requestId = body.requestId;
  const orderId = body.orderId ?? null;
  const draftId = body.draftId ?? null;
  const expectedVersion = body.expectedVersion;
  if (typeof requestId !== 'string' || !UUID_PATTERN.test(requestId) ||
      (orderId !== null && (typeof orderId !== 'string' || !UUID_PATTERN.test(orderId))) ||
      (draftId !== null && (typeof draftId !== 'string' || !UUID_PATTERN.test(draftId))) ||
      typeof expectedVersion !== 'number' || !Number.isSafeInteger(expectedVersion) || expectedVersion < 0) {
    return reply({ ok: false, message: '版本或幂等请求编号错误' }, 400);
  }

  const checked = validateSupplierOrder(body.snapshot);
  if (!checked.ok) return reply({ ok: false, message: checked.message }, 422);
  const lockSupplier = await validateSystemLockSupplier(
    ctx.db,
    ctx.profile.org_id,
    checked.snapshot,
    ctx.profile.role,
  );
  if (!lockSupplier.ok) {
    return reply({ ok: false, message: lockSupplier.message }, lockSupplier.status);
  }

  const { data, error } = await ctx.db.rpc('commercial_supplier_order_issue', {
    p_request_id: requestId,
    p_order_id: orderId,
    p_expected_version: expectedVersion,
    p_draft_id: draftId,
    p_snapshot: checked.snapshot,
    p_total_thousandths: checked.amountThousandths,
  });
  if (error) {
    const code = error.message.includes('VERSION_CONFLICT') ? 'VERSION_CONFLICT'
      : error.message.includes('REQUEST_MISMATCH') ? 'REQUEST_MISMATCH'
      : error.message.includes('AMOUNT_MISMATCH') ? 'AMOUNT_MISMATCH'
      : error.message.includes('FIXED_PRICE_MISMATCH') ? 'FIXED_PRICE_MISMATCH'
      : error.message.includes('SUPPLIER_REFERENCE_INVALID') ? 'SUPPLIER_REFERENCE_INVALID'
      : error.message.includes('SUPPLIER_PRODUCT_INVALID') ? 'SUPPLIER_PRODUCT_INVALID'
      : error.message.includes('SUPPLIER_PRICE_TYPE_MISMATCH') ? 'PRICE_TYPE_MISMATCH'
      : error.message.includes('SUPPLIER_FILE_REFERENCE_INVALID') ? 'FILE_REFERENCE_INVALID'
      : error.message.includes('ORDER_NOT_RETURNED') ? 'ORDER_NOT_RETURNED'
      : error.message.includes('DRAFT_REQUIRED') ? 'DRAFT_REQUIRED'
      : error.message.includes('NOT_AUTHORIZED') ? 'NOT_AUTHORIZED'
      : error.message.includes('DRAFT_UNAVAILABLE') ? 'DRAFT_UNAVAILABLE'
      : 'SAVE_FAILED';
    const status = code === 'VERSION_CONFLICT' || code === 'REQUEST_MISMATCH' ? 409
      : ['SUPPLIER_REFERENCE_INVALID','SUPPLIER_PRODUCT_INVALID','FILE_REFERENCE_INVALID','NOT_AUTHORIZED','DRAFT_UNAVAILABLE','ORDER_NOT_RETURNED','DRAFT_REQUIRED'].includes(code) ? 403
      : ['AMOUNT_MISMATCH','FIXED_PRICE_MISMATCH','PRICE_TYPE_MISMATCH'].includes(code) ? 422 : 503;
    return reply({
      ok: false,
      code,
      message: code === 'VERSION_CONFLICT' ? '订单已有更新版本，请重新打开后核对'
        : code === 'REQUEST_MISMATCH' ? '本次请求号对应另一份内容，请重新保存'
        : code === 'ORDER_NOT_RETURNED' ? '已开具布产单必须先退回草稿箱才能生成下一版本'
        : code === 'DRAFT_REQUIRED' ? '重新开具必须引用原单退回草稿'
        : code === 'DRAFT_UNAVAILABLE' ? '来源草稿已失效或不属于当前账号'
        : code === 'AMOUNT_MISMATCH' ? '订单金额与明细不一致'
        : code === 'FIXED_PRICE_MISMATCH' ? '固定产品价格已变化，请重新选择产品价格'
        : code === 'PRICE_TYPE_MISMATCH' ? '产品价格类型已变化，请重新选择'
        : code === 'SUPPLIER_REFERENCE_INVALID' ? '供应商已停用、删除或与公司名称不一致'
        : code === 'SUPPLIER_PRODUCT_INVALID' ? '供应商产品已停用或不属于当前供应商'
        : code === 'FILE_REFERENCE_INVALID' ? '产品图片或技术附件引用无效'
        : '正式布产单保存失败，原始内容未覆盖',
    }, status);
  }
  const row = Array.isArray(data) ? data[0] : null;
  if (!row) return reply({ ok: false, message: '归档响应异常' }, 503);
  const confirmedVersion = await ctx.db.from('commercial_supplier_order_versions')
    .select('snapshot,total_thousandths')
    .eq('org_id', ctx.profile.org_id)
    .eq('order_id', row.order_id)
    .eq('version', row.version)
    .maybeSingle();
  if (confirmedVersion.error || !confirmedVersion.data) {
    return reply({
      ok: false,
      code: 'CONFIRMATION_UNAVAILABLE',
      message: '正式单据已保存，但确认快照读取失败；请重试，系统不会重复开具',
    }, 503);
  }
  return reply({
    ok: true,
    orderId: row.order_id,
    version: row.version,
    orderNo: row.order_no,
    savedAt: row.saved_at,
    snapshot: confirmedVersion.data.snapshot,
    totalThousandths: Number(confirmedVersion.data.total_thousandths),
  }, 201);
}
