import { NextRequest, NextResponse } from 'next/server';
import {
  draftContext,
  privateHeaders,
} from '@/lib/commercial-documents/cloud-drafts';
import { isStatementSnapshot } from '@/lib/commercial-statements/validation';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const reply = (body: Record<string, unknown>, status = 200) =>
  NextResponse.json(body, { status, headers: privateHeaders });

export async function GET(
  _request: NextRequest,
  { params }: { params: { id: string } },
) {
  if (!UUID.test(params.id)) return reply({ ok: false }, 400);
  const ctx = await draftContext();
  if (!ctx) return reply({ ok: false }, 403);
  let query = ctx.db.from('commercial_statement_drafts')
    .select('id,draft:statement_json,revision,updated_at,owner_profile_id,source_statement_id,source_statement_version')
    .eq('id', params.id)
    .eq('org_id', ctx.profile.org_id)
    .eq('status', 'active');
  if (!['admin','manager'].includes(ctx.profile.role)) {
    query = query.eq('owner_profile_id', ctx.profile.id);
  }
  const result = await query.maybeSingle();
  if (result.error) return reply({ ok: false, message: '读取失败' }, 503);
  if (!result.data || !isStatementSnapshot(result.data.draft)) {
    return reply({ ok: false, message: '草稿不存在或无权限' }, 404);
  }
  return reply({
    ok: true,
    ...result.data,
    canEdit: result.data.owner_profile_id === ctx.profile.id,
  });
}

export async function PATCH(
  request: NextRequest,
  { params }: { params: { id: string } },
) {
  if (!UUID.test(params.id)) return reply({ ok: false }, 400);
  const ctx = await draftContext();
  if (!ctx) return reply({ ok: false }, 403);
  let body: Record<string, unknown>;
  try {
    body = await request.json() as Record<string, unknown>;
  } catch {
    return reply({ ok: false }, 400);
  }
  const revision = Number(body.expectedRevision ?? 0);
  const requestId = String(body.requestId ?? '');
  if (!Number.isSafeInteger(revision)
    || revision < 1
    || !UUID.test(requestId)
    || !isStatementSnapshot(body.draft)) {
    return reply({ ok: false, message: '草稿修订或内容无效' }, 422);
  }
  const replay = await ctx.db.from('commercial_statement_drafts')
    .select('id,revision,updated_at,statement_json')
    .eq('id', params.id)
    .eq('org_id', ctx.profile.org_id)
    .eq('last_request_id', requestId)
    .maybeSingle();
  if (replay.error) return reply({ ok: false, message: '保存回执读取失败' }, 503);
  if (replay.data) {
    if (JSON.stringify(replay.data.statement_json) !== JSON.stringify(body.draft)) {
      return reply({ ok: false, code: 'REQUEST_MISMATCH', message: '请求回执与草稿内容不一致' }, 409);
    }
    return reply({
      ok: true,
      id: params.id,
      revision: replay.data.revision,
      updatedAt: replay.data.updated_at,
      status: 'REPLAYED',
    });
  }
  const result = await ctx.db.from('commercial_statement_drafts').update({
    statement_json: body.draft,
    document_no: body.draft.documentNo.trim(),
    customer_name: body.draft.customer.trim(),
    statement_month: body.draft.month,
    revision: revision + 1,
    updated_by_profile_id: ctx.profile.id,
    updated_at: new Date().toISOString(),
    last_request_id: requestId,
  })
    .eq('id', params.id)
    .eq('org_id', ctx.profile.org_id)
    .eq('owner_profile_id', ctx.profile.id)
    .eq('revision', revision)
    .eq('status', 'active')
    .select('revision,updated_at')
    .maybeSingle();
  if (result.error) return reply({ ok: false, message: '保存失败，请保留当前内容' }, 503);
  if (!result.data) {
    return reply({
      ok: false,
      code: 'VERSION_CONFLICT',
      message: '草稿已在其他窗口更新，请重新打开核对',
    }, 409);
  }
  return reply({
    ok: true,
    id: params.id,
    revision: result.data.revision,
    updatedAt: result.data.updated_at,
    status: 'SAVED',
  });
}

export async function DELETE(
  request: NextRequest,
  { params }: { params: { id: string } },
) {
  if (!UUID.test(params.id)) return reply({ ok: false }, 400);
  const ctx = await draftContext();
  if (!ctx) return reply({ ok: false }, 403);
  let body: Record<string, unknown>;
  try {
    body = await request.json() as Record<string, unknown>;
  } catch {
    return reply({ ok: false }, 400);
  }
  const revision = Number(body.revision ?? 0);
  if (!Number.isSafeInteger(revision) || revision < 1) {
    return reply({ ok: false }, 400);
  }
  const result = await ctx.db.from('commercial_statement_drafts').update({
    status: 'deleted',
    revision: revision + 1,
    updated_at: new Date().toISOString(),
    updated_by_profile_id: ctx.profile.id,
  })
    .eq('id', params.id)
    .eq('org_id', ctx.profile.org_id)
    .eq('owner_profile_id', ctx.profile.id)
    .eq('revision', revision)
    .eq('status', 'active')
    .select('id')
    .maybeSingle();
  if (result.error) return reply({ ok: false, message: '删除失败' }, 503);
  if (!result.data) return reply({ ok: false, code: 'VERSION_CONFLICT' }, 409);
  return reply({ ok: true });
}
