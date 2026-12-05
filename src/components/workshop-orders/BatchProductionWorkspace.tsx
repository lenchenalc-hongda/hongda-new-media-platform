'use client';

import { useEffect, useMemo, useState } from 'react';
import {
  fetchWosBatchProduction,
  submitWosBatchProduction,
} from '@/lib/workshop-orders/batch-delivery-production-client';
import {
  isWosBatchOrderView,
  isWosBatchWorkspaceResult,
  type WosBatchOrderView,
  type WosBatchProductionOperation,
  type WosBatchProductionStage,
  type WosBatchTaskView,
  type WosBatchWorkspaceResult,
} from '@/lib/workshop-orders/batch-delivery-production-contract';
import {
  fetchWosSchedulingResources,
  type WosProductionMachine,
  type WosSchedulingWorker,
} from '@/lib/workshop-orders/scheduling-client';

type Action = (
  operation: WosBatchProductionOperation,
) => Promise<Record<string, unknown> | null>;

const STAGES: readonly {
  readonly value: WosBatchProductionStage;
  readonly label: string;
}[] = [
  { value: 'ALL', label: '全部' },
  { value: 'WAITING_MATERIAL', label: '待物料' },
  { value: 'MATERIAL_READY', label: '物料齐套' },
  { value: 'SCHEDULED', label: '已排产' },
  { value: 'RELEASED', label: '已放行' },
  { value: 'IN_PRODUCTION', label: '生产中' },
  { value: 'PAUSED', label: '暂停保机' },
  { value: 'PENDING_SHIPMENT', label: '待出货' },
  { value: 'DELIVERY_COMPLETE', label: '待结案' },
  { value: 'CLOSED', label: '已关闭' },
];

function uuid(): string {
  return crypto.randomUUID();
}

function nowIso(): string {
  return new Date().toISOString();
}

function tomorrowDate(): string {
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Shanghai',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).formatToParts(new Date(Date.now() + 86400000));
  const map = Object.fromEntries(parts.map(part => [part.type, part.value]));
  return `${map.year}-${map.month}-${map.day}`;
}

function taskStatusLabel(status: string): string {
  const labels: Record<string, string> = {
    DRAFT: '草稿',
    WAITING_MATERIAL: '待物料',
    MATERIAL_READY: '物料齐套',
    READY_TO_SCHEDULE: '待排产',
    SCHEDULED: '已排产',
    RELEASED: '已放行',
    IN_PRODUCTION: '生产中',
    PAUSED: '暂停保机',
    PRODUCTION_COMPLETE: '产量已足',
    COMPLETED: '已完工',
    SHORT_CLOSED: '短数完工',
    CANCELLED: '已取消',
  };
  return labels[status] ?? status;
}

function statusTone(status: string): string {
  if (status === 'PAUSED') return 'border-amber-300 bg-amber-50 text-amber-950';
  if (status === 'IN_PRODUCTION') {
    return 'border-blue-300 bg-blue-50 text-blue-950';
  }
  if (status === 'COMPLETED' || status === 'SHORT_CLOSED') {
    return 'border-emerald-300 bg-emerald-50 text-emerald-950';
  }
  if (status === 'CANCELLED') return 'border-red-300 bg-red-50 text-red-950';
  return 'border-slate-200 bg-slate-50 text-slate-700';
}

function canEditTaskSchedule(task: WosBatchTaskView): boolean {
  return task.canSchedule && !task.activeRelease;
}

function numberValue(value: string, fallback = 0): number {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : fallback;
}

function checkedNote(value: string, fallback: string): string {
  return value.trim().length >= 5 ? value.trim() : fallback;
}

function SchedulePreviewSummary({
  preview,
}: {
  readonly preview: Record<string, unknown> | null;
}) {
  if (!preview) return null;
  const plan = preview.plan && typeof preview.plan === 'object'
    ? preview.plan as Record<string, unknown>
    : null;
  if (!plan) return null;
  return (
    <div className="mt-2 rounded border border-blue-200 bg-blue-50 p-2 text-xs text-blue-950">
      <p>
        {String(plan.workingDayCount ?? '—')} 个工作日 ·
        {' '}{String(plan.segmentCount ?? '—')} 个片段 ·
        {' '}{String(plan.effectiveHours ?? '—')} 有效工时
      </p>
      <p className="mt-1">
        {String(plan.scheduledStart ?? '—')} 至
        {' '}{String(plan.scheduledEnd ?? '—')}
      </p>
    </div>
  );
}

function TaskCard({
  detail,
  task,
  machines,
  workers,
  busy,
  onAction,
}: {
  readonly detail: WosBatchOrderView;
  readonly task: WosBatchTaskView;
  readonly machines: readonly WosProductionMachine[];
  readonly workers: readonly WosSchedulingWorker[];
  readonly busy: boolean;
  readonly onAction: Action;
}) {
  const firstMachine = machines[0];
  const firstWorker = workers[0];
  const [materialType, setMaterialType] = useState(
    task.materialRequirements[0]?.resourceType ?? 'INCOMING_MATERIAL',
  );
  const requirement = task.materialRequirements.find(row =>
    row.resourceType === materialType);
  const [materialUnit, setMaterialUnit] = useState(
    requirement?.unit ?? 'PIECE',
  );
  const [receiveQuantity, setReceiveQuantity] = useState('');
  const [arrivalId, setArrivalId] = useState('');
  const [allocateQuantity, setAllocateQuantity] = useState('');
  const [machineId, setMachineId] = useState(firstMachine?.id ?? '');
  const [scheduleDate, setScheduleDate] = useState(tomorrowDate());
  const [scheduleTime, setScheduleTime] = useState('07:30');
  const [primaryWorkerId, setPrimaryWorkerId] = useState(
    firstWorker?.id ?? '',
  );
  const [assistantWorkerIds, setAssistantWorkerIds] = useState<string[]>([]);
  const [previewRequestId, setPreviewRequestId] = useState('');
  const [preview, setPreview] = useState<Record<string, unknown> | null>(null);
  const [goodDelta, setGoodDelta] = useState('');
  const [defectDelta, setDefectDelta] = useState('0');
  const [actualWorkerId, setActualWorkerId] = useState('');
  const [reason, setReason] = useState('');
  const [batchId, setBatchId] = useState(detail.batches[0]?.id ?? '');
  const [allocationQuantity, setAllocationQuantity] = useState('');
  const [allocationId, setAllocationId] = useState(
    task.goodAllocations[0]?.id ?? '',
  );
  const [shipQuantity, setShipQuantity] = useState('');
  const [shipmentItemId, setShipmentItemId] = useState(
    task.shipmentItems[0]?.id ?? '',
  );
  const [correctionQuantity, setCorrectionQuantity] = useState('');
  const [splitQuantities, setSplitQuantities] = useState('');

  const matchingArrivals = detail.materialArrivals.filter(arrival =>
    arrival.resourceType === materialType && arrival.remainingQuantity > 0);
  const selectedMachine = machines.find(row => row.id === machineId)
    ?? firstMachine;

  useEffect(() => {
    setMaterialUnit(requirement?.unit ?? 'PIECE');
  }, [requirement?.unit]);

  useEffect(() => {
    if (matchingArrivals[0] && !matchingArrivals.some(row => row.id === arrivalId)) {
      setArrivalId(matchingArrivals[0].id);
    }
  }, [arrivalId, matchingArrivals]);

  useEffect(() => {
    if (task.goodAllocations[0]
      && !task.goodAllocations.some(row => row.id === allocationId)) {
      setAllocationId(task.goodAllocations[0].id);
    }
  }, [allocationId, task.goodAllocations]);

  useEffect(() => {
    if (task.shipmentItems[0]
      && !task.shipmentItems.some(row => row.id === shipmentItemId)) {
      setShipmentItemId(task.shipmentItems[0].id);
    }
  }, [shipmentItemId, task.shipmentItems]);

  const scheduledStart = new Date(
    `${scheduleDate}T${scheduleTime}:00+08:00`,
  ).toISOString();

  async function previewSchedule(): Promise<void> {
    if (!selectedMachine || !primaryWorkerId) return;
    const requestId = uuid();
    const result = await onAction({
      operation: 'PREVIEW_SCHEDULE',
      requestId,
      taskId: task.id,
      machineId: selectedMachine.id,
      expectedConfigurationRevision: selectedMachine.configurationRevision,
      requestedStart: scheduledStart,
      primaryWorkerId,
      assistantWorkerIds,
      note: null,
    } as WosBatchProductionOperation);
    if (result) {
      setPreview(result);
      setPreviewRequestId(
        typeof result.previewRequestId === 'string'
          ? result.previewRequestId
          : requestId,
      );
    }
  }

  return (
    <article className="border border-slate-200 bg-white">
      <header className="flex flex-wrap items-start justify-between gap-3 border-b border-slate-200 p-3">
        <div>
          <p className="text-sm font-semibold text-slate-950">
            {task.taskNumber} · 目标 {task.targetQuantity} 件
          </p>
          <p className="mt-1 text-xs text-slate-600">
            良品 {task.goodQuantity} · 不良 {task.defectQuantity} ·
            待分配 {task.unallocatedGoodQuantity} · 已发 {task.netShippedQuantity}
          </p>
        </div>
        <span className={`rounded-full border px-2 py-1 text-[11px] font-semibold ${statusTone(task.status)}`}>
          {taskStatusLabel(task.status)}
        </span>
      </header>

      <div className="grid gap-3 p-3 lg:grid-cols-2">
        <details className="border border-slate-200" open={task.materialReady === false}>
          <summary className="cursor-pointer bg-slate-50 px-3 py-2 text-xs font-semibold text-slate-900">
            物料与任务 M2
          </summary>
          <div className="space-y-2 p-3 text-xs">
            {task.materialRequirements.map(row => (
              <p key={row.resourceType} className="flex justify-between gap-2">
                <span>{row.resourceType} · {row.unit}</span>
                <span className={row.reservedQuantity >= row.requiredQuantity
                  ? 'font-semibold text-emerald-700'
                  : 'font-semibold text-amber-700'}>
                  {row.reservedQuantity} / {row.requiredQuantity}
                </span>
              </p>
            ))}
            <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
              <label>
                物料类型
                <select
                  className="mt-1 min-h-9 w-full border border-slate-300 bg-white px-2"
                  value={materialType}
                  onChange={event => setMaterialType(event.target.value)}
                >
                  {task.materialRequirements.map(row => (
                    <option key={row.resourceType} value={row.resourceType}>
                      {row.resourceType}
                    </option>
                  ))}
                </select>
              </label>
              <label>
                单位
                <input
                  className="mt-1 min-h-9 w-full border border-slate-300 px-2"
                  value={materialUnit}
                  onChange={event => setMaterialUnit(event.target.value)}
                />
              </label>
            </div>
            <div className="grid grid-cols-1 gap-2 sm:grid-cols-[minmax(0,1fr)_auto]">
              <input
                type="number"
                min="0.001"
                step="0.001"
                placeholder="到料数量"
                className="min-h-9 border border-slate-300 px-2"
                value={receiveQuantity}
                onChange={event => setReceiveQuantity(event.target.value)}
              />
              <button
                type="button"
                disabled={busy || numberValue(receiveQuantity) <= 0}
                onClick={() => void onAction({
                  operation: 'RECEIVE_MATERIAL',
                  requestId: uuid(),
                  taskId: task.id,
                  resourceType: materialType as 'INCOMING_MATERIAL'
                    | 'FILM' | 'FIXTURE' | 'SIGNED_SAMPLE',
                  unit: materialUnit,
                  quantity: numberValue(receiveQuantity),
                  arrivedAt: nowIso(),
                  note: null,
                })}
                className="border border-slate-300 px-3 font-semibold text-slate-800 disabled:opacity-40"
              >
                登记到料
              </button>
            </div>
            <div className="grid grid-cols-1 gap-2 sm:grid-cols-[minmax(0,1fr)_minmax(0,0.55fr)_auto]">
              <select
                value={arrivalId}
                onChange={event => setArrivalId(event.target.value)}
                className="min-h-9 border border-slate-300 bg-white px-2"
              >
                <option value="">选择到料</option>
                {matchingArrivals.map(arrival => (
                  <option key={arrival.id} value={arrival.id}>
                    {arrival.quantity} {arrival.unit} · 余 {arrival.remainingQuantity}
                  </option>
                ))}
              </select>
              <input
                type="number"
                min="0.001"
                step="0.001"
                placeholder="配额"
                className="min-h-9 border border-slate-300 px-2"
                value={allocateQuantity}
                onChange={event => setAllocateQuantity(event.target.value)}
              />
              <button
                type="button"
                disabled={busy || !arrivalId || numberValue(allocateQuantity) <= 0}
                onClick={() => void onAction({
                  operation: 'ALLOCATE_MATERIAL',
                  requestId: uuid(),
                  taskId: task.id,
                  arrivalId,
                  quantity: numberValue(allocateQuantity),
                  note: null,
                })}
                className="border border-slate-300 px-3 font-semibold text-slate-800 disabled:opacity-40"
              >
                分配
              </button>
            </div>
            {!task.materialReady ? (
              <button
                type="button"
                disabled={busy || !task.canManageMaterial}
                onClick={() => void onAction({
                  operation: 'MATERIAL_READY',
                  requestId: uuid(),
                  taskId: task.id,
                  physicalCheckAttested: true,
                  note: checkedNote(
                    reason,
                    '现场物料与当前生产基准已核对。',
                  ),
                })}
                className="min-h-9 w-full bg-slate-900 px-3 font-semibold text-white disabled:opacity-40"
              >
                确认任务物料齐套
              </button>
            ) : null}
          </div>
        </details>

        <details
          className="border border-slate-200"
          open={canEditTaskSchedule(task)}
        >
          <summary className="cursor-pointer bg-slate-50 px-3 py-2 text-xs font-semibold text-slate-900">
            任务排程与放行
          </summary>
          <div className="space-y-2 p-3 text-xs">
            {task.currentSchedule ? (
              <div className="border border-emerald-200 bg-emerald-50 p-2 text-emerald-950">
                <p className="font-semibold">
                  {task.currentSchedule.machineName} · {task.currentSchedule.revision} 版
                </p>
                <p className="mt-1">
                  {task.currentSchedule.workingDayCount} 个工作日 ·
                  {' '}{task.currentSchedule.segmentCount} 段 ·
                  {' '}{task.currentSchedule.effectiveMinutes} 分钟
                </p>
              </div>
            ) : null}
            {canEditTaskSchedule(task) ? (
              <>
                <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
                  <label>
                    机台
                    <select
                      className="mt-1 min-h-9 w-full border border-slate-300 bg-white px-2"
                      value={machineId}
                      onChange={event => setMachineId(event.target.value)}
                    >
                      {machines.map(machine => (
                        <option key={machine.id} value={machine.id}>
                          {machine.machineName} · {machine.capacityPerHour}/小时
                        </option>
                      ))}
                    </select>
                  </label>
                  <label>
                    主生产人
                    <select
                      className="mt-1 min-h-9 w-full border border-slate-300 bg-white px-2"
                      value={primaryWorkerId}
                      onChange={event => setPrimaryWorkerId(event.target.value)}
                    >
                      {workers.map(worker => (
                        <option key={worker.id} value={worker.id}>
                          {worker.employeeName} · {worker.workerRole}
                        </option>
                      ))}
                    </select>
                  </label>
                  <label>
                    开始日期
                    <input
                      type="date"
                      className="mt-1 min-h-9 w-full border border-slate-300 px-2"
                      value={scheduleDate}
                      onChange={event => setScheduleDate(event.target.value)}
                    />
                  </label>
                  <label>
                    开始时间
                    <input
                      type="time"
                      className="mt-1 min-h-9 w-full border border-slate-300 px-2"
                      value={scheduleTime}
                      onChange={event => setScheduleTime(event.target.value)}
                    />
                  </label>
                </div>
                <fieldset>
                  <legend className="mb-1 font-medium text-slate-700">
                    协助人员
                  </legend>
                  <div className="flex flex-wrap gap-3">
                    {workers.filter(worker => worker.id !== primaryWorkerId)
                      .map(worker => (
                        <label key={worker.id} className="flex items-center gap-1">
                          <input
                            type="checkbox"
                            checked={assistantWorkerIds.includes(worker.id)}
                            onChange={event => {
                              setAssistantWorkerIds(current =>
                                event.target.checked
                                  ? [...current, worker.id]
                                  : current.filter(id => id !== worker.id));
                            }}
                          />
                          {worker.employeeName}
                        </label>
                      ))}
                  </div>
                </fieldset>
                <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
                  <button
                    type="button"
                    disabled={busy || !task.materialReady}
                    onClick={() => void previewSchedule()}
                    className="min-h-9 border border-blue-300 bg-blue-50 px-3 font-semibold text-blue-950 disabled:opacity-40"
                  >
                    {task.currentSchedule ? '重新生成任务排程预览' : '生成整单排程预览'}
                  </button>
                  <button
                    type="button"
                    disabled={busy || !previewRequestId || !selectedMachine}
                    onClick={() => void onAction({
                      operation: 'PUBLISH_SCHEDULE',
                      requestId: uuid(),
                      previewRequestId,
                      taskId: task.id,
                      machineId: selectedMachine.id,
                      expectedConfigurationRevision:
                        selectedMachine.configurationRevision,
                      requestedStart: scheduledStart,
                      primaryWorkerId,
                      assistantWorkerIds,
                      note: null,
                    })}
                    className="min-h-9 bg-blue-700 px-3 font-semibold text-white disabled:opacity-40"
                  >
                    发布正式排程
                  </button>
                </div>
                <SchedulePreviewSummary preview={preview} />
              </>
            ) : null}
            {task.currentSchedule && task.activeRelease ? (
              <div className="border border-emerald-200 bg-emerald-50 p-2">
                已放行 · {new Date(task.activeRelease.releasedAt)
                  .toLocaleString('zh-CN')}
              </div>
            ) : task.currentSchedule && task.canRelease ? (
              <button
                type="button"
                disabled={busy}
                onClick={() => void onAction({
                  operation: 'RELEASE_TASK',
                  requestId: uuid(),
                  taskId: task.id,
                  scheduleRevisionId: task.currentSchedule?.id ?? '',
                  note: checkedNote(
                    reason,
                    '经理核对任务物料、排程、人员与证据后放行。',
                  ),
                })}
                className="min-h-9 w-full bg-emerald-700 px-3 font-semibold text-white disabled:opacity-40"
              >
                {task.status === 'PAUSED'
                  ? '重新核验并批准恢复'
                  : '经理批准开工放行'}
              </button>
            ) : null}
            {task.eligibilityReason ? (
              <p className="text-[11px] font-medium text-red-700">
                {task.eligibilityReason}
              </p>
            ) : null}
          </div>
        </details>

        <details
          className="border border-slate-200"
          open={detail.capabilities.canExecute && (
            task.status === 'IN_PRODUCTION'
            || task.status === 'PAUSED'
            || task.status === 'RELEASED'
          )}
        >
          <summary className="cursor-pointer bg-slate-50 px-3 py-2 text-xs font-semibold text-slate-900">
            现场执行、报数与完工
          </summary>
          <div className="space-y-2 p-3 text-xs">
            {task.openRun && (
              <div className="border border-slate-200 bg-slate-50 p-2">
                Run {task.openRun.id.slice(0, 8)} · {task.openRun.status} ·
                机台{task.openRun.machineHeld ? '保机中' : '已释放'}
              </div>
            )}
            <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
              {task.canStart && task.activeRelease ? (
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => void onAction({
                    operation: 'START_TASK',
                    requestId: uuid(),
                    taskId: task.id,
                    releaseId: task.activeRelease?.id ?? '',
                    startedAt: nowIso(),
                    note: null,
                  })}
                  className="min-h-9 bg-blue-700 px-3 font-semibold text-white"
                >
                  确认实际开工
                </button>
              ) : null}
              {detail.capabilities.canExecute
                && task.openRun?.status === 'RUNNING' ? (
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => void onAction({
                    operation: 'PAUSE_TASK',
                    requestId: uuid(),
                    taskId: task.id,
                    runId: task.openRun?.id ?? '',
                    pausedAt: nowIso(),
                    reason: checkedNote(
                      reason,
                      '现场根据当前生产安排暂停并保留机台。',
                    ),
                  })}
                  className="min-h-9 border border-amber-300 bg-amber-50 px-3 font-semibold text-amber-950"
                >
                  暂停并保机
                </button>
              ) : null}
              {task.canResume && task.openRun ? (
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => void onAction({
                    operation: 'RESUME_TASK',
                    requestId: uuid(),
                    taskId: task.id,
                    runId: task.openRun?.id ?? '',
                    resumedAt: nowIso(),
                    note: '现场确认机台、人员和物料后恢复原 run。',
                  })}
                  className="min-h-9 bg-emerald-700 px-3 font-semibold text-white"
                >
                  恢复原 run
                </button>
              ) : null}
            </div>
            {detail.capabilities.canExecute && task.openRun && (
              <>
                <div className="grid grid-cols-1 gap-2 sm:grid-cols-3">
                  <input
                    type="number"
                    placeholder="良品增量"
                    className="min-h-9 border border-slate-300 px-2"
                    value={goodDelta}
                    onChange={event => setGoodDelta(event.target.value)}
                  />
                  <input
                    type="number"
                    placeholder="不良增量"
                    className="min-h-9 border border-slate-300 px-2"
                    value={defectDelta}
                    onChange={event => setDefectDelta(event.target.value)}
                  />
                  <select
                    className="min-h-9 border border-slate-300 bg-white px-2"
                    value={actualWorkerId}
                    onChange={event => setActualWorkerId(event.target.value)}
                  >
                    <option value="">实际工人</option>
                    {workers.map(worker => (
                      <option key={worker.id} value={worker.id}>
                        {worker.employeeName}
                      </option>
                    ))}
                  </select>
                </div>
                <button
                  type="button"
                  disabled={busy || (numberValue(goodDelta) === 0
                    && numberValue(defectDelta) === 0)}
                  onClick={() => void onAction({
                    operation: 'REPORT_PRODUCTION',
                    requestId: uuid(),
                    taskId: task.id,
                    runId: task.openRun?.id ?? '',
                    reportKind: 'REPORT',
                    goodDelta: numberValue(goodDelta),
                    defectDelta: numberValue(defectDelta),
                    actualWorkerId: actualWorkerId || null,
                    correctsReportId: null,
                    reason: null,
                    note: null,
                    recordedAt: nowIso(),
                  })}
                  className="min-h-9 w-full border border-slate-300 bg-white px-3 font-semibold text-slate-800"
                >
                  追加本次报数
                </button>
                <input
                  className="min-h-9 w-full border border-slate-300 px-2"
                  placeholder="完工/短数原因（短数至少 5 字）"
                  value={reason}
                  onChange={event => setReason(event.target.value)}
                />
                <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
                  <button
                    type="button"
                    disabled={busy || task.goodQuantity < task.targetQuantity}
                    onClick={() => void onAction({
                      operation: 'FINISH_TASK',
                      requestId: uuid(),
                      taskId: task.id,
                      runId: task.openRun?.id ?? '',
                      finishMode: 'NORMAL',
                      reason: null,
                      finishedAt: nowIso(),
                    })}
                    className="min-h-9 bg-emerald-700 px-3 font-semibold text-white disabled:opacity-40"
                  >
                    正常完工
                  </button>
                  <button
                    type="button"
                    disabled={busy || !detail.capabilities.canShortClose
                      || reason.trim().length < 5
                      || task.goodQuantity >= task.targetQuantity}
                    onClick={() => void onAction({
                      operation: 'FINISH_TASK',
                      requestId: uuid(),
                      taskId: task.id,
                      runId: task.openRun?.id ?? '',
                      finishMode: 'SHORT',
                      reason,
                      finishedAt: nowIso(),
                    })}
                    className="min-h-9 border border-amber-300 bg-amber-50 px-3 font-semibold text-amber-950 disabled:opacity-40"
                  >
                    经理确认短数完工
                  </button>
                </div>
              </>
            )}
          </div>
        </details>

        <details
          className="border border-slate-200"
          open={(detail.capabilities.canShip
            || detail.capabilities.canCloseOrder)
            && task.goodQuantity > 0}
        >
          <summary className="cursor-pointer bg-slate-50 px-3 py-2 text-xs font-semibold text-slate-900">
            良品分配、实际出货与更正
          </summary>
          <div className="space-y-2 p-3 text-xs">
            {detail.capabilities.canShip ? (
              <>
                <div className="grid grid-cols-1 gap-2 sm:grid-cols-[minmax(0,1fr)_minmax(0,0.55fr)_auto]">
                  <select
                    className="min-h-9 border border-slate-300 bg-white px-2"
                    value={batchId}
                    onChange={event => setBatchId(event.target.value)}
                  >
                    {detail.batches.map(batch => (
                      <option key={batch.id} value={batch.id}>
                        第 {batch.batchNumber} 批 · 欠 {batch.outstandingQuantity}
                      </option>
                    ))}
                  </select>
                  <input
                    type="number"
                    min="1"
                    className="min-h-9 border border-slate-300 px-2"
                    placeholder="分配数量"
                    value={allocationQuantity}
                    onChange={event => setAllocationQuantity(event.target.value)}
                  />
                  <button
                    type="button"
                    disabled={busy || numberValue(allocationQuantity) <= 0}
                    onClick={() => void onAction({
                      operation: 'ALLOCATE_GOODS',
                      requestId: uuid(),
                      taskId: task.id,
                      deliveryBatchId: batchId,
                      quantity: numberValue(allocationQuantity),
                      note: null,
                      allocatedAt: nowIso(),
                    })}
                    className="min-h-9 border border-slate-300 px-3 font-semibold text-slate-800"
                  >
                    分配良品
                  </button>
                </div>
                <div className="grid grid-cols-1 gap-2 sm:grid-cols-[minmax(0,1fr)_minmax(0,0.55fr)_auto]">
                  <select
                    className="min-h-9 border border-slate-300 bg-white px-2"
                    value={allocationId}
                    onChange={event => setAllocationId(event.target.value)}
                  >
                    <option value="">选择良品分配</option>
                    {task.goodAllocations.map(allocation => (
                      <option key={allocation.id} value={allocation.id}>
                        {allocation.quantity} · 已发 {allocation.netShippedQuantity}
                      </option>
                    ))}
                  </select>
                  <input
                    type="number"
                    min="1"
                    className="min-h-9 border border-slate-300 px-2"
                    placeholder="实际出货"
                    value={shipQuantity}
                    onChange={event => setShipQuantity(event.target.value)}
                  />
                  <button
                    type="button"
                    disabled={busy || !allocationId
                      || numberValue(shipQuantity) <= 0}
                    onClick={() => void onAction({
                      operation: 'SHIP_GOODS',
                      requestId: uuid(),
                      orderId: detail.order.id,
                      items: [{
                        allocationId,
                        quantity: numberValue(shipQuantity),
                      }],
                      shippedAt: nowIso(),
                      deliveryDocumentId: null,
                      note: null,
                    })}
                    className="min-h-9 bg-blue-700 px-3 font-semibold text-white disabled:opacity-40"
                  >
                    确认实际出货
                  </button>
                </div>
              </>
            ) : null}
            {task.shipmentItems.length > 0 && detail.capabilities.canCloseOrder ? (
              <div className="grid grid-cols-1 gap-2 sm:grid-cols-[minmax(0,1fr)_minmax(0,0.55fr)_auto]">
                <select
                  className="min-h-9 border border-slate-300 bg-white px-2"
                  value={shipmentItemId}
                  onChange={event => setShipmentItemId(event.target.value)}
                >
                  {task.shipmentItems.map(item => (
                    <option key={item.id} value={item.id}>
                      出货 {item.quantity} · 更正 {item.correctedQuantity}
                    </option>
                  ))}
                </select>
                <input
                  type="number"
                  min="1"
                  className="min-h-9 border border-slate-300 px-2"
                  placeholder="更正数量"
                  value={correctionQuantity}
                  onChange={event => setCorrectionQuantity(event.target.value)}
                />
                <button
                  type="button"
                  disabled={busy || !shipmentItemId
                    || numberValue(correctionQuantity) <= 0
                    || reason.trim().length < 5}
                  onClick={() => void onAction({
                    operation: 'CORRECT_SHIPMENT',
                    requestId: uuid(),
                    shipmentItemId,
                    quantity: numberValue(correctionQuantity),
                    reason,
                  })}
                  className="min-h-9 border border-red-300 px-3 font-semibold text-red-800 disabled:opacity-40"
                >
                  经理更正出货
                </button>
              </div>
            ) : null}
          </div>
        </details>
      </div>
    </article>
  );
}

export default function BatchProductionWorkspace({
  writeEnabled,
}: {
  readonly writeEnabled: boolean;
}) {
  const [stage, setStage] = useState<WosBatchProductionStage>('ALL');
  const [query, setQuery] = useState('');
  const [workspace, setWorkspace] = useState<WosBatchWorkspaceResult | null>(null);
  const [detail, setDetail] = useState<WosBatchOrderView | null>(null);
  const [machines, setMachines] = useState<readonly WosProductionMachine[]>([]);
  const [workers, setWorkers] = useState<readonly WosSchedulingWorker[]>([]);
  const [selectedOrderId, setSelectedOrderId] = useState('');
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const [error, setError] = useState('');
  const [createTarget, setCreateTarget] = useState('');
  const [mergeTaskIds, setMergeTaskIds] = useState<string[]>([]);
  const [insertionRootRunId, setInsertionRootRunId] = useState('');
  const [insertionInsertedTaskId, setInsertionInsertedTaskId] = useState('');
  const [insertionId, setInsertionId] = useState('');
  const [reason, setReason] = useState('');

  const loadWorkspace = async (): Promise<void> => {
    setLoading(true);
    setError('');
    const result = await fetchWosBatchProduction({
      view: 'workspace',
      stage,
      query: query.trim() || undefined,
      limit: 100,
    });
    if (!result.ok || !isWosBatchWorkspaceResult(result.data)) {
      setError(result.code);
      setWorkspace(null);
      setLoading(false);
      return;
    }
    setWorkspace(result.data);
    const nextId = result.data.items.some(item => item.order.id === selectedOrderId)
      ? selectedOrderId
      : result.data.items[0]?.order.id ?? '';
    setSelectedOrderId(nextId);
    setLoading(false);
  };

  const loadDetail = async (orderId: string): Promise<void> => {
    if (!orderId) {
      setDetail(null);
      return;
    }
    const result = await fetchWosBatchProduction({ view: 'order', orderId });
    if (!result.ok || !isWosBatchOrderView(result.data, orderId)) {
      setError(result.code);
      return;
    }
    setDetail(result.data);
    setMergeTaskIds([]);
    const activeInsertions = result.data.tasks.flatMap(task =>
      task.activeInsertion ? [task.activeInsertion] : []);
    setInsertionId(current => activeInsertions.some(row => row.id === current)
      ? current
      : activeInsertions.find(row => row.status === 'SCHEDULED')?.id
        ?? activeInsertions[0]?.id
        ?? '');
    setInsertionRootRunId(
      result.data.tasks.find(task => task.openRun?.status === 'PAUSED')
        ?.openRun?.id ?? '',
    );
    setInsertionInsertedTaskId(
      result.data.tasks.find(task => task.status === 'RELEASED')
        ?.id ?? '',
    );
  };

  const refreshAll = async (): Promise<void> => {
    await loadWorkspace();
    if (selectedOrderId) await loadDetail(selectedOrderId);
  };

  useEffect(() => {
    void loadWorkspace();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [stage]);

  useEffect(() => {
    if (selectedOrderId) void loadDetail(selectedOrderId);
  }, [selectedOrderId]);

  useEffect(() => {
    let active = true;
    void fetchWosSchedulingResources().then(result => {
      if (!active || !result.ok || !result.data
        || typeof result.data !== 'object') return;
      const data = result.data as {
        readonly machines?: { readonly machines?: readonly WosProductionMachine[] };
        readonly workers?: { readonly workers?: readonly WosSchedulingWorker[] };
      };
      setMachines(data.machines?.machines ?? []);
      setWorkers(data.workers?.workers ?? []);
    });
    return () => { active = false; };
  }, []);

  const pausedTasks = useMemo(() => detail?.tasks.filter(task =>
    task.openRun?.status === 'PAUSED') ?? [], [detail]);
  const releasedTasks = useMemo(() => detail?.tasks.filter(task =>
    task.status === 'RELEASED') ?? [], [detail]);
  const activeInsertions = useMemo(
    () => detail?.tasks.flatMap(task =>
      task.activeInsertion ? [task.activeInsertion] : []) ?? [],
    [detail],
  );
  const activeInsertion = useMemo(
    () => activeInsertions.find(row => row.id === insertionId)
      ?? activeInsertions.find(row => row.status === 'SCHEDULED')
      ?? activeInsertions[0]
      ?? null,
    [activeInsertions, insertionId],
  );

  async function runOperation(
    operation: WosBatchProductionOperation,
  ): Promise<Record<string, unknown> | null> {
    if (!writeEnabled) {
      setError('当前环境为只读。');
      return null;
    }
    setBusy(true);
    setMessage('');
    setError('');
    const result = await submitWosBatchProduction(operation);
    if (!result.ok) {
      setError(result.code);
      setBusy(false);
      return null;
    }
    const status = result.data && typeof result.data === 'object'
      ? String((result.data as Record<string, unknown>).status ?? 'OK')
      : 'OK';
    if (operation.operation === 'PREPARE_INSERTION'
      && result.data
      && typeof result.data === 'object') {
      const preparedInsertionId = (result.data as Record<string, unknown>)
        .insertionId;
      if (typeof preparedInsertionId === 'string') {
        setInsertionId(preparedInsertionId);
      }
    }
    setMessage(`${operation.operation} · ${status}`);
    await refreshAll();
    setBusy(false);
    return result.data && typeof result.data === 'object'
      ? result.data as Record<string, unknown>
      : null;
  }

  return (
    <div className="space-y-4">
      <section className="border border-slate-200 bg-white p-3">
        <div className="flex flex-wrap gap-2">
          {STAGES.map(item => (
            <button
              key={item.value}
              type="button"
              onClick={() => setStage(item.value)}
              className={`min-h-9 border px-3 text-xs font-semibold ${
                stage === item.value
                  ? 'border-blue-700 bg-blue-50 text-blue-950'
                  : 'border-slate-200 bg-white text-slate-600'
              }`}
            >
              {item.label}
              <span className="ml-1 text-[10px] text-slate-500">
                {workspace?.counts[item.value] ?? 0}
              </span>
            </button>
          ))}
        </div>
        <div className="mt-3 flex flex-wrap gap-2">
          <input
            className="min-h-10 min-w-0 flex-1 border border-slate-300 px-3 text-sm"
            placeholder="订单、客户、项目或产品"
            value={query}
            onChange={event => setQuery(event.target.value)}
            onKeyDown={event => {
              if (event.key === 'Enter') void loadWorkspace();
            }}
          />
          <button
            type="button"
            className="min-h-10 border border-slate-300 px-4 text-sm font-semibold"
            onClick={() => void loadWorkspace()}
          >
            搜索
          </button>
          <button
            type="button"
            className="min-h-10 border border-slate-300 px-4 text-sm font-semibold"
            onClick={() => void refreshAll()}
          >
            刷新
          </button>
        </div>
        {loading && <p className="mt-2 text-xs text-slate-500">正在读取分批生产数据…</p>}
        {message && <p className="mt-2 text-xs font-semibold text-emerald-700">{message}</p>}
        {error && <p className="mt-2 text-xs font-semibold text-red-700">{error}</p>}
      </section>

      <div className="grid gap-4 xl:grid-cols-[minmax(250px,0.3fr)_minmax(0,1fr)]">
        <section className="min-w-0 border border-slate-200 bg-white">
          <h2 className="border-b border-slate-200 px-3 py-2 text-sm font-semibold">
            分批生产订单
          </h2>
          <div className="max-h-[75vh] overflow-auto">
            {workspace?.items.map(item => (
              <button
                key={item.order.id}
                type="button"
                onClick={() => setSelectedOrderId(item.order.id)}
                className={`block w-full border-b border-slate-200 p-3 text-left ${
                  selectedOrderId === item.order.id
                    ? 'bg-blue-50'
                    : 'hover:bg-slate-50'
                }`}
              >
                <p className="truncate text-xs font-semibold text-slate-950">
                  {item.order.productName}
                </p>
                <p className="mt-1 truncate text-[11px] text-slate-500">
                  {item.order.orderNumber} · {item.order.customerName}
                </p>
                <p className="mt-1 text-[11px] text-slate-600">
                  良品 {item.totals.goodQuantity}/{item.totals.customerDemand} ·
                  已发 {item.totals.netShippedQuantity} ·
                  欠 {item.totals.customerOutstandingQuantity}
                </p>
              </button>
            ))}
            {!loading && workspace?.items.length === 0 && (
              <p className="p-4 text-xs text-slate-500">当前筛选没有父订单。</p>
            )}
          </div>
        </section>

        <section className="min-w-0 space-y-4">
          {detail ? (
            <>
              <div className="border border-slate-200 bg-white p-4">
                <div className="flex flex-wrap items-start justify-between gap-3">
                  <div>
                    <h2 className="text-base font-semibold text-slate-950">
                      {detail.order.productName}
                    </h2>
                    <p className="mt-1 text-xs text-slate-600">
                      {detail.order.orderNumber} · {detail.order.customerName} ·
                      {' '}{detail.order.versionLabel}/v{detail.order.version}
                    </p>
                  </div>
                  <span className="border border-slate-200 bg-slate-50 px-3 py-1 text-xs font-semibold text-slate-700">
                    {detail.stage}
                  </span>
                </div>
                <dl className="mt-3 grid grid-cols-2 gap-2 text-xs sm:grid-cols-4">
                  <div className="border border-slate-200 p-2">
                    <dt className="text-slate-500">客户需求</dt>
                    <dd className="mt-1 font-semibold">{detail.totals.customerDemand}</dd>
                  </div>
                  <div className="border border-slate-200 p-2">
                    <dt className="text-slate-500">累计良品</dt>
                    <dd className="mt-1 font-semibold">{detail.totals.goodQuantity}</dd>
                  </div>
                  <div className="border border-slate-200 p-2">
                    <dt className="text-slate-500">待分配良品</dt>
                    <dd className="mt-1 font-semibold">
                      {detail.totals.unallocatedGoodQuantity}
                    </dd>
                  </div>
                  <div className="border border-slate-200 p-2">
                    <dt className="text-slate-500">客户欠交</dt>
                    <dd className="mt-1 font-semibold text-amber-800">
                      {detail.totals.customerOutstandingQuantity}
                    </dd>
                  </div>
                </dl>
                <div className="mt-3 grid gap-2 sm:grid-cols-3">
                  {detail.batches.map(batch => (
                    <div key={batch.id} className="border border-slate-200 p-2 text-xs">
                      <p className="font-semibold">第 {batch.batchNumber} 批</p>
                      <p className="mt-1 text-slate-600">
                        {batch.netShippedQuantity}/{batch.quantity} ·
                        欠 {batch.outstandingQuantity}
                      </p>
                      <p className="text-slate-500">计划出货 {batch.plannedShipDate}</p>
                    </div>
                  ))}
                </div>
              </div>

              {detail.capabilities.canManageTasks && (
                <div className="border border-slate-200 bg-white p-3">
                  <h3 className="text-sm font-semibold">任务拆分与补做</h3>
                  <div className="mt-2 flex flex-wrap gap-2">
                    <input
                      type="number"
                      min="1"
                      className="min-h-9 w-40 border border-slate-300 px-2 text-xs"
                      placeholder="新任务目标"
                      value={createTarget}
                      onChange={event => setCreateTarget(event.target.value)}
                    />
                    <button
                      type="button"
                      disabled={busy || numberValue(createTarget) <= 0}
                      className="min-h-9 border border-slate-300 px-3 text-xs font-semibold"
                      onClick={() => void runOperation({
                        operation: 'CREATE_TASK',
                        requestId: uuid(),
                        taskId: uuid(),
                        orderId: detail.order.id,
                        targetQuantity: numberValue(createTarget),
                        deliveryBatchIds: detail.batches.map(batch => batch.id),
                        requestedStart: null,
                        note: '按当前剩余交付需求创建补做或独立生产任务。',
                      })}
                    >
                      创建任务
                    </button>
                  </div>
                  <div className="mt-2 flex flex-wrap items-center gap-2">
                    {detail.tasks.filter(task =>
                      ['DRAFT', 'WAITING_MATERIAL'].includes(task.status))
                      .map(task => (
                        <label key={task.id} className="text-xs">
                          <input
                            type="checkbox"
                            checked={mergeTaskIds.includes(task.id)}
                            onChange={event => {
                              setMergeTaskIds(current =>
                                event.target.checked
                                  ? [...current, task.id]
                                  : current.filter(id => id !== task.id));
                            }}
                          />
                          {' '}{task.taskNumber}
                        </label>
                      ))}
                    <button
                      type="button"
                      disabled={busy || mergeTaskIds.length < 2}
                      className="min-h-9 border border-slate-300 px-3 text-xs font-semibold disabled:opacity-40"
                      onClick={() => void runOperation({
                        operation: 'MERGE_TASKS',
                        requestId: uuid(),
                        sourceTaskIds: mergeTaskIds,
                        note: '合并未开工任务。',
                      })}
                    >
                      合并未开工任务
                    </button>
                  </div>
                </div>
              )}

              <div className="space-y-3">
                {detail.tasks.filter(task => task.status !== 'CANCELLED').map(task => (
                  <TaskCard
                    key={task.id}
                    detail={detail}
                    task={task}
                    machines={machines}
                    workers={workers}
                    busy={busy}
                    onAction={runOperation}
                  />
                ))}
              </div>

              {(detail.capabilities.canManageTasks
                || detail.capabilities.canExecute) ? (
              <div className="border border-slate-200 bg-white p-3">
                <h3 className="text-sm font-semibold">受控插单</h3>
                <p className="mt-1 text-xs text-slate-500">
                  仅允许已暂停保机任务插入一个同机任务；B 完成或取消后 A 仍需人工恢复。
                </p>
                {detail.capabilities.canManageTasks ? (
                <div className="mt-2 grid gap-2 sm:grid-cols-2">
                  <select
                    className="min-h-9 border border-slate-300 bg-white px-2 text-xs"
                    value={insertionRootRunId}
                    onChange={event => setInsertionRootRunId(event.target.value)}
                  >
                    <option value="">选择暂停的根 run</option>
                    {pausedTasks.map(task => (
                      <option key={task.id} value={task.openRun?.id ?? ''}>
                        {task.taskNumber} · {task.currentSchedule?.machineName}
                      </option>
                    ))}
                  </select>
                  <select
                    className="min-h-9 border border-slate-300 bg-white px-2 text-xs"
                    value={insertionInsertedTaskId}
                    onChange={event => setInsertionInsertedTaskId(event.target.value)}
                  >
                    <option value="">选择已放行插单任务</option>
                    {releasedTasks.map(task => (
                      <option key={task.id} value={task.id}>
                        {task.taskNumber} · {task.currentSchedule?.machineName}
                      </option>
                    ))}
                  </select>
                </div>
                ) : null}
                {activeInsertions.length > 1 ? (
                  <select
                    className="mt-2 min-h-9 w-full border border-blue-200 bg-blue-50 px-2 text-xs text-blue-950"
                    value={activeInsertion?.id ?? ''}
                    onChange={event => setInsertionId(event.target.value)}
                  >
                    {activeInsertions.map(insertion => (
                      <option key={insertion.id} value={insertion.id}>
                        {insertion.status} · 根 {insertion.rootTaskId.slice(0, 8)}
                        {' '}→ 插单 {insertion.insertedTaskId.slice(0, 8)}
                      </option>
                    ))}
                  </select>
                ) : activeInsertion ? (
                  <div className="mt-2 border border-blue-200 bg-blue-50 p-2 text-xs text-blue-950">
                    插单 {activeInsertion.id.slice(0, 8)} · {activeInsertion.status}
                    {' '}· 根 task {activeInsertion.rootTaskId.slice(0, 8)}
                    {' '}→ 插单 task {activeInsertion.insertedTaskId.slice(0, 8)}
                  </div>
                ) : null}
                <div className="mt-2 flex flex-wrap gap-2">
                  {detail.capabilities.canManageTasks ? (
                  <button
                    type="button"
                    disabled={busy || !insertionRootRunId || !insertionInsertedTaskId}
                    className="min-h-9 border border-slate-300 px-3 text-xs font-semibold disabled:opacity-40"
                    onClick={() => void runOperation({
                      operation: 'PREPARE_INSERTION',
                      requestId: uuid(),
                      rootTaskId: pausedTasks.find(task =>
                        task.openRun?.id === insertionRootRunId)?.id ?? '',
                      rootRunId: insertionRootRunId,
                      insertedTaskId: insertionInsertedTaskId,
                      note: '根任务保机，安排单层受控插单。',
                    })}
                  >
                    准备插单
                  </button>
                  ) : null}
                  <input
                    className="min-h-9 min-w-0 flex-1 border border-slate-300 px-2 text-xs"
                    placeholder="插单关系 ID（准备后自动填充）"
                    value={activeInsertion?.id ?? ''}
                    readOnly
                  />
                  <button
                    type="button"
                    disabled={busy || !activeInsertion
                      || activeInsertion?.status !== 'SCHEDULED'}
                    className="min-h-9 bg-blue-700 px-3 text-xs font-semibold text-white disabled:opacity-40"
                    onClick={() => void runOperation({
                      operation: 'START_INSERTION',
                      requestId: uuid(),
                      insertionId: activeInsertion?.id ?? '',
                      startedAt: nowIso(),
                    })}
                  >
                    开始插单
                  </button>
                  <button
                    type="button"
                    disabled={busy || !activeInsertion
                      || activeInsertion?.status !== 'SCHEDULED'
                      || reason.trim().length < 5}
                    className="min-h-9 border border-amber-300 px-3 text-xs font-semibold text-amber-900 disabled:opacity-40"
                    onClick={() => void runOperation({
                      operation: 'CANCEL_INSERTION',
                      requestId: uuid(),
                      insertionId: activeInsertion?.id ?? '',
                      reason,
                    })}
                  >
                    取消未开工插单
                  </button>
                </div>
              </div>
              ) : null}

              <div className="border border-slate-200 bg-white p-3">
                <h3 className="text-sm font-semibold">父单结案</h3>
                <p className="mt-1 text-xs text-slate-500">
                  仅有效交付义务全部履行、无未结束任务或插单时允许。
                </p>
                <div className="mt-2 flex flex-wrap gap-2">
                  <input
                    className="min-h-9 min-w-0 flex-1 border border-slate-300 px-2 text-xs"
                    placeholder="结案说明（至少 5 字）"
                    value={reason}
                    onChange={event => setReason(event.target.value)}
                  />
                  <button
                    type="button"
                    disabled={busy || !detail.capabilities.canCloseOrder
                      || reason.trim().length < 5}
                    className="min-h-9 bg-emerald-700 px-4 text-xs font-semibold text-white disabled:opacity-40"
                    onClick={() => void runOperation({
                      operation: 'CLOSE_ORDER',
                      requestId: uuid(),
                      orderId: detail.order.id,
                      note: reason,
                    })}
                  >
                    确认交付完成并结案
                  </button>
                </div>
              </div>
            </>
          ) : (
            <p className="border border-slate-200 bg-white p-4 text-sm text-slate-500">
              请选择一张父订单。
            </p>
          )}
        </section>
      </div>
    </div>
  );
}
