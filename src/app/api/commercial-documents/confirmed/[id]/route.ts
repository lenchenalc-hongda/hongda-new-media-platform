import { NextRequest,NextResponse } from 'next/server';
import { draftContext,privateHeaders } from '@/lib/commercial-documents/cloud-drafts';
export const dynamic='force-dynamic';
const uuid=/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
export async function GET(request:NextRequest,{params}:{params:{id:string}}) {
 if(!uuid.test(params.id)) return NextResponse.json({ok:false},{status:400,headers:privateHeaders});
 const ctx=await draftContext();
 if(!ctx) return NextResponse.json({ok:false},{status:403,headers:privateHeaders});
 let q=ctx.db.from('commercial_confirmed_quotes')
 .select('id,owner_profile_id,document_no,latest_version,created_at,status,returned_at,deleted_at')
 .eq('id',params.id).eq('org_id',ctx.profile.org_id);
 if(!['admin','manager'].includes(ctx.user.role)) q=q.eq('owner_profile_id',ctx.profile.id);
 const {data:quote,error}=await q.maybeSingle();
 if(error||!quote) return NextResponse.json({ok:false,message:'找不到报价或无权限'},{status:404,headers:privateHeaders});
 const {data:versions,error:e}=await ctx.db.from('commercial_confirmed_quote_versions')
  .select('id,version,amount_thousandths,currency,buyer_name,project_name,confirmed_at')
  .eq('quote_id',quote.id).eq('org_id',ctx.profile.org_id).order('version',{ascending:false});
 if(e) return NextResponse.json({ok:false,message:'读取历史版本失败'},{status:503,headers:privateHeaders});
 const v=Number(request.nextUrl.searchParams.get('version')||quote.latest_version);
 if(!Number.isSafeInteger(v)||v<1) return NextResponse.json({ok:false},{status:400,headers:privateHeaders});
 const {data:row,error:detailError}=await ctx.db.from('commercial_confirmed_quote_versions')
 .select('version,snapshot,payment_snapshot,confirmed_at,amount_thousandths')
 .eq('quote_id',quote.id).eq('org_id',ctx.profile.org_id).eq('version',v).maybeSingle();
 if(detailError||!row) return NextResponse.json({ok:false,message:'找不到历史版本'},{status:404,headers:privateHeaders});
 return NextResponse.json({
   ok:true,
   quote,
   versions:versions||[],
   selected:row,
   canEdit:quote.owner_profile_id===ctx.profile.id,
   canReturnOrDelete:quote.status==='ISSUED'
     && (
       quote.owner_profile_id===ctx.profile.id
       || ['admin','manager'].includes(ctx.profile.role)
     ),
 },{headers:privateHeaders});
}

export async function POST(
  request: NextRequest,
  { params }: { params: { id: string } },
) {
  if (!uuid.test(params.id)) {
    return NextResponse.json({ ok: false }, { status: 400, headers: privateHeaders });
  }
  const ctx = await draftContext();
  if (!ctx) {
    return NextResponse.json({ ok: false }, { status: 403, headers: privateHeaders });
  }
  let body: Record<string, unknown>;
  try {
    body = await request.json() as Record<string, unknown>;
  } catch {
    return NextResponse.json({ ok: false }, { status: 400, headers: privateHeaders });
  }
  const requestId = String(body.requestId ?? '');
  const expectedVersion = Number(body.expectedVersion ?? 0);
  if (!uuid.test(requestId)
    || !Number.isSafeInteger(expectedVersion)
    || expectedVersion < 1) {
    return NextResponse.json({
      ok: false,
      message: '请求回执或版本号无效',
    }, { status: 400, headers: privateHeaders });
  }
  if (body.action !== 'RETURN_TO_DRAFT') {
    return NextResponse.json({
      ok: false,
      message: '不支持的操作',
    }, { status: 400, headers: privateHeaders });
  }
  const result = await ctx.db.rpc('commercial_quote_return_to_draft', {
    p_quote_id: params.id,
    p_expected_version: expectedVersion,
    p_request_id: requestId,
  });
  if (result.error) {
    const message = result.error.message;
    const conflict = message.includes('VERSION_CONFLICT')
      || message.includes('IDEMPOTENCY');
    const locked = message.includes('QUOTE_NOT_RETURNABLE')
      || message.includes('QUOTE_FORBIDDEN')
      || message.includes('RETURNED_DRAFT_ALREADY_EXISTS');
    return NextResponse.json({
      ok: false,
      code: locked ? 'RETURN_LOCKED'
        : conflict ? 'VERSION_CONFLICT' : 'RETURN_FAILED',
      message: locked
        ? '当前报价状态或权限不允许退回草稿箱'
        : conflict
          ? '报价已变化或请求回执冲突，请重新核对'
          : '退回草稿箱失败，数据库事务已回滚',
    }, {
      status: locked ? 403 : conflict ? 409 : 503,
      headers: privateHeaders,
    });
  }
  return NextResponse.json({
    ok: true,
    result: result.data,
  }, { headers: privateHeaders });
}

export async function DELETE(
  request: NextRequest,
  { params }: { params: { id: string } },
) {
  if (!uuid.test(params.id)) {
    return NextResponse.json({ ok: false }, { status: 400, headers: privateHeaders });
  }
  const ctx = await draftContext();
  if (!ctx) {
    return NextResponse.json({ ok: false }, { status: 403, headers: privateHeaders });
  }
  let body: Record<string, unknown>;
  try {
    body = await request.json() as Record<string, unknown>;
  } catch {
    return NextResponse.json({ ok: false }, { status: 400, headers: privateHeaders });
  }
  const requestId = String(body.requestId ?? '');
  const expectedVersion = Number(body.expectedVersion ?? 0);
  if (!uuid.test(requestId)
    || !Number.isSafeInteger(expectedVersion)
    || expectedVersion < 1) {
    return NextResponse.json({
      ok: false,
      message: '请求回执或版本号无效',
    }, { status: 400, headers: privateHeaders });
  }
  const result = await ctx.db.rpc('commercial_quote_soft_delete', {
    p_quote_id: params.id,
    p_expected_version: expectedVersion,
    p_request_id: requestId,
  });
  if (result.error) {
    const message = result.error.message;
    const conflict = message.includes('VERSION_CONFLICT')
      || message.includes('IDEMPOTENCY');
    const locked = message.includes('QUOTE_NOT_DELETABLE')
      || message.includes('QUOTE_FORBIDDEN');
    return NextResponse.json({
      ok: false,
      code: locked ? 'DELETE_LOCKED'
        : conflict ? 'VERSION_CONFLICT' : 'DELETE_FAILED',
      message: locked
        ? '当前报价状态或权限不允许删除'
        : conflict
          ? '报价已变化或请求回执冲突，请重新核对'
          : '删除失败，历史版本保持不变',
    }, {
      status: locked ? 403 : conflict ? 409 : 503,
      headers: privateHeaders,
    });
  }
  return NextResponse.json({
    ok: true,
    result: result.data,
  }, { headers: privateHeaders });
}
