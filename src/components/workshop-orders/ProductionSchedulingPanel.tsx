'use client';

import Link from 'next/link';
import { useCallback, useEffect, useRef, useState } from 'react';
import {
  fetchWosSchedulingOrder,
  submitWosAcceptForScheduling,
  type WosScheduleOrderResult,
  type WosScheduleRevision,
} from '@/lib/workshop-orders/scheduling-client';
import {
  isWosScheduleOrderResult,
  isWosSchedulingMutationResult,
  type WosAcceptForSchedulingOperation,
} from '@/lib/workshop-orders/scheduling-contract';

function when(value: string): string {
  return new Intl.DateTimeFormat('zh-CN', {
    timeZone: 'Asia/Shanghai',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  }).format(new Date(value));
}

function ScheduleSummary({
  schedule,
}: {
  readonly schedule: WosScheduleRevision;
}) {
  return (
    <div className="grid gap-2 text-xs sm:grid-cols-2 xl:grid-cols-4">
      <p><span className="text-slate-500">排程修订：</span>V{schedule.revision}</p>
      <p><span className="text-slate-500">机台：</span>{schedule.machine.machineName}</p>
      <p><span className="text-slate-500">跨期：</span>{when(schedule.scheduledStart)} 至 {when(schedule.scheduledEnd)}</p>
      <p><span className="text-slate-500">主生产人：</span>{schedule.primaryWorker.employeeName}</p>
      <p><span className="text-slate-500">协助人员：</span>{schedule.assistantWorkers.map(worker => worker.employeeName).join('、') || '无'}</p>
      <p><span className="text-slate-500">整单数量：</span>{schedule.plannedQuantity} 件</p>
      <p><span className="text-slate-500">有效工时：</span>{schedule.estimatedHours} 小时（{schedule.effectiveMinutes} 分钟）</p>
      <p><span className="text-slate-500">工作日：</span>{schedule.workingDayCount} 天 · {schedule.segmentCount} 个片段</p>
    </div>
  );
}

export default function ProductionSchedulingPanel({
  orderId,
  orderVersion,
  workflowStatus,
  baselineId,
  writeEnabled,
  onChanged,
}: {
  readonly orderId: string;
  readonly orderVersion: number;
  readonly workflowStatus: string;
  readonly baselineId: string | null;
  readonly writeEnabled: boolean;
  readonly onChanged: () => void;
}) {
  const [detail, setDetail] = useState<WosScheduleOrderResult | null>(null);
  const [note, setNote] = useState('');
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const pending = useRef<{ readonly fingerprint: string; readonly requestId: string } | null>(null);

  const load = useCallback(async (signal?: AbortSignal) => {
    setLoading(true);
    try {
      const result = await fetchWosSchedulingOrder(orderId, signal);
      if (signal?.aborted) return;
      if (!result.ok || result.code !== 'OK'
        || !isWosScheduleOrderResult(result.data, orderId)) {
        setDetail(null);
        setMessage('排产状态读取失败：' + result.code);
        return;
      }
      setDetail(result.data as WosScheduleOrderResult);
    } catch {
      if (!signal?.aborted) {
        setDetail(null);
        setMessage('排产状态网络读取失败。');
      }
    } finally {
      if (!signal?.aborted) setLoading(false);
    }
  }, [orderId]);

  useEffect(() => {
    const controller = new AbortController();
    void load(controller.signal);
    return () => controller.abort();
  }, [load, orderVersion, workflowStatus]);

  async function accept(): Promise<void> {
    if (busy || !writeEnabled || !baselineId) return;
    const operation: Omit<WosAcceptForSchedulingOperation, 'requestId'> = {
      operation: 'ACCEPT_FOR_SCHEDULING',
      orderId,
      expectedVersion: orderVersion,
      baselineId,
      note: note.trim() || undefined,
    };
    const fingerprint = JSON.stringify(operation);
    const requestId = pending.current?.fingerprint === fingerprint
      ? pending.current.requestId
      : crypto.randomUUID();
    pending.current = { fingerprint, requestId };
    const request: WosAcceptForSchedulingOperation = {
      ...operation,
      requestId,
    };
    setBusy(true);
    setMessage('正在校验当前 M2 回执、Baseline、Proof 与物料证据...');
    try {
      const result = await submitWosAcceptForScheduling(request);
      if (!result.ok
        || result.code !== 'ACCEPT_FOR_SCHEDULING_VERIFIED'
        || !isWosSchedulingMutationResult(result.data, request)) {
        setMessage('受理排产未完成：' + result.code);
        return;
      }
      pending.current = null;
      setNote('');
      setMessage('已受理排产，订单进入待排产。');
      await load();
      onChanged();
    } catch {
      setMessage('网络结果未知；相同内容重试会复用请求 ID。');
    } finally {
      setBusy(false);
    }
  }

  const canAccept = Boolean(
    writeEnabled
    && detail?.capabilities.canAccept
    && baselineId
    && workflowStatus === 'READINESS_CHECK',
  );
  const schedule = detail?.currentSchedule ?? null;
  const isLegacyReady = workflowStatus === 'READY_TO_START' && !schedule;

  return (
    <section className="rounded-lg border border-slate-200 bg-white p-4">
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div>
          <h2 className="text-sm font-semibold text-slate-950">正式排产</h2>
          <p className="mt-1 text-xs text-slate-600">
            M2 齐套、排产受理、机台人员时间与资源冲突分别留痕。
          </p>
        </div>
        {(workflowStatus === 'READY_TO_SCHEDULE'
          || workflowStatus === 'SCHEDULED') && (
          <Link
            href={'/workshop-orders/schedule?orderId=' + encodeURIComponent(orderId)}
            className="inline-flex min-h-10 items-center rounded-md border border-blue-700 bg-blue-50 px-3 text-xs font-semibold text-blue-950"
          >
            {workflowStatus === 'READY_TO_SCHEDULE' ? '安排排产' : '调整排程'}
          </Link>
        )}
      </div>

      {loading && <p className="mt-3 text-xs text-slate-600">正在读取排产状态...</p>}
      {message && (
        <p role="status" className="mt-3 border-l-4 border-amber-500 bg-amber-50 px-3 py-2 text-xs text-amber-950">
          {message}
        </p>
      )}

      {schedule && (
        <div className="mt-3 border-t border-slate-200 pt-3">
          <ScheduleSummary schedule={schedule} />
        </div>
      )}

      {detail && detail.history.length > 0 && (
        <details className="mt-3 border-t border-slate-200 pt-3 text-xs text-slate-700">
          <summary className="cursor-pointer font-semibold text-slate-900">
            排程修订历史（{detail.history.length}）
          </summary>
          <ol className="mt-2 space-y-2">
            {detail.history.map(revision => (
              <li key={revision.id} className="border-l-2 border-slate-300 pl-3">
                <p className="font-medium text-slate-900">
                  V{revision.revision} · {revision.status}
                </p>
                <p className="mt-1">
                  跨期 {when(revision.scheduledStart)} 至 {when(revision.scheduledEnd)}
                  {' '}· {revision.machine.machineName}
                  {' '}· {revision.primaryWorker.employeeName}
                  {' '}· {revision.workingDayCount} 天 / {revision.segmentCount} 段
                </p>
                {revision.note && <p className="mt-1">{revision.note}</p>}
              </li>
            ))}
          </ol>
        </details>
      )}

      {canAccept && (
        <div className="mt-3 space-y-2 border-t border-slate-200 pt-3">
          <label className="block text-xs font-medium text-slate-800">
            受理说明（选填）
            <textarea
              value={note}
              onChange={event => setNote(event.target.value)}
              maxLength={500}
              rows={2}
              disabled={busy}
              className="mt-1 w-full rounded-md border border-slate-300 p-2 text-sm"
            />
          </label>
          <button
            type="button"
            onClick={() => { void accept(); }}
            disabled={busy}
            className="min-h-11 rounded-md bg-slate-900 px-4 text-xs font-semibold text-white disabled:opacity-40"
          >
            {busy ? '受理中...' : '受理排产'}
          </button>
        </div>
      )}

      {!loading && workflowStatus === 'READINESS_CHECK'
        && !detail?.capabilities.canAccept
        && writeEnabled && (
        <p className="mt-3 text-xs text-slate-600">
          当前账号不能受理排产；需由同组织在职经理或管理员执行。
        </p>
      )}

      {isLegacyReady && (
        <p className="mt-3 border-l-4 border-amber-500 bg-amber-50 px-3 py-2 text-xs text-amber-950">
          该订单来自旧开工放行流程，没有关联正式排程；历史放行回执保持只读，不补造排程。
        </p>
      )}

      <p className="mt-3 text-xs font-medium text-red-800">
        已排产不会自动放行或开工；canStart=false、productionStarted=false。
      </p>
    </section>
  );
}
