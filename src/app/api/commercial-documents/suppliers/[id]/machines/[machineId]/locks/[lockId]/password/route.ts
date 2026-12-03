import type { NextRequest } from 'next/server';
import { draftContext } from '@/lib/commercial-documents/cloud-drafts';
import { supplierManagementEnabled } from '@/lib/commercial-supplier-orders/availability';
import { decryptMachineLockEnvelope } from '@/lib/commercial-supplier-orders/machine-lock-crypto';
import {
  machineLockErrorReply,
} from '@/lib/commercial-supplier-orders/machine-lock-server';
import { supplierReply, supplierUuid } from '@/lib/commercial-supplier-orders/server';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

type Context = { params: { id: string; machineId: string; lockId: string } };

export async function POST(request: NextRequest, { params }: Context) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  if (!supplierUuid(params.id)
    || !supplierUuid(params.machineId)
    || !supplierUuid(params.lockId)) {
    return supplierReply({ ok: false }, 400);
  }
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  if (!['admin', 'manager'].includes(ctx.profile.role)) {
    return supplierReply({ ok: false, message: '无机器系统锁密码查看权限' }, 403);
  }
  let payload: Record<string, unknown>;
  try {
    payload = await request.json() as Record<string, unknown>;
  } catch {
    return supplierReply({ ok: false, message: '请求格式无效' }, 400);
  }
  const action = String(payload.action ?? '');
  const requestId = String(payload.requestId ?? '');
  if (!supplierUuid(requestId) || !['REVEAL','COPY'].includes(action)) {
    return supplierReply({ ok: false, message: '密码访问请求参数无效' }, 400);
  }
  const result = await ctx.db.rpc(
    'commercial_supplier_machine_lock_password_access',
    {
      p_machine_id: params.machineId,
      p_lock_id: params.lockId,
      p_request_id: requestId,
      p_action: action,
    },
  );
  if (result.error) return machineLockErrorReply(result.error);
  const row = result.data as {
    sequence?: number;
    ciphertext?: string;
    iv?: string;
    tag?: string;
    keyVersion?: string;
  };
  try {
    if (!row?.sequence || !row.ciphertext || !row.iv || !row.tag || !row.keyVersion) {
      throw new Error('MACHINE_LOCK_CIPHERTEXT_INVALID');
    }
    const password = decryptMachineLockEnvelope({
      ciphertext: row.ciphertext,
      iv: row.iv,
      tag: row.tag,
      keyVersion: row.keyVersion,
    }, row.sequence);
    return supplierReply({
      ok: true,
      password,
      sequence: row.sequence,
      machineId: params.machineId,
      lockId: params.lockId,
      expiresInSeconds: 30,
    });
  } catch {
    return supplierReply({
      ok: false,
      code: 'MACHINE_LOCK_DECRYPTION_FAILED',
      message: '密码密文校验失败，已安全停止显示',
    }, 503);
  }
}
