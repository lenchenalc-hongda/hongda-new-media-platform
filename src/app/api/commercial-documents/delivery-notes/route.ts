import type { NextRequest } from 'next/server';
import {
  DELIVERY_UUID_RE,
  deliveryContext,
  deliveryResponse,
} from '@/lib/commercial-delivery-notes/server';
import {
  isDeliveryNoteSnapshot,
  validateDeliveryNote,
} from '@/lib/commercial-delivery-notes/contract';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function GET(request: NextRequest) {
  const ctx = await deliveryContext();
  if (!ctx) return deliveryResponse({ ok: false, message: '请重新登录' }, 403);
  let query = ctx.db.from('commercial_delivery_notes')
    .select('id,owner_profile_id,document_no,status,latest_version,customer_name_snapshot,project_name_snapshot,updated_at')
    .eq('org_id', ctx.profile.org_id)
    .order('issued_at', { ascending: false })
    .limit(100);
  if (!['admin', 'manager'].includes(ctx.profile.role)) {
    query = query.eq('owner_profile_id', ctx.profile.id);
  }
  const notes = await query;
  if (notes.error) {
    return deliveryResponse({ ok: false, message: '已开具送货单读取失败' }, 503);
  }
  return deliveryResponse({
    ok: true,
    notes: (notes.data ?? []).map(row => ({
      id: row.id,
      owner_profile_id: row.owner_profile_id,
      document_no: row.document_no,
      status: row.status,
      latest_version: row.latest_version,
      customer_name: row.customer_name_snapshot,
      project_name: row.project_name_snapshot,
      updated_at: row.updated_at,
    })),
  });
}

export async function POST(request: NextRequest) {
  const ctx = await deliveryContext();
  if (!ctx) return deliveryResponse({ ok: false, message: '无权开具送货单' }, 403);
  let payload: Record<string, unknown>;
  try {
    payload = await request.json() as Record<string, unknown>;
  } catch {
    return deliveryResponse({ ok: false, message: '请求格式无效' }, 400);
  }
  const snapshot = payload.snapshot;
  if (!isDeliveryNoteSnapshot(snapshot)) {
    return deliveryResponse({ ok: false, message: '送货单格式无效' }, 422);
  }
  const requestId = String(payload.requestId ?? '');
  const expectedVersion = Number(payload.expectedVersion ?? 0);
  const draftId = payload.draftId ? String(payload.draftId) : null;
  const noteId = payload.noteId ? String(payload.noteId) : null;
  if (!DELIVERY_UUID_RE.test(requestId)
    || !Number.isSafeInteger(expectedVersion)
    || expectedVersion < 0
    || (draftId !== null && !DELIVERY_UUID_RE.test(draftId))
    || (noteId !== null && !DELIVERY_UUID_RE.test(noteId))) {
    return deliveryResponse({ ok: false, message: '请求回执或版本参数无效' }, 400);
  }
  const errors = validateDeliveryNote(snapshot);
  if (errors.length > 0) {
    return deliveryResponse({
      ok: false,
      message: '正式开具前请修正送货单',
      errors,
    }, 422);
  }
  const result = await ctx.db.rpc('commercial_delivery_issue_note', {
    p_draft_id: draftId,
    p_note_id: noteId,
    p_expected_version: expectedVersion,
    p_request_id: requestId,
    p_snapshot: snapshot,
  });
  if (result.error) {
    const code = result.error.message;
    const documentNoConflict = code.includes('DOCUMENT_NO_CONFLICT')
      || code.includes('commercial_delivery_notes_org_id_document_no_key')
      || (code.toLowerCase().includes('duplicate key')
        && code.toLowerCase().includes('document_no'));
    let errorCode = 'ISSUE_FAILED';
    let message = '正式开具失败，数据库事务已回滚';
    let status = 503;
    if (code.includes('SAVE_DRAFT_BEFORE_ISSUE')) {
      errorCode = 'SAVE_DRAFT_BEFORE_ISSUE';
      message = '请先保存当前草稿修订，再正式开具';
    } else if (documentNoConflict) {
      errorCode = 'DOCUMENT_NO_CONFLICT';
      message = '送货单编号已存在，请更换后重试';
      status = 409;
    } else if (code.includes('VERSION_CONFLICT')) {
      errorCode = 'VERSION_CONFLICT';
      message = '单据已在别处更新，请重新核对';
      status = 409;
    } else if (code.includes('IDEMPOTENCY')) {
      errorCode = 'IDEMPOTENCY_CONFLICT';
      message = '请求回执冲突，请重新核对';
      status = 409;
    }
    return deliveryResponse({
      ok: false,
      code: errorCode,
      message,
    }, status);
  }
  return deliveryResponse({ ok: true, result: result.data }, 201);
}
