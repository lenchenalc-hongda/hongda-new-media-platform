import { randomInt } from 'node:crypto';
import { NextRequest, NextResponse } from 'next/server';
import { privateHeaders } from '@/lib/commercial-documents/cloud-drafts';
import { supplierOrdersEnabled } from '@/lib/commercial-supplier-orders/availability';
import { supplierOrderDocumentContext } from '@/lib/commercial-supplier-orders/document-server';
import { UUID_PATTERN } from '@/lib/commercial-supplier-orders/validation';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const reply = (body: Record<string, unknown>, status = 200) =>
  NextResponse.json(body, { status, headers: privateHeaders });

export async function POST(request: NextRequest) {
  if (!supplierOrdersEnabled()) {
    return reply({ ok: false, message: '功能尚未开放' }, 503);
  }
  const ctx = await supplierOrderDocumentContext();
  if (!ctx) return reply({ ok: false, message: '无权生成系统锁密码' }, 403);
  if (!['admin', 'manager', 'sales'].includes(ctx.profile.role)) {
    return reply({ ok: false, message: 'Operator 无权生成机器系统锁密码' }, 403);
  }

  let body: Record<string, unknown>;
  try {
    body = await request.json() as Record<string, unknown>;
  } catch {
    return reply({ ok: false, message: '请求格式无效' }, 400);
  }
  const supplierId = String(body.supplierId ?? '');
  if (!UUID_PATTERN.test(supplierId)) {
    return reply({ ok: false, message: '供应商编号无效' }, 400);
  }

  const supplier = await ctx.db.from('commercial_suppliers')
    .select('id,category,status')
    .eq('id', supplierId)
    .eq('org_id', ctx.profile.org_id)
    .maybeSingle();
  if (supplier.error) {
    return reply({ ok: false, message: '供应商权限校验失败' }, 503);
  }
  if (!supplier.data
    || supplier.data.status !== 'active'
    || supplier.data.category !== '设备供应商') {
    return reply({
      ok: false,
      message: '只有启用的设备供应商可以生成系统锁密码',
    }, 422);
  }

  const password = randomInt(0, 100_000_000)
    .toString()
    .padStart(8, '0');
  return reply({ ok: true, password });
}
