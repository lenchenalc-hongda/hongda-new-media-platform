import type { NextRequest } from 'next/server';
import { draftContext } from '@/lib/commercial-documents/cloud-drafts';
import { supplierManagementEnabled } from '@/lib/commercial-supplier-orders/availability';
import { supplierReply, supplierUuid } from '@/lib/commercial-supplier-orders/server';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function GET(request: NextRequest) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  const customerId = request.nextUrl.searchParams.get('customerId');
  if (customerId) {
    if (!supplierUuid(customerId)) return supplierReply({ ok: false }, 400);
    const customer = await ctx.db.from('cpc_customer_references')
      .select('id,display_name_snapshot,status')
      .eq('id', customerId)
      .eq('org_id', ctx.profile.org_id)
      .maybeSingle();
    if (customer.error || !customer.data) {
      return supplierReply({ ok: false, message: '客户不存在或无权访问' }, 404);
    }
    const projects = await ctx.db.from('cpc_projects')
      .select('id,title,status,archived_at')
      .eq('org_id', ctx.profile.org_id)
      .eq('customer_reference_id', customerId)
      .eq('status', 'active')
      .order('title', { ascending: true })
      .limit(50);
    if (projects.error) {
      return supplierReply({ ok: false, message: '项目读取失败' }, 503);
    }
    return supplierReply({
      ok: true,
      projects: (projects.data ?? [])
        .filter(row => row.archived_at === null)
        .map(row => ({ id: row.id, title: row.title })),
    });
  }
  const term = (request.nextUrl.searchParams.get('q') ?? '')
    .trim().slice(0, 80).replace(/[%_\\]/g, '');
  if (!term) return supplierReply({ ok: true, customers: [] });
  const result = await ctx.db.from('cpc_customer_references')
    .select('id,display_name_snapshot,status')
    .eq('org_id', ctx.profile.org_id)
    .in('status', ['active', 'pending_review'])
    .ilike('display_name_snapshot', '%' + term + '%')
    .order('display_name_snapshot', { ascending: true })
    .limit(25);
  if (result.error) {
    return supplierReply({ ok: false, message: 'CPC 客户池读取失败' }, 503);
  }
  return supplierReply({
    ok: true,
    customers: (result.data ?? []).map(row => ({
      id: row.id,
      name: row.display_name_snapshot,
      status: row.status,
    })),
  });
}
