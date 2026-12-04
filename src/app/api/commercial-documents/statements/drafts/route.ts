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

export async function GET(request: NextRequest) {
  const ctx = await draftContext();
  if (!ctx) return reply({ ok: false, message: '请重新登录' }, 403);
  const search = (request.nextUrl.searchParams.get('search') ?? '')
    .trim().slice(0, 80).replace(/[%_,().\\]/g, '');
  let query = ctx.db.from('commercial_statement_drafts')
    .select('id,owner_profile_id,document_no,customer_name,statement_month,revision,updated_at,source_statement_id,source_statement_version')
    .eq('org_id', ctx.profile.org_id)
    .eq('status', 'active')
    .order('updated_at', { ascending: false })
    .limit(100);
  if (!['admin','manager'].includes(ctx.profile.role)) {
    query = query.eq('owner_profile_id', ctx.profile.id);
  }
  if (search) {
    query = query.or(
      'document_no.ilike.%' + search + '%,customer_name.ilike.%' + search + '%',
    );
  }
  const result = await query;
  if (result.error) return reply({ ok: false, message: '对账单草稿读取失败' }, 503);
  return reply({ ok: true, drafts: result.data ?? [] });
}

export async function POST(request: NextRequest) {
  const ctx = await draftContext();
  if (!ctx) return reply({ ok: false, message: '无权保存' }, 403);
  let body: Record<string, unknown>;
  try {
    body = await request.json() as Record<string, unknown>;
  } catch {
    return reply({ ok: false, message: '请求格式无效' }, 400);
  }
  if (!isStatementSnapshot(body.draft)) {
    return reply({ ok: false, message: '对账单草稿格式无效' }, 422);
  }
  const requestId = String(body.requestId ?? '');
  if (!UUID.test(requestId)) return reply({ ok: false, message: '请求回执无效' }, 400);
  const existing = await ctx.db.from('commercial_statement_drafts')
    .select('id,revision,updated_at,statement_json')
    .eq('org_id', ctx.profile.org_id)
    .eq('last_request_id', requestId)
    .maybeSingle();
  if (existing.error) return reply({ ok: false, message: '保存回执读取失败' }, 503);
  if (existing.data) {
    if (JSON.stringify(existing.data.statement_json) !== JSON.stringify(body.draft)) {
      return reply({ ok: false, code: 'REQUEST_MISMATCH', message: '请求回执与草稿内容不一致' }, 409);
    }
    return reply({
      ok: true,
      id: existing.data.id,
      revision: existing.data.revision,
      updatedAt: existing.data.updated_at,
      status: 'REPLAYED',
    });
  }
  const inserted = await ctx.db.from('commercial_statement_drafts').insert({
    org_id: ctx.profile.org_id,
    owner_profile_id: ctx.profile.id,
    updated_by_profile_id: ctx.profile.id,
    statement_json: body.draft,
    document_no: body.draft.documentNo.trim(),
    customer_name: body.draft.customer.trim(),
    statement_month: body.draft.month,
    last_request_id: requestId,
  }).select('id,revision,updated_at').single();
  if (inserted.error || !inserted.data) {
    return reply({ ok: false, message: '云端保存失败，请保留当前内容' }, 503);
  }
  return reply({
    ok: true,
    id: inserted.data.id,
    revision: inserted.data.revision,
    updatedAt: inserted.data.updated_at,
    status: 'SAVED',
  }, 201);
}
