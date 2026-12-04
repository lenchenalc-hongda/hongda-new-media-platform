import { hasAuthorizedQuotationImages } from '@/lib/commercial-documents/item-images';
import { NextRequest, NextResponse } from 'next/server';
import { draftContext, draftMetadata, privateHeaders, safeDraft } from '@/lib/commercial-documents/cloud-drafts';
export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';
function response(body: Record<string, unknown>, status = 200) {
  return NextResponse.json(body, { status, headers: privateHeaders });
}
export async function GET(request: NextRequest) {
  const ctx = await draftContext();
  if (!ctx) return response({ ok: false, message: '请重新登录' }, 403);
  const search = (request.nextUrl.searchParams.get('search') ?? '').trim().slice(0, 80);
  let query = ctx.db.from('commercial_quotation_drafts')
    .select('id,owner_profile_id,document_no,buyer_name,project_name,language,revision,updated_at,status')
    .eq('org_id', ctx.profile.org_id).eq('status', 'active')
    .order('updated_at', { ascending: false }).limit(80);
  if (!['admin','manager'].includes(ctx.user.role)) query = query.eq('owner_profile_id', ctx.profile.id);
  if (search) {
    const safe = search.replace(/[%_,().\\]/g, '');
    if (safe) query = query.or(
      'document_no.ilike.%' + safe + '%,buyer_name.ilike.%' + safe + '%,project_name.ilike.%' + safe + '%',
    );
  }
  const { data, error } = await query;
  if (error) return response({ ok: false, message: '云端草稿库暂不可用' }, 503);
  return response({ ok: true, drafts: data ?? [] });
}
export async function POST(request: NextRequest) {
  const ctx = await draftContext();
  if (!ctx) return response({ ok: false, message: '无权创建报价草稿' }, 403);
  let payload: unknown;
  try { payload = await request.json(); } catch { return response({ ok: false, message: '请求格式无效' }, 400); }
  const body = typeof payload === 'object' && payload !== null
    ? payload as Record<string, unknown>
    : {};
  const value = body.draft ?? null;
  const requestId = String(body.requestId ?? '');
  if (!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(requestId)) {
    return response({ ok: false, message: '保存请求回执无效' }, 400);
  }
  const draft = safeDraft(value, ctx.user.name);
  if (!draft) return response({ ok: false, message: '草稿内容格式无效或超过容量限制' }, 422);
  if (!hasAuthorizedQuotationImages(draft, ctx.profile.org_id, ctx.profile.id, ctx.user.role)) return response({ ok: false, message: '报价照片归属校验失败' }, 403);
  const replay = await ctx.db.from('commercial_quotation_drafts')
    .select('id,revision,updated_at,draft_json')
    .eq('org_id', ctx.profile.org_id)
    .eq('owner_profile_id', ctx.profile.id)
    .eq('last_request_id', requestId)
    .maybeSingle();
  if (replay.error) return response({ ok: false, message: '保存回执读取失败' }, 503);
  if (replay.data) {
    if (JSON.stringify(replay.data.draft_json) !== JSON.stringify(draft)) {
      return response({
        ok: false,
        code: 'REQUEST_MISMATCH',
        message: '保存回执对应的草稿内容不一致',
      }, 409);
    }
    return response({
      ok: true,
      id: replay.data.id,
      revision: replay.data.revision,
      updatedAt: replay.data.updated_at,
      status: 'REPLAYED',
    });
  }
  const { data, error } = await ctx.db.from('commercial_quotation_drafts')
    .insert({
      org_id: ctx.profile.org_id, owner_profile_id: ctx.profile.id,
      updated_by_profile_id: ctx.profile.id, draft_json: draft,
      ...draftMetadata(draft), last_request_id: requestId,
    }).select('id,revision,updated_at').single();
  if (error || !data) {
    const raced = await ctx.db.from('commercial_quotation_drafts')
      .select('id,revision,updated_at,draft_json')
      .eq('org_id', ctx.profile.org_id)
      .eq('owner_profile_id', ctx.profile.id)
      .eq('last_request_id', requestId)
      .maybeSingle();
    if (raced.data
      && JSON.stringify(raced.data.draft_json) === JSON.stringify(draft)) {
      return response({
        ok: true,
        id: raced.data.id,
        revision: raced.data.revision,
        updatedAt: raced.data.updated_at,
        status: 'REPLAYED',
      });
    }
    if (raced.data) {
      return response({
        ok: false,
        code: 'REQUEST_MISMATCH',
        message: '保存回执对应的草稿内容不一致',
      }, 409);
    }
    return response({ ok: false, message: '草稿保存失败，请保留当前编辑内容' }, 503);
  }
  return response({ ok: true, id: data.id, revision: data.revision, updatedAt: data.updated_at }, 201);
}
