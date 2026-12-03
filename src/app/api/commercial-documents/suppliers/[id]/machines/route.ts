import type { NextRequest } from 'next/server';
import { draftContext } from '@/lib/commercial-documents/cloud-drafts';
import { supplierManagementEnabled } from '@/lib/commercial-supplier-orders/availability';
import {
  encryptedLockPayload,
  machineLockBindingId,
  machineLockErrorReply,
  parseMachineLockSavePayload,
} from '@/lib/commercial-supplier-orders/machine-lock-server';
import {
  supplierReply,
  supplierUuid,
} from '@/lib/commercial-supplier-orders/server';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

type Context = { params: { id: string } };

export async function GET(_request: NextRequest, { params }: Context) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  if (!supplierUuid(params.id)) return supplierReply({ ok: false }, 400);
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  const result = await ctx.db.rpc('commercial_supplier_machine_lock_list', {
    p_supplier_id: params.id,
  });
  if (result.error) return machineLockErrorReply(result.error);
  return supplierReply({ ok: true, ...(result.data as Record<string, unknown>) });
}

export async function POST(request: NextRequest, { params }: Context) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  if (!supplierUuid(params.id)) return supplierReply({ ok: false }, 400);
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  if (!['admin', 'manager'].includes(ctx.profile.role)) {
    return supplierReply({ ok: false, message: '无机器系统锁维护权限' }, 403);
  }
  if (Number(request.headers.get('content-length') || '0') > 120000) {
    return supplierReply({ ok: false, message: '机器系统锁请求内容过大' }, 413);
  }
  let rawPayload: unknown;
  try {
    rawPayload = await request.json();
  } catch {
    return supplierReply({ ok: false, message: '请求格式无效' }, 400);
  }
  if (!rawPayload || typeof rawPayload !== 'object' || Array.isArray(rawPayload)) {
    return supplierReply({ ok: false, message: '请求格式无效' }, 400);
  }
  const payload = rawPayload as Record<string, unknown>;
  const requestId = String(payload.requestId ?? '');
  const expectedVersion = Number(payload.expectedVersion ?? 0);
  const machineId = payload.machineId
    ? String(payload.machineId)
    : null;
  const parsed = parseMachineLockSavePayload(payload);
  if (!supplierUuid(requestId)
    || !Number.isSafeInteger(expectedVersion)
    || expectedVersion < 0
    || (machineId !== null && !supplierUuid(machineId))
    || !parsed) {
    return supplierReply({ ok: false, message: '机器系统锁请求参数无效' }, 400);
  }
  const bindingId = machineLockBindingId(machineId, parsed.machine);
  if (!bindingId) {
    return supplierReply({ ok: false, message: '机器锁临时绑定标识无效' }, 400);
  }
  let locks: Array<Record<string, unknown>>;
  try {
    locks = encryptedLockPayload(parsed.locks, bindingId);
  } catch (error) {
    const message = error instanceof Error ? error.message : '';
    return supplierReply({
      ok: false,
      code: 'PASSWORD_TOKEN_INVALID',
      message: message.includes('EXPIRED')
        ? '系统锁密码已过期，请重新生成后再保存'
        : '系统锁密码凭证无效，请重新生成',
    }, 422);
  }
  const result = await ctx.db.rpc('commercial_supplier_machine_lock_save', {
    p_machine_id: machineId,
    p_supplier_id: params.id,
    p_expected_version: expectedVersion,
    p_request_id: requestId,
    p_machine: parsed.machine,
    p_locks: locks,
  });
  if (result.error) return machineLockErrorReply(result.error);
  return supplierReply({ ok: true, machine: result.data }, 201);
}
