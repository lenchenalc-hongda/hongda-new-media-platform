'use client';

import React from 'react';
import {
  buildProductionDeliveryPlan,
  type DeliveryFollowUpBatchDraft,
  type ProductionOrderDraft,
  type ProductionOrderFieldErrors,
} from '@/lib/workshop-orders/office-entry';

const inputClassName =
  'mt-1 min-h-11 w-full rounded-lg border border-gray-300 bg-white px-3 py-2 text-sm text-gray-900 outline-none focus:border-blue-500 focus:ring-1 focus:ring-blue-500 disabled:bg-gray-100';

export default function ProductionDeliveryPlanEditor({
  draft,
  errors,
  disabled = false,
  onChange,
  onFollowUpBatchesChange,
}: {
  readonly draft: ProductionOrderDraft;
  readonly errors: ProductionOrderFieldErrors;
  readonly disabled?: boolean;
  readonly onChange: (
    key: 'requestedQuantity' | 'plannedShipDate' | 'splitDelivery',
    value: string | boolean,
  ) => void;
  readonly onFollowUpBatchesChange: (
    batches: readonly DeliveryFollowUpBatchDraft[],
  ) => void;
}) {
  const requested = /^[1-9]\d*$/.test(draft.requestedQuantity.trim())
    ? Number(draft.requestedQuantity)
    : null;
  const plan = buildProductionDeliveryPlan({
    requestedQuantity: requested,
    splitDelivery: draft.splitDelivery,
    firstBatchDate: draft.plannedShipDate,
    followUpBatches: draft.followUpBatches,
  });
  const followUpTotal = draft.followUpBatches.reduce((sum, batch) => {
    return /^[1-9]\d*$/.test(batch.quantity.trim())
      ? sum + Number(batch.quantity)
      : sum;
  }, 0);
  const scheduledTotal = plan.ok
    ? plan.batches.reduce((sum, batch) => sum + batch.quantity, 0)
    : null;

  function updateBatch(
    index: number,
    key: keyof DeliveryFollowUpBatchDraft,
    value: string,
  ): void {
    onFollowUpBatchesChange(draft.followUpBatches.map((batch, current) =>
      current === index ? { ...batch, [key]: value } : batch));
  }

  function addBatch(): void {
    if (draft.followUpBatches.length >= 19) return;
    onFollowUpBatchesChange([
      ...draft.followUpBatches,
      { quantity: '', plannedShipDate: '' },
    ]);
  }

  function removeBatch(index: number): void {
    onFollowUpBatchesChange(
      draft.followUpBatches.filter((_, current) => current !== index),
    );
  }

  return (
    <div className="space-y-4">
      <div className="grid gap-4 sm:grid-cols-2">
        <label htmlFor="requestedQuantity" className="text-xs font-medium text-gray-700">
          总生产数量（件）<span className="ml-1 text-red-600">*</span>
          <input
            id="requestedQuantity"
            name="requestedQuantity"
            type="number"
            min={1}
            step={1}
            disabled={disabled}
            value={draft.requestedQuantity}
            placeholder="例如：3500"
            onChange={event => onChange('requestedQuantity', event.target.value)}
            className={inputClassName}
          />
          <span className="mt-1 block text-xs font-normal text-gray-500">
            客户本次要求交付的合格产品数量。
          </span>
          {errors.requestedQuantity && (
            <span className="mt-1 block text-xs font-normal text-red-600">
              {errors.requestedQuantity}
            </span>
          )}
        </label>

        <label htmlFor="plannedShipDate" className="text-xs font-medium text-gray-700">
          {draft.splitDelivery ? '第一批计划出货日期' : '计划出货日期'}
          <span className="ml-1 text-red-600">*</span>
          <input
            id="plannedShipDate"
            name="plannedShipDate"
            type="date"
            disabled={disabled}
            value={draft.plannedShipDate}
            onChange={event => onChange('plannedShipDate', event.target.value)}
            className={inputClassName}
          />
          {errors.plannedShipDate && (
            <span className="mt-1 block text-xs font-normal text-red-600">
              {errors.plannedShipDate}
            </span>
          )}
        </label>
      </div>

      <label className="flex min-h-11 items-start gap-3 rounded-lg border border-gray-200 bg-gray-50 px-3 py-2 text-sm text-gray-900">
        <input
          id="splitDelivery"
          type="checkbox"
          checked={draft.splitDelivery}
          disabled={disabled}
          onChange={event => {
            const next = event.target.checked;
            if (!next && draft.followUpBatches.length > 0
              && !window.confirm('关闭分批交付将清除已填写的后续批次，是否继续？')) {
              return;
            }
            if (!next) onFollowUpBatchesChange([]);
            onChange('splitDelivery', next);
          }}
          className="mt-0.5 h-4 w-4 rounded border-gray-300 text-blue-600 focus:ring-blue-500"
        />
        <span>
          <span className="font-medium">分批交付</span>
          <span className="mt-0.5 block text-xs text-gray-500">
            开启后按批次安排数量与日期，第一批数量自动计算。
          </span>
        </span>
      </label>

      {draft.splitDelivery && (
        <div className="rounded-lg border border-blue-200 bg-blue-50 p-3">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div>
              <p className="text-xs font-semibold text-blue-950">交付批次计划</p>
              <p className="mt-1 text-xs text-blue-800">
                {plan.ok
                  ? `已安排：${scheduledTotal} / ${requested} 件`
                  : `后续批次暂计：${followUpTotal} 件`}
              </p>
            </div>
            <div className="rounded-md border border-blue-200 bg-white px-3 py-2 text-xs text-blue-950">
              第一批：
              <strong className="ml-1">
                {plan.ok ? `${plan.firstBatchQuantity} 件` : '等待校验'}
              </strong>
            </div>
          </div>

          <div className="mt-3 space-y-2">
            {draft.followUpBatches.map((batch, index) => (
              <div
                key={index}
                className="grid gap-2 rounded-md border border-blue-200 bg-white p-2 sm:grid-cols-[auto_minmax(0,1fr)_minmax(0,1fr)_auto] sm:items-end"
              >
                <span className="pb-2 text-xs font-semibold text-blue-950">
                  第{index + 2}批
                </span>
                <label className="text-xs text-gray-700">
                  数量（件）
                  <input
                    type="number"
                    min={1}
                    step={1}
                    disabled={disabled}
                    value={batch.quantity}
                    onChange={event =>
                      updateBatch(index, 'quantity', event.target.value)}
                    className={inputClassName}
                  />
                </label>
                <label className="text-xs text-gray-700">
                  计划出货日期
                  <input
                    type="date"
                    disabled={disabled}
                    value={batch.plannedShipDate}
                    onChange={event =>
                      updateBatch(index, 'plannedShipDate', event.target.value)}
                    className={inputClassName}
                  />
                </label>
                <button
                  type="button"
                  disabled={disabled}
                  aria-label={`删除第${index + 2}批`}
                  onClick={() => removeBatch(index)}
                  className="min-h-11 rounded-md border border-red-200 px-3 text-xs font-medium text-red-700 hover:bg-red-50 disabled:opacity-40"
                >
                  删除
                </button>
              </div>
            ))}
          </div>

          <button
            type="button"
            disabled={disabled || draft.followUpBatches.length >= 19}
            onClick={addBatch}
            className="mt-3 min-h-10 rounded-md border border-blue-300 bg-white px-3 text-xs font-semibold text-blue-900 hover:bg-blue-100 disabled:opacity-40"
          >
            + 增加一批
          </button>
          {errors.deliveryBatches && (
            <p role="alert" className="mt-2 text-xs font-medium text-red-700">
              {errors.deliveryBatches}
            </p>
          )}
        </div>
      )}
    </div>
  );
}
