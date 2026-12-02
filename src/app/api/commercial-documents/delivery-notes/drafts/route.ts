import type { NextRequest } from 'next/server';
import {
  DELIVERY_UUID_RE,
  deliveryContext,
  deliveryResponse,
} from '@/lib/commercial-delivery-notes/server';
import {
  isDeliveryNoteSnapshot,
} from '@/lib/commercial-delivery-notes/contract';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function GET(request: NextRequest) {
  const ctx = await deliveryContext();
  if (!ctx) return deliveryResponse({ ok: false, message: '请重新登录' }, 403);
  const search = (request.nextUrl.searchParams.get('search') ?? '')
    .trim().slice(0, 80).replace(/[%_,().\\]/g, '');
  let query = ctx.db.from('commercial_delivery_drafts')
    .select('id,owner_profile_id,revision,language,customer_name_snapshot,project_name_snapshot,source_note_id,source_note_version,updated_at')
    .eq('org_id', ctx.profile.org_id)
    .eq('status', 'active')
    .order('updated_at', { ascending: false })
    .limit(80);
  if (!['admin', 'manager'].includes(ctx.profile.role)) {
    query = query.eq('owner_profile_id', ctx.profile.id);
  }
  if (search) {
    query = query.or(
      'customer_name_snapshot.ilike.%' + search
      + '%,project_name_snapshot.ilike.%' + search + '%',
    );
  }
  const result = await query;
  if (result.error) {
    return deliveryResponse({ ok: false, message: '草稿箱读取失败' }, 503);
  }
  return deliveryResponse({
    ok: true,
    drafts: (result.data ?? []).map(row => ({
      id: row.id,
      owner_profile_id: row.owner_profile_id,
      revision: row.revision,
      language: row.language,
      customer_name: row.customer_name_snapshot,
      project_name: row.project_name_snapshot,
      source_note_id: row.source_note_id,
      source_note_version: row.source_note_version,
      updated_at: row.updated_at,
    })),
  });
}

export async function POST(request: NextRequest) {
  const ctx = await deliveryContext();
  if (!ctx) return deliveryResponse({ ok: false, message: '无权创建送货单草稿' }, 403);
  let payload: Record<string, unknown>;
  try {
    payload = await request.json() as Record<string, unknown>;
  } catch {
    return deliveryResponse({ ok: false, message: '请求格式无效' }, 400);
  }
  const requestId = String(payload.requestId ?? '');
  if (!DELIVERY_UUID_RE.test(requestId)) {
    return deliveryResponse({ ok: false, message: '请求回执无效' }, 400);
  }
  const snapshot = payload.snapshot;
  if (!isDeliveryNoteSnapshot(snapshot)) {
    return deliveryResponse({ ok: false, message: '送货单数据格式无效' }, 422);
  }
  const result = await ctx.db.rpc('commercial_delivery_save_draft', {
    p_draft_id: null,
    p_expected_revision: 0,
    p_request_id: requestId,
    p_snapshot: snapshot,
  });
  if (result.error) {
    return deliveryResponse({
      ok: false,
      code: result.error.message.includes('IDEMPOTENCY')
        ? 'IDEMPOTENCY_CONFLICT'
        : 'SAVE_FAILED',
      message: '草稿保存失败，请保留当前编辑内容',
    }, result.error.message.includes('IDEMPOTENCY') ? 409 : 503);
  }
  const row = result.data as Record<string, unknown> | null;
  return deliveryResponse({
    ok: true,
    draftId: row?.draftId,
    revision: row?.revision,
    status: row?.status,
  }, 201);
}
