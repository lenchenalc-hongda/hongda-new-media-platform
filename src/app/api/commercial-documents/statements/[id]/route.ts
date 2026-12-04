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
  request: NextRequest,
  { params }: { params: { id: string } },
) {
  if (!UUID.test(params.id)) return reply({ ok: false }, 400);
  const ctx = await draftContext();
  if (!ctx) return reply({ ok: false }, 403);
  let query = ctx.db.from('commercial_statements')
    .select('id,owner_profile_id,document_no,latest_version,status,created_at,updated_at')
    .eq('id', params.id)
    .eq('org_id', ctx.profile.org_id);
  if (!['admin','manager'].includes(ctx.profile.role)) {
    query = query.eq('owner_profile_id', ctx.profile.id);
  }
  const statement = await query.maybeSingle();
  if (statement.error || !statement.data) {
    return reply({ ok: false, message: '对账单不存在或无权限' }, 404);
  }
  const versions = await ctx.db.from('commercial_statement_versions')
    .select('id,version,snapshot,issued_at,issued_by_profile_id')
    .eq('statement_id', params.id)
    .eq('org_id', ctx.profile.org_id)
    .order('version', { ascending: false });
  if (versions.error) return reply({ ok: false, message: '历史版本读取失败' }, 503);
  const requested = Number(
    request.nextUrl.searchParams.get('version') ?? statement.data.latest_version,
  );
  const selected = (versions.data ?? []).find(row => row.version === requested);
  if (!selected || !isStatementSnapshot(selected.snapshot)) {
    return reply({ ok: false, message: '找不到指定版本' }, 404);
  }
  return reply({
    ok: true,
    statement: statement.data,
    selected,
    versions: versions.data ?? [],
    canReturnOrDelete: statement.data.status === 'ISSUED'
      && (
        statement.data.owner_profile_id === ctx.profile.id
        || ['admin','manager'].includes(ctx.profile.role)
      ),
  });
}

export async function POST(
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
  const requestId = String(body.requestId ?? '');
  const expectedVersion = Number(body.expectedVersion ?? 0);
  if (body.action !== 'RETURN_TO_DRAFT'
    || !UUID.test(requestId)
    || !Number.isSafeInteger(expectedVersion)
    || expectedVersion < 1) {
    return reply({ ok: false, message: '请求参数无效' }, 400);
  }
  const result = await ctx.db.rpc('commercial_statement_return_to_draft', {
    p_statement_id: params.id,
    p_expected_version: expectedVersion,
    p_request_id: requestId,
  });
  if (result.error) {
    const conflict = result.error.message.includes('VERSION_CONFLICT')
      || result.error.message.includes('IDEMPOTENCY');
    return reply({
      ok: false,
      code: conflict ? 'VERSION_CONFLICT' : 'RETURN_LOCKED',
      message: conflict
        ? '对账单已变化，请重新核对'
        : '当前对账单状态或权限不允许退回草稿箱',
    }, conflict ? 409 : 403);
  }
  return reply({ ok: true, result: result.data });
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
  const requestId = String(body.requestId ?? '');
  const expectedVersion = Number(body.expectedVersion ?? 0);
  if (!UUID.test(requestId)
    || !Number.isSafeInteger(expectedVersion)
    || expectedVersion < 1) {
    return reply({ ok: false, message: '请求参数无效' }, 400);
  }
  const result = await ctx.db.rpc('commercial_statement_soft_delete', {
    p_statement_id: params.id,
    p_expected_version: expectedVersion,
    p_request_id: requestId,
  });
  if (result.error) {
    const conflict = result.error.message.includes('VERSION_CONFLICT')
      || result.error.message.includes('IDEMPOTENCY');
    return reply({
      ok: false,
      code: conflict ? 'VERSION_CONFLICT' : 'DELETE_LOCKED',
      message: conflict
        ? '对账单已变化，请重新核对'
        : '当前对账单状态或权限不允许删除',
    }, conflict ? 409 : 403);
  }
  return reply({ ok: true, result: result.data });
}
