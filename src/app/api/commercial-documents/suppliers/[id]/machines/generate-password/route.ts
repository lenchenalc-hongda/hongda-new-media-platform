import type { NextRequest } from 'next/server';
import { draftContext } from '@/lib/commercial-documents/cloud-drafts';
import { supplierManagementEnabled } from '@/lib/commercial-supplier-orders/availability';
import {
  encryptMachineLockPassword,
  generateMachineLockPassword,
} from '@/lib/commercial-supplier-orders/machine-lock-crypto';
import { supplierReply, supplierUuid } from '@/lib/commercial-supplier-orders/server';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

type Context = { params: { id: string } };

export async function POST(request: NextRequest, { params }: Context) {
  if (!supplierManagementEnabled()) {
    return supplierReply({ ok: false, message: '功能尚未开放' }, 503);
  }
  if (!supplierUuid(params.id)) return supplierReply({ ok: false }, 400);
  const ctx = await draftContext();
  if (!ctx) return supplierReply({ ok: false, message: '请重新登录' }, 403);
  if (!['admin', 'manager'].includes(ctx.profile.role)) {
    return supplierReply({ ok: false, message: '无机器系统锁密码生成权限' }, 403);
  }
  let payload: Record<string, unknown>;
  try {
    payload = await request.json() as Record<string, unknown>;
  } catch {
    return supplierReply({ ok: false, message: '请求格式无效' }, 400);
  }
  const machineId = payload.machineId ? String(payload.machineId) : '';
  const draftId = payload.clientDraftId ? String(payload.clientDraftId) : '';
  const bindingId = machineId || draftId;
  const sequence = Number(payload.sequence ?? 0);
  if (!supplierUuid(bindingId)
    || (machineId && !supplierUuid(machineId))
    || (draftId && !supplierUuid(draftId))
    || !Number.isSafeInteger(sequence)
    || sequence < 1
    || sequence > 3) {
    return supplierReply({ ok: false, message: '密码生成参数无效' }, 400);
  }

  const list = await ctx.db.rpc('commercial_supplier_machine_lock_list', {
    p_supplier_id: params.id,
  });
  if (list.error) {
    return supplierReply({ ok: false, message: '设备供应商权限校验失败' }, 403);
  }
  if (list.data?.supplierCategory !== '设备供应商') {
    return supplierReply({ ok: false, message: '只有设备供应商可以生成机器系统锁密码' }, 422);
  }

  let forbiddenFingerprints = new Set<string>();
  if (machineId) {
    const machineRows = Array.isArray(list.data?.machines)
      ? list.data.machines as Array<Record<string, unknown>>
      : [];
    if (!machineRows.some(machine => machine.id === machineId)) {
      return supplierReply({ ok: false, message: '机器记录不存在或不属于该供应商' }, 404);
    }
    const index = await ctx.db.rpc('commercial_supplier_machine_lock_password_index', {
      p_machine_id: machineId,
    });
    if (index.error) {
      return supplierReply({ ok: false, message: '已有系统锁密码索引读取失败' }, 503);
    }
    forbiddenFingerprints = new Set(
      (index.data ?? []).map((row: { fingerprint: string }) => row.fingerprint),
    );
  }
  try {
    const password = generateMachineLockPassword(forbiddenFingerprints);
    const encrypted = encryptMachineLockPassword(password, bindingId, sequence);
    return supplierReply({
      ok: true,
      password,
      passwordToken: encrypted.token,
      expiresAt: new Date(Date.now() + 30 * 60 * 1000).toISOString(),
    });
  } catch {
    return supplierReply({
      ok: false,
      code: 'MACHINE_LOCK_KEY_UNAVAILABLE',
      message: '机器锁加密密钥不可用，已安全停止密码生成',
    }, 503);
  }
}
