import { NextRequest, NextResponse } from 'next/server';
import {
  draftContext,
  privateHeaders,
} from '@/lib/commercial-documents/cloud-drafts';
import {
  isStatementSnapshot,
  statementClosingCents,
  validateStatementForIssue,
} from '@/lib/commercial-statements/validation';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const reply = (body: Record<string, unknown>, status = 200) =>
  NextResponse.json(body, { status, headers: privateHeaders });

export async function GET(request: NextRequest) {
  const ctx = await draftContext();
  if (!ctx) return reply({ ok: false }, 403);
  const search = (request.nextUrl.searchParams.get('q') ?? '')
    .trim().slice(0, 80).replace(/[%_,().\\]/g, '');
  let query = ctx.db.from('commercial_statements')
    .select('id,owner_profile_id,document_no,latest_version,status,created_at,updated_at')
    .eq('org_id', ctx.profile.org_id)
    .eq('status', 'ISSUED')
    .order('created_at', { ascending: false })
    .limit(100);
  if (!['admin','manager'].includes(ctx.profile.role)) {
    query = query.eq('owner_profile_id', ctx.profile.id);
  }
  if (search) query = query.ilike('document_no', '%' + search + '%');
  const result = await query;
  if (result.error) return reply({ ok: false, message: '已开具对账单读取失败' }, 503);
  return reply({ ok: true, statements: result.data ?? [] });
}

export async function POST(request: NextRequest) {
  const ctx = await draftContext();
  if (!ctx) return reply({ ok: false }, 403);
  let body: Record<string, unknown>;
  try {
    body = await request.json() as Record<string, unknown>;
  } catch {
    return reply({ ok: false }, 400);
  }
  if (!isStatementSnapshot(body.snapshot)) {
    return reply({ ok: false, message: '对账单格式无效' }, 422);
  }
  const errors = validateStatementForIssue(body.snapshot);
  if (errors.length) {
    return reply({ ok: false, message: '正式开具前请修正对账单', errors }, 422);
  }
  const total = statementClosingCents(body.snapshot);
  if (total === null) return reply({ ok: false, message: '金额计算失败' }, 422);
  const requestId = String(body.requestId ?? '');
  const statementId = body.statementId ? String(body.statementId) : null;
  const draftId = body.draftId ? String(body.draftId) : null;
  const expectedVersion = Number(body.expectedVersion ?? 0);
  if (!UUID.test(requestId)
    || (statementId !== null && !UUID.test(statementId))
    || (draftId !== null && !UUID.test(draftId))
    || !Number.isSafeInteger(expectedVersion)
    || expectedVersion < 0) {
    return reply({ ok: false, message: '版本或请求回执无效' }, 400);
  }
  const result = await ctx.db.rpc('commercial_statement_issue', {
    p_request_id: requestId,
    p_statement_id: statementId,
    p_expected_version: expectedVersion,
    p_draft_id: draftId,
    p_snapshot: body.snapshot,
    p_total_cents: total,
  });
  if (result.error) {
    const amountInvalid = result.error.message.includes('STATEMENT_AMOUNT_INVALID')
      || result.error.message.includes('STATEMENT_AMOUNT_OUT_OF_RANGE');
    const amountMismatch = result.error.message.includes('STATEMENT_TOTAL_MISMATCH');
    const conflict = result.error.message.includes('VERSION_CONFLICT')
      || result.error.message.includes('REQUEST_MISMATCH');
    const forbidden = result.error.message.includes('FORBIDDEN')
      || result.error.message.includes('DRAFT_UNAVAILABLE')
      || result.error.message.includes('DRAFT_REQUIRED')
      || result.error.message.includes('STATEMENT_NOT_RETURNED')
      || result.error.message.includes('NUMBER_MISMATCH');
    return reply({
      ok: false,
      code: amountMismatch
        ? 'AMOUNT_MISMATCH'
        : amountInvalid
          ? 'INVALID_AMOUNT'
          : forbidden
            ? 'NOT_AUTHORIZED'
            : conflict
              ? 'VERSION_CONFLICT'
              : 'ISSUE_FAILED',
      message: amountMismatch
        ? '对账单总金额与明细计算结果不一致，请重新核对；当前编辑内容已保留'
        : amountInvalid
          ? '对账单金额或数量格式无效，请重新核对；当前编辑内容已保留'
          : forbidden
            ? '当前账号无权开具这份对账单'
            : conflict
              ? '对账单已在别处更新，请重新核对'
              : '正式开具失败，数据库事务已回滚',
    }, amountMismatch || amountInvalid ? 422 : forbidden ? 403 : conflict ? 409 : 503);
  }
  const issued = result.data as Record<string, unknown>;
  return reply({ ok: true, result: issued }, 201);
}
