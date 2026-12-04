'use client';

import { useRef, useState } from 'react';
import {
  getWosProductionInboxActions,
  normalizeWosOperatorActionNote,
  toggleWosOperatorAction,
  validateWosOperatorActionNote,
  WOS_OPERATOR_ACTION_NOTE_MAX,
  wosOperatorActionRequiresNote,
  wosOperatorActionErrorMessage,
  type WosOperatorActionNotice,
  type WosOperatorWorkflowAction,
} from '@/lib/workshop-orders/operator-order-actions';
import {
  fetchWosV1,
  isWosV1VerifiedOperation,
} from '@/lib/workshop-orders/production-app-client';
import { isWosV1RpcResult } from '@/lib/workshop-orders/production-app-contract';
import {
  formatDateOnly,
  type WosInboxDetail,
  type WosInboxOrder,
} from '@/lib/workshop-orders/production-order-presentation';

type Row = Record<string, unknown>;

interface Props {
  readonly order: WosInboxOrder;
  readonly detail: WosInboxDetail;
  readonly writeEnabled: boolean;
  readonly onSuccess: (notice: WosOperatorActionNotice) => void;
  readonly onRefreshRequired: (notice: WosOperatorActionNotice) => void;
}

function object(value: unknown): Row | null {
  return value && typeof value === 'object' && !Array.isArray(value)
    ? value as Row
    : null;
}

export default function ProductionOperatorActions({
  order,
  detail,
  writeEnabled,
  onSuccess,
  onRefreshRequired,
}: Props) {
  const actions = getWosProductionInboxActions(order, detail);
  const [openAction, setOpenAction] = useState<WosOperatorWorkflowAction | null>(null);
  const [reasonByAction, setReasonByAction] = useState<
    Partial<Record<WosOperatorWorkflowAction, string>>
  >({});
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const pending = useRef<{ fingerprint: string; requestId: string } | null>(null);

  if (actions.length === 0) {
    return (
      <p className="rounded-md border border-slate-200 bg-slate-50 p-3 text-xs text-slate-700">
        当前状态不提供接单、资料核对或退回操作，请按 M2 物料、签样和安全检查要求继续处理。
      </p>
    );
  }

  const selected = openAction
    ? actions.find(option => option.action === openAction) ?? null
    : null;
  const reason = openAction ? reasonByAction[openAction] ?? '' : '';
  const requiresNote = selected
    ? wosOperatorActionRequiresNote(selected.action)
    : false;
  const validation = selected
    ? validateWosOperatorActionNote(reason, selected.action)
    : { length: 0, remaining: 0, valid: true, message: '' };
  const confirmationId = `operator-action-confirmation-${order.id}`;
  const confirmationTitleId = `${confirmationId}-title`;
  const statusHint = order.workflow_status === 'WORKSHOP_REVIEW'
    ? actions[0]?.action === 'REVIEW_CORRECTION'
      ? '已接单 · 待复核修订'
      : '已接单 · 待资料核对'
    : null;

  function openOperation(action: WosOperatorWorkflowAction): void {
    setOpenAction(current => toggleWosOperatorAction(current, action));
    setMessage('');
  }

  async function submit(): Promise<void> {
    if (!selected || busy || !writeEnabled || !validation.valid) return;
    const operation = selected.action === 'REVIEW_CORRECTION'
      ? 'REVIEW_CORRECTION'
      : 'OPERATOR_ACTION';
    const cleanReason = normalizeWosOperatorActionNote(reason);
    const fingerprint = JSON.stringify({
      orderId: order.id,
      version: order.version,
      action: selected.action,
      reason: cleanReason ?? '',
    });
    const requestId = pending.current?.fingerprint === fingerprint
      ? pending.current.requestId
      : crypto.randomUUID();
    pending.current = { fingerprint, requestId };
    setBusy(true);
    setMessage('正在提交数据库事务，取得版本回执前不会假定成功。');
    try {
      const body = operation === 'REVIEW_CORRECTION'
        ? {
            operation: 'REVIEW_CORRECTION' as const,
            orderId: order.id,
            expectedVersion: order.version,
            requestId,
            note: cleanReason ?? undefined,
          }
        : {
            operation: 'OPERATOR_ACTION' as const,
            orderId: order.id,
            expectedVersion: order.version,
            requestId,
            action: selected.action as Exclude<WosOperatorWorkflowAction, 'REVIEW_CORRECTION'>,
            reason: cleanReason ?? undefined,
          };
      const result = await fetchWosV1({
        method: 'POST',
        body,
      });

      if (!isWosV1VerifiedOperation(result, operation)) {
        const code = result.code || 'WOS_V1_UNVERIFIED_TRANSACTION_RESULT';
        const failure = wosOperatorActionErrorMessage(code, selected.action);
        if ([
          'VERSION_CONFLICT',
          'IDEMPOTENCY_CONFLICT',
          'VERSION_OR_IDEMPOTENCY_CONFLICT',
          'SOURCE_RECEIPT_MISMATCH',
          'INVALID_TRANSITION',
          'WOS_V1_UNVERIFIED_TRANSACTION_RESULT',
          'INVALID_JSON_RESPONSE',
        ].includes(code)) {
          pending.current = null;
          onRefreshRequired({
            orderId: order.id,
            tone: 'warning',
            title: '订单状态需要重新核对',
            message: failure,
            action: selected.action,
            version: order.version,
            versionLabel: order.version_label,
            workflowStatus: order.workflow_status,
          });
          return;
        }
        setMessage(failure);
        return;
      }

      const data = object(result.data);
      const row = object(data?.result);
      if (!row || !isWosV1RpcResult(body, row)) {
        pending.current = null;
        onRefreshRequired({
          orderId: order.id,
          tone: 'warning',
          title: '操作回执未通过前端核验',
          message: '数据库可能已经处理，但返回内容不完整。正在重新读取订单，请以最新回执为准。',
          action: selected.action,
          version: order.version,
          versionLabel: order.version_label,
          workflowStatus: order.workflow_status,
        });
        return;
      }

      pending.current = null;
      onSuccess({
        orderId: order.id,
        tone: 'success',
        title: selected.successTitle,
        message: cleanReason
          ? `${selected.successTitle}，操作和补充备注已经写入正式审计记录。`
          : `${selected.successTitle}，操作者、操作时间和事务回执已经写入正式审计记录。`,
        nextStep: selected.nextStep,
        action: selected.action,
        version: Number(row.version),
        versionLabel: String(row.versionLabel),
        workflowStatus: String(row.workflowStatus),
      });
    } catch {
      setMessage(
        '网络中断，执行结果未知。请先刷新 Inbox 核对是否已有接单回执；'
        + '保持同一说明重试会复用请求编号。',
      );
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="mt-3 space-y-3 border-t border-slate-200 pt-3">
      {statusHint && (
        <p role="status" className="rounded-md border border-sky-200 bg-sky-50 p-3 text-xs font-semibold text-sky-950">
          {statusHint}
        </p>
      )}
      <div className="grid gap-2 sm:grid-cols-2">
        {actions.map(option => {
          const active = openAction === option.action;
          const panelId = `${confirmationId}-${option.action.toLowerCase()}`;
          return (
            <button
              key={option.action}
              type="button"
              aria-pressed={active}
              aria-expanded={active}
              aria-controls={panelId}
              disabled={busy}
              onClick={() => openOperation(option.action)}
              className={active
                ? 'rounded-md bg-slate-900 px-4 py-3 text-left text-xs text-white disabled:opacity-50'
                : 'rounded-md border border-slate-300 bg-white px-4 py-3 text-left text-xs text-slate-800 hover:bg-slate-50 disabled:opacity-50'}
            >
              <span className="block font-semibold">{option.buttonLabel}</span>
              <span className={active
                ? 'mt-1 block leading-5 text-slate-200'
                : 'mt-1 block leading-5 text-slate-600'}>
                {option.description}
              </span>
            </button>
          );
        })}
      </div>

      {selected && (
        <section
          id={`${confirmationId}-${selected.action.toLowerCase()}`}
          role="dialog"
          aria-modal="false"
          aria-labelledby={confirmationTitleId}
          className="rounded-lg border border-slate-300 bg-slate-50 p-4"
        >
          <div className="flex flex-wrap items-start justify-between gap-2">
            <div>
              <h5 id={confirmationTitleId} className="text-sm font-semibold text-slate-950">
                {selected.confirmLabel}
              </h5>
              <p className="mt-1 text-xs leading-5 text-slate-600">{selected.description}</p>
            </div>
            <button
              type="button"
              disabled={busy}
              onClick={() => setOpenAction(null)}
              className="min-h-10 rounded-md border border-slate-300 bg-white px-3 py-2 text-xs font-medium text-slate-700 disabled:opacity-50"
            >
              取消
            </button>
          </div>

          <dl className="mt-3 grid gap-2 sm:grid-cols-2 xl:grid-cols-5">
            {[
              ['加工项目', order.manufacturing_project_name || '未关联加工项目'],
              ['产品名称', order.product_name || '未填写产品名称'],
              ['生产数量', `${order.requested_quantity} 件`],
              ['业务版本', `${order.version_label} / 事务 v${order.version}`],
              ['计划交期', formatDateOnly(order.planned_ship_date)],
            ].map(([label, value]) => (
              <div key={label} className="rounded-md border border-slate-200 bg-white p-2.5">
                <dt className="text-[11px] text-slate-500">{label}</dt>
                <dd className="mt-1 text-xs font-semibold text-slate-900">{value}</dd>
              </div>
            ))}
          </dl>

          {!writeEnabled && (
            <p role="alert" className="mt-3 rounded-md border border-amber-300 bg-amber-50 p-3 text-xs text-amber-950">
              系统当前禁止提交，请联系管理员开启正式写入 Gate。当前只能查看流程，不能确认{selected.buttonLabel}。
            </p>
          )}

          <label className="mt-3 block text-xs font-medium text-slate-800">
            {requiresNote
              ? `${selected.noteLabel}（必填，10–500 字）`
              : selected.noteLabel}
            <textarea
              autoFocus
              rows={4}
              maxLength={WOS_OPERATOR_ACTION_NOTE_MAX * 2}
              value={reason}
              disabled={busy}
              onChange={event => {
                setReasonByAction(current => ({
                  ...current,
                  [selected.action]: Array.from(event.target.value)
                    .slice(0, WOS_OPERATOR_ACTION_NOTE_MAX)
                    .join(''),
                }));
                setMessage('');
              }}
              placeholder={selected.notePlaceholder}
              className="mt-1 w-full rounded-md border border-slate-300 bg-white p-3 text-sm text-slate-900 disabled:bg-slate-100"
            />
          </label>
          <p
            aria-live="polite"
            className={`mt-1 text-xs ${
              validation.valid ? 'text-emerald-800' : 'text-amber-900'
            }`}
          >
            {validation.message}
          </p>

          {message && (
            <p
              role={message.includes('正在提交') ? 'status' : 'alert'}
              className={`mt-3 rounded-md p-3 text-xs ${
                message.includes('正在提交')
                  ? 'border border-slate-200 bg-white text-slate-700'
                  : 'border border-red-200 bg-red-50 text-red-800'
              }`}
            >
              {message}
            </p>
          )}

          <div className="mt-3 flex flex-wrap gap-2">
            <button
              type="button"
              disabled={busy || !writeEnabled || !validation.valid}
              onClick={() => { void submit(); }}
              className="min-h-11 rounded-md bg-slate-900 px-4 py-2 text-xs font-semibold text-white disabled:cursor-not-allowed disabled:opacity-40"
            >
              {busy ? '数据库事务处理中...' : selected.confirmLabel}
            </button>
            <button
              type="button"
              disabled={busy}
              onClick={() => setOpenAction(null)}
              className="min-h-11 rounded-md border border-slate-300 bg-white px-4 py-2 text-xs font-medium text-slate-700 disabled:opacity-50"
            >
              取消
            </button>
          </div>
        </section>
      )}

      <p className="text-xs text-red-800">
        canStart=false。接单、资料核对和退回都不会直接进入生产或自动放行开工。
      </p>
    </section>
  );
}
