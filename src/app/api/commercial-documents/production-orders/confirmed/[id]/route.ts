import { NextRequest,NextResponse } from 'next/server';
import { privateHeaders } from '@/lib/commercial-documents/cloud-drafts';
import { UUID_PATTERN } from '@/lib/commercial-supplier-orders/validation';
import { supplierOrdersEnabled } from '@/lib/commercial-supplier-orders/availability';
import { supplierOrderDocumentContext } from '@/lib/commercial-supplier-orders/document-server';
export const dynamic='force-dynamic';
const reply=(data:Record<string,unknown>,status=200)=>NextResponse.json(data,{status,headers:privateHeaders});
export async function GET(_req:NextRequest,{params}:{params:{id:string}}){
 if(!supplierOrdersEnabled())return reply({ok:false,message:'功能尚未开放'},503);
 const ctx=await supplierOrderDocumentContext();if(!ctx)return reply({ok:false,message:'未授权'},403);
 if(!UUID_PATTERN.test(params.id))return reply({ok:false,message:'编号无效'},400);
 let q=ctx.db.from('commercial_supplier_orders').select('id,order_no,latest_version,owner_profile_id,supplier_id,supplier_mode,status,returned_at,deleted_at').eq('id',params.id).eq('org_id',ctx.profile.org_id);
 if(!['admin','manager'].includes(ctx.profile.role))q=q.eq('owner_profile_id',ctx.profile.id);
 const {data:order,error}=await q.maybeSingle();
 if(error)return reply({ok:false,message:'查询失败'},503);
 if(!order)return reply({ok:false,message:'未找到单据'},404);
 const {data:versions,error:err}=await ctx.db.from('commercial_supplier_order_versions').select('version,snapshot,saved_at').eq('org_id',ctx.profile.org_id).eq('order_id',order.id).order('version',{ascending:false}).limit(100);
 if(err)return reply({ok:false,message:'历史版本读取失败'},503);
 return reply({
  ok:true,
  order,
  versions:versions||[],
  readOnly:order.status!=='RETURNED_TO_DRAFT',
  canReturnOrDelete:order.status==='ISSUED'
    && (
      order.owner_profile_id===ctx.profile.id
      || ['admin','manager'].includes(ctx.profile.role)
    ),
 });
}

export async function POST(req:NextRequest,{params}:{params:{id:string}}){
 if(!supplierOrdersEnabled())return reply({ok:false,message:'功能尚未开放'},503);
 const ctx=await supplierOrderDocumentContext();if(!ctx)return reply({ok:false,message:'未授权'},403);
 if(!UUID_PATTERN.test(params.id))return reply({ok:false,message:'编号无效'},400);
 let body:Record<string,unknown>;try{body=await req.json();}catch{return reply({ok:false,message:'请求格式无效'},400);}
 const requestId=String(body.requestId??'');
 const expectedVersion=Number(body.expectedVersion??0);
 if(!UUID_PATTERN.test(requestId)||!Number.isSafeInteger(expectedVersion)||expectedVersion<1){
  return reply({ok:false,message:'请求回执或版本号无效'},400);
 }
 if(body.action!=='RETURN_TO_DRAFT')return reply({ok:false,message:'不支持的操作'},400);
 const result=await ctx.db.rpc('commercial_supplier_order_return_to_draft',{
  p_order_id:params.id,p_expected_version:expectedVersion,p_request_id:requestId,
 });
 if(result.error){
  const message=result.error.message;
  const conflict=message.includes('VERSION_CONFLICT')||message.includes('IDEMPOTENCY');
  const locked=message.includes('ORDER_NOT_RETURNABLE')
    ||message.includes('ORDER_FORBIDDEN')
    ||message.includes('RETURNED_DRAFT_ALREADY_EXISTS');
  return reply({
    ok:false,
    code:locked?'RETURN_LOCKED':conflict?'VERSION_CONFLICT':'RETURN_FAILED',
    message:locked?'当前布产单状态或权限不允许退回草稿箱'
      :conflict?'布产单已变化或请求回执冲突，请重新核对'
      :'退回草稿箱失败，数据库事务已回滚',
  },locked?403:conflict?409:503);
 }
 return reply({ok:true,result:result.data});
}

export async function DELETE(req:NextRequest,{params}:{params:{id:string}}){
 if(!supplierOrdersEnabled())return reply({ok:false,message:'功能尚未开放'},503);
 const ctx=await supplierOrderDocumentContext();if(!ctx)return reply({ok:false,message:'未授权'},403);
 if(!UUID_PATTERN.test(params.id))return reply({ok:false,message:'编号无效'},400);
 let body:Record<string,unknown>;try{body=await req.json();}catch{return reply({ok:false,message:'请求格式无效'},400);}
 const requestId=String(body.requestId??'');
 const expectedVersion=Number(body.expectedVersion??0);
 if(!UUID_PATTERN.test(requestId)||!Number.isSafeInteger(expectedVersion)||expectedVersion<1){
  return reply({ok:false,message:'请求回执或版本号无效'},400);
 }
 const result=await ctx.db.rpc('commercial_supplier_order_soft_delete',{
  p_order_id:params.id,p_expected_version:expectedVersion,p_request_id:requestId,
 });
 if(result.error){
  const message=result.error.message;
  const conflict=message.includes('VERSION_CONFLICT')||message.includes('IDEMPOTENCY');
  const locked=message.includes('ORDER_NOT_DELETABLE')||message.includes('ORDER_FORBIDDEN');
  return reply({
    ok:false,
    code:locked?'DELETE_LOCKED':conflict?'VERSION_CONFLICT':'DELETE_FAILED',
    message:locked?'当前布产单状态或权限不允许删除'
      :conflict?'布产单已变化或请求回执冲突，请重新核对'
      :'删除失败，历史版本保持不变',
  },locked?403:conflict?409:503);
 }
 return reply({ok:true,result:result.data});
}
