import type { NextRequest } from 'next/server';
import {
  DELIVERY_UUID_RE,
  deliveryContext,
  deliveryResponse,
} from '@/lib/commercial-delivery-notes/server';
import { isDeliveryNoteSnapshot } from '@/lib/commercial-delivery-notes/contract';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

type Context = { params: { id: string } };

export async function GET(_request: NextRequest, { params }: Context) {
  if (!DELIVERY_UUID_RE.test(params.id)) {
    return deliveryResponse({ ok: false }, 400);
  }
  const ctx = await deliveryContext();
  if (!ctx) return deliveryResponse({ ok: false }, 403);
  let query = ctx.db.from('commercial_delivery_drafts')
    .select('id,owner_profile_id,revision,draft_json,source_note_id,source_note_version,updated_at')
    .eq('id', params.id)
    .eq('org_id', ctx.profile.org_id)
    .eq('status', 'active');
  if (!['admin', 'manager'].includes(ctx.profile.role)) {
    query = query.eq('owner_profile_id', ctx.profile.id);
  }
  const draft = await query.maybeSingle();
  if (draft.error) return deliveryResponse({ ok: false, message: '草稿读取失败' }, 503);
  if (!draft.data || !isDeliveryNoteSnapshot(draft.data.draft_json)) {
    return deliveryResponse({ ok: false, message: '草稿不存在或没有权限' }, 404);
  }
  const revisions = await ctx.db.from('commercial_delivery_draft_revisions')
    .select('revision,editor_profile_id,created_at')
    .eq('draft_id', params.id)
    .eq('org_id', ctx.profile.org_id)
    .order('revision', { ascending: false })
    .limit(30);
  return deliveryResponse({
    ok: true,
    draft: draft.data.draft_json,
    id: draft.data.id,
    revision: draft.data.revision,
    sourceNoteId: draft.data.source_note_id,
    sourceNoteVersion: draft.data.source_note_version,
    updatedAt: draft.data.updated_at,
    canEdit: draft.data.owner_profile_id === ctx.profile.id,
    revisions: revisions.data ?? [],
  });
}

export async function PATCH(request: NextRequest, { params }: Context) {
  if (!DELIVERY_UUID_RE.test(params.id)) {
    return deliveryResponse({ ok: false }, 400);
  }
  const ctx = await deliveryContext();
  if (!ctx) return deliveryResponse({ ok: false }, 403);
  let payload: Record<string, unknown>;
  try {
    payload = await request.json() as Record<string, unknown>;
  } catch {
    return deliveryResponse({ ok: false }, 400);
  }
  const snapshot = payload.snapshot;
  if (!isDeliveryNoteSnapshot(snapshot)) {
    return deliveryResponse({ ok: false, message: '草稿格式无效' }, 422);
  }
  const revision = Number(payload.revision);
  const requestId = String(payload.requestId ?? '');
  if (!DELIVERY_UUID_RE.test(requestId)
    || !Number.isSafeInteger(revision)
    || revision < 1) {
    return deliveryResponse({ ok: false, message: '请求回执或修订版本无效' }, 400);
  }
  const result = await ctx.db.rpc('commercial_delivery_save_draft', {
    p_draft_id: params.id,
    p_expected_revision: revision,
    p_request_id: requestId,
    p_snapshot: snapshot,
  });
  if (result.error) {
    const conflict = result.error.message.includes('VERSION_CONFLICT')
      || result.error.message.includes('IDEMPOTENCY');
    return deliveryResponse({
      ok: false,
      code: conflict ? 'REVISION_CONFLICT' : 'SAVE_FAILED',
      message: conflict
        ? '草稿已在别处更新，请重新打开核对后继续'
        : '草稿保存失败，请保留当前内容',
    }, conflict ? 409 : 503);
  }
  return deliveryResponse({ ok: true, result: result.data });
}

export async function DELETE(request: NextRequest, { params }: Context) {
  if (!DELIVERY_UUID_RE.test(params.id)) {
    return deliveryResponse({ ok: false }, 400);
  }
  const ctx = await deliveryContext();
  if (!ctx) return deliveryResponse({ ok: false }, 403);
  let payload: Record<string, unknown>;
  try {
    payload = await request.json() as Record<string, unknown>;
  } catch {
    return deliveryResponse({ ok: false }, 400);
  }
  const revision = Number(payload.revision);
  if (!Number.isSafeInteger(revision) || revision < 1) {
    return deliveryResponse({ ok: false, message: '修订版本无效' }, 400);
  }
  const result = await ctx.db.rpc('commercial_delivery_delete_draft', {
    p_draft_id: params.id,
    p_expected_revision: revision,
  });
  if (result.error) {
    const returnedDraft = result.error.message.includes(
      'RETURNED_DRAFT_DELETE_FORBIDDEN',
    );
    return deliveryResponse({
      ok: false,
      message: returnedDraft
        ? '退回草稿关联原正式送货单，不能直接移入回收'
        : result.error.message.includes('VERSION_CONFLICT')
        ? '草稿已改变，不能直接删除'
        : '删除失败',
    }, returnedDraft
      ? 403
      : result.error.message.includes('VERSION_CONFLICT') ? 409 : 503);
  }
  return deliveryResponse({ ok: true });
}
