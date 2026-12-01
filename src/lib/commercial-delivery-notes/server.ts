import 'server-only';

import { NextResponse } from 'next/server';
import { getCurrentUser } from '@/lib/auth/current-user';
import { createClient } from '@/lib/supabase/server';

export const DELIVERY_PRIVATE_HEADERS = {
  'Cache-Control': 'private, no-store, max-age=0',
} as const;

export function deliveryResponse(
  body: Record<string, unknown>,
  status = 200,
): NextResponse {
  return NextResponse.json(body, {
    status,
    headers: DELIVERY_PRIVATE_HEADERS,
  });
}

export async function deliveryContext() {
  const user = await getCurrentUser();
  if (!user || !['admin', 'manager', 'sales'].includes(user.role)) return null;
  const db = await createClient();
  if (!db) return null;
  const profileResult = await db.from('profiles')
    .select('id,org_id,role,is_active')
    .eq('user_id', user.id)
    .maybeSingle();
  const profile = profileResult.data;
  if (profileResult.error || !profile?.is_active || profile.role !== user.role) {
    return null;
  }
  return { user, db, profile };
}

export const DELIVERY_UUID_RE =
  /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
