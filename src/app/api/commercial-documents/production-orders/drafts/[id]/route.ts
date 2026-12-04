import { NextRequest, NextResponse } from 'next/server';
import { privateHeaders } from '@/lib/commercial-documents/cloud-drafts';
import { supplierOrdersEnabled } from '@/lib/commercial-supplier-orders/availability';
import { supplierUuid } from '@/lib/commercial-supplier-orders/server';
import {
 supplierOrderDocumentContext,
 validateSystemLockSupplier,
} from '@/lib/commercial-supplier-orders/document-server';
import type { SupplierOrderPayload } from '@/lib/commercial-supplier-orders/validation';
export const dynamic='force-dynamic';
const table='commercial_supplier_order_drafts';
const reply=(data:Record<string,unknown>,status=200)=>NextResponse.json(data,{status,headers:privateHeaders});
const uuid=(s:string)=>/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(s);
export async function GET(_req:NextRequest,{params}:{params:{id:string}}){
 if(!supplierOrdersEnabled())return reply({ok:false,message:'功能尚未开放'},503);
 const ctx=await supplierOrderDocumentContext();if(!ctx)return reply({ok:false,message:'无权访问'},403);
 if(!uuid(params.id))return reply({ok:false,message:'ID错误'},400);
 let q=ctx.db.from(table).select('id,draft_json,revision,updated_at,owner_profile_id').eq('org_id',ctx.profile.org_id).eq('id',params.id).eq('status','active');
 if(!['admin','manager'].includes(ctx.profile.role))q=q.eq('owner_profile_id',ctx.profile.id);
 const {data,error}=await q.maybeSingle();return error?reply({ok:false,message:'读取失败'},503):!data?reply({ok:false,message:'草稿不存在或无权限'},404):reply({ok:true,draft:data.draft_json,id:data.id,revision:data.revision,updatedAt:data.updated_at,readOnly:data.owner_profile_id!==ctx.profile.id});
}
export async function PATCH(req:NextRequest,{params}:{params:{id:string}}){
 if(!supplierOrdersEnabled())return reply({ok:false,message:'功能尚未开放'},503);
 const ctx=await supplierOrderDocumentContext();if(!ctx)return reply({ok:false,message:'无权访问'},403);
 if(!uuid(params.id))return reply({ok:false,message:'ID错误'},400);
 let body:Record<string,unknown>;try{body=await req.json();}catch{return reply({ok:false,message:'格式无效'},400);}
 const rev=body.expectedRevision;if(!Number.isSafeInteger(rev)||Number(rev)<1)return reply({ok:false,message:'版本无效'},422);
 const requestId=body.requestId===undefined?crypto.randomUUID():String(body.requestId);
 if(!supplierUuid(requestId))return reply({ok:false,message:'请求回执无效'},400);
 const draft=body.draft;
 if(!draft||typeof draft!=='object'||Array.isArray(draft))return reply({ok:false,message:'草稿格式无效'},422);
 const d=draft as Record<string,unknown>,o=d.order;
 if(!o||typeof o!=='object'||Array.isArray(o)||!Array.isArray(d.lines)||d.lines.length>100||typeof (o as Record<string,unknown>).supplier!=='string'||JSON.stringify(d).length>80000) return reply({ok:false,message:'草稿格式无效'},422);
 const lockSupplier = await validateSystemLockSupplier(
  ctx.db,
  ctx.profile.org_id,
  d as unknown as SupplierOrderPayload,
  ctx.profile.role,
 );
 if(!lockSupplier.ok) return reply({ok:false,message:lockSupplier.message},lockSupplier.status);
 const existing=await ctx.db.from(table)
  .select('id,revision,updated_at,draft_json')
  .eq('id',params.id)
  .eq('org_id',ctx.profile.org_id)
  .eq('owner_profile_id',ctx.profile.id)
  .eq('last_request_id',requestId)
  .maybeSingle();
 if(existing.error)return reply({ok:false,message:'保存回执读取失败'},503);
 if(existing.data){
  if(JSON.stringify(existing.data.draft_json)!==JSON.stringify(d)){
   return reply({ok:false,code:'REQUEST_MISMATCH',message:'请求回执与草稿内容不一致'},409);
  }
  return reply({ok:true,id:params.id,revision:existing.data.revision,updatedAt:existing.data.updated_at,status:'REPLAYED'});
 }
 const {data,error}=await ctx.db.from(table).update({
  draft_json:d,
  supplier_name:String((o as Record<string,unknown>).supplier).slice(0,300),
  revision:Number(rev)+1,
  updated_by_profile_id:ctx.profile.id,
  updated_at:new Date().toISOString(),
  last_request_id:requestId,
 })
  .eq('id',params.id).eq('org_id',ctx.profile.org_id).eq('owner_profile_id',ctx.profile.id).eq('revision',rev).eq('status','active').select('revision,updated_at').maybeSingle();
 if(error)return reply({ok:false,message:'保存失败，请保留当前内容'},503);
 if(!data)return reply({ok:false,code:'VERSION_CONFLICT',message:'草稿已经被其他页面更新，请重新打开后核对'},409);
 return reply({ok:true,id:params.id,revision:data.revision,updatedAt:data.updated_at,status:'SAVED'});
}

export async function DELETE(req:NextRequest,{params}:{params:{id:string}}){
 if(!supplierOrdersEnabled())return reply({ok:false,message:'功能尚未开放'},503);
 const ctx=await supplierOrderDocumentContext();if(!ctx)return reply({ok:false,message:'无权访问'},403);
 if(!uuid(params.id))return reply({ok:false,message:'ID错误'},400);
 let body:Record<string,unknown>;try{body=await req.json();}catch{return reply({ok:false,message:'格式无效'},400);}
 const revision=Number(body.revision??0);
 if(!Number.isSafeInteger(revision)||revision<1)return reply({ok:false,message:'版本无效'},422);
 const result=await ctx.db.from(table).update({
  status:'deleted',revision:revision+1,updated_at:new Date().toISOString(),
  updated_by_profile_id:ctx.profile.id,
 })
  .eq('id',params.id).eq('org_id',ctx.profile.org_id)
  .eq('owner_profile_id',ctx.profile.id).eq('revision',revision)
  .eq('status','active').select('id').maybeSingle();
 if(result.error)return reply({ok:false,message:'删除失败'},503);
 if(!result.data)return reply({ok:false,code:'VERSION_CONFLICT',message:'草稿已变化，不能直接删除'},409);
 return reply({ok:true});
}
