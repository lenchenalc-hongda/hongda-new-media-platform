'use client';

import { useEffect, useMemo, useState } from 'react';
import {
  isoToShanghaiInput,
  lockedAtShanghai,
  machineLockValidationErrors,
  shanghaiInputToIso,
  type LockDraft,
  type SupplierMachine,
  type SupplierMachineAuditEvent,
} from '@/lib/commercial-supplier-orders/machine-locks';

type MachineProduct = {
  id: string;
  name: string;
  category: string;
  spec_model: string;
  status: 'active' | 'inactive';
};

type MachineForm = {
  clientDraftId: string;
  supplierProductId: string;
  name: string;
  model: string;
  serialNo: string;
  purchaseOrderRef: string;
  notes: string;
  lockEnabled: boolean;
};

const emptyMachine = (): MachineForm => ({
  clientDraftId: crypto.randomUUID(),
  supplierProductId: '',
  name: '',
  model: '',
  serialNo: '',
  purchaseOrderRef: '',
  notes: '',
  lockEnabled: false,
});

const emptyLock = (sequence: number): LockDraft => ({
  id: '',
  sequence,
  lockedAt: '',
  note: '',
  saved: false,
  passwordToken: '',
  visiblePassword: '',
});

function Field({
  label,
  value,
  onChange,
  type = 'text',
  multiline = false,
  required = false,
  maxLength = 300,
  disabled = false,
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  type?: string;
  multiline?: boolean;
  required?: boolean;
  maxLength?: number;
  disabled?: boolean;
}) {
  return (
    <label className="block min-w-0">
      <span className="mb-1 block text-xs font-medium text-slate-600">
        {label}{required && <span className="ml-1 text-red-600">*</span>}
      </span>
      {multiline ? (
        <textarea
          rows={2}
          value={value}
          maxLength={maxLength}
          disabled={disabled}
          onChange={event => onChange(event.target.value)}
          className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm disabled:bg-slate-100 disabled:text-slate-500"
        />
      ) : (
        <input
          type={type}
          value={value}
          maxLength={maxLength}
          disabled={disabled}
          onChange={event => onChange(event.target.value)}
          className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm disabled:bg-slate-100 disabled:text-slate-500"
        />
      )}
    </label>
  );
}

function actionLabel(action: string) {
  if (action === 'MACHINE_LOCK_CONFIG_SAVED') return '保存锁配置';
  if (action === 'MACHINE_LOCK_PASSWORD_REVEALED') return '查看密码';
  if (action === 'MACHINE_LOCK_PASSWORD_COPIED') return '复制密码';
  return action;
}

export default function MachineLockManagement({
  supplierId,
  supplierCategory,
  products,
  canManage,
}: {
  supplierId: string;
  supplierCategory: string;
  products: MachineProduct[];
  canManage: boolean;
}) {
  const [machines, setMachines] = useState<SupplierMachine[]>([]);
  const [history, setHistory] = useState<SupplierMachineAuditEvent[]>([]);
  const [editingMachineId, setEditingMachineId] = useState('');
  const [machineForm, setMachineForm] = useState<MachineForm>(emptyMachine);
  const [machineVersion, setMachineVersion] = useState(0);
  const [locks, setLocks] = useState<LockDraft[]>([]);
  const [loading, setLoading] = useState(false);
  const [busyAction, setBusyAction] = useState('');
  const [message, setMessage] = useState('');
  const [errors, setErrors] = useState<string[]>([]);
  const [visibleUntil, setVisibleUntil] = useState(0);

  const equipmentSupplier = supplierCategory === '设备供应商';
  const activeProducts = useMemo(
    () => products.filter(product => product.status === 'active'),
    [products],
  );
  const selectedHistory = useMemo(
    () => history.filter(event =>
      !editingMachineId || event.machineId === editingMachineId),
    [editingMachineId, history],
  );

  function configureMachine(machine: SupplierMachine | null) {
    if (!machine) {
      setEditingMachineId('');
      setMachineForm(emptyMachine());
      setMachineVersion(0);
      setLocks([]);
      setErrors([]);
      return;
    }
    setEditingMachineId(machine.id);
    setMachineForm({
      clientDraftId: machine.id,
      supplierProductId: machine.supplierProductId ?? '',
      name: machine.name,
      model: machine.model,
      serialNo: machine.serialNo,
      purchaseOrderRef: machine.purchaseOrderRef,
      notes: machine.notes,
      lockEnabled: machine.lockEnabled,
    });
    setMachineVersion(machine.version);
    setLocks(machine.locks.map(lock => ({
      id: lock.id,
      sequence: lock.sequence,
      lockedAt: isoToShanghaiInput(lock.lockedAt),
      note: lock.note,
      saved: true,
      passwordToken: '',
      visiblePassword: '',
    })));
    setErrors([]);
  }

  async function loadMachines(preferredId = editingMachineId, reselect = false) {
    if (!equipmentSupplier) {
      setMachines([]);
      setHistory([]);
      return;
    }
    setLoading(true);
    try {
      const response = await fetch(
        `/api/commercial-documents/suppliers/${encodeURIComponent(supplierId)}/machines`,
        { cache: 'no-store' },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) {
        throw new Error(json?.message || '机器系统锁读取失败');
      }
      const rows = (json.machines ?? []) as SupplierMachine[];
      setMachines(rows);
      setHistory((json.history ?? []) as SupplierMachineAuditEvent[]);
      const target = preferredId
        ? rows.find(machine => machine.id === preferredId)
        : rows[0];
      if (reselect && target) configureMachine(target);
    } catch (error) {
      setMessage(error instanceof Error ? error.message : '机器系统锁读取失败');
    } finally {
      setLoading(false);
    }
  }

  useEffect(() => {
    if (!equipmentSupplier) {
      setMachines([]);
      setHistory([]);
      return;
    }
    setEditingMachineId('');
    setMachineForm(emptyMachine());
    setMachineVersion(0);
    setLocks([]);
    setMessage('');
    void loadMachines('', true);
  }, [equipmentSupplier, supplierId]);

  useEffect(() => {
    if (!visibleUntil) return;
    const timer = window.setTimeout(() => {
      setLocks(previous => previous.map(lock => ({
        ...lock,
        visiblePassword: '',
      })));
      setVisibleUntil(0);
    }, Math.max(0, visibleUntil - Date.now()));
    return () => window.clearTimeout(timer);
  }, [visibleUntil]);

  function selectMachine(machine: SupplierMachine) {
    configureMachine(machine);
    setMessage('');
  }

  function startNewMachine() {
    configureMachine(null);
    setMessage('正在新增机器记录');
  }

  function setLockEnabled(enabled: boolean) {
    if (!enabled && machineForm.lockEnabled && editingMachineId) {
      const confirmed = window.confirm(
        '确定关闭这台机器的系统锁吗？已保存的锁定计划和密码历史会保留并记录审计。',
      );
      if (!confirmed) return;
    }
    setMachineForm(previous => ({ ...previous, lockEnabled: enabled }));
    setLocks(enabled ? current => current.length > 0 ? current : [emptyLock(1)] : []);
  }

  function addLock() {
    setLocks(current => {
      if (current.length >= 3) return current;
      return [...current, emptyLock(current.length + 1)];
    });
  }

  function removeLastLock() {
    const lock = locks[locks.length - 1];
    if (!lock) return;
    if (lock.id && !window.confirm('确定移除最后一道已保存的系统锁吗？操作会写入审计历史。')) {
      return;
    }
    setLocks(current => current.slice(0, -1));
  }

  function updateLock(index: number, patch: Partial<LockDraft>) {
    setLocks(current => current.map((lock, rowIndex) =>
      rowIndex === index ? { ...lock, ...patch } : lock));
  }

  async function generatePassword(index: number) {
    if (!canManage || busyAction) return;
    const current = locks[index];
    if (!current) return;
    if (current.id && !window.confirm(
      '确定重新生成这道系统锁的密码吗？旧密码会失效，变更会记录操作人和时间。',
    )) {
      return;
    }
    setBusyAction(`generate-${index}`);
    setErrors([]);
    try {
      for (let attempt = 0; attempt < 4; attempt += 1) {
        const response = await fetch(
          `/api/commercial-documents/suppliers/${encodeURIComponent(supplierId)}/machines/generate-password`,
          {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
              machineId: editingMachineId || '',
              clientDraftId: machineForm.clientDraftId,
              sequence: current.sequence,
            }),
          },
        );
        const json = await response.json().catch(() => null);
        if (!response.ok || !json?.ok) {
          throw new Error(json?.message || '密码生成失败');
        }
        const password = String(json.password ?? '');
        const duplicate = locks.some((lock, rowIndex) =>
          rowIndex !== index && lock.visiblePassword === password);
        if (duplicate) continue;
        updateLock(index, {
          passwordToken: String(json.passwordToken ?? ''),
          visiblePassword: password,
        });
        setVisibleUntil(Date.now() + 30_000);
        setMessage(`第 ${current.sequence} 道系统锁密码已生成，保存前不会离开当前浏览器`);
        return;
      }
      throw new Error('随机密码重复，请重新生成');
    } catch (error) {
      setErrors([error instanceof Error ? error.message : '密码生成失败']);
    } finally {
      setBusyAction('');
    }
  }

  async function accessSavedPassword(action: 'REVEAL' | 'COPY', lock: LockDraft) {
    if (!editingMachineId || !lock.id) {
      return lock.visiblePassword;
    }
    const response = await fetch(
      `/api/commercial-documents/suppliers/${encodeURIComponent(supplierId)}`
      + `/machines/${encodeURIComponent(editingMachineId)}`
      + `/locks/${encodeURIComponent(lock.id)}/password`,
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action, requestId: crypto.randomUUID() }),
      },
    );
    const json = await response.json().catch(() => null);
    if (!response.ok || !json?.ok) {
      throw new Error(json?.message || '密码访问失败');
    }
    return String(json.password ?? '');
  }

  async function revealPassword(index: number) {
    const lock = locks[index];
    if (!lock || busyAction) return;
    if (lock.visiblePassword) {
      updateLock(index, { visiblePassword: '' });
      return;
    }
    setBusyAction(`reveal-${index}`);
    setErrors([]);
    try {
      if (lock.passwordToken && !lock.visiblePassword) {
        throw new Error('新密码已隐藏，请先保存；保存后可再次通过权限校验查看，或重新生成');
      }
      const password = lock.passwordToken
        ? lock.visiblePassword
        : await accessSavedPassword('REVEAL', lock);
      if (!password) throw new Error('未找到当前有效密码');
      updateLock(index, { visiblePassword: password });
      setVisibleUntil(Date.now() + 30_000);
    } catch (error) {
      setErrors([error instanceof Error ? error.message : '密码查看失败']);
    } finally {
      setBusyAction('');
    }
  }

  async function copyPassword(index: number) {
    const lock = locks[index];
    if (!lock || busyAction) return;
    setBusyAction(`copy-${index}`);
    setErrors([]);
    try {
      let copiedAuditRecorded = false;
      let password = lock.visiblePassword;
      if (!password && !lock.passwordToken) {
        password = await accessSavedPassword('COPY', lock);
        copiedAuditRecorded = Boolean(lock.id);
      }
      if (!password) throw new Error('未找到当前有效密码');
      await navigator.clipboard.writeText(password);
      if (!copiedAuditRecorded && lock.id) {
        await accessSavedPassword('COPY', lock);
      }
      setMessage('密码已复制到剪贴板，请勿在公共设备长期保留');
    } catch (error) {
      setErrors([error instanceof Error ? error.message : '密码复制失败']);
    } finally {
      setBusyAction('');
    }
  }

  async function saveConfiguration() {
    if (!canManage || busyAction) return;
    setErrors([]);
    const validation = machineLockValidationErrors(
      machineForm.lockEnabled,
      locks.map(lock => ({
        sequence: lock.sequence,
        lockedAt: lock.lockedAt,
        hasPassword: Boolean(lock.id || lock.passwordToken),
        password: lock.visiblePassword || undefined,
      })),
    );
    if (!machineForm.name.trim()) validation.unshift('请填写机器名称');
    if (validation.length > 0) {
      setErrors(validation);
      return;
    }
    setBusyAction('save');
    setMessage('正在保存机器系统锁配置…');
    try {
      const response = await fetch(
        `/api/commercial-documents/suppliers/${encodeURIComponent(supplierId)}/machines`,
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            requestId: crypto.randomUUID(),
            machineId: editingMachineId || null,
            expectedVersion: machineVersion,
            machine: {
              clientDraftId: machineForm.clientDraftId,
              supplierProductId: machineForm.supplierProductId || null,
              name: machineForm.name.trim(),
              model: machineForm.model.trim(),
              serialNo: machineForm.serialNo.trim(),
              purchaseOrderRef: machineForm.purchaseOrderRef.trim(),
              notes: machineForm.notes.trim(),
              lockEnabled: machineForm.lockEnabled,
            },
            locks: machineForm.lockEnabled
              ? locks.map(lock => ({
                id: lock.id || null,
                sequence: lock.sequence,
                lockedAt: shanghaiInputToIso(lock.lockedAt),
                note: lock.note.trim(),
                passwordToken: lock.passwordToken || null,
              }))
              : [],
          }),
        },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) {
        throw new Error(json?.message || '机器系统锁保存失败');
      }
      const saved = json.machine as SupplierMachine;
      configureMachine(saved);
      await loadMachines(saved.id, false);
      setMessage(`机器 ${saved.machineNo} 的系统锁配置已保存`);
    } catch (error) {
      setErrors([error instanceof Error ? error.message : '机器系统锁保存失败']);
      setMessage('');
    } finally {
      setBusyAction('');
    }
  }

  if (!equipmentSupplier) return null;

  return (
    <section className="rounded-lg border border-slate-200 bg-white p-4">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 className="text-sm font-semibold text-slate-900">机器系统锁管理</h2>
          <p className="mt-1 text-xs text-slate-500">
            按具体机器实例维护最多三道锁定计划；这里仅保存配置，不会远程控制设备。
          </p>
        </div>
        <div className="flex flex-wrap gap-2">
          <button type="button" className="btn-secondary btn-sm"
            disabled={loading}
            onClick={() => { void loadMachines(editingMachineId, true); }}>
            {loading ? '读取中…' : '刷新记录'}
          </button>
          <button type="button" className="btn-primary btn-sm"
            disabled={!canManage}
            onClick={startNewMachine}>新增机器</button>
        </div>
      </div>

      {message && (
        <p role="status" className="mt-3 rounded-md border border-blue-200 bg-blue-50 p-3 text-xs text-blue-900">
          {message}
        </p>
      )}
      {errors.length > 0 && (
        <div role="alert" className="mt-3 rounded-md border border-red-200 bg-red-50 p-3 text-xs text-red-900">
          <ul className="list-disc pl-4">
            {errors.map(error => <li key={error}>{error}</li>)}
          </ul>
        </div>
      )}

      <div className="mt-4 grid gap-4 2xl:grid-cols-[260px_minmax(0,1fr)]">
        <div className="min-w-0">
          <div className="max-h-[620px] space-y-2 overflow-auto pr-1">
            {machines.map(machine => (
              <button
                key={machine.id}
                type="button"
                onClick={() => selectMachine(machine)}
                className={'w-full rounded-md border p-3 text-left ' + (
                  editingMachineId === machine.id
                    ? 'border-blue-400 bg-blue-50'
                    : 'border-slate-200 hover:bg-slate-50'
                )}>
                <div className="flex items-start justify-between gap-2">
                  <strong className="min-w-0 break-words text-sm text-slate-900">
                    {machine.name}
                  </strong>
                  <span className={'badge ' + (machine.lockEnabled ? 'badge-blue' : 'badge-gray')}>
                    {machine.lockEnabled ? `${machine.locks.length} 道锁` : '无锁'}
                  </span>
                </div>
                <p className="mt-1 break-words text-xs text-slate-500">
                  {machine.machineNo}
                </p>
                <p className="mt-1 break-words text-xs text-slate-500">
                  {[machine.model, machine.serialNo].filter(Boolean).join(' · ') || '未填写型号 / 序列号'}
                </p>
              </button>
            ))}
            {!loading && machines.length === 0 && (
              <p className="rounded-md border border-dashed border-slate-300 p-5 text-center text-xs text-slate-500">
                尚未建立机器记录
              </p>
            )}
          </div>
        </div>

        <div className="min-w-0 space-y-4">
          <div className="rounded-md border border-slate-200 p-3">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <h3 className="text-sm font-semibold text-slate-900">
                {editingMachineId
                  ? machines.find(machine => machine.id === editingMachineId)?.machineNo || '机器记录'
                  : '新增机器记录'}
              </h3>
              {editingMachineId && (
                <span className="text-[11px] text-slate-500">
                  配置版本 V{machineVersion}
                </span>
              )}
            </div>
            <div className="mt-3 grid gap-3 sm:grid-cols-2">
              <label className="block sm:col-span-2">
                <span className="mb-1 block text-xs font-medium text-slate-600">选择常用机器产品（可选）</span>
                <select
                  value={machineForm.supplierProductId}
                  onChange={event => {
                    const product = activeProducts.find(row => row.id === event.target.value);
                    setMachineForm(previous => ({
                      ...previous,
                      supplierProductId: event.target.value,
                      name: previous.name || product?.name || '',
                      model: previous.model || product?.spec_model || '',
                    }));
                  }}
                  className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm">
                  <option value="">不关联常用产品</option>
                  {activeProducts.map(product => (
                    <option key={product.id} value={product.id}>
                      {product.name} {product.spec_model ? `· ${product.spec_model}` : ''}
                    </option>
                  ))}
                </select>
              </label>
              <Field label="机器名称" required value={machineForm.name}
                onChange={value => setMachineForm(previous => ({ ...previous, name: value }))} />
              <Field label="型号" value={machineForm.model}
                onChange={value => setMachineForm(previous => ({ ...previous, model: value }))} />
              <Field label="序列号 / 出厂编号" value={machineForm.serialNo}
                onChange={value => setMachineForm(previous => ({ ...previous, serialNo: value }))} />
              <Field label="关联采购订单" value={machineForm.purchaseOrderRef}
                onChange={value => setMachineForm(previous => ({ ...previous, purchaseOrderRef: value }))} />
              <div className="sm:col-span-2">
                <Field label="备注" value={machineForm.notes} multiline maxLength={3000}
                  onChange={value => setMachineForm(previous => ({ ...previous, notes: value }))} />
              </div>
            </div>

            <div className="mt-3 flex flex-wrap items-center justify-between gap-3 rounded-md border border-slate-200 bg-slate-50 px-3 py-2">
              <div>
                <p className="text-xs font-semibold text-slate-800">是否需要带系统锁？</p>
                <p className="text-[11px] text-slate-500">默认不需要；开启后至少配置第一道锁。</p>
              </div>
              <div className="flex rounded-md border border-slate-300 bg-white p-0.5" role="group" aria-label="系统锁开关">
                <button type="button"
                  className={'rounded px-3 py-1.5 text-xs font-medium ' + (
                    !machineForm.lockEnabled ? 'bg-slate-800 text-white' : 'text-slate-600'
                  )}
                  onClick={() => setLockEnabled(false)}>
                  不需要
                </button>
                <button type="button"
                  className={'rounded px-3 py-1.5 text-xs font-medium ' + (
                    machineForm.lockEnabled ? 'bg-blue-700 text-white' : 'text-slate-600'
                  )}
                  onClick={() => setLockEnabled(true)}>
                  需要
                </button>
              </div>
            </div>
          </div>

          {machineForm.lockEnabled && (
            <div className="space-y-3">
              {locks.map((lock, index) => (
                <div key={lock.sequence} className="rounded-md border border-slate-200 p-3">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <div className="flex items-center gap-2">
                      <span className="inline-flex h-7 min-w-7 items-center justify-center rounded-full bg-blue-100 px-2 text-xs font-semibold text-blue-900">
                        {lock.sequence}
                      </span>
                      <strong className="text-sm text-slate-900">
                        第 {['一','二','三'][index]} 道系统锁
                      </strong>
                    </div>
                    {index === locks.length - 1 && index > 0 && (
                      <button type="button"
                        className="text-xs font-medium text-red-700 hover:text-red-800"
                        onClick={removeLastLock}>
                        移除本道锁
                      </button>
                    )}
                  </div>
                  <div className="mt-3 grid gap-3 2xl:grid-cols-2">
                    <label className="block min-w-0">
                      <span className="mb-1 block text-xs font-medium text-slate-600">
                        锁定时间（中国时间）<span className="ml-1 text-red-600">*</span>
                      </span>
                      <input type="datetime-local" value={lock.lockedAt}
                        onChange={event => updateLock(index, { lockedAt: event.target.value })}
                        className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm" />
                    </label>
                    <Field label="备注" value={lock.note} maxLength={1000}
                      onChange={value => updateLock(index, { note: value })} />
                  </div>
                  <div className="mt-3 rounded-md border border-slate-200 bg-slate-50 p-3">
                    <div className="flex flex-wrap items-center justify-between gap-3">
                      <div className="min-w-0">
                        <p className="text-[11px] font-medium text-slate-500">8 位数字密码</p>
                        <p className="mt-1 font-mono text-lg font-semibold tracking-[0.18em] text-slate-950">
                          {lock.visiblePassword || (lock.id ? '********' : '---- ----')}
                        </p>
                        <p className="mt-1 text-[11px] text-slate-500">
                          {lock.passwordToken
                            ? '新密码待保存'
                            : lock.id
                              ? '已加密保存'
                              : '尚未生成'}
                        </p>
                      </div>
                      <div className="flex flex-wrap gap-2">
                        <button type="button" className="btn-secondary btn-sm"
                          disabled={busyAction !== '' || !canManage}
                          onClick={() => { void generatePassword(index); }}>
                          {busyAction === `generate-${index}`
                            ? '生成中…'
                            : lock.id ? '重新生成' : '生成密码'}
                        </button>
                        <button type="button" className="btn-secondary btn-sm"
                          disabled={busyAction !== '' || !canManage || (!lock.id && !lock.passwordToken)}
                          onClick={() => { void revealPassword(index); }}>
                          {busyAction === `reveal-${index}`
                            ? '校验中…'
                            : lock.visiblePassword ? '隐藏密码' : '查看密码'}
                        </button>
                        <button type="button" className="btn-secondary btn-sm"
                          disabled={busyAction !== '' || !canManage || (!lock.id && !lock.passwordToken)}
                          onClick={() => { void copyPassword(index); }}>
                          {busyAction === `copy-${index}` ? '复制中…' : '复制密码'}
                        </button>
                      </div>
                    </div>
                    <p className="mt-2 text-[11px] text-slate-500">
                      查看后 30 秒自动隐藏；查看和复制都会记录审核日志。
                    </p>
                  </div>
                </div>
              ))}
              {locks.length < 3 && (
                <button type="button" className="btn-secondary btn-sm"
                  onClick={addLock}>
                  + 添加第{['二','三'][locks.length - 1]}道锁
                </button>
              )}
            </div>
          )}

          <div className="flex flex-wrap items-center justify-between gap-3 border-t border-slate-200 pt-3">
            <p className="text-[11px] text-slate-500">
              保存只更新 HongdaOS 配置，不会自动锁机、解锁或写入 PLC。
            </p>
            <button type="button" className="btn-primary"
              disabled={busyAction !== '' || !canManage}
              onClick={() => { void saveConfiguration(); }}>
              {busyAction === 'save' ? '保存中…' : '保存系统锁配置'}
            </button>
          </div>
        </div>
      </div>

      {editingMachineId && (
        <div className="mt-5 border-t border-slate-200 pt-3">
          <h3 className="text-xs font-semibold text-slate-800">该机器操作历史</h3>
          <div className="mt-2 max-h-52 space-y-1 overflow-auto">
            {selectedHistory.map(event => (
              <div key={event.id}
                className="flex flex-wrap items-center justify-between gap-2 rounded border border-slate-100 px-2 py-1.5 text-[11px]">
                <span className="font-medium text-slate-700">{actionLabel(event.action)}</span>
                <span className="text-slate-500">
                  {event.actorName} · {lockedAtShanghai(event.createdAt)}
                </span>
              </div>
            ))}
            {selectedHistory.length === 0 && (
              <p className="py-3 text-center text-xs text-slate-500">暂无操作历史</p>
            )}
          </div>
        </div>
      )}
    </section>
  );
}
