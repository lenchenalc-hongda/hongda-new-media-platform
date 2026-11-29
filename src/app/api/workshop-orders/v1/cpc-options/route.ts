import { NextRequest, NextResponse } from 'next/server';
import { getCurrentUser } from '@/lib/auth/current-user';
import { createClient } from '@/lib/supabase/server';
import { sanitizeWosCpcSearchQuery } from '@/lib/workshop-orders/production-cpc-options';
import { WOS_V1_APP_OFFICE_ROLES } from '@/lib/workshop-orders/production-app-contract';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function respond(
  status: number,
  ok: boolean,
  code: string,
  data: unknown = null,
  message?: string,
) {
  return NextResponse.json(
    { ok, code, data, ...(message ? { message } : {}) },
    {
      status,
      headers: { 'Cache-Control': 'private, no-store, max-age=0' },
    },
  );
}

export async function GET(request: NextRequest): Promise<NextResponse> {
  const user = await getCurrentUser();
  if (!user) {
    return respond(401, false, 'UNAUTHENTICATED', null, '请先登录');
  }

  const db = await createClient();
  if (!db) {
    return respond(503, false, 'WOS_CPC_OPTIONS_UNAVAILABLE');
  }

  const profileResult = await db.from('profiles')
    .select('id,user_id,org_id,role,is_active')
    .eq('user_id', user.id)
    .maybeSingle();
  const profile = profileResult.data;
  if (profileResult.error
    || !profile
    || profile.is_active !== true
    || typeof profile.org_id !== 'string'
    || !(WOS_V1_APP_OFFICE_ROLES as readonly string[]).includes(String(profile.role))) {
    return respond(403, false, 'WOS_CPC_OPTIONS_FORBIDDEN');
  }
  const organizationId = profile.org_id;

  const q = request.nextUrl.searchParams.get('q');
  const customerId = request.nextUrl.searchParams.get('customerId');
  if ((q && customerId) || (!q && !customerId)) {
    return respond(400, false, 'WOS_CPC_OPTIONS_QUERY_INVALID');
  }

  if (q !== null) {
    const query = sanitizeWosCpcSearchQuery(q);
    if (!query) return respond(200, true, 'OK', []);
    const result = await db.from('cpc_customer_references')
      .select('id,display_name_snapshot,status')
      .eq('org_id', organizationId)
      .in('status', ['active', 'pending_review'])
      .ilike('display_name_snapshot', '%' + query + '%')
      .order('display_name_snapshot', { ascending: true })
      .order('id', { ascending: true })
      .limit(25);
    if (result.error) {
      return respond(503, false, 'WOS_CPC_CUSTOMER_SEARCH_UNAVAILABLE');
    }
    return respond(
      200,
      true,
      'OK',
      (result.data ?? [])
        .filter(row =>
          typeof row.id === 'string'
          && typeof row.display_name_snapshot === 'string'
          && (row.status === 'active' || row.status === 'pending_review'))
        .map(row => ({
          id: row.id,
          name: row.display_name_snapshot,
          status: row.status,
        })),
    );
  }

  if (!customerId || !uuidPattern.test(customerId)) {
    return respond(400, false, 'WOS_CPC_CUSTOMER_ID_INVALID');
  }
  const customer = await db.from('cpc_customer_references')
    .select('id,display_name_snapshot,status')
    .eq('org_id', organizationId)
    .eq('id', customerId)
    .in('status', ['active', 'pending_review'])
    .maybeSingle();
  if (customer.error || !customer.data) {
    return respond(403, false, 'WOS_CPC_CUSTOMER_NOT_FOUND');
  }

  const projects = await db.from('cpc_projects')
    .select('id,customer_reference_id,title,owner_profile_id,status,archived_at')
    .eq('org_id', organizationId)
    .eq('customer_reference_id', customerId)
    .eq('status', 'active')
    .is('archived_at', null)
    .order('title', { ascending: true })
    .order('id', { ascending: true })
    .limit(100);
  if (projects.error) {
    return respond(503, false, 'WOS_CPC_PROJECT_LIST_UNAVAILABLE');
  }
  const ownerIds = Array.from(new Set(
    (projects.data ?? [])
      .map(row => row.owner_profile_id)
      .filter((value): value is string => typeof value === 'string'),
  ));
  let validOwnerIds = new Set<string>();
  if (ownerIds.length > 0) {
    const owners = await db.from('profiles')
      .select('id')
      .eq('org_id', organizationId)
      .eq('is_active', true)
      .in('role', ['admin', 'manager', 'sales'])
      .in('id', ownerIds);
    if (owners.error) {
      return respond(503, false, 'WOS_CPC_PROJECT_OWNER_UNAVAILABLE');
    }
    validOwnerIds = new Set(
      (owners.data ?? [])
        .map(row => row.id)
        .filter((value): value is string => typeof value === 'string'),
    );
  }
  return respond(
    200,
    true,
    'OK',
    (projects.data ?? [])
      .filter(row =>
        typeof row.id === 'string'
        && typeof row.customer_reference_id === 'string'
        && typeof row.title === 'string'
        && typeof row.owner_profile_id === 'string'
        && validOwnerIds.has(row.owner_profile_id))
      .map(row => ({
        id: row.id,
        customerId: row.customer_reference_id,
        name: row.title,
        ownerProfileId: row.owner_profile_id,
      })),
  );
}
