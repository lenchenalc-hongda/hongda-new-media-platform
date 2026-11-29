'use client';

import { useCallback, useEffect, useRef, useState } from 'react';
import {
  fetchWosAssignment,
  fetchWosWorkshopRoster,
  submitWosAssignment,
  type WosAssignmentView,
  type WosProductionAssignment,
  type WosWorkshopWorker,
} from '@/lib/workshop-orders/production-assignment-client';
import {
  isWosAssignmentGetResult,
  isWosAssignmentSaveResult,
  isWosPrimaryWorkerRoleEligible,
  isWosWorkerListResult,
  isWosWorkerSaveResult,
  wosWorkerRoleLabel,
} from '@/lib/workshop-orders/production-assignment-contract';
import type {
  WosSaveAssignmentOperation,
  WosWorkshopWorkerRole,
} from '@/lib/workshop-orders/production-assignment-contract';

export interface AssignmentOrder {
  readonly id: string;
  readonly order_number: string;
  readonly product_name: string;
  readonly current_batch_quantity: number;
  readonly version: number;
  readonly version_label: string;
  readonly workflow_status: string;
}

const workerRoles: readonly {
  readonly value: WosWorkshopWorkerRole;
  readonly label: string;
}[] = [
  { value: 'MACHINE_OPERATOR', label: '机长' },
  { value: 'PRODUCTION_WORKER', label: '普工' },
  { value: 'TECHNICIAN', label: '技术员' },
  { value: 'TEMPORARY', label: '临时工' },
  { value: 'WORKSHOP_SUPERVISOR', label: '车间主管' },
  { value: 'QC_SUPERVISOR', label: 'QC 主管' },
  { value: 'QUALITY_INSPECTOR', label: '品质员' },
];

function when(value: string | null | undefined): string {
  if (!value) return '未记录';
  const date = new Date(value);
  return Number.isFinite(date.getTime())
    ? date.toLocaleString('zh-CN', {
        year: 'numeric',
        month: '2-digit',
        day: '2-digit',
        hour: '2-digit',
        minute: '2-digit',
      })
    : value;
}

function WorkerName({
  worker,
}: {
  readonly worker: WosWorkshopWorker | null | undefined;
}) {
  return worker
    ? <span>{worker.employeeName}（{wosWorkerRoleLabel(worker.workerRole)}）</span>
    : <span className="text-gray-500">未分配</span>;
}

function AssignmentSummary({
  assignment,
}: {
  readonly assignment: WosProductionAssignment | null;
}) {
  if (!assignment) {
    return <p className="text-xs text-amber-800">当前版本尚未完成生产人员分派。</p>;
  }
  return (
    <div className="space-y-1 text-xs text-gray-700">
      <p>主负责人：<WorkerName worker={assignment.primaryWorker} /></p>
      <p>
        协助人员：{assignment.assistantWorkers.length > 0
          ? assignment.assistantWorkers.map(worker => worker.employeeName).join('、')
          : '无'}
      </p>
      <p>订单版本：{assignment.versionLabel} / v{assignment.orderVersion}</p>
      <p>分派确认：{when(assignment.assignedAt)}</p>
      <p>
        分派操作人：{assignment.assignedByProfile?.fullName
          || assignment.assignedByProfileId}
      </p>
      {assignment.changeReason && <p>最近说明：{assignment.changeReason}</p>}
    </div>
  );
}

export function WorkshopRosterManager({
  writeEnabled,
  onChanged = () => {},
}: {
  readonly writeEnabled: boolean;
  readonly onChanged?: () => void;
}) {
  const [workers, setWorkers] = useState<readonly WosWorkshopWorker[]>([]);
  const [search, setSearch] = useState('');
  const [editing, setEditing] = useState<WosWorkshopWorker | null>(null);
  const [name, setName] = useState('');
  const [code, setCode] = useState('');
  const [role, setRole] = useState<WosWorkshopWorkerRole>('MACHINE_OPERATOR');
  const [active, setActive] = useState(true);
  const [notes, setNotes] = useState('');
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const pending = useRef<{ fingerprint: string; requestId: string } | null>(null);

  const load = useCallback(async (term = search) => {
    setLoading(true);
    setMessage('');
    try {
      const result = await fetchWosWorkshopRoster(term);
      if (!result.ok || result.code !== 'OK'
        || !isWosWorkerListResult(result.data)) {
        setWorkers([]);
        setMessage('人员名单读取失败：' + result.code);
        return;
      }
      const data = result.data as { workers: readonly WosWorkshopWorker[] };
      setWorkers(data.workers);
    } catch {
      setWorkers([]);
      setMessage('人员名单网络读取失败。');
    } finally {
      setLoading(false);
    }
  }, [search]);

  useEffect(() => { void load(''); }, []);

  function resetForm(): void {
    setEditing(null);
    setName('');
    setCode('');
    setRole('MACHINE_OPERATOR');
    setActive(true);
    setNotes('');
    setMessage('');
  }

  function editWorker(worker: WosWorkshopWorker): void {
    setEditing(worker);
    setName(worker.employeeName);
    setCode(worker.employeeCode ?? '');
    setRole(worker.workerRole);
    setActive(worker.isActive);
    setNotes(worker.notes ?? '');
    setMessage('');
  }

  async function saveWorker(nextActive = active): Promise<void> {
    if (busy || !writeEnabled) return;
    const payload = {
      action: 'SAVE_WORKER' as const,
      workerId: editing?.id ?? null,
      employeeName: name.trim(),
      employeeCode: code.trim() || null,
      workerRole: role,
      isActive: nextActive,
      notes: notes.trim() || null,
    };
    if (payload.employeeName.length < 1) {
      setMessage('请填写员工姓名。');
      return;
    }
    const fingerprint = JSON.stringify(payload);
    const requestId = pending.current?.fingerprint === fingerprint
      ? pending.current.requestId
      : crypto.randomUUID();
    pending.current = { fingerprint, requestId };
    setBusy(true);
    setMessage('正在保存车间人员名单...');
    try {
      const result = await submitWosAssignment({ ...payload, requestId });
      if (!result.ok || result.code !== 'WOS_V1_WORKER_SAVED'
        || !isWosWorkerSaveResult(result.data)) {
        setMessage('人员未保存：' + result.code);
        return;
      }
      pending.current = null;
      resetForm();
      setMessage('人员名单已保存。');
      await load(search);
      onChanged();
    } catch {
      setMessage('网络结果未知；保持内容不变重试会复用请求 ID。');
    } finally {
      setBusy(false);
    }
  }

  async function toggleWorker(worker: WosWorkshopWorker): Promise<void> {
    if (busy || !writeEnabled) return;
    const payload = {
      action: 'SAVE_WORKER' as const,
      workerId: worker.id,
      employeeName: worker.employeeName,
      employeeCode: worker.employeeCode,
      workerRole: worker.workerRole,
      isActive: !worker.isActive,
      notes: worker.notes,
    };
    const fingerprint = JSON.stringify(payload);
    const requestId = pending.current?.fingerprint === fingerprint
      ? pending.current.requestId
      : crypto.randomUUID();
    pending.current = { fingerprint, requestId };
    setBusy(true);
    setMessage(worker.isActive ? '正在停用人员...' : '正在启用人员...');
    try {
      const result = await submitWosAssignment({ ...payload, requestId });
      if (!result.ok || result.code !== 'WOS_V1_WORKER_SAVED'
        || !isWosWorkerSaveResult(result.data)) {
        setMessage('人员状态未保存：' + result.code);
        return;
      }
      pending.current = null;
      await load(search);
      onChanged();
    } catch {
      setMessage('网络结果未知；保持内容不变重试会复用请求 ID。');
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="space-y-3 rounded-lg border border-slate-300 bg-white p-4">
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div>
          <h2 className="text-sm font-semibold text-slate-950">车间人员管理</h2>
          <p className="mt-1 text-xs text-slate-600">
            这里只记录生产任务分配，不代表员工本人登录、接受任务或开工。
          </p>
        </div>
        <button type="button" onClick={() => { void load(search); }}
          disabled={loading}
          className="min-h-10 rounded-md border border-slate-300 px-3 text-xs font-medium disabled:opacity-50">
          {loading ? '读取中...' : '刷新名单'}
        </button>
      </div>
      <div className="grid gap-2 sm:grid-cols-[1fr_auto]">
        <input value={search} onChange={event => setSearch(event.target.value)}
          placeholder="按姓名或员工编号查找"
          className="min-h-10 rounded-md border border-slate-300 px-3 text-sm" />
        <button type="button" onClick={() => { void load(search); }}
          className="min-h-10 rounded-md bg-slate-900 px-4 text-xs font-semibold text-white">
          查找
        </button>
      </div>
      {message && <p role="status" className="rounded-md bg-amber-50 p-2 text-xs text-amber-950">{message}</p>}
      <div className="grid gap-2 sm:grid-cols-2">
        <label className="text-xs font-medium text-slate-800">
          员工姓名
          <input value={name} onChange={event => setName(event.target.value)}
            disabled={busy || !writeEnabled} maxLength={80}
            className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm disabled:bg-slate-100" />
        </label>
        <label className="text-xs font-medium text-slate-800">
          员工编号（可选）
          <input value={code} onChange={event => setCode(event.target.value)}
            disabled={busy || !writeEnabled} maxLength={40}
            className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm disabled:bg-slate-100" />
        </label>
        <label className="text-xs font-medium text-slate-800">
          工作岗位
          <select value={role} onChange={event => setRole(event.target.value as WosWorkshopWorkerRole)}
            disabled={busy || !writeEnabled}
            className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm disabled:bg-slate-100">
            {workerRoles.map(item => <option key={item.value} value={item.value}>{item.label}</option>)}
          </select>
        </label>
        <label className="text-xs font-medium text-slate-800">
          当前状态
          <select value={active ? 'ACTIVE' : 'INACTIVE'}
            onChange={event => setActive(event.target.value === 'ACTIVE')}
            disabled={busy || !writeEnabled}
            className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm disabled:bg-slate-100">
            <option value="ACTIVE">在职</option>
            <option value="INACTIVE">停用</option>
          </select>
        </label>
      </div>
      <label className="block text-xs font-medium text-slate-800">
        备注（可选，不填写私人联系方式）
        <textarea value={notes} onChange={event => setNotes(event.target.value)}
          disabled={busy || !writeEnabled} maxLength={500} rows={2}
          className="mt-1 w-full rounded-md border border-slate-300 p-2 text-sm disabled:bg-slate-100" />
      </label>
      <div className="flex flex-wrap gap-2">
        <button type="button" onClick={() => { void saveWorker(); }}
          disabled={busy || !writeEnabled || name.trim().length === 0}
          className="min-h-10 rounded-md bg-slate-900 px-4 text-xs font-semibold text-white disabled:opacity-40">
          {busy ? '保存中...' : editing ? '保存人员修改' : '新增人员'}
        </button>
        {editing && (
          <button type="button" onClick={resetForm} disabled={busy}
            className="min-h-10 rounded-md border border-slate-300 px-4 text-xs font-medium">
            取消编辑
          </button>
        )}
      </div>
      <div className="divide-y divide-slate-100 border-t border-slate-200">
        {workers.length === 0
          ? <p className="py-3 text-xs text-slate-600">暂无人员，请先新增实际车间员工。</p>
          : workers.map(worker => (
            <div key={worker.id} className="flex flex-wrap items-center justify-between gap-2 py-3">
              <div className="min-w-0">
                <p className="text-sm font-medium text-slate-900">
                  {worker.employeeName} · {wosWorkerRoleLabel(worker.workerRole)}
                </p>
                <p className="mt-1 text-xs text-slate-600">
                  {worker.employeeCode ? `编号 ${worker.employeeCode} · ` : ''}
                  {worker.isActive ? '在职' : '已停用'}
                  {worker.notes ? ` · ${worker.notes}` : ''}
                </p>
              </div>
              <div className="flex gap-2">
                <button type="button" onClick={() => editWorker(worker)}
                  disabled={busy || !writeEnabled}
                  className="min-h-9 rounded-md border border-slate-300 px-3 text-xs font-medium disabled:opacity-40">
                  编辑
                </button>
                <button type="button"
                  onClick={() => { void toggleWorker(worker); }}
                  disabled={busy || !writeEnabled}
                  className="min-h-9 rounded-md border border-amber-300 px-3 text-xs font-medium text-amber-900 disabled:opacity-40">
                  {worker.isActive ? '停用' : '启用'}
                </button>
              </div>
            </div>
          ))}
      </div>
    </section>
  );
}

export default function ProductionAssignmentPanel({
  order,
  surface,
  writeEnabled,
  onChanged,
}: {
  readonly order: AssignmentOrder;
  readonly surface: 'office' | 'workshop';
  readonly writeEnabled: boolean;
  readonly onChanged: () => void;
}) {
  const [view, setView] = useState<WosAssignmentView | null>(null);
  const [loading, setLoading] = useState(true);
  const [message, setMessage] = useState('');
  const [editorOpen, setEditorOpen] = useState(false);
  const [primaryId, setPrimaryId] = useState('');
  const [assistantIds, setAssistantIds] = useState<readonly string[]>([]);
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const pending = useRef<{ fingerprint: string; requestId: string } | null>(null);

  const load = useCallback(async (signal?: AbortSignal) => {
    setLoading(true);
    setMessage('');
    try {
      const result = await fetchWosAssignment(order.id, signal);
      if (signal?.aborted) return;
      if (!result.ok || result.code !== 'OK'
        || !isWosAssignmentGetResult(result.data)) {
        setView(null);
        setMessage('生产人员分派读取失败：' + result.code);
        return;
      }
      const next = result.data as WosAssignmentView;
      setView(next);
      setPrimaryId(next.assignment?.primaryWorker.id
        ?? next.staleAssignment?.primaryWorker.id
        ?? '');
      setAssistantIds(next.assignment?.assistantWorkers.map(worker => worker.id)
        ?? next.staleAssignment?.assistantWorkers.map(worker => worker.id)
        ?? []);
      setEditorOpen(next.status !== 'CURRENT');
    } catch {
      if (signal?.aborted) return;
      setView(null);
      setMessage('生产人员分派网络读取失败。');
    } finally {
      setLoading(false);
    }
  }, [order.id, order.version, order.version_label]);

  useEffect(() => {
    const controller = new AbortController();
    void load(controller.signal);
    return () => controller.abort();
  }, [load]);

  const activeWorkers = view?.workers.filter(worker => worker.isActive) ?? [];
  const primaryCandidates = activeWorkers.filter(
    worker => isWosPrimaryWorkerRoleEligible(worker.workerRole),
  );
  const current = view?.assignment ?? null;
  const stale = view?.staleAssignment ?? null;
  const editable = surface === 'workshop' && Boolean(view?.canEdit && writeEnabled);
  const needsReason = Boolean(current || stale);

  function toggleAssistant(workerId: string): void {
    setAssistantIds(current =>
      current.includes(workerId)
        ? current.filter(id => id !== workerId)
        : [...current, workerId]);
  }

  async function save(): Promise<void> {
    if (busy || !editable || !view || !primaryId) return;
    if (needsReason && reason.trim().length < 5) {
      setMessage('换人或重新确认时必须填写至少 5 个字的调整原因。');
      return;
    }
    const operation: Omit<WosSaveAssignmentOperation, 'requestId'> = {
      action: 'SAVE_ASSIGNMENT' as const,
      orderId: order.id,
      expectedOrderVersion: order.version,
      expectedVersionLabel: order.version_label,
      expectedAssignmentRevision: current?.assignmentRevision
        ?? stale?.assignmentRevision ?? 0,
      primaryWorkerId: primaryId,
      assistantWorkerIds: [...assistantIds],
      changeReason: reason.trim() || null,
    };
    const fingerprint = JSON.stringify(operation);
    const requestId = pending.current?.fingerprint === fingerprint
      ? pending.current.requestId
      : crypto.randomUUID();
    const request: WosSaveAssignmentOperation = { ...operation, requestId };
    pending.current = { fingerprint, requestId };
    setBusy(true);
    setMessage('正在原子保存人员分派并写入历史回执...');
    try {
      const result = await submitWosAssignment(request);
      if (!result.ok || result.code !== 'WOS_V1_ASSIGNMENT_SAVED'
        || !isWosAssignmentSaveResult(result.data, request)) {
        setMessage('人员分派未保存：' + result.code);
        return;
      }
      pending.current = null;
      setReason('');
      setMessage('生产人员分派已保存；订单核心版本和签认未被修改。');
      setEditorOpen(false);
      await load();
      onChanged();
    } catch {
      setMessage('网络结果未知；保持内容不变重试会复用请求 ID。');
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="mt-3 space-y-3 border-t border-slate-300 pt-3">
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div>
          <h3 className="text-sm font-semibold text-slate-950">车间生产安排</h3>
          <p className="mt-1 text-xs text-slate-600">
            {order.order_number} · {order.product_name} · {order.version_label}/v{order.version}
            {' '}· 本批 {order.current_batch_quantity}
          </p>
        </div>
        <span className="rounded-full border border-slate-200 bg-slate-50 px-2 py-1 text-xs font-medium text-slate-800">
          {view?.status === 'CURRENT'
            ? '当前版本已确认'
            : view?.status === 'REASSIGNMENT_REQUIRED'
              ? '人员分派待重新确认'
              : view?.status === 'UNASSIGNED'
                ? '未分配'
                : '读取中'}
        </span>
      </div>
      {loading && <p className="text-xs text-slate-600">正在读取当前分派...</p>}
      {message && <p role="status" className="rounded-md bg-slate-50 p-2 text-xs text-slate-800">{message}</p>}
      {view?.status === 'REASSIGNMENT_REQUIRED' && (
        <p className="rounded-md border border-amber-200 bg-amber-50 p-2 text-xs text-amber-950">
          订单版本已变化。旧版本人员记录保留，请车间主管重新确认当前版本人员和调整原因。
        </p>
      )}
      {current && <AssignmentSummary assignment={current} />}
      {!current && stale && (
        <details className="rounded-md border border-amber-200 bg-amber-50 p-2 text-xs text-amber-950">
          <summary className="cursor-pointer font-medium">查看上一版本人员安排</summary>
          <div className="mt-2"><AssignmentSummary assignment={stale} /></div>
        </details>
      )}
      {!current && !stale && <p className="text-xs text-amber-800">当前订单尚未分配生产人员。</p>}
      {editable && (
        <div className="space-y-2 rounded-md border border-slate-200 p-3">
          {editorOpen ? (
            <>
              <label className="block text-xs font-medium text-slate-800">
                主负责人
                <select value={primaryId} onChange={event => setPrimaryId(event.target.value)}
                  disabled={busy}
                  className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm">
                  <option value="">请选择主负责人</option>
                  {activeWorkers.length === 0 && (
                    <option value="__no_workers" disabled>
                      请先在车间人员管理新增在职员工
                    </option>
                  )}
                  {primaryCandidates.length === 0 && activeWorkers.length > 0 && (
                    <option value="__no_operators" disabled>
                      当前没有具备机长资格的在职员工
                    </option>
                  )}
                  {primaryCandidates.map(worker => (
                    <option key={worker.id} value={worker.id}>
                      {worker.employeeName} · {wosWorkerRoleLabel(worker.workerRole)}
                      {worker.employeeCode ? ` · ${worker.employeeCode}` : ''}
                    </option>
                  ))}
                </select>
                <p className="mt-1 text-[11px] text-slate-500">
                  主负责人仅可选择机长；其他岗位可作为协助人员参与订单。
                </p>
              </label>
              <div>
                <p className="text-xs font-medium text-slate-800">协助人员（可多选）</p>
                <div className="mt-1 grid gap-1 sm:grid-cols-2">
                  {activeWorkers.filter(worker => worker.id !== primaryId).map(worker => (
                    <label key={worker.id} className="flex min-h-9 items-center gap-2 rounded border border-slate-200 px-2 text-xs text-slate-800">
                      <input type="checkbox"
                        checked={assistantIds.includes(worker.id)}
                        onChange={() => toggleAssistant(worker.id)}
                        disabled={busy}
                        className="h-4 w-4" />
                      <span>{worker.employeeName} · {wosWorkerRoleLabel(worker.workerRole)}</span>
                    </label>
                  ))}
                </div>
              </div>
              <label className="block text-xs font-medium text-slate-800">
                {needsReason ? '调整原因（至少 5 个字）' : '分派备注（可选）'}
                <textarea rows={2} maxLength={500} value={reason}
                  onChange={event => setReason(event.target.value)}
                  disabled={busy}
                  className="mt-1 w-full rounded-md border border-slate-300 p-2 text-sm" />
              </label>
              <div className="flex flex-wrap gap-2">
                <button type="button" onClick={() => { void save(); }}
                  disabled={busy || !primaryId || (needsReason && reason.trim().length < 5)}
                  className="min-h-10 rounded-md bg-slate-900 px-4 text-xs font-semibold text-white disabled:opacity-40">
                  {busy ? '保存中...' : needsReason ? '确认调整分派' : '确认分派'}
                </button>
                {current && <button type="button" onClick={() => setEditorOpen(false)}
                  disabled={busy}
                  className="min-h-10 rounded-md border border-slate-300 px-4 text-xs font-medium">
                  取消
                </button>}
              </div>
            </>
          ) : (
            <button type="button" onClick={() => setEditorOpen(true)}
              className="min-h-10 rounded-md border border-slate-500 px-4 text-xs font-semibold text-slate-900">
              调整人员
            </button>
          )}
        </div>
      )}
      {!view?.canEdit && !loading && (
        <p className="text-xs text-slate-600">当前角色或订单状态只读，不能修改生产人员。</p>
      )}
      {view && view.history.length > 0 && (
        <details className="rounded-md border border-slate-200 p-2 text-xs text-slate-700">
          <summary className="cursor-pointer font-medium">查看分派历史（{view.history.length}）</summary>
          <ul className="mt-2 space-y-2">
            {view.history.map(history => (
              <li key={history.id} className="rounded border border-slate-100 bg-slate-50 p-2">
                <p className="font-medium text-slate-900">
                  {history.versionLabel}/v{history.orderVersion} · {history.newPrimaryWorker.employeeName}
                </p>
                <p className="mt-1">
                  原主负责人：{history.previousPrimaryWorker?.employeeName ?? '无'}
                  {' '}→ 新主负责人：{history.newPrimaryWorker.employeeName}
                </p>
                <p className="mt-1">
                  协助：{history.newAssistantWorkers.map(worker => worker.employeeName).join('、') || '无'}
                </p>
                <p className="mt-1">
                  {when(history.createdAt)} · {history.actorProfile?.fullName || history.actorProfileId}
                  {history.changeReason ? ` · ${history.changeReason}` : ''}
                </p>
              </li>
            ))}
          </ul>
        </details>
      )}
      <p className="text-xs text-red-800">
        仅记录实际人员安排；员工无需登录，系统不会把分派当作本人签认或开工。canStart=false。
      </p>
    </section>
  );
}
