import { randomUUID } from 'node:crypto';
import type { NextRequest } from 'next/server';
import { draftContext } from '@/lib/commercial-documents/cloud-drafts';
import {
  MAX_IMAGE_UPLOAD_BYTES,
  QUOTATION_IMAGE_BUCKET,
  QUOTATION_IMAGE_URL_TTL_SECONDS,
  imageExtension,
  validImageSignature,
} from '@/lib/commercial-documents/item-images';
import { supplierManagementEnabled } from '@/lib/commercial-supplier-orders/availability';
import {
  SUPPLIER_FILE_BUCKET,
  supplierReply,
  supplierUuid,
} from '@/lib/commercial-supplier-orders/server';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

function detectImageMime(bytes: Uint8Array): 'image/jpeg' | 'image/png' | 'image/webp' | null {
  for (const mime of ['image/jpeg','image/png','image/webp'] as const) {
    if (validImageSignature(bytes, mime)) return mime;
  }
  return null;
}

export async function POST(request: NextRequest) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '标准产品库尚未开放' }, 503);
  }
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  let payload: Record<string, unknown>;
  try {
    payload = await request.json() as Record<string, unknown>;
  } catch {
    return supplierReply({ ok: false, message: '请求格式无效' }, 400);
  }
  const productId = String(payload.productId ?? '');
  if (!supplierUuid(productId)) {
    return supplierReply({ ok: false, message: '产品编号无效' }, 400);
  }
  const product = await ctx.db.rpc('commercial_supplier_catalog_image_path', {
    p_product_id: productId,
  });
  if (product.error && product.error.code !== 'P0002') {
    return supplierReply({ ok: false, message: '产品图片读取失败' }, 503);
  }
  if (product.error || typeof product.data !== 'string' && product.data !== null) {
    return supplierReply({ ok: false, message: '产品不存在或已停用' }, 404);
  }
  if (!product.data) {
    return supplierReply({ ok: true, path: null, url: null });
  }
  const download = await ctx.db.storage
    .from(SUPPLIER_FILE_BUCKET)
    .download(product.data);
  if (download.error || !download.data) {
    return supplierReply({ ok: false, message: '产品图片暂时无法读取' }, 404);
  }
  const bytes = new Uint8Array(await download.data.arrayBuffer());
  const mime = detectImageMime(bytes);
  if (!mime || bytes.length < 12 || bytes.length > MAX_IMAGE_UPLOAD_BYTES) {
    return supplierReply({
      ok: false,
      message: '产品图片不是受支持的图片，或超过报价图片 3 MB 限制',
    }, 422);
  }
  const extension = imageExtension(mime);
  if (!extension) return supplierReply({ ok: false, message: '产品图片格式无效' }, 422);
  const path = [ctx.profile.org_id, ctx.profile.id, randomUUID() + '.' + extension].join('/');
  const bucket = ctx.db.storage.from(QUOTATION_IMAGE_BUCKET);
  const upload = await bucket.upload(path, bytes, {
    contentType: mime,
    cacheControl: '3600',
    upsert: false,
  });
  if (upload.error) {
    return supplierReply({ ok: false, message: '产品图片复制失败，报价仍可不含图片保存' }, 503);
  }
  const signed = await bucket.createSignedUrl(path, QUOTATION_IMAGE_URL_TTL_SECONDS);
  if (signed.error || !signed.data?.signedUrl) {
    return supplierReply({ ok: true, path, url: null });
  }
  return supplierReply({
    ok: true,
    path,
    url: signed.data.signedUrl,
  }, 201);
}
