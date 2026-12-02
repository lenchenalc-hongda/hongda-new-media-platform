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

export async function GET(request: NextRequest, { params }: Context) {
  if (!DELIVERY_UUID_RE.test(params.id)) {
    return deliveryResponse({ ok: false }, 400);
  }
  const ctx = await deliveryContext();
  if (!ctx) return deliveryResponse({ ok: false }, 403);
  let noteQuery = ctx.db.from('commercial_delivery_notes')
    .select('id,owner_profile_id,document_no,status,latest_version,issued_at,updated_at')
    .eq('id', params.id)
    .eq('org_id', ctx.profile.org_id)
    .in('status', ['ISSUED', 'RECEIPT_RECORDED', 'VOID']);
  if (!['admin', 'manager'].includes(ctx.profile.role)) {
    noteQuery = noteQuery.eq('owner_profile_id', ctx.profile.id);
  }
  const note = await noteQuery.maybeSingle();
  if (note.error || !note.data) {
    return deliveryResponse({ ok: false, message: '找不到送货单或无权限' }, 404);
  }
  const versions = await ctx.db.from('commercial_delivery_note_versions')
    .select('id,version,snapshot,issued_at,issued_by_profile_id')
    .eq('note_id', params.id)
    .eq('org_id', ctx.profile.org_id)
    .order('version', { ascending: false });
  if (versions.error) {
    return deliveryResponse({ ok: false, message: '历史版本读取失败' }, 503);
  }
  const requested = Number(
    request.nextUrl.searchParams.get('version') ?? note.data.latest_version,
  );
  const selected = (versions.data ?? []).find(row => row.version === requested);
  if (!selected || !isDeliveryNoteSnapshot(selected.snapshot)) {
    return deliveryResponse({ ok: false, message: '找不到指定历史版本' }, 404);
  }
  return deliveryResponse({
    ok: true,
    note: note.data,
    selected,
    versions: (versions.data ?? []).map(row => ({
      id: row.id,
      version: row.version,
      issued_at: row.issued_at,
      issued_by_profile_id: row.issued_by_profile_id,
    })),
    canEdit: note.data.owner_profile_id === ctx.profile.id
      || ['admin', 'manager'].includes(ctx.profile.role),
    canReturnOrDelete: note.data.status === 'ISSUED'
      && (
        note.data.owner_profile_id === ctx.profile.id
        || ['admin', 'manager'].includes(ctx.profile.role)
      ),
  });
}

export async function POST(request: NextRequest, { params }: Context) {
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
  const action = String(payload.action ?? '');
  const expectedVersion = Number(payload.expectedVersion ?? 0);
  const requestId = String(payload.requestId ?? '');
  if (!DELIVERY_UUID_RE.test(requestId)
    || !Number.isSafeInteger(expectedVersion)
    || expectedVersion < 1) {
    return deliveryResponse({ ok: false, message: '请求回执或版本参数无效' }, 400);
  }
  if (action === 'RETURN_TO_DRAFT') {
    const result = await ctx.db.rpc('commercial_delivery_return_note_to_draft', {
      p_note_id: params.id,
      p_expected_version: expectedVersion,
      p_request_id: requestId,
    });
    if (result.error) {
      const message = result.error.message;
      const conflict = message.includes('VERSION_CONFLICT')
        || message.includes('IDEMPOTENCY');
      const locked = message.includes('RECEIPTED_NOTE_LOCKED')
        || message.includes('NOTE_NOT_RETURNABLE')
        || message.includes('NOTE_FORBIDDEN');
      return deliveryResponse({
        ok: false,
        code: locked
          ? 'RETURN_LOCKED'
          : conflict
            ? 'VERSION_CONFLICT'
            : 'RETURN_FAILED',
        message: message.includes('RECEIPTED_NOTE_LOCKED')
          ? '已登记签收的送货单不能退回草稿箱'
          : locked
            ? '当前送货单状态或权限不允许退回草稿箱'
            : conflict
              ? '送货单已变化或请求回执冲突，请重新核对'
              : '退回草稿箱失败，数据库事务已回滚',
      }, locked ? 403 : conflict ? 409 : 503);
    }
    return deliveryResponse({ ok: true, result: result.data });
  }
  if (action === 'VOID') {
    const result = await ctx.db.rpc('commercial_delivery_void_note', {
      p_note_id: params.id,
      p_expected_version: expectedVersion,
      p_request_id: requestId,
      p_reason: String(payload.reason ?? ''),
    });
    if (result.error) {
      const conflict = result.error.message.includes('VERSION_CONFLICT')
        || result.error.message.includes('IDEMPOTENCY');
      const locked = result.error.message.includes(
        'RETURNED_DELIVERY_NOTE_REQUIRES_REISSUE',
      ) || result.error.message.includes('DELETED_DELIVERY_NOTE_IMMUTABLE');
      return deliveryResponse({
        ok: false,
        message: locked
          ? '该送货单当前状态不允许作废'
          : conflict ? '送货单已变化或请求回执冲突，请重新核对' : '作废失败',
      }, locked ? 403 : conflict ? 409 : 503);
    }
    return deliveryResponse({ ok: true, result: result.data });
  }
  if (action === 'RECEIPT') {
    const result = await ctx.db.rpc('commercial_delivery_record_receipt', {
      p_note_id: params.id,
      p_expected_version: expectedVersion,
      p_request_id: requestId,
      p_received_by_name: String(payload.receivedByName ?? ''),
      p_received_at: String(payload.receivedAt ?? ''),
      p_received_quantity: String(payload.receivedQuantity ?? ''),
      p_difference_note: String(payload.differenceNote ?? ''),
      p_evidence_path: payload.evidencePath ?? null,
      p_evidence_source: String(payload.evidenceSource ?? ''),
    });
    if (result.error) {
      const conflict = result.error.message.includes('VERSION_CONFLICT')
        || result.error.message.includes('IDEMPOTENCY');
      const locked = result.error.message.includes('NOTE_FORBIDDEN')
        || result.error.message.includes('RECEIPTED_NOTE_REQUIRES_MANAGER');
      return deliveryResponse({
        ok: false,
        message: locked
          ? '当前送货单状态或权限不允许登记签收'
          : conflict ? '送货单已变化或请求回执冲突，请重新核对' : '签收登记失败',
      }, locked ? 403 : conflict ? 409 : 503);
    }
    return deliveryResponse({ ok: true, result: result.data });
  }
  return deliveryResponse({ ok: false, message: '不支持的操作' }, 400);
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
  const expectedVersion = Number(payload.expectedVersion ?? 0);
  const requestId = String(payload.requestId ?? '');
  if (!DELIVERY_UUID_RE.test(requestId)
    || !Number.isSafeInteger(expectedVersion)
    || expectedVersion < 1) {
    return deliveryResponse({ ok: false, message: '请求回执或版本参数无效' }, 400);
  }
  const result = await ctx.db.rpc('commercial_delivery_delete_note', {
    p_note_id: params.id,
    p_expected_version: expectedVersion,
    p_request_id: requestId,
  });
  if (result.error) {
    const message = result.error.message;
    const conflict = message.includes('VERSION_CONFLICT')
      || message.includes('IDEMPOTENCY');
    const locked = message.includes('RECEIPTED_NOTE_LOCKED')
      || message.includes('NOTE_NOT_DELETABLE')
      || message.includes('NOTE_FORBIDDEN');
    return deliveryResponse({
      ok: false,
      code: locked
        ? 'DELETE_LOCKED'
        : conflict
          ? 'VERSION_CONFLICT'
          : 'DELETE_FAILED',
      message: message.includes('RECEIPTED_NOTE_LOCKED')
        ? '已登记签收的送货单不能删除'
        : locked
          ? '当前送货单状态或权限不允许删除'
          : conflict
            ? '送货单已变化或请求回执冲突，请重新核对'
            : '删除失败，原送货单与审计记录保持不变',
    }, locked ? 403 : conflict ? 409 : 503);
  }
  return deliveryResponse({ ok: true, result: result.data });
}
