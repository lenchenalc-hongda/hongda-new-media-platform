import type { NextRequest } from 'next/server';
import {
  DELIVERY_UUID_RE,
  deliveryContext,
  deliveryResponse,
} from '@/lib/commercial-delivery-notes/server';

export const dynamic = 'force-dynamic';

export async function GET(request: NextRequest) {
  const ctx = await deliveryContext();
  if (!ctx) return deliveryResponse({ ok: false, message: '无权读取客户池' }, 403);
  const customerId = request.nextUrl.searchParams.get('customerId');
  if (customerId) {
    if (!DELIVERY_UUID_RE.test(customerId)) {
      return deliveryResponse({ ok: false, message: '客户引用无效' }, 400);
    }
    const customer = await ctx.db.from('cpc_customer_references')
      .select('id,display_name_snapshot,status')
      .eq('id', customerId)
      .eq('org_id', ctx.profile.org_id)
      .maybeSingle();
    if (customer.error
      || !customer.data
      || !['active', 'pending_review'].includes(customer.data.status)) {
      return deliveryResponse({ ok: false, message: '客户不存在或当前账号无权访问' }, 404);
    }
    const projects = await ctx.db.from('cpc_projects')
      .select('id,title,status,archived_at')
      .eq('org_id', ctx.profile.org_id)
      .eq('customer_reference_id', customerId)
      .eq('status', 'active')
      .order('title', { ascending: true })
      .limit(50);
    if (projects.error) {
      return deliveryResponse({ ok: false, message: '项目读取失败' }, 503);
    }
    return deliveryResponse({
      ok: true,
      projects: (projects.data ?? [])
        .filter(row => row.archived_at === null)
        .map(row => ({ id: row.id, title: row.title })),
    });
  }

  const raw = request.nextUrl.searchParams.get('q') ?? '';
  const term = raw.trim().slice(0, 80).replace(/[%_\\]/g, '');
  if (!term) return deliveryResponse({ ok: true, customers: [] });
  const result = await ctx.db.from('cpc_customer_references')
    .select('id,display_name_snapshot,status')
    .eq('org_id', ctx.profile.org_id)
    .in('status', ['active', 'pending_review'])
    .ilike('display_name_snapshot', '%' + term + '%')
    .order('display_name_snapshot', { ascending: true })
    .limit(25);
  if (result.error) {
    return deliveryResponse({ ok: false, message: '客户池暂不可用' }, 503);
  }
  return deliveryResponse({
    ok: true,
    customers: (result.data ?? []).map(row => ({
      id: row.id,
      name: row.display_name_snapshot,
      status: row.status,
    })),
  });
}
