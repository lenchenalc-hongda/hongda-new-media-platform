'use client';

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  fetchWosSchedulingBoard,
  fetchWosSchedulingOrder,
  fetchWosSchedulingResources,
  submitWosPreviewSchedule,
  submitWosPublishSchedule,
  submitWosSaveMachine,
  type WosProductionMachine,
  type WosScheduleBoardItem,
  type WosScheduleBoardResult,
  type WosScheduleOrderResult,
  type WosSchedulePreviewResult,
  type WosScheduleRevision,
  type WosScheduleSegment,
  type WosSchedulingWorker,
} from '@/lib/workshop-orders/scheduling-client';
import {
  isWosMachineListResult,
  isWosMachineSaveResult,
  isWosScheduleBoardResult,
  isWosScheduleOrderResult,
  isWosSchedulePreviewResult,
  isWosScheduleWorkerListResult,
  isWosSchedulingMutationResult,
  sameWosInstant,
  shanghaiLocalToIso,
  type WosPreviewScheduleOperation,
  type WosPublishScheduleOperation,
  type WosRescheduleOperation,
  type WosSaveMachineOperation,
} from '@/lib/workshop-orders/scheduling-contract';
import {
  resolveWosSchedulingSelection,
  type WosSchedulingTab,
} from '@/lib/workshop-orders/scheduling-selection';
import { wosWorkerRoleLabel } from '@/lib/workshop-orders/production-assignment-contract';
import {
  WOS_WEEKDAYS,
  applyWeeklyWindowPreset,
  groupScheduleSegments,
  sortWorkWindows,
  validateWorkWindows,
  type WosMachineWindowDraft,
} from '@/lib/workshop-orders/scheduling-calendar';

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

function schedulingErrorLabel(code: string): string {
  const normalized = code.split(':')[0]?.trim() ?? code;
  const detail = code.includes(':')
    ? code.slice(code.indexOf(':') + 1).trim()
    : '';
  const withDetail = (label: string) => detail ? `${label} ${detail}` : label;
  switch (normalized) {
    case 'WOS_V1_SCHEDULE_MACHINE_TIME_CONFLICT':
      return withDetail('该机台在指定片段已有排程，请查看冲突详情。');
    case 'WOS_V1_SCHEDULE_WORKER_TIME_CONFLICT':
      return withDetail('所选人员在指定片段已有排程，请查看冲突详情。');
    case 'WOS_V1_SCHEDULE_MACHINE_CONFIGURATION_CONFLICT':
      return '机台配置已被其他账号更新，请刷新后重试。';
    case 'WOS_V1_SCHEDULE_MACHINE_VERSIONED_RPC_REQUIRED':
      return '该机台已配置多个工作时段，请刷新页面后使用新版周历表单。';
    case 'WOS_V1_SCHEDULE_MACHINE_WINDOWS_OVERLAP':
      return '同一工作日的工作时段不能重复或重叠。';
    case 'WOS_V1_SCHEDULE_WORK_WINDOWS_MISSING':
      return '机台尚未配置有效工作日历。';
    case 'WOS_V1_SCHEDULE_CALENDAR_LIMIT_EXCEEDED':
      return '按当前工作日历无法在搜索上限内完成整单，请检查工作日、时段或产能。';
    case 'WOS_V1_SCHEDULE_SEGMENT_LIMIT_EXCEEDED':
      return '整单所需工作片段超过上限，请调整工作日历或产能。';
    case 'WOS_V1_SCHEDULE_PREVIEW_STALE':
      return '机台、工作日历、订单或人员已变化，请重新生成排程预览。';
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
      return withDetail(normalized);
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
          <>
            <p>
              跨期 {dateTimeLabel(item.schedule.scheduledStart)}
              {' '}至 {dateTimeLabel(item.schedule.scheduledEnd)}
            </p>
            <p>
              {item.schedule.workingDayCount} 个工作日 ·
              {' '}{item.schedule.estimatedHours} 有效工时 ·
              {' '}{item.schedule.segmentCount} 个片段
            </p>
          </>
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

function timeLabel(value: string): string {
  return new Intl.DateTimeFormat('zh-CN', {
    timeZone: 'Asia/Shanghai',
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  }).format(new Date(value));
}

function DailySegments({
  segments,
}: {
  readonly segments: readonly WosScheduleSegment[];
}) {
  const days = groupScheduleSegments(segments);
  return (
    <div className="mt-2 space-y-2">
      {days.map(day => (
        <section
          key={day.workDate}
          className="border border-slate-200 bg-slate-50 p-2"
        >
          <p className="font-semibold text-slate-900">
            {day.workDate} · {
              WOS_WEEKDAYS.find(item => item.value === day.weekday)?.label
            }
          </p>
          <ul className="mt-1 grid gap-1 sm:grid-cols-2">
            {day.segments.map(segment => (
              <li key={segment.id || segment.sequence}>
                第 {segment.sequence} 段：
                {' '}{timeLabel(segment.scheduledStart)}
                -{timeLabel(segment.scheduledEnd)}
                {' '}（{segment.effectiveMinutes} 分钟）
              </li>
            ))}
          </ul>
        </section>
      ))}
    </div>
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
            跨期 {dateTimeLabel(revision.scheduledStart)}
            {' '}至 {dateTimeLabel(revision.scheduledEnd)}
          </p>
          <p className="mt-1 text-slate-600">
            {revision.machine.machineName} · {revision.primaryWorker.employeeName}
            {' '}· {revision.workingDayCount} 个工作日
            {' '}· {revision.estimatedHours} 有效工时
            {' '}· {revision.segmentCount} 个片段
          </p>
          {revision.note && <p className="mt-1 text-slate-700">{revision.note}</p>}
          {revision.segments.length > 0 && (
            <details className="mt-2">
              <summary className="cursor-pointer font-medium text-slate-800">
                查看每日片段
              </summary>
              <DailySegments segments={revision.segments} />
            </details>
          )}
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
  const [tab, setTab] = useState<WosSchedulingTab>('READY_TO_SCHEDULE');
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
  const [machineConfigurationRevision, setMachineConfigurationRevision] =
    useState<number | null>(null);
  const [machineWindows, setMachineWindows] = useState<
    readonly WosMachineWindowDraft[]
  >([
    { weekday: 1, localStartTime: '09:00', localEndTime: '18:00' },
  ]);
  const [presetMorningStart, setPresetMorningStart] = useState('07:30');
  const [presetMorningEnd, setPresetMorningEnd] = useState('11:45');
  const [presetAfternoonStart, setPresetAfternoonStart] = useState('13:45');
  const [presetAfternoonEnd, setPresetAfternoonEnd] = useState('17:30');
  const [scheduleForm, setScheduleForm] = useState({
    machineId: '',
    scheduleDate: defaultScheduleDate(),
    startTime: '09:00',
    primaryWorkerId: '',
    assistantWorkerIds: [] as readonly string[],
    note: '',
  });
  const [preview, setPreview] = useState<WosSchedulePreviewResult | null>(null);
  const [previewBusy, setPreviewBusy] = useState(false);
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
      setPreview(null);
      if (next.currentSchedule) {
        const start = localParts(next.currentSchedule.scheduledStart);
        setScheduleForm({
          machineId: next.currentSchedule.machine.id,
          scheduleDate: start.date,
          startTime: start.time,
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
    const selection = resolveWosSchedulingSelection({
      focusedOrderId,
      appliedFocusedOrderId: appliedFocusedOrderId.current,
      boardLoaded: Boolean(board),
      items: board?.items ?? [],
      selectedOrderId,
      tab,
    });
    appliedFocusedOrderId.current = selection.appliedFocusedOrderId;
    if (selection.selectedOrderId !== selectedOrderId) {
      setSelectedOrderId(selection.selectedOrderId);
    }
    if (selection.tab !== tab) setTab(selection.tab);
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
  const machineWindowIssues = validateWorkWindows(machineWindows);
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

  useEffect(() => {
    setPreview(null);
  }, [
    scheduleForm.machineId,
    scheduleForm.scheduleDate,
    scheduleForm.startTime,
    scheduleForm.primaryWorkerId,
    scheduleForm.assistantWorkerIds,
    orderDetail?.order.version,
    orderDetail?.order.workflowStatus,
    orderDetail?.currentSchedule?.revision,
  ]);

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

  function updateMachineWindow(
    index: number,
    patch: Partial<WosMachineWindowDraft>,
  ): void {
    setMachineWindows(current => current.map((window, currentIndex) =>
      currentIndex === index ? { ...window, ...patch } : window));
  }

  function addMachineWindow(weekday: number): void {
    setMachineWindows(current => sortWorkWindows([
      ...current,
      { weekday, localStartTime: '09:00', localEndTime: '18:00' },
    ]));
  }

  function removeMachineWindow(index: number): void {
    setMachineWindows(current =>
      current.filter((_, currentIndex) => currentIndex !== index));
  }

  function applyPreset(weekdaysToApply: readonly number[]): void {
    const presetWindows = [
      {
        localStartTime: presetMorningStart,
        localEndTime: presetMorningEnd,
      },
      {
        localStartTime: presetAfternoonStart,
        localEndTime: presetAfternoonEnd,
      },
    ];
    const issues = validateWorkWindows(
      presetWindows.map(window => ({
        weekday: 1,
        ...window,
      })),
    );
    if (issues.length > 0) {
      setMessage(issues.join(' '));
      return;
    }
    setMachineWindows(current => applyWeeklyWindowPreset({
      windows: current,
      weekdays: weekdaysToApply,
      presetWindows,
    }));
    setMessage('');
  }

  async function saveMachine(): Promise<void> {
    if (busy || !writeEnabled || !canManageMachines) return;
    const sortedWindows = sortWorkWindows(machineWindows);
    const issues = validateWorkWindows(sortedWindows);
    if (!machineName.trim()
      || !Number.isSafeInteger(Number(capacityPerHour))
      || Number(capacityPerHour) < 1
      || issues.length > 0) {
      setMessage(
        !machineName.trim()
          ? '请填写机台名称。'
          : issues[0]
            ?? '请完整填写人工估算产能和工作时段。',
      );
      return;
    }
    const operation: Omit<WosSaveMachineOperation, 'requestId'> = {
      operation: 'SAVE_MACHINE',
      machineId,
      machineName: machineName.trim(),
      machineCode: machineCode.trim() || null,
      isActive: machineActive,
      capacityPerHour: Number(capacityPerHour),
      windows: sortedWindows.map(window => ({ ...window })),
      expectedConfigurationRevision: machineId
        ? machineConfigurationRevision
        : null,
    };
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
      setMachineConfigurationRevision(null);
      setMachineWindows([
        { weekday: 1, localStartTime: '09:00', localEndTime: '18:00' },
      ]);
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
    if (busy || previewBusy || !writeEnabled || !orderDetail || !canEditOrder
      || orderDetail.order.id !== selectedOrderId
      || !scheduleForm.primaryWorkerId
      || !preview
      || !preview.schedulable) return;
    if (preview.orderId !== orderDetail.order.id
      || preview.expectedVersion !== orderDetail.order.version
      || preview.machine.id !== scheduleForm.machineId
      || preview.primaryWorkerId !== scheduleForm.primaryWorkerId
      || preview.plannedQuantity !== orderDetail.order.requestedQuantity
      || !sameWosInstant(
        preview.plan.requestedStart,
        shanghaiLocalToIso(
          scheduleForm.scheduleDate,
          scheduleForm.startTime,
        ),
      )
      || JSON.stringify([...preview.assistantWorkerIds].sort())
        !== JSON.stringify([...scheduleForm.assistantWorkerIds].sort())) {
      setMessage('预览已过期，请重新生成完整排程预览。');
      setPreview(null);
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
      expectedConfigurationRevision:
        preview.machine.configurationRevision,
      scheduleDate: scheduleForm.scheduleDate,
      startTime: scheduleForm.startTime,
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
      setPreview(null);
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

  async function generatePreview(): Promise<void> {
    if (previewBusy || busy || !orderDetail || !canEditOrder
      || !scheduleForm.machineId || !scheduleForm.primaryWorkerId) return;
    const operation: Omit<WosPreviewScheduleOperation, 'requestId'> = {
      operation: 'PREVIEW_SCHEDULE',
      orderId: orderDetail.order.id,
      expectedVersion: orderDetail.order.version,
      machineId: scheduleForm.machineId,
      scheduleDate: scheduleForm.scheduleDate,
      startTime: scheduleForm.startTime,
      primaryWorkerId: scheduleForm.primaryWorkerId,
      assistantWorkerIds: [...scheduleForm.assistantWorkerIds],
      plannedQuantity: orderDetail.order.requestedQuantity,
      note: scheduleForm.note.trim() || undefined,
    };
    const request: WosPreviewScheduleOperation = {
      ...operation,
      requestId: crypto.randomUUID(),
    };
    setPreviewBusy(true);
    setMessage('正在按工作日历计算整单片段与资源冲突...');
    try {
      const result = await submitWosPreviewSchedule(request);
      if (!result.ok
        || result.code !== 'PREVIEW_SCHEDULE_VERIFIED'
        || !isWosSchedulePreviewResult(result.data, request)) {
        setPreview(null);
        setMessage('排程预览失败：' + schedulingErrorLabel(result.code));
        return;
      }
      const next = result.data as WosSchedulePreviewResult;
      setPreview(next);
      setMessage(next.schedulable
        ? `整单可排：${next.plan.effectiveHours} 有效工时，`
          + `${next.plan.workingDayCount} 个工作日，`
          + `${next.plan.segmentCount} 个工作片段。`
        : `发现 ${next.conflicts.length} 个资源冲突，请按下方片段信息调整。`);
    } catch {
      setPreview(null);
      setMessage('排程预览网络读取失败，请重试。');
    } finally {
      setPreviewBusy(false);
    }
  }

  function editMachine(machine: WosProductionMachine): void {
    setMachineId(machine.id);
    setMachineName(machine.machineName);
    setMachineCode(machine.machineCode ?? '');
    setMachineActive(machine.isActive);
    setCapacityPerHour(String(machine.capacityPerHour));
    setMachineConfigurationRevision(machine.configurationRevision);
    setMachineWindows(machine.windows.map(window => ({
      weekday: window.weekday,
      localStartTime: window.localStartTime.slice(0, 5),
      localEndTime: window.localEndTime.slice(0, 5),
    })));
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
                setCapacityPerHour('100');
                setMachineConfigurationRevision(null);
                setMachineWindows([
                  { weekday: 1, localStartTime: '09:00', localEndTime: '18:00' },
                ]);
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
                    WOS_WEEKDAYS.find(day => day.value === window.weekday)?.label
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
              <div className="mt-4 border border-slate-200 bg-slate-50 p-3">
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <div>
                    <p className="text-xs font-semibold text-slate-900">
                      批量周历模板
                    </p>
                    <p className="mt-1 text-[11px] text-slate-600">
                      上午、下午会作为两个独立工作片段；周日默认无时段。
                    </p>
                  </div>
                  <div className="flex flex-wrap gap-2">
                    <button
                      type="button"
                      onClick={() => applyPreset([1, 2, 3, 4, 5, 6])}
                      className="min-h-9 rounded-md border border-slate-400 bg-white px-3 text-xs font-semibold text-slate-900"
                    >
                      应用到周一至周六
                    </button>
                    <button
                      type="button"
                      onClick={() => setMachineWindows(current =>
                        current.filter(window => window.weekday !== 7))}
                      className="min-h-9 rounded-md border border-slate-300 bg-white px-3 text-xs font-medium text-slate-700"
                    >
                      清空周日
                    </button>
                  </div>
                </div>
                <div className="mt-3 grid gap-2 sm:grid-cols-2 xl:grid-cols-4">
                  <label className="text-xs font-medium text-slate-800">
                    上午开始
                    <input
                      type="time"
                      value={presetMorningStart}
                      onChange={event => setPresetMorningStart(event.target.value)}
                      className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                    />
                  </label>
                  <label className="text-xs font-medium text-slate-800">
                    上午结束
                    <input
                      type="time"
                      value={presetMorningEnd}
                      onChange={event => setPresetMorningEnd(event.target.value)}
                      className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                    />
                  </label>
                  <label className="text-xs font-medium text-slate-800">
                    下午开始
                    <input
                      type="time"
                      value={presetAfternoonStart}
                      onChange={event => setPresetAfternoonStart(event.target.value)}
                      className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                    />
                  </label>
                  <label className="text-xs font-medium text-slate-800">
                    下午结束
                    <input
                      type="time"
                      value={presetAfternoonEnd}
                      onChange={event => setPresetAfternoonEnd(event.target.value)}
                      className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                    />
                  </label>
                </div>
              </div>

              <div className="mt-3 grid gap-2">
                {WOS_WEEKDAYS.map(day => {
                  const windowsForDay = machineWindows
                    .map((window, index) => ({ window, index }))
                    .filter(item => item.window.weekday === day.value);
                  return (
                    <section
                      key={day.value}
                      className="border border-slate-200 bg-white p-2"
                    >
                      <div className="flex items-center justify-between gap-2">
                        <p className="text-xs font-semibold text-slate-900">
                          {day.label}
                          {windowsForDay.length === 0 && (
                            <span className="ml-2 font-normal text-slate-500">
                              休息
                            </span>
                          )}
                        </p>
                        <button
                          type="button"
                          onClick={() => addMachineWindow(day.value)}
                          className="min-h-8 rounded-md border border-slate-300 px-2 text-[11px] font-medium text-slate-700"
                        >
                          增加时段
                        </button>
                      </div>
                      {windowsForDay.length > 0 && (
                        <div className="mt-2 grid gap-2 sm:grid-cols-2">
                          {windowsForDay.map(({ window, index }) => (
                            <div
                              key={`${day.value}-${index}`}
                              className="flex min-w-0 items-end gap-2"
                            >
                              <label className="min-w-0 flex-1 text-[11px] text-slate-600">
                                开始
                                <input
                                  type="time"
                                  value={window.localStartTime}
                                  onChange={event => updateMachineWindow(index, {
                                    localStartTime: event.target.value,
                                  })}
                                  className="mt-1 min-h-9 w-full rounded-md border border-slate-300 px-2 text-sm"
                                />
                              </label>
                              <label className="min-w-0 flex-1 text-[11px] text-slate-600">
                                结束
                                <input
                                  type="time"
                                  value={window.localEndTime}
                                  onChange={event => updateMachineWindow(index, {
                                    localEndTime: event.target.value,
                                  })}
                                  className="mt-1 min-h-9 w-full rounded-md border border-slate-300 px-2 text-sm"
                                />
                              </label>
                              <button
                                type="button"
                                onClick={() => removeMachineWindow(index)}
                                aria-label={`删除${day.label}工作时段`}
                                className="min-h-9 rounded-md border border-red-200 px-2 text-[11px] font-medium text-red-800"
                              >
                                删除
                              </button>
                            </div>
                          ))}
                        </div>
                      )}
                    </section>
                  );
                })}
              </div>
              {machineWindowIssues.length > 0 && (
                <div className="mt-3 border-l-4 border-red-500 bg-red-50 px-3 py-2 text-xs text-red-900">
                  {machineWindowIssues.map(issue => (
                    <p key={issue}>{issue}</p>
                  ))}
                </div>
              )}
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
                <div className="border-y border-slate-200 py-3 text-xs">
                  <div className="grid gap-2 sm:grid-cols-2 xl:grid-cols-4">
                    <p><span className="text-slate-500">机台：</span>{orderDetail.currentSchedule.machine.machineName}</p>
                    <p><span className="text-slate-500">跨期：</span>{dateTimeLabel(orderDetail.currentSchedule.scheduledStart)} 至 {dateTimeLabel(orderDetail.currentSchedule.scheduledEnd)}</p>
                    <p><span className="text-slate-500">主生产人：</span>{orderDetail.currentSchedule.primaryWorker.employeeName}</p>
                    <p><span className="text-slate-500">协助人员：</span>{orderDetail.currentSchedule.assistantWorkers.map(worker => worker.employeeName).join('、') || '无'}</p>
                    <p><span className="text-slate-500">整单数量：</span>{orderDetail.currentSchedule.plannedQuantity} 件</p>
                    <p><span className="text-slate-500">有效工时：</span>{orderDetail.currentSchedule.estimatedHours} 小时（{orderDetail.currentSchedule.effectiveMinutes} 分钟）</p>
                    <p><span className="text-slate-500">工作日：</span>{orderDetail.currentSchedule.workingDayCount} 天</p>
                    <p><span className="text-slate-500">工作片段：</span>{orderDetail.currentSchedule.segmentCount} 段</p>
                    <p><span className="text-slate-500">产能上限：</span>{orderDetail.currentSchedule.capacityQuantity} 件</p>
                    <p><span className="text-slate-500">产能来源：</span>人工估算</p>
                  </div>
                  {orderDetail.currentSchedule.startAdjusted && (
                    <p className="mt-2 border-l-4 border-amber-500 bg-amber-50 px-3 py-2 text-amber-950">
                      {orderDetail.currentSchedule.startAdjustmentReason}
                    </p>
                  )}
                  {orderDetail.currentSchedule.segments.length > 0 && (
                    <details className="mt-3">
                      <summary className="cursor-pointer font-semibold text-slate-900">
                        查看完整每日工作片段
                      </summary>
                      <DailySegments segments={orderDetail.currentSchedule.segments} />
                    </details>
                  )}
                </div>
              )}

              {canEditOrder && (
                <div className="space-y-3">
                  <div className="grid gap-3 md:grid-cols-2">
                    <label className="text-xs font-medium text-slate-800">
                      机台
                      <select
                        value={scheduleForm.machineId}
                        onChange={event => {
                          setPreview(null);
                          setScheduleForm(current => ({
                            ...current,
                            machineId: event.target.value,
                          }));
                        }}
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
                        onChange={event => {
                          setPreview(null);
                          setScheduleForm(current => ({
                            ...current,
                            scheduleDate: event.target.value,
                          }));
                        }}
                        disabled={busy}
                        className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                      />
                    </label>
                    <label className="text-xs font-medium text-slate-800">
                      开始时间
                      <input
                        type="time"
                        value={scheduleForm.startTime}
                        onChange={event => {
                          setPreview(null);
                          setScheduleForm(current => ({
                            ...current,
                            startTime: event.target.value,
                          }));
                        }}
                        disabled={busy}
                        className="mt-1 min-h-10 w-full rounded-md border border-slate-300 px-2 text-sm"
                      />
                    </label>
                    <label className="text-xs font-medium text-slate-800">
                      主生产人
                      <select
                        value={scheduleForm.primaryWorkerId}
                        onChange={event => {
                          setPreview(null);
                          setScheduleForm(current => ({
                            ...current,
                            primaryWorkerId: event.target.value,
                            assistantWorkerIds: current.assistantWorkerIds
                              .filter(id => id !== event.target.value),
                          }));
                        }}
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

                  <div className="border-l-4 border-blue-500 bg-blue-50 px-3 py-2 text-xs text-blue-950">
                    <div className="flex flex-wrap items-center justify-between gap-2">
                      <p>
                        {selectedMachine
                          ? `${selectedMachine.machineName} · `
                            + `${selectedMachine.capacityPerHour} 件/小时 · `
                            + `${selectedMachine.windows.length} 个周历时段`
                          : '请选择机台。'}
                      </p>
                      <button
                        type="button"
                        onClick={() => { void generatePreview(); }}
                        disabled={busy || previewBusy
                          || !scheduleForm.machineId
                          || !scheduleForm.primaryWorkerId}
                        className="min-h-9 rounded-md border border-blue-700 bg-white px-3 font-semibold disabled:opacity-40"
                      >
                        {previewBusy ? '计算中...' : '生成整单排程预览'}
                      </button>
                    </div>
                    <p className="mt-1 text-[11px]">
                      结束时间、跨日数量和全部资源冲突均由服务器按当前周历重新计算。
                    </p>
                  </div>

                  {preview && (
                    <div className={`border px-3 py-3 text-xs ${
                      preview.schedulable
                        ? 'border-emerald-200 bg-emerald-50 text-emerald-950'
                        : 'border-red-200 bg-red-50 text-red-950'
                    }`}>
                      <div className="grid gap-1 sm:grid-cols-2 xl:grid-cols-4">
                        <p><strong>整单：</strong>{preview.plannedQuantity} 件</p>
                        <p><strong>人工产能：</strong>{preview.plan.capacityPerHour} 件/小时</p>
                        <p><strong>所需有效时间：</strong>{preview.plan.effectiveHours} 小时（{preview.plan.effectiveMinutes} 分钟）</p>
                        <p><strong>工作日：</strong>{preview.plan.workingDayCount} 天</p>
                        <p><strong>预计开始：</strong>{dateTimeLabel(preview.plan.scheduledStart)}</p>
                        <p><strong>预计完成：</strong>{dateTimeLabel(preview.plan.scheduledEnd)}</p>
                        <p><strong>工作片段：</strong>{preview.plan.segmentCount} 段</p>
                        <p><strong>估算产能：</strong>{preview.plan.capacityQuantity} 件</p>
                      </div>
                      {preview.plan.startAdjusted && (
                        <p className="mt-2 border-l-4 border-amber-500 bg-amber-50 px-2 py-1 text-amber-950">
                          {preview.plan.startAdjustmentReason}
                        </p>
                      )}
                      {preview.conflicts.length > 0 && (
                        <div className="mt-2 space-y-1">
                          {preview.conflicts.map(conflict => (
                            <p key={`${conflict.sequence}-${conflict.resourceType}-${conflict.resourceId}`}>
                              {dateTimeLabel(conflict.scheduledStart)}
                              {' '}至 {dateTimeLabel(conflict.scheduledEnd)}
                              {' '}· {conflict.resourceType === 'MACHINE' ? '机台' : '人员'}
                              {' '}{conflict.resourceLabel}
                              {' '}与 {conflict.conflictingOrderNumber}
                              {' '}V{conflict.conflictingRevision} 冲突
                            </p>
                          ))}
                        </div>
                      )}
                      {preview.schedulable && preview.plan.segments.length > 0 && (
                        <details className="mt-2">
                          <summary className="cursor-pointer font-semibold">
                            展开 {preview.plan.segmentCount} 个工作片段
                          </summary>
                          <DailySegments segments={preview.plan.segments} />
                        </details>
                      )}
                    </div>
                  )}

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
                    disabled={busy || previewBusy
                      || !scheduleForm.machineId
                      || !scheduleForm.primaryWorkerId
                      || !preview
                      || !preview.schedulable
                      || preview.orderId !== orderDetail.order.id
                      || preview.expectedVersion !== orderDetail.order.version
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
