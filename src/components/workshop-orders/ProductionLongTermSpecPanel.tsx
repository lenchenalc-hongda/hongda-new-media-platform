'use client';

import React, { useEffect, useState } from 'react';
import {
  fetchManufacturingProject,
  manufacturingSpecFormValues,
  submitManufacturingOperation,
  wosManufacturingStatusLabel,
  type WosManufacturingProjectDetail,
  type WosManufacturingProject,
  type WosManufacturingSpec,
  type WosManufacturingVariant,
  type WosManufacturingProjectSelection,
} from '@/lib/workshop-orders/manufacturing-projects';

type TemplateValues = ReturnType<typeof manufacturingSpecFormValues>;

const fieldLabels: Record<string, string> = {
  productMaterial: '产品材质',
  surfaceTreatment: '表面处理',
  patternScope: '图案范围',
  positionReference: '印刷位置',
  customerAcceptanceStandard: '验收标准',
  packagingMethod: '包装方式',
  cartonQuantity: '装箱量',
  labelMarkingRule: '唛头标签',
  materialNotes: '材料说明',
  filmSpecNotes: '花膜说明',
  fixtureNotes: '夹具要求',
};

function differences(current: TemplateValues, template: TemplateValues): string[] {
  return Object.keys(fieldLabels).filter(key =>
    current[key as keyof TemplateValues].trim()
      !== template[key as keyof TemplateValues].trim());
}

function dateTime(value: string | null): string {
  if (!value) return '未记录';
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? '未记录'
    : date.toLocaleString('zh-CN', { hour12: false });
}

export default function ProductionLongTermSpecPanel({
  project,
  variant: selectedVariant,
  selection,
  currentSpecValues,
  disabled,
  onApplyTemplate,
  onSpecRevisionCreated,
}: {
  readonly project: WosManufacturingProject | null;
  readonly variant: WosManufacturingVariant | null;
  readonly selection: WosManufacturingProjectSelection | null;
  readonly currentSpecValues: TemplateValues;
  readonly disabled: boolean;
  readonly onApplyTemplate: (spec: WosManufacturingSpec) => void;
  readonly onSpecRevisionCreated: (
    spec: WosManufacturingSpec,
    variant: WosManufacturingVariant,
  ) => void;
}) {
  const [detail, setDetail] = useState<WosManufacturingProjectDetail | null>(null);
  const [loading, setLoading] = useState(false);
  const [busy, setBusy] = useState(false);
  const [historyOpen, setHistoryOpen] = useState(false);
  const [editorOpen, setEditorOpen] = useState(false);
  const [confirmReload, setConfirmReload] = useState(false);
  const [reason, setReason] = useState('确认更新产品长期生产标准');
  const [message, setMessage] = useState('');

  async function load(): Promise<WosManufacturingProjectDetail | null> {
    if (!project?.id) {
      setDetail(null);
      return null;
    }
    setLoading(true);
    const result = await fetchManufacturingProject(project.id);
    setLoading(false);
    if (!result.ok) {
      setMessage('生产规格读取失败：' + result.code);
      setDetail(null);
      return null;
    }
    setDetail(result.data);
    return result.data;
  }

  useEffect(() => {
    setHistoryOpen(false);
    setEditorOpen(false);
    setConfirmReload(false);
    setMessage('');
    void load();
  }, [project?.id, selectedVariant?.id]);

  const variant = detail?.variants.find(row =>
    row.id === selectedVariant?.id) ?? selectedVariant;
  const specs = detail?.specRevisions.filter(row =>
    row.variantId === variant?.id) ?? [];
  const referenced = specs.find(spec =>
    spec.id === selection?.specRevisionId)
    ?? variant?.currentSpec
    ?? null;
  const currentTemplate = variant?.currentSpec ?? null;
  const comparedTemplate = referenced;
  const changedFields = comparedTemplate
    ? differences(
      currentSpecValues,
      manufacturingSpecFormValues(comparedTemplate),
    )
    : [];
  const currentLabel = referenced
    ? `长期产品规格 V${referenced.revisionNumber}`
    : '尚无已确认长期规格';

  async function saveLongTerm(): Promise<void> {
    if (!variant || busy || disabled) return;
    if (reason.trim().length < 5) {
      setMessage('长期规格变更原因至少填写 5 个字。');
      return;
    }
    setBusy(true);
    setMessage('');
    const bindCurrentOrder = currentTemplate === null;
    try {
      const result = await submitManufacturingOperation<{
        status: 'SAVED' | 'REPLAYED' | 'NO_CHANGE';
        spec: WosManufacturingSpec;
        variant: WosManufacturingVariant;
      }>({
        action: 'SAVE_SPEC',
        requestId: crypto.randomUUID(),
        variantId: variant.id,
        expectedRevision: specs.reduce(
          (maximum, spec) => Math.max(maximum, spec.revisionNumber),
          0,
        ),
        confirm: true,
        productMaterial: currentSpecValues.productMaterial,
        surfaceTreatment: currentSpecValues.surfaceTreatment || null,
        patternScope: currentSpecValues.patternScope || null,
        seamTolerance: currentSpecValues.seamTolerance || null,
        positionReference: currentSpecValues.positionReference || null,
        customerAcceptanceStandard:
          currentSpecValues.customerAcceptanceStandard || null,
        packagingMethod: currentSpecValues.packagingMethod || null,
        cartonQuantity: currentSpecValues.cartonQuantity
          ? Number(currentSpecValues.cartonQuantity)
          : null,
        labelMarkingRule: currentSpecValues.labelMarkingRule || null,
        materialNotes: currentSpecValues.materialNotes || null,
        filmSpecNotes: currentSpecValues.filmSpecNotes || null,
        fixtureNotes: currentSpecValues.fixtureNotes || null,
        changeReason: reason.trim(),
      });
      if (!result.ok) {
        setMessage('长期规格保存失败：' + result.code);
        return;
      }
      setEditorOpen(false);
      const refreshed = await load();
      const refreshedVariant = refreshed?.variants.find(row =>
        row.id === variant.id) ?? result.data.variant;
      if (result.data.status === 'NO_CHANGE') {
        setMessage('本次资料与当前长期规格一致，未生成新模板版本。');
        return;
      }
      onSpecRevisionCreated(result.data.spec, refreshedVariant);
      setMessage(
        `长期产品规格已更新为 V${result.data.spec.revisionNumber}；`
        + (bindCurrentOrder
          ? '首版规格已绑定本次新订单。'
          : '本次订单原有引用不会被自动改写。'),
      );
    } finally {
      setBusy(false);
    }
  }

  if (!project || !selectedVariant) {
    return (
      <section className="rounded-lg border border-slate-200 bg-slate-50 p-4">
        <h2 className="text-sm font-semibold text-gray-900">06 历史生产规格复用</h2>
        <p className="mt-1 text-xs text-gray-600">
          选择 CPC 客户、WOS 加工项目和产品款式后读取长期规格。
        </p>
      </section>
    );
  }

  return (
    <section className="rounded-lg border border-slate-200 bg-white p-4">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 className="text-sm font-semibold text-gray-900">06 历史生产规格复用</h2>
          <p className="mt-1 text-xs font-medium text-gray-800">
            当前引用：{currentLabel}
          </p>
          <p className="mt-1 text-xs text-gray-600">
            已带入历史生产规格。本次生产数量、客户来料、花膜到位、交期及分批安排需要单独填写。
          </p>
        </div>
        <button
          type="button"
          disabled={loading}
          onClick={() => void load()}
          className="min-h-10 rounded-md border border-slate-300 px-3 text-xs font-medium text-slate-800 disabled:opacity-40"
        >
          {loading ? '读取中...' : '刷新规格'}
        </button>
      </div>

      {variant && (
        <div className="mt-3 grid gap-2 sm:grid-cols-3">
          <div className="rounded-md border border-slate-200 bg-slate-50 p-2">
            <p className="text-[11px] text-gray-500">产品款式</p>
            <p className="mt-1 text-sm font-semibold">{variant.productName}</p>
          </div>
          <div className="rounded-md border border-slate-200 bg-slate-50 p-2">
            <p className="text-[11px] text-gray-500">长期规格状态</p>
            <p className="mt-1 text-sm font-semibold">
              {referenced ? wosManufacturingStatusLabel(referenced.status) : '待建立'}
            </p>
          </div>
          <div className="rounded-md border border-slate-200 bg-slate-50 p-2">
            <p className="text-[11px] text-gray-500">历史订单</p>
            <p className="mt-1 text-sm font-semibold">
              {variant.orderCount > 0
                ? `${variant.orderCount} 张`
                : '暂无关联生产订单'}
            </p>
          </div>
        </div>
      )}

      {referenced && changedFields.length > 0 && (
        <div className="mt-3 rounded-md border border-amber-300 bg-amber-50 p-3 text-xs text-amber-950">
          <p className="font-semibold">
            本次订单资料已调整，长期模板保持 V{referenced.revisionNumber} 不变。
          </p>
          <p className="mt-1">
            已调整：{changedFields.map(key => fieldLabels[key]).join('、')}
          </p>
        </div>
      )}

      <div className="mt-3 flex flex-wrap gap-2">
        {specs.length > 0 && (
          <button type="button" onClick={() => setHistoryOpen(value => !value)}
            className="min-h-10 rounded-md border border-slate-300 px-3 text-xs font-medium text-slate-800">
            {historyOpen ? '收起历史规格' : '查看历史规格'}
          </button>
        )}
        {currentTemplate && (
          <button
            type="button"
            disabled={disabled}
            onClick={() => {
              if (changedFields.length > 0) {
                setConfirmReload(true);
                return;
              }
              onApplyTemplate(currentTemplate);
              setMessage(`已载入长期产品规格 V${currentTemplate.revisionNumber}。`);
            }}
            className="min-h-10 rounded-md border border-slate-300 px-3 text-xs font-medium text-slate-800 disabled:opacity-40"
          >
            重新载入标准规格
          </button>
        )}
        {variant && (
          <button type="button" disabled={disabled}
            onClick={() => setEditorOpen(value => !value)}
            className="min-h-10 rounded-md bg-slate-900 px-3 text-xs font-semibold text-white disabled:opacity-40">
            {currentTemplate ? '更新产品标准规格' : '确认并保存首版产品规格'}
          </button>
        )}
      </div>

      {historyOpen && (
        <div className="mt-3 space-y-2 rounded-md border border-slate-200 bg-slate-50 p-3">
          {specs.map(spec => (
            <div key={spec.id} className="rounded border border-slate-200 bg-white p-2 text-xs">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <span className="font-semibold">
                  V{spec.revisionNumber} · {wosManufacturingStatusLabel(spec.status)}
                </span>
                <span className="text-gray-500">
                  确认：{dateTime(spec.confirmedAt)}
                </span>
              </div>
              <p className="mt-1 text-gray-600">{spec.changeReason}</p>
              {spec.status === 'CONFIRMED' && (
                <button type="button" disabled={disabled}
                  onClick={() => {
                    onApplyTemplate(spec);
                    setMessage(`已载入长期产品规格 V${spec.revisionNumber}。`);
                  }}
                  className="mt-2 min-h-9 rounded border border-slate-300 px-3 font-medium text-slate-800 disabled:opacity-40">
                  引用此版本
                </button>
              )}
            </div>
          ))}
        </div>
      )}

      {confirmReload && currentTemplate && (
        <div className="mt-3 rounded-md border border-amber-300 bg-amber-50 p-3 text-xs text-amber-950">
          <p className="font-semibold">
            重新载入将覆盖本次表单中已经修改的材质、工艺及包装资料。
          </p>
          <p className="mt-1">
            订单数量、来料数量、来料信息、交期、分批计划和已选择图片不会被清除。
          </p>
          <div className="mt-3 flex flex-wrap gap-2">
            <button type="button" onClick={() => setConfirmReload(false)}
              className="min-h-10 rounded-md border border-amber-300 px-3 font-medium">
              取消
            </button>
            <button type="button" onClick={() => {
              onApplyTemplate(currentTemplate);
              setConfirmReload(false);
              setMessage(`已载入长期产品规格 V${currentTemplate.revisionNumber}。`);
            }} className="min-h-10 rounded-md bg-amber-800 px-3 font-semibold text-white">
              确认重新载入
            </button>
          </div>
        </div>
      )}

      {editorOpen && (
        <div className="mt-3 rounded-md border border-red-200 bg-white p-3 text-xs text-red-950">
          <p className="font-semibold">
            {currentTemplate
              ? '此操作会更新未来新订单默认使用的长期产品规格。'
              : '确认保存后，当前填写的生产规格可用于本订单和未来订单。'}
          </p>
          <p className="mt-1">历史规格与历史订单资料会完整保留。</p>
          <label className="mt-3 block font-medium">
            变更或确认原因
            <textarea
              rows={2}
              value={reason}
              disabled={disabled || busy}
              onChange={event => setReason(event.target.value)}
              className="mt-1 w-full rounded-md border border-red-200 p-2 text-sm"
            />
          </label>
          <button type="button"
            disabled={disabled || busy || reason.trim().length < 5
              || !currentSpecValues.productMaterial.trim()}
            onClick={() => void saveLongTerm()}
            className="mt-3 min-h-10 rounded-md bg-red-800 px-3 font-semibold text-white disabled:opacity-40">
            {busy ? '保存中...' : currentTemplate
              ? '确认更新长期标准'
              : '确认并保存首版产品规格'}
          </button>
        </div>
      )}
      {message && <p role="status" className="mt-3 text-xs text-slate-800">{message}</p>}
    </section>
  );
}
