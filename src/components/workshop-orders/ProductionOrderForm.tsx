'use client';

import React, { useState, type ChangeEvent } from 'react';
import LiveQaProductionSubmit from './LiveQaProductionSubmit';
import LiveQaCpcDraft from './LiveQaCpcDraft';
import ProductionOfficeWorkflow from './ProductionOfficeWorkflow';
import ProductionManufacturingSelector, {
  type ManufacturingBindingChange,
} from './ProductionManufacturingSelector';
import ProductionSpareRateNotice from './ProductionSpareRateNotice';
import {
  PRODUCTION_ORDER_ENTRY_SECTIONS,
  createEmptyProductionOrderDraft,
  validateProductionOrderDraft,
  type OfficeEntryFieldDefinition,
  type ProductionOrderDraft,
  type ProductionOrderEntryFieldKey,
} from '../../lib/workshop-orders/office-entry';
import {
  isWosManufacturingSelectionConsistent,
  manufacturingSpecFormValues,
  type WosManufacturingProjectSelection,
} from '../../lib/workshop-orders/manufacturing-projects';
import {
  calculateProductionSpareRate,
} from '../../lib/workshop-orders/production-quantity';

const inputClassName =
  'mt-1 w-full rounded-lg border border-gray-300 bg-white px-3 py-2 text-sm text-gray-900 outline-none focus:border-blue-500 focus:ring-1 focus:ring-blue-500';

export default function ProductionOrderForm({
  qaLive = false,
  productionLive = false,
  productionWritesEnabled = false,
  initialManufacturingProjectId,
  initialManufacturingVariantId,
}: {
  qaLive?: boolean;
  productionLive?: boolean;
  productionWritesEnabled?: boolean;
  initialManufacturingProjectId?: string;
  initialManufacturingVariantId?: string;
}) {
  const [draft, setDraft] = useState<ProductionOrderDraft>(
    createEmptyProductionOrderDraft,
  );
  const [hasValidated, setHasValidated] = useState(false);
  const [createdOrderNumber, setCreatedOrderNumber] = useState('');
  const [manufacturingSelection, setManufacturingSelection] =
    useState<WosManufacturingProjectSelection | null>(null);

  const validation = validateProductionOrderDraft(draft);
  const errorCount = Object.keys(validation.fieldErrors).length;
  const manufacturingSelectionValid =
    isWosManufacturingSelectionConsistent(manufacturingSelection)
    && manufacturingSelection.customerName === validation.normalized.customerName
    && manufacturingSelection.projectName === validation.normalized.projectName
    && manufacturingSelection.variantName === validation.normalized.productName;
  const liveOrderQuantity = /^[1-9]\d*$/.test(draft.requestedQuantity.trim())
    ? Number(draft.requestedQuantity)
    : null;
  const liveIncomingQuantity = /^(0|[1-9]\d*)$/.test(
    draft.incomingMaterialQuantity.trim(),
  )
    ? Number(draft.incomingMaterialQuantity)
    : null;
  const spareRate = calculateProductionSpareRate(
    liveOrderQuantity,
    liveIncomingQuantity,
  );

  function updateFieldValue(
    key: ProductionOrderEntryFieldKey,
    value: string | boolean,
  ): void {
    setDraft((current) => ({ ...current, [key]: value }));
  }

  function handleValidate(): void {
    setHasValidated(true);
  }

  function handleManufacturingBindingChange(
    change: ManufacturingBindingChange,
  ): void {
    setManufacturingSelection(change.selection);
    setDraft(current => {
      const template = change.applyTemplate
        ? manufacturingSpecFormValues(change.applyTemplate)
        : null;
      return {
        ...current,
        customerName: change.customer?.name ?? '',
        projectName: change.project?.projectName ?? '',
        productName: change.variant?.productName ?? '',
        ...(template ?? {}),
      };
    });
  }

  function renderField(field: OfficeEntryFieldDefinition) {
    if (productionLive && field.key === 'customerName') {
      return (
        <ProductionManufacturingSelector
          key="manufacturing-project-variant"
          disabled={!productionWritesEnabled}
          selection={manufacturingSelection}
          showErrors={hasValidated}
          currentSpecValues={manufacturingSpecFormValues({
            id: '',
            variantId: '',
            revisionNumber: 0,
            status: 'DRAFT',
            productMaterial: draft.productMaterial,
            surfaceTreatment: draft.surfaceTreatment || null,
            patternScope: draft.patternScope || null,
            seamTolerance: draft.seamTolerance || null,
            positionReference: draft.positionReference || null,
            customerAcceptanceStandard:
              draft.customerAcceptanceStandard || null,
            packagingMethod: draft.packagingMethod || null,
            cartonQuantity: draft.cartonQuantity
              ? Number(draft.cartonQuantity)
              : null,
            labelMarkingRule: draft.labelMarkingRule || null,
            materialNotes: draft.materialNotes || null,
            filmSpecNotes: draft.filmSpecNotes || null,
            fixtureNotes: draft.fixtureNotes || null,
            changeReason: '',
            confirmedAt: null,
            createdAt: '',
          })}
          initialProjectId={initialManufacturingProjectId}
          initialVariantId={initialManufacturingVariantId}
          onBindingChange={handleManufacturingBindingChange}
        />
      );
    }
    if (productionLive
      && (field.key === 'projectName' || field.key === 'productName')) {
      return null;
    }
    if (productionLive && field.key === 'orderNumber') {
      return (
        <div key={field.key}>
          <p className="text-xs font-medium text-gray-700">订单编号</p>
          <div className="mt-1 rounded-lg border border-gray-200 bg-gray-50 px-3 py-2 text-sm text-gray-900">
            {createdOrderNumber || '创建订单时由系统自动生成'}
          </div>
          <p className="mt-1 text-xs text-gray-500">
            正式编号创建成功后生成，不能手工修改。
          </p>
        </div>
      );
    }
    if (productionLive && field.key === 'versionLabel') {
      return (
        <div key={field.key}>
          <p className="text-xs font-medium text-gray-700">当前生产版本</p>
          <div className="mt-1 rounded-lg border border-gray-200 bg-gray-50 px-3 py-2 text-sm font-semibold text-gray-900">
            V1
          </div>
          <p className="mt-1 text-xs text-gray-500">
            生产资料或图稿实际变更后，系统自动升级版本。
          </p>
        </div>
      );
    }

    const error = hasValidated ? validation.fieldErrors[field.key] : undefined;
    const errorId = `${field.key}-error`;
    const helpId = `${field.key}-help`;
    const describedBy = [error ? errorId : null, field.help ? helpId : null]
      .filter(Boolean)
      .join(' ');
    const value = draft[field.key];
    const wide =
      field.kind === 'textarea'
        ? 'sm:col-span-2 xl:col-span-3'
        : '';

    if (field.kind === 'checkbox') {
      return (
        <div key={field.key} className={wide}>
          <label
            htmlFor={field.key}
            className="flex min-h-11 items-start gap-3 rounded-lg border border-gray-200 bg-gray-50 px-3 py-2 text-sm text-gray-900"
          >
            <input
              id={field.key}
              name={field.key}
              type="checkbox"
              checked={Boolean(value)}
              aria-describedby={describedBy || undefined}
              onChange={(event: ChangeEvent<HTMLInputElement>) =>
                updateFieldValue(field.key, event.target.checked)
              }
              className="mt-0.5 h-4 w-4 rounded border-gray-300 text-blue-600 focus:ring-blue-500"
            />
            <span>
              <span className="font-medium">{field.label}</span>
              {field.help && (
                <span id={helpId} className="mt-0.5 block text-xs text-gray-500">
                  {field.help}
                </span>
              )}
            </span>
          </label>
          {error && (
            <p id={errorId} className="mt-1 text-xs text-red-600">
              {error}
            </p>
          )}
        </div>
      );
    }

    return (
      <div key={field.key} className={wide}>
        <label htmlFor={field.key} className="text-xs font-medium text-gray-700">
          {field.label}
          {field.required && <span className="ml-1 text-red-600">*</span>}
        </label>
        {field.kind === 'select' ? (
          <select
            id={field.key}
            name={field.key}
            value={String(value)}
            aria-invalid={error ? true : undefined}
            aria-describedby={describedBy || undefined}
            onChange={(event: ChangeEvent<HTMLSelectElement>) =>
              updateFieldValue(field.key, event.target.value)
            }
            className={inputClassName}
          >
            {field.placeholder && <option value="">{field.placeholder}</option>}
            {field.options?.map((option) => (
              <option key={option.value} value={option.value}>
                {option.label}
              </option>
            ))}
          </select>
        ) : field.kind === 'textarea' ? (
          <textarea
            id={field.key}
            name={field.key}
            rows={4}
            value={String(value)}
            placeholder={field.placeholder}
            aria-invalid={error ? true : undefined}
            aria-describedby={describedBy || undefined}
            onChange={(event: ChangeEvent<HTMLTextAreaElement>) =>
              updateFieldValue(field.key, event.target.value)
            }
            className={inputClassName}
          />
        ) : (
          <input
            id={field.key}
            name={field.key}
            type={field.kind === 'number' ? 'number' : field.kind === 'date' ? 'date' : 'text'}
            inputMode={field.kind === 'number' ? 'numeric' : undefined}
            min={field.kind === 'number'
              ? field.key === 'incomingMaterialQuantity' ? 0 : 1
              : undefined}
            step={field.kind === 'number' ? 1 : undefined}
            value={String(value)}
            placeholder={field.placeholder}
            aria-invalid={error ? true : undefined}
            aria-describedby={describedBy || undefined}
            onChange={(event: ChangeEvent<HTMLInputElement>) =>
              updateFieldValue(field.key, event.target.value)
            }
            className={inputClassName}
          />
        )}
        {field.help && (
          <p id={helpId} className="mt-1 text-xs text-gray-500">
            {field.help}
          </p>
        )}
        {error && (
          <p id={errorId} className="mt-1 text-xs text-red-600">
            {error}
          </p>
        )}
      </div>
    );
  }

  return (
    <form
      noValidate
      onSubmit={(event) => {
        event.preventDefault();
        handleValidate();
      }}
      className="space-y-5"
    >
      <div className="rounded-lg border border-blue-200 bg-blue-50 p-4">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <p className="text-sm font-semibold text-blue-950">本地资料完整性</p>
            <p className="mt-1 text-xs text-blue-800">
              {qaLive
                ? '先检查字段完整性，再使用下方受控 QA 区域上传图片并提交真实非生产测试单。'
                : productionLive
                  ? '先完成字段检查，再通过正式数据库事务创建订单、验证四类图片并原子提交。'
                  : '本页面仅作本地录入与校验，不会保存草稿，也不会向数据库提交生产单。'}
            </p>
          </div>
          <div className="text-right">
            <p className="text-2xl font-bold text-blue-950">
              {validation.completenessPercent}%
            </p>
            <p className="text-xs text-blue-800">
              必填 {validation.completedRequiredCount}/{validation.requiredFieldCount} 项
            </p>
          </div>
        </div>
        <div
          role="progressbar"
          aria-label="生产单资料完整性"
          aria-valuemin={0}
          aria-valuemax={100}
          aria-valuenow={validation.completenessPercent}
          className="mt-3 h-2 overflow-hidden rounded-full bg-blue-100"
        >
          <div
            className="h-full rounded-full bg-blue-600 transition-all"
            style={{ width: `${validation.completenessPercent}%` }}
          />
        </div>

        {hasValidated && validation.ok && productionLive
          && !manufacturingSelectionValid && (
          <div role="alert" className="mt-3 rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-xs text-red-800">
            请选择已确认的 CPC 客户、独立加工项目、产品款式和生产规格版本。
          </div>
        )}
        {hasValidated && validation.ok
          && (!productionLive || manufacturingSelectionValid) && (
          <div
            role="status"
            className="mt-3 rounded-lg border border-emerald-200 bg-emerald-50 px-3 py-2 text-xs text-emerald-800"
          >
            {qaLive
              ? '本地字段完整性检查通过。若要提交非生产单，请继续选择图片并点击下方专用 QA 提交按钮。'
              : productionLive
                ? '本地字段完整性检查通过。请在下方正式区域选择四类 PNG，完成图片验证后提交。'
                : '本地完整性检查通过：资料已齐。当前页面未保存、未提交，请等待后续受控的正式提交功能。'}
          </div>
        )}
        {hasValidated && !validation.ok && (
          <div
            role="alert"
            className="mt-3 rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-xs text-red-800"
          >
            <p className="font-semibold">还有 {errorCount} 项需要修正：</p>
            <ul className="mt-1 list-disc space-y-0.5 pl-4">
              {Object.entries(validation.fieldErrors).map(([key, message]) => (
                <li key={key}>{message}</li>
              ))}
            </ul>
          </div>
        )}
      </div>

      {PRODUCTION_ORDER_ENTRY_SECTIONS.map((section) => (
        <section
          key={section.id}
          className="rounded-lg border border-gray-200 bg-white p-4"
        >
          <div className="mb-4">
            <h2 className="text-sm font-semibold text-gray-900">{section.title}</h2>
            <p className="mt-1 text-xs text-gray-500">{section.description}</p>
          </div>
          <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-3">
            {section.fields.map((field) => renderField(field))}
          </div>
          {section.id === 'quantity-delivery' && (
            <div className="mt-4">
              <ProductionSpareRateNotice result={spareRate} />
            </div>
          )}
        </section>
      ))}

      {qaLive && (
        <LiveQaCpcDraft draft={validation.normalized} valid={validation.ok} />
      )}

      {productionLive && (
        <ProductionOfficeWorkflow
          draft={validation.normalized}
          valid={validation.ok && manufacturingSelectionValid}
          writeEnabled={productionWritesEnabled}
          manufacturingSelection={manufacturingSelection}
          onOrderNumberCreated={setCreatedOrderNumber}
        />
      )}

      {qaLive && (
        <LiveQaProductionSubmit
          draft={validation.normalized}
          valid={validation.ok}
          onFillQaSample={(reuseOrderNumber) => {
            const planned = new Date();
            planned.setUTCDate(planned.getUTCDate() + 7);
            const plannedDate = planned.toISOString().slice(0, 10);
            setDraft({
              ...createEmptyProductionOrderDraft(),
              customerName: 'QA NONPRODUCTION ONLY',
              projectName: 'WOS Preview Browser Acceptance',
              orderNumber: reuseOrderNumber ?? ('QA-NONPROD-' + crypto.randomUUID()),
              productName: 'QA printed plastic cup',
              priority: 'MEDIUM',
              versionLabel: 'V1',
              requestedQuantity: '100',
              incomingMaterialQuantity: '104',
              currentBatchQuantity: '100',
              plannedShipDate: plannedDate,
              productMaterial: 'PP plastic',
              surfaceTreatment: 'None (QA only)',
              patternScope: 'FULL',
              seamTolerance: '1 mm QA tolerance',
              positionReference: '12 mm below rim, QA only',
              customerAcceptanceStandard: 'Synthetic QA visual acceptance only. Not a real customer requirement.',
              packagingMethod: 'QA sample carton',
              cartonQuantity: '50',
              labelMarkingRule: 'QA NONPRODUCTION ONLY - DO NOT SHIP',
            });
            setHasValidated(false);
          }}
        />
      )}
      <div className="sticky bottom-0 flex flex-wrap items-center justify-between gap-3 rounded-lg border border-gray-200 bg-white/95 p-3 shadow-sm backdrop-blur">
        <p className="text-xs text-gray-500">
          {qaLive
            ? 'QA 提交只写入隔离数据库；同标签页刷新可恢复合成订单编号与原幂等键，网络结果未知时先到车间 Inbox 对账。'
            : productionLive
              ? '正式提交以数据库事务回执为准；网络未知时保持当前页面并原样重试，客户端不会伪造成功。'
              : '校验结果只保留在当前页面，刷新后不会恢复，也不会写入浏览器存储。'}
        </p>
        <button
          type="submit"
          className="min-h-11 rounded-lg bg-gray-900 px-5 py-2 text-sm font-medium text-white hover:bg-gray-800 focus:outline-none focus:ring-2 focus:ring-gray-900 focus:ring-offset-2"
        >
          检查资料完整性
        </button>
      </div>
    </form>
  );
}
