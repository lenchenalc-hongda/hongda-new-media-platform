import type { SupabaseClient } from '@supabase/supabase-js';
import { draftContext } from '@/lib/commercial-documents/cloud-drafts';
import {
  supplierOrderHasSystemLockData,
  supplierSystemLockEnabled,
} from './system-lock';
import {
  UUID_PATTERN,
  type SupplierOrderPayload,
} from './validation';

export async function supplierOrderDocumentContext() {
  const ctx = await draftContext();
  if (!ctx || !['admin', 'manager', 'operator', 'sales'].includes(ctx.profile.role)) {
    return null;
  }
  return ctx;
}

type SupplierValidation =
  | { ok: true }
  | { ok: false; status: 403 | 422 | 503; message: string };

export async function validateSystemLockSupplier(
  db: SupabaseClient,
  orgId: string,
  snapshot: SupplierOrderPayload,
  actorRole: string,
): Promise<SupplierValidation> {
  const order = snapshot.order;
  const hasLockData = supplierOrderHasSystemLockData(order, snapshot.systemLocks);
  if (!hasLockData) return { ok: true };
  if (actorRole === 'operator') {
    return {
      ok: false,
      status: 403,
      message: 'Operator 只能处理不包含机器系统锁信息的普通布产单',
    };
  }
  if (!supplierSystemLockEnabled(order)) {
    return {
      ok: false,
      status: 422,
      message: '未启用系统锁的布产单不能携带锁定时间或密码',
    };
  }
  if (order.supplierMode !== 'REGISTERED'
    || !UUID_PATTERN.test(String(order.supplierId ?? ''))) {
    return {
      ok: false,
      status: 422,
      message: '系统锁仅适用于已建档且启用的设备供应商',
    };
  }
  const supplier = await db.from('commercial_suppliers')
    .select('id,category,status')
    .eq('id', order.supplierId)
    .eq('org_id', orgId)
    .maybeSingle();
  if (supplier.error) {
    return {
      ok: false,
      status: 503,
      message: '供应商系统锁权限校验失败',
    };
  }
  if (!supplier.data
    || supplier.data.status !== 'active'
    || supplier.data.category !== '设备供应商') {
    return {
      ok: false,
      status: 422,
      message: '系统锁仅适用于已建档且启用的设备供应商',
    };
  }
  return { ok: true };
}
