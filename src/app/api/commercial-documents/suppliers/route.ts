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

export async function GET(request: NextRequest) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);

  const search = (request.nextUrl.searchParams.get('search') ?? '')
    .trim().slice(0, 80).replace(/[%_,().\\]/g, '');
  const category = (request.nextUrl.searchParams.get('category') ?? '')
    .trim().slice(0, 100);
  const status = request.nextUrl.searchParams.get('status') ?? '';
  let query = ctx.db.from('commercial_suppliers')
    .select('id,supplier_no,company_name,category,contact_name,phone,address,default_payment_terms,default_delivery_terms,notes,status,version,updated_at')
    .eq('org_id', ctx.profile.org_id)
    .order('updated_at', { ascending: false })
    .limit(200);
  if (search) query = query.ilike('company_name', '%' + search + '%');
  if (category) query = query.eq('category', category);
  if (status === 'active' || status === 'inactive') query = query.eq('status', status);

  const result = await query;
  if (result.error) {
    return supplierReply({ ok: false, message: '供应商列表读取失败' }, 503);
  }
  return supplierReply({ ok: true, suppliers: result.data ?? [] });
}

export async function POST(request: NextRequest) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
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
  const supplier = parseSupplierPayload(payload.supplier);
  if (!supplierUuid(requestId) || !supplier) {
    return supplierReply({ ok: false, message: '供应商请求参数无效' }, 400);
  }
  const result = await ctx.db.rpc('commercial_supplier_save_supplier', {
    p_supplier_id: null,
    p_expected_version: 0,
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
        ? '供应商名称已存在或请求回执冲突'
        : '供应商创建失败，数据库事务已回滚',
    }, conflict ? 409 : 503);
  }
  return supplierReply({ ok: true, result: result.data }, 201);
}
