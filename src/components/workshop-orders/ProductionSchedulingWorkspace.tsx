'use client';

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  fetchWosSchedulingBoard,
  fetchWosSchedulingOrder,
  fetchWosSchedulingResources,
  submitWosPublishSchedule,
  submitWosSaveMachine,
  type WosProductionMachine,
  type WosScheduleBoardItem,
  type WosScheduleBoardResult,
  type WosScheduleOrderResult,
  type WosScheduleRevision,
  type WosSchedulingWorker,
} from '@/lib/workshop-orders/scheduling-client';
import {
  isWosMachineListResult,
  isWosMachineSaveResult,
  isWosScheduleBoardResult,
  isWosScheduleOrderResult,
  isWosScheduleWorkerListResult,
  isWosSchedulingMutationResult,
  type WosPublishScheduleOperation,
  type WosRescheduleOperation,
  type WosSaveMachineOperation,
} from '@/lib/workshop-orders/scheduling-contract';
import { wosWorkerRoleLabel } from '@/lib/workshop-orders/production-assignment-contract';

const WEEKDAYS = [
  { value: 1, label: '周一' },
  { value: 2, label: '周二' },
  { value: 3, label: '周三' },
  { value: 4, label: '周四' },
  { value: 5, label: '周五' },
  { value: 6, label: '周六' },
  { value: 7, label: '周日' },
] as const;

function dateTimeLabel(value: string | null | undefined): string {
  if (!value) return '未记录';
  const date = new Date(value);
  if (!Number.isFinite(date.getTime())) return value;
  return new Intl.DateTimeFormat('zh-CN', {
    timeZone: 'Asia/Shanghai',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  }).format(date);
}

function localParts(value: string): {
  readonly date: string;
  readonly time: string;
} {
  const shifted = new Date(new Date(value).getTime() + 8 * 60 * 60 * 1000);
  return {
    date: shifted.toISOString().slice(0, 10),
    time: shifted.toISOString().slice(11, 16),
  };
}

function defaultScheduleDate(): string {
  return new Date(Date.now() + 8 * 60 * 60 * 1000 + 24 * 60 * 60 * 1000)
    .toISOString()
    .slice(0, 10);
}

function weekdayForLocalDate(value: string): number {
  const day = new Date(value + 'T00:00:00Z').getUTCDay();
  return day === 0 ? 7 : day;
}

function schedulingErrorLabel(code: string): string {
  switch (code) {
    case 'WOS_V1_SCHEDULE_MACHINE_TIME_CONFLICT':
      return '该机台在所选时间已有排程。';
    case 'WOS_V1_SCHEDULE_WORKER_TIME_CONFLICT':
      return '所选人员在对应时间已有排程。';
    case 'WOS_V1_SCHEDULE_OUTSIDE_WORK_WINDOW':
      return '所选时间超出机台配置的工作时段。';
    case 'WOS_V1_SCHEDULE_CAPACITY_EXCEEDED':
      return '所选时段的产能不足，无法覆盖整单数量。';
    case 'WOS_V1_SCHEDULE_WHOLE_ORDER_QUANTITY_REQUIRED':
      return 'V1 必须安排整单数量。';
    case 'WOS_V1_SCHEDULE_PAST_START_DENIED':
      return '首次排程不能使用已经过去的开始时间。';
    case 'WOS_V1_SCHEDULE_NEW_START_MUST_BE_FUTURE':
      return '改期后的开始时间必须晚于当前时间。';
    case 'WOS_V1_SCHEDULING_ACCEPTANCE_REQUIRED':
      return '缺少有效的经理排产受理。';
    case 'WOS_V1_SCHEDULING_ACCEPTANCE_PROOF_STALE':
      return '当前 Proof、Baseline 或物料证据已变化，请重新受理排产。';
    case 'WOS_V1_SCHEDULE_REVISION_CONFLICT':
    case 'WOS_V1_SCHEDULE_ORDER_STATE_CONFLICT':
    case 'WOS_V1_SCHEDULE_CONCURRENT_CONFLICT':
      return '排程版本已变化，请刷新后重试。';
    case 'WOS_V1_SCHEDULE_MACHINE_REQUIRED':
      return '请选择已经启用的机台。';
    case 'WOS_V1_SCHEDULE_WORKER_NOT_ACTIVE_OR_CROSS_ORG':
      return '所选人员已停用、不存在或不属于当前组织。';
    case 'WOS_V1_SCHEDULE_MACHINE_HAS_CURRENT_RESERVATION':
    case 'WOS_V1_SCHEDULE_MACHINE_STILL_RESERVED':
      return '该机台仍被当前排程占用，不能修改或停用。';
    default:
      return code;
  }
}

function OrderCard({
  item,
  selected,
  onSelect,
}: {
  readonly item: WosScheduleBoardItem;
  readonly selected: boolean;
  readonly onSelect: () => void;
}) {
  return (
    <button
      type="button"
      onClick={onSelect}
      className={`w-full border-l-4 px-3 py-3 text-left ${
        selected
          ? 'border-blue-700 bg-blue-50'
          : 'border-transparent bg-white hover:bg-slate-50'
      }`}
    >
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div className="min-w-0">
          <p className="truncate text-xs font-semibold text-slate-950">
            {item.productName}
          </p>
          <p className="mt-1 truncate text-[11px] text-slate-500">
            {item.orderNumber} · {item.customerName}
          </p>
        </div>
        <span className={`rounded-full px-2 py-0.5 text-[11px] font-medium ${
          item.workflowStatus === 'READY_TO_SCHEDULE'
            ? 'bg-amber-100 text-amber-900'
            : 'bg-emerald-100 text-emerald-900'
        }`}>
          {item.workflowStatus === 'READY_TO_SCHEDULE' ? '待排产' : '已排产'}
        </span>
      </div>
      <div className="mt-2 grid gap-1 text-[11px] text-slate-600">
        <p>整单 {item.requestedQuantity} 件 · {item.versionLabel}/v{item.version}</p>
        {item.schedule ? (
          <p>
            {dateTimeLabel(item.schedule.scheduledStart)}
            {' '}至 {dateTimeLabel(item.schedule.scheduledEnd)}
          </p>
        ) : (
          <p>计划出货 {item.plannedShipDate || '未填写'}</p>
        )}
        {item.schedule && (
          <p>{item.schedule.machineName} · 主生产人 {item.schedule.primaryWorkerName}</p>
        )}
      </div>
    </button>
  );
}

function ScheduleHistory({
  history,
}: {
  readonly history: readonly WosScheduleRevision[];
}) {
  if (history.length === 0) {
    return <p className="text-xs text-slate-500">暂无排程修订。</p>;
  }
  return (
    <ol className="space-y-2">
      {history.map(revision => (
        <li key={revision.id} className="border-l-2 border-slate-300 pl-3 text-xs">
          <p className="font-semibold text-slate-900">
            V{revision.revision} · {revision.status}
          </p>
          <p className="mt-1 text-slate-600">
            {dateTimeLabel(revision.scheduledStart)}
            {' '}至 {dateTimeLabel(revision.scheduledEnd)}
          </p>
          <p className="mt-1 text-slate-600">
            {revision.machine.machineName} · {revision.primaryWorker.employeeName}
            {' '}· 预计 {revision.estimatedHours} 小时
          </p>
          {revision.note && <p className="mt-1 text-slate-700">{revision.note}</p>}
        </li>
      ))}
    </ol>
  );
}

export default function ProductionSchedulingWorkspace({
  focusedOrderId,
  writeEnabled,
  onChanged = () => {},
}: {
  readonly focusedOrderId?: string;
  readonly writeEnabled: boolean;
  readonly onChanged?: () => void;
}) {
  const [board, setBoard] = useState<WosScheduleBoardResult | null>(null);
  const [machines, setMachines] = useState<readonly WosProductionMachine[]>([]);
  const [workers, setWorkers] = useState<readonly WosSchedulingWorker[]>([]);
  const [canManageMachines, setCanManageMachines] = useState(false);
  const [selectedOrderId, setSelectedOrderId] = useState<string | null>(
    focusedOrderId ?? null,
  );
  const [orderDetail, setOrderDetail] =
    useState<WosScheduleOrderResult | null>(null);
  const [tab, setTab] = useState<'READY_TO_SCHEDULE' | 'SCHEDULED'>(
    'READY_TO_SCHEDULE',
  );
  const [loading, setLoading] = useState(true);
  const [detailLoading, setDetailLoading] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const [machineEditorOpen, setMachineEditorOpen] = useState(false);
  const [machineId, setMachineId] = useState<string | null>(null);
  const [machineName, setMachineName] = useState('');
  const [machineCode, setMachineCode] = useState('');
  const [machineActive, setMachineActive] = useState(true);
  const [capacityPerHour, setCapacityPerHour] = useState('100');
  const [weekdays, setWeekdays] = useState<readonly number[]>([1, 2, 3, 4, 5, 6]);
  const [workStart, setWorkStart] = useState('09:00');
  const [workEnd, setWorkEnd] = useState('18:00');
  const [scheduleForm, setScheduleForm] = useState({
    machineId: '',
    scheduleDate: defaultScheduleDate(),
    startTime: '09:00',
    endTime: '18:00',
    primaryWorkerId: '',
    assistantWorkerIds: [] as readonly string[],
    note: '',
  });
  const pendingRequests = useRef(new Map<string, string>());
  const appliedFocusedOrderId = useRef<string | null>(null);

  const loadBoard = useCallback(async (signal?: AbortSignal) => {
    try {
      const result = await fetchWosSchedulingBoard(signal);
      if (signal?.aborted) return null;
      if (!result.ok || result.code !== 'OK'
        || !isWosScheduleBoardResult(result.data)) {
        setMessage('排程列表读取失败：' + result.code);
        return null;
      }
      const next = result.data as WosScheduleBoardResult;
      setBoard(next);
      return next;
    } catch {
      if (!signal?.aborted) {
        setMessage('排程列表网络读取失败。');
      }
      return null;
    }
  }, []);

  const loadResources = useCallback(async (signal?: AbortSignal) => {
    try {
      const result = await fetchWosSchedulingResources(signal);
      if (signal?.aborted) return;
      const data = result.data && typeof result.data === 'object'
        ? result.data as Record<string, unknown>
        : null;
      const machineData = data?.machines;
      const workerData = data?.workers;
      if (!result.ok
        || !isWosMachineListResult(machineData)
        || !isWosScheduleWorkerListResult(workerData)) {
        setMessage('机台或人员配置读取失败：' + result.code);
        return;
      }
      const machineRows = machineData as {
        readonly machines: readonly WosProductionMachine[];
        readonly canManage: boolean;
      };
      const workerRows = workerData as {
        readonly workers: readonly WosSchedulingWorker[];
      };
      setMachines(machineRows.machines);
      setCanManageMachines(machineRows.canManage);
      setWorkers(workerRows.workers);
    } catch {
      if (!signal?.aborted) {
        setMessage('机台或人员配置网络读取失败。');
      }
    }
  }, []);

  const loadOrder = useCallback(async (
    orderId: string,
    signal?: AbortSignal,
  ) => {
    setDetailLoading(true);
    try {
      const result = await fetchWosSchedulingOrder(orderId, signal);
      if (signal?.aborted) return;
      if (!result.ok || result.code !== 'OK'
        || !isWosScheduleOrderResult(result.data, orderId)) {
        setOrderDetail(null);
        setMessage('订单排程详情读取失败：' + result.code);
        return;
      }
      const next = result.data as WosScheduleOrderResult;
      setOrderDetail(next);
      if (next.currentSchedule) {
        const start = localParts(next.currentSchedule.scheduledStart);
        const end = localParts(next.currentSchedule.scheduledEnd);
        setScheduleForm({
          machineId: next.currentSchedule.machine.id,
          scheduleDate: start.date,
          startTime: start.time,
          endTime: end.time,
          primaryWorkerId: next.currentSchedule.primaryWorker.id,
          assistantWorkerIds: next.currentSchedule.assistantWorkers
            .map(worker => worker.id),
          note: '',
        });
      } else {
        const firstMachine = machines.find(machine => machine.isActive);
        const firstWorker = workers[0];
        setScheduleForm(current => ({
          ...current,
          machineId: firstMachine?.id ?? '',
          primaryWorkerId: firstWorker?.id ?? '',
          assistantWorkerIds: [],
          note: '',
        }));
      }
    } catch {
      if (!signal?.aborted) {
        setOrderDetail(null);
        setMessage('订单排程详情网络读取失败。');
      }
    } finally {
      if (!signal?.aborted) setDetailLoading(false);
    }
  }, [machines, workers]);

  useEffect(() => {
    const controller = new AbortController();
    setLoading(true);
    void Promise.all([
      loadBoard(controller.signal),
      loadResources(controller.signal),
    ]).finally(() => {
      if (!controller.signal.aborted) setLoading(false);
    });
    return () => controller.abort();
  }, [loadBoard, loadResources]);

  useEffect(() => {
    if (focusedOrderId && appliedFocusedOrderId.current !== focusedOrderId) {
      const focusedItem = board?.items.find(item => item.id === focusedOrderId);
      setSelectedOrderId(focusedOrderId);
      if (focusedItem) {
        setTab(focusedItem.workflowStatus);
        appliedFocusedOrderId.current = focusedOrderId;
      }
      return;
    }
    if (!focusedOrderId) appliedFocusedOrderId.current = null;
    if (selectedOrderId || !board) return;
    const first = board.items.find(item => item.workflowStatus === tab)
      ?? board.items[0];
    if (first) setSelectedOrderId(first.id);
  }, [board, focusedOrderId, selectedOrderId, tab]);

  useEffect(() => {
    if (!selectedOrderId) {
      setOrderDetail(null);
      return;
    }
    setOrderDetail(null);
    const controller = new AbortController();
    void loadOrder(selectedOrderId, controller.signal);
    return () => controller.abort();
  }, [loadOrder, selectedOrderId]);

  const visibleItems = useMemo(() => (
    board?.items.filter(item => item.workflowStatus === tab) ?? []
  ), [board, tab]);
  const activeMachines = machines.filter(machine => machine.isActive);
  const selectedMachine = activeMachines.find(
    machine => machine.id === scheduleForm.machineId,
  ) ?? null;
  const selectedWeekday = weekdayForLocalDate(scheduleForm.scheduleDate);
  const selectedWindow = selectedMachine?.windows.find(window =>
    window.weekday === selectedWeekday
    && window.localStartTime.slice(0, 5) <= scheduleForm.startTime
    && window.localEndTime.slice(0, 5) >= scheduleForm.endTime) ?? null;
  const canEditOrder = Boolean(
    writeEnabled
    && !detailLoading
    && orderDetail
    && orderDetail.order.id === selectedOrderId
    && (
      (orderDetail.capabilities.canPublish
        && orderDetail.order.workflowStatus === 'READY_TO_SCHEDULE')
      || (orderDetail.capabilities.canReschedule
        && orderDetail.order.workflowStatus === 'SCHEDULED')
    ),
  );

  function requestIdFor(fingerprint: string): string {
    const current = pendingRequests.current.get(fingerprint)
      ?? crypto.randomUUID();
    pendingRequests.current.set(fingerprint, current);
    return current;
  }

  function toggleAssistant(workerId: string): void {
    setScheduleForm(current => ({
      ...current,
      assistantWorkerIds: current.assistantWorkerIds.includes(workerId)
        ? current.assistantWorkerIds.filter(id => id !== workerId)
        : [...current.assistantWorkerIds, workerId],
    }));
  }

  async function saveMachine(): Promise<void> {
    if (busy || !writeEnabled || !canManageMachines) return;
    const operation: Omit<WosSaveMachineOperation, 'requestId'> = {
      operation: 'SAVE_MACHINE',
      machineId,
      machineName: machineName.trim(),
      machineCode: machineCode.trim() || null,
      isActive: machineActive,
      capacityPerHour: Number(capacityPerHour),
      weekdays: [...weekdays].sort((left, right) => left - right),
      localStartTime: workStart,
      localEndTime: workEnd,
    };
    if (!operation.machineName
      || !Number.isSafeInteger(operation.capacityPerHour)
      || operation.capacityPerHour < 1
      || operation.weekdays.length === 0
      || operation.localStartTime >= operation.localEndTime) {
      setMessage('请完整填写机台名称、人工估算产能、工作时段和工作日。');
      return;
    }
    const fingerprint = JSON.stringify(operation);
    const request: WosSaveMachineOperation = {
      ...operation,
      requestId: requestIdFor(fingerprint),
    };
    setBusy(true);
    setMessage('正在保存机台配置...');
    try {
      const result = await submitWosSaveMachine(request);
      if (!result.ok
        || result.code !== 'WOS_V1_MACHINE_SAVED'
        || !isWosMachineSaveResult(result.data, request)) {
        setMessage('机台未保存：' + schedulingErrorLabel(result.code));
        return;
      }
      pendingRequests.current.delete(fingerprint);
      setMachineEditorOpen(false);
      setMachineId(null);
      setMachineName('');
      setMachineCode('');
      setCapacityPerHour('100');
      setWeekdays([1, 2, 3, 4, 5, 6]);
      setWorkStart('09:00');
      setWorkEnd('18:00');
      setMachineActive(true);
      setMessage('机台与工作时段已保存。');
      await loadResources();
      onChanged();
    } catch {
      setMessage('网络结果未知；相同内容重试会复用请求 ID。');
    } finally {
      setBusy(false);
    }
  }

  async function publishSchedule(): Promise<void> {
    if (busy || !writeEnabled || !orderDetail || !canEditOrder
      || orderDetail.order.id !== selectedOrderId
      || !scheduleForm.primaryWorkerId) return;
    if (!selectedWindow) {
      setMessage('所选时间不在该机台已配置的工作时段内。');
      return;
    }
    const reschedule = orderDetail.order.workflowStatus === 'SCHEDULED';
    if (reschedule && scheduleForm.note.trim().length < 5) {
      setMessage('改期、换机台或换人时必须填写至少 5 个字的调整原因。');
      return;
    }
    if (reschedule && !orderDetail.currentSchedule) {
      setMessage('当前排程修订缺失，请刷新后重试。');
      return;
    }

    const base = {
      orderId: orderDetail.order.id,
      expectedVersion: orderDetail.order.version,
      machineId: scheduleForm.machineId,
      scheduleDate: scheduleForm.scheduleDate,
      startTime: scheduleForm.startTime,
      endTime: scheduleForm.endTime,
      primaryWorkerId: scheduleForm.primaryWorkerId,
      assistantWorkerIds: [...scheduleForm.assistantWorkerIds],
      plannedQuantity: orderDetail.order.requestedQuantity,
      note: scheduleForm.note.trim() || undefined,
    };
    const operation = reschedule
      ? {
          ...base,
          operation: 'RESCHEDULE_SCHEDULE' as const,
          expectedScheduleRevision:
            orderDetail.currentSchedule?.revision ?? 0,
          note: scheduleForm.note.trim(),
        }
      : {
          ...base,
          operation: 'PUBLISH_SCHEDULE' as const,
        };

    const fingerprint = JSON.stringify(operation);
    const request = {
      ...operation,
      requestId: requestIdFor(fingerprint),
    } as WosPublishScheduleOperation | WosRescheduleOperation;
    setBusy(true);
    setMessage('正在原子校验证据、产能和资源冲突...');
    try {
      const result = await submitWosPublishSchedule(request);
      if (!result.ok
        || result.code !== operation.operation + '_VERIFIED'
        || !isWosSchedulingMutationResult(result.data, request)) {
        setMessage('排程未保存：' + schedulingErrorLabel(result.code));
        return;
      }
      pendingRequests.current.delete(fingerprint);
      setMessage(reschedule ? '排程调整已保存并保留旧修订。' : '正式排程已发布。');
      const nextBoard = await loadBoard();
      await loadOrder(orderDetail.order.id);
      if (nextBoard) {
        setTab('SCHEDULED');
        setSelectedOrderId(orderDetail.order.id);
      }
      onChanged();
    } catch {
      setMessage('网络结果未知；相同内容重试会复用请求 ID。');
    } finally {
      setBusy(false);
    }
  }

  function editMachine(machine: WosProductionMachine): void {
    const firstWindow = machine.windows[0];
    setMachineId(machine.id);
    setMachineName(machine.machineName);
    setMachineCode(machine.machineCode ?? '');
    setMachineActive(machine.isActive);
    setCapacityPerHour(String(machine.capacityPerHour));
    setWeekdays(machine.windows.map(window => window.weekday));
    setWorkStart(firstWindow?.localStartTime.slice(0, 5) ?? '09:00');
    setWorkEnd(firstWindow?.localEndTime.slice(0, 5) ?? '18:00');
    setMachineEditorOpen(true);
    setMessage('');
  }

  return (
    <div className="space-y-5">
      {message && (
        <p role="status" className="border-l-4 border-amber-500 bg-amber-50 px-3 py-2 text-xs text-amber-950">
          {message}
        </p>
      )}

      {!loading && canManageMachines && (
        <section className="border-y border-slate-200 bg-white py-4">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div>
              <h2 className="text-sm font-semibold text-slate-950">机台与工作时段</h2>
              <p className="mt-1 text-xs text-slate-600">
                产能来源统一标记为人工估算；启用机台前必须填写真实工作时段。
              </p>
            </div>
            <button
              type="button"
              onClick={() => {
                setMachineId(null);
                setMachineName('');
                setMachineCode('');
                setMachineActive(true);
                setMachineEditorOpen(current => !current);
              }}
              className="min-h-10 rounded-md border border-slate-400 px-3 text-xs font-semibold text-slate-900"
            >
              {machineEditorOpen ? '收起机台表单' : '新增机台'}
            </button>
          </div>

          <div className="mt-3 grid gap-2 md:grid-cols-2 xl:grid-cols-3">
            {machines.length === 0 && (
              <p className="border border-dashed border-slate-300 p-3 text-xs text-slate-600">
                尚未配置机台。正式排程前必须补充真实机台、工作时段和人工产能估算。
              </p>
            )}
            {machines.map(machine => (
              <article key={machine.id} className="border border-slate-200 bg-slate-50 p-3">
                <div className="flex items-start justify-between gap-2">
                  <div>
                    <p className="text-sm font-semibold text-slate-950">
                      {machine.machineName}
                    </p>
                    <p className="mt-1 text-xs text-slate-600">
                      {machine.machineCode || '无编号'} · {machine.isActive ? '启用' : '停用'}
                    </p>
                  </div>
                  <button
                    type="button"
                    onClick={() => editMachine(machine)}
                    className="min-h-9 rounded-md border border-slate-300 bg-white px-2 text-xs font-medium"
                  >
                    编辑
                  </button>
                </div>
                <p className="mt-2 text-xs text-slate-700">
                  人工估算 {machine.capacityPerHour} 件/小时
                </p>
                <p className="mt-1 text-[11px] text-slate-600">
                  {machine.windows.map(window =>
                    WEEKDAYS.find(day => day.value === window.weekday)?.label
                    + ' '
                    + window.localStartTime.slice(0, 5)
                    + '-'
                    + window.localEndTime.slice(0, 5)).join('；') || '未配置时段'}
                </p>
              </article>
            ))}
          </div>

          {machineEditorOpen && (
            <div className="mt-4 border-t border-slate-200 pt-4">
              <div className="grid gap-3 md:grid-cols-2 xl:grid-cols-4">
                <label className="text-xs font-medium text-slate-800">
                  机台名称
                  <input
                    value={machineName}
                    onChange={event => setMachineName(event.target.value)}
                    maxLength={120}
                    className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                  />
                </label>
                <label className="text-xs font-medium text-slate-800">
                  机台编号
                  <input
                    value={machineCode}
                    onChange={event => setMachineCode(event.target.value)}
                    maxLength={60}
                    className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                  />
                </label>
                <label className="text-xs font-medium text-slate-800">
                  人工估算产能（件/小时）
                  <input
                    type="number"
                    min={1}
                    max={1000000}
                    value={capacityPerHour}
                    onChange={event => setCapacityPerHour(event.target.value)}
                    className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                  />
                </label>
                <label className="text-xs font-medium text-slate-800">
                  状态
                  <select
                    value={machineActive ? 'ACTIVE' : 'INACTIVE'}
                    onChange={event => setMachineActive(event.target.value === 'ACTIVE')}
                    className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                  >
                    <option value="ACTIVE">启用</option>
                    <option value="INACTIVE">停用</option>
                  </select>
                </label>
              </div>
              <div className="mt-3 flex flex-wrap items-center gap-3 text-xs text-slate-800">
                <span className="font-medium">工作日</span>
                {WEEKDAYS.map(day => (
                  <label key={day.value} className="inline-flex items-center gap-1">
                    <input
                      type="checkbox"
                      checked={weekdays.includes(day.value)}
                      onChange={() => setWeekdays(current =>
                        current.includes(day.value)
                          ? current.filter(value => value !== day.value)
                          : [...current, day.value])}
                      className="h-4 w-4"
                    />
                    {day.label}
                  </label>
                ))}
              </div>
              <div className="mt-3 grid gap-3 sm:grid-cols-2">
                <label className="text-xs font-medium text-slate-800">
                  工作开始
                  <input
                    type="time"
                    value={workStart}
                    onChange={event => setWorkStart(event.target.value)}
                    className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                  />
                </label>
                <label className="text-xs font-medium text-slate-800">
                  工作结束
                  <input
                    type="time"
                    value={workEnd}
                    onChange={event => setWorkEnd(event.target.value)}
                    className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                  />
                </label>
              </div>
              <button
                type="button"
                onClick={() => { void saveMachine(); }}
                disabled={busy || !writeEnabled}
                className="mt-3 min-h-10 rounded-md bg-slate-900 px-4 text-xs font-semibold text-white disabled:opacity-40"
              >
                {busy ? '保存中...' : '保存机台配置'}
              </button>
            </div>
          )}
        </section>
      )}

      <div className="grid gap-5 xl:grid-cols-[minmax(280px,0.8fr)_minmax(0,1.7fr)]">
        <section className="min-w-0 border-y border-slate-200 bg-white">
          <div className="flex border-b border-slate-200" role="tablist" aria-label="排产状态">
            <button
              type="button"
              role="tab"
              aria-selected={tab === 'READY_TO_SCHEDULE'}
              onClick={() => {
                setTab('READY_TO_SCHEDULE');
                const first = board?.items.find(item =>
                  item.workflowStatus === 'READY_TO_SCHEDULE');
                if (first) setSelectedOrderId(first.id);
              }}
              className={`min-h-11 flex-1 border-b-2 px-3 text-xs font-semibold ${
                tab === 'READY_TO_SCHEDULE'
                  ? 'border-blue-700 text-blue-900'
                  : 'border-transparent text-slate-600'
              }`}
            >
              待排产 {board?.counts.READY_TO_SCHEDULE ?? 0}
            </button>
            <button
              type="button"
              role="tab"
              aria-selected={tab === 'SCHEDULED'}
              onClick={() => {
                setTab('SCHEDULED');
                const first = board?.items.find(item =>
                  item.workflowStatus === 'SCHEDULED');
                if (first) setSelectedOrderId(first.id);
              }}
              className={`min-h-11 flex-1 border-b-2 px-3 text-xs font-semibold ${
                tab === 'SCHEDULED'
                  ? 'border-blue-700 text-blue-900'
                  : 'border-transparent text-slate-600'
              }`}
            >
              已排产 {board?.counts.SCHEDULED ?? 0}
            </button>
          </div>
          <div className="divide-y divide-slate-100">
            {loading && (
              <p className="p-4 text-xs text-slate-600">正在读取排程...</p>
            )}
            {!loading && visibleItems.length === 0 && (
              <p className="p-4 text-xs text-slate-600">
                {tab === 'READY_TO_SCHEDULE'
                  ? '当前没有已受理、等待排产的订单。'
                  : '当前没有已排产订单。'}
              </p>
            )}
            {visibleItems.map(item => (
              <OrderCard
                key={item.id}
                item={item}
                selected={selectedOrderId === item.id}
                onSelect={() => setSelectedOrderId(item.id)}
              />
            ))}
          </div>
        </section>

        <section className="min-w-0 border-y border-slate-200 bg-white p-4">
          {!selectedOrderId && (
            <p className="text-sm text-slate-600">请选择一张订单查看或安排排程。</p>
          )}
          {detailLoading && (
            <p className="text-xs text-slate-600">正在读取订单排程详情...</p>
          )}
          {orderDetail && (
            <div className="space-y-4">
              <div className="flex flex-wrap items-start justify-between gap-3">
                <div>
                  <h2 className="text-base font-semibold text-slate-950">
                    {orderDetail.order.productName}
                  </h2>
                  <p className="mt-1 text-xs text-slate-600">
                    {orderDetail.order.orderNumber} · {orderDetail.order.customerName}
                    {' '}· {orderDetail.order.versionLabel}/v{orderDetail.order.version}
                  </p>
                </div>
                <span className={`rounded-full px-3 py-1 text-xs font-semibold ${
                  orderDetail.order.workflowStatus === 'SCHEDULED'
                    ? 'bg-emerald-100 text-emerald-900'
                    : 'bg-amber-100 text-amber-900'
                }`}>
                  {orderDetail.order.workflowStatus === 'SCHEDULED'
                    ? '已排产，等待开工放行'
                    : '待安排机台、人员和时间'}
                </span>
              </div>

              {orderDetail.blockers.length > 0 && (
                <div className="border-l-4 border-red-500 bg-red-50 px-3 py-2">
                  {orderDetail.blockers.map(blocker => (
                    <p key={blocker.code} className="text-xs text-red-900">
                      {blocker.label}
                    </p>
                  ))}
                </div>
              )}

              {orderDetail.currentSchedule && (
                <div className="grid gap-2 border-y border-slate-200 py-3 text-xs sm:grid-cols-2 xl:grid-cols-4">
                  <p><span className="text-slate-500">机台：</span>{orderDetail.currentSchedule.machine.machineName}</p>
                  <p><span className="text-slate-500">时间：</span>{dateTimeLabel(orderDetail.currentSchedule.scheduledStart)} 至 {dateTimeLabel(orderDetail.currentSchedule.scheduledEnd)}</p>
                  <p><span className="text-slate-500">主生产人：</span>{orderDetail.currentSchedule.primaryWorker.employeeName}</p>
                  <p><span className="text-slate-500">协助人员：</span>{orderDetail.currentSchedule.assistantWorkers.map(worker => worker.employeeName).join('、') || '无'}</p>
                  <p><span className="text-slate-500">整单数量：</span>{orderDetail.currentSchedule.plannedQuantity} 件</p>
                  <p><span className="text-slate-500">预计工时：</span>{orderDetail.currentSchedule.estimatedHours} 小时</p>
                  <p><span className="text-slate-500">产能上限：</span>{orderDetail.currentSchedule.capacityQuantity} 件</p>
                  <p><span className="text-slate-500">产能来源：</span>人工估算</p>
                </div>
              )}

              {canEditOrder && (
                <div className="space-y-3">
                  <div className="grid gap-3 md:grid-cols-2">
                    <label className="text-xs font-medium text-slate-800">
                      机台
                      <select
                        value={scheduleForm.machineId}
                        onChange={event => setScheduleForm(current => ({
                          ...current,
                          machineId: event.target.value,
                        }))}
                        disabled={busy}
                        className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                      >
                        <option value="">请选择机台</option>
                        {activeMachines.map(machine => (
                          <option key={machine.id} value={machine.id}>
                            {machine.machineName} · 人工估算 {machine.capacityPerHour} 件/小时
                          </option>
                        ))}
                      </select>
                    </label>
                    <label className="text-xs font-medium text-slate-800">
                      排产日期（中国时间）
                      <input
                        type="date"
                        value={scheduleForm.scheduleDate}
                        onChange={event => setScheduleForm(current => ({
                          ...current,
                          scheduleDate: event.target.value,
                        }))}
                        disabled={busy}
                        className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                      />
                    </label>
                    <label className="text-xs font-medium text-slate-800">
                      开始时间
                      <input
                        type="time"
                        value={scheduleForm.startTime}
                        onChange={event => setScheduleForm(current => ({
                          ...current,
                          startTime: event.target.value,
                        }))}
                        disabled={busy}
                        className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                      />
                    </label>
                    <label className="text-xs font-medium text-slate-800">
                      结束时间
                      <input
                        type="time"
                        value={scheduleForm.endTime}
                        onChange={event => setScheduleForm(current => ({
                          ...current,
                          endTime: event.target.value,
                        }))}
                        disabled={busy}
                        className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                      />
                    </label>
                    <label className="text-xs font-medium text-slate-800">
                      主生产人
                      <select
                        value={scheduleForm.primaryWorkerId}
                        onChange={event => setScheduleForm(current => ({
                          ...current,
                          primaryWorkerId: event.target.value,
                          assistantWorkerIds: current.assistantWorkerIds
                            .filter(id => id !== event.target.value),
                        }))}
                        disabled={busy}
                        className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                      >
                        <option value="">请选择主生产人</option>
                        {workers.map(worker => (
                          <option key={worker.id} value={worker.id}>
                            {worker.employeeName} · {wosWorkerRoleLabel(worker.workerRole)}
                            {worker.employeeCode ? ` · ${worker.employeeCode}` : ''}
                          </option>
                        ))}
                      </select>
                    </label>
                    <div className="text-xs font-medium text-slate-800">
                      整单计划数量
                      <p className="mt-1 flex min-h-10 items-center rounded-md border border-slate-200 bg-slate-50 px-3 text-sm font-semibold text-slate-900">
                        {orderDetail.order.requestedQuantity} 件
                      </p>
                    </div>
                  </div>

                  <fieldset>
                    <legend className="text-xs font-medium text-slate-800">
                      协助人员（可多选）
                    </legend>
                    <div className="mt-1 grid gap-1 sm:grid-cols-2 xl:grid-cols-3">
                      {workers.filter(worker =>
                        worker.id !== scheduleForm.primaryWorkerId).map(worker => (
                        <label key={worker.id} className="flex min-h-9 items-center gap-2 border border-slate-200 px-2 text-xs text-slate-800">
                          <input
                            type="checkbox"
                            checked={scheduleForm.assistantWorkerIds.includes(worker.id)}
                            onChange={() => toggleAssistant(worker.id)}
                            disabled={busy}
                            className="h-4 w-4"
                          />
                          <span>{worker.employeeName} · {wosWorkerRoleLabel(worker.workerRole)}</span>
                        </label>
                      ))}
                    </div>
                  </fieldset>

                  <p className={`border-l-4 px-3 py-2 text-xs ${
                    selectedWindow
                      ? 'border-emerald-500 bg-emerald-50 text-emerald-950'
                      : 'border-amber-500 bg-amber-50 text-amber-950'
                  }`}>
                    {selectedMachine
                      ? selectedWindow
                        ? `工作时段 ${selectedWindow.localStartTime.slice(0, 5)}-${selectedWindow.localEndTime.slice(0, 5)}；最终冲突与产能由数据库重新核验。`
                        : '当前所选时间不在该机台配置的工作时段内。'
                      : '请选择机台。'}
                  </p>

                  <label className="block text-xs font-medium text-slate-800">
                    {orderDetail.order.workflowStatus === 'SCHEDULED'
                      ? '调整原因（至少 5 个字）'
                      : '排程备注（选填）'}
                    <textarea
                      value={scheduleForm.note}
                      onChange={event => setScheduleForm(current => ({
                        ...current,
                        note: event.target.value,
                      }))}
                      disabled={busy}
                      maxLength={500}
                      rows={2}
                      className="mt-1 w-full rounded-md border border-slate-300 p-2 text-sm"
                    />
                  </label>

                  <button
                    type="button"
                    onClick={() => { void publishSchedule(); }}
                    disabled={busy
                      || !scheduleForm.machineId
                      || !scheduleForm.primaryWorkerId
                      || !selectedWindow
                      || (orderDetail.order.workflowStatus === 'SCHEDULED'
                        && scheduleForm.note.trim().length < 5)}
                    className="min-h-11 rounded-md bg-blue-900 px-4 text-xs font-semibold text-white disabled:opacity-40"
                  >
                    {busy
                      ? '保存中...'
                      : orderDetail.order.workflowStatus === 'SCHEDULED'
                        ? '确认改期 / 换机 / 换人'
                        : '发布正式排程'}
                  </button>
                </div>
              )}

              <details className="border-t border-slate-200 pt-3">
                <summary className="cursor-pointer text-xs font-semibold text-slate-900">
                  排程修订历史（{orderDetail.history.length}）
                </summary>
                <div className="mt-3">
                  <ScheduleHistory history={orderDetail.history} />
                </div>
              </details>

              <p className="text-xs font-medium text-red-800">
                已排产不代表已放行或已开工；canStart=false、productionStarted=false。
              </p>
            </div>
          )}
        </section>
      </div>
    </div>
  );
}
