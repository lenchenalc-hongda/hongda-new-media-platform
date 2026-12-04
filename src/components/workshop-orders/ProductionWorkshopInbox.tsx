'use client';

import Link from 'next/link';
import {
  useCallback,
  useDeferredValue,
  useEffect,
  useRef,
  useState,
} from 'react';
import {
  fetchWosV1,
} from '@/lib/workshop-orders/production-app-client';
import {
  parseWosV1M2Capability,
  type WosV1M2Capability,
} from '@/lib/workshop-orders/production-m2-client';
import ProductionAssignmentPanel from './ProductionAssignmentPanel';
import ProductionM2Workbench from './ProductionM2Workbench';
import ProductionOperatorActions from './ProductionOperatorActions';
import ProductionStageProgress from './ProductionStageProgress';
import type { WosOperatorActionNotice } from '@/lib/workshop-orders/operator-order-actions';
import {
  deriveWosProductionStage,
  emptyWosProductionStageCounts,
  isWosProductionStageCounts,
  WOS_PRODUCTION_STAGE_FILTERS,
  type WosProductionStageCounts,
  type WosProductionStageFilterKey,
} from '@/lib/workshop-orders/production-stage-presentation';
import { useCurrentUserRole } from '@/components/layout/RoleProvider';
import {
  deliveryDateSummary,
  filmMaterialLabel,
  fixtureMaterialLabel,
  formatDateOnly,
  incomingMaterialLabel,
  imageCategoryLabel,
  materialGapLabels,
  materialOverallStatus,
  materialOverallToneClass,
  productionOrderTitle,
  productionQuantitySummary,
  rollerMaterialLabel,
  workflowStatusLabel,
  workflowStatusTone,
  workshopMaterialSettled,
  workshopVerifiedResourceTypes,
  type WosInboxDetail,
  type WosInboxOrder,
} from '@/lib/workshop-orders/production-order-presentation';

export default function ProductionWorkshopInbox() {
  const role = useCurrentUserRole();
  const canFilterOwner = role === 'admin' || role === 'manager';
  const [items, setItems] = useState<readonly WosInboxOrder[]>([]);
  const [details, setDetails] = useState<Record<string, WosInboxDetail>>({});
  const [writeEnabled, setWriteEnabled] = useState(false);
  const [m2, setM2] = useState<WosV1M2Capability | null>(null);
  const [loading, setLoading] = useState(true);
  const [nextCursor, setNextCursor] = useState<string | null>(null);
  const [counts, setCounts] = useState<WosProductionStageCounts>(
    emptyWosProductionStageCounts,
  );
  const [total, setTotal] = useState(0);
  const [unknownStageCount, setUnknownStageCount] = useState(0);
  const [selectedStage, setSelectedStage] =
    useState<WosProductionStageFilterKey>('ALL');
  const [query, setQuery] = useState('');
  const deferredQuery = useDeferredValue(query);
  const [dateFrom, setDateFrom] = useState('');
  const [dateTo, setDateTo] = useState('');
  const [ownerQuery, setOwnerQuery] = useState('');
  const [message, setMessage] = useState('');
  const [actionNotices, setActionNotices] = useState<
    Record<string, WosOperatorActionNotice>
  >({});
  const generation = useRef(0);
  const abort = useRef<AbortController | null>(null);
  const detailGeneration = useRef(new Map<string, number>());
  const detailAbort = useRef(new Map<string, AbortController>());

  const listQuery = useCallback((cursor?: string): string => {
    const search = new URLSearchParams({
      view: 'inbox',
      stage: selectedStage,
    });
    if (deferredQuery.trim()) search.set('query', deferredQuery.trim());
    if (dateFrom) search.set('dateFrom', dateFrom);
    if (dateTo) search.set('dateTo', dateTo);
    if (ownerQuery.trim()) search.set('ownerQuery', ownerQuery.trim());
    if (cursor) search.set('cursor', cursor);
    return '?' + search.toString();
  }, [dateFrom, dateTo, deferredQuery, ownerQuery, selectedStage]);

  const openDetail = useCallback(async (order: WosInboxOrder): Promise<void> => {
    const key = order.id + ':' + order.version;
    const nextGeneration = (detailGeneration.current.get(key) ?? 0) + 1;
    detailGeneration.current.set(key, nextGeneration);
    detailAbort.current.get(key)?.abort();
    const controller = new AbortController();
    detailAbort.current.set(key, controller);
    setMessage('');
    try {
      const result = await fetchWosV1({
        method: 'GET',
        query: '?view=inbox&orderId=' + encodeURIComponent(order.id),
        signal: controller.signal,
      });
      if (controller.signal.aborted
        || detailGeneration.current.get(key) !== nextGeneration) return;
      const data = result.data && typeof result.data === 'object'
        ? result.data as Record<string, unknown>
        : null;
      const detail = data?.detail && typeof data.detail === 'object'
        ? data.detail as WosInboxDetail
        : null;
      if (!result.ok || result.code !== 'OK' || !detail
        || detail.order.version !== order.version
        || detail.order.version_label !== order.version_label) {
        setMessage('订单详情版本不一致，拒绝显示旧内容。');
        return;
      }
      setDetails(current => ({ ...current, [key]: detail }));
    } catch {
      if (!controller.signal.aborted
        && detailGeneration.current.get(key) === nextGeneration) {
        setMessage('订单详情读取失败，未显示缓存。');
      }
    } finally {
      if (detailAbort.current.get(key) === controller) {
        detailAbort.current.delete(key);
      }
    }
  }, []);

  const refresh = useCallback(async (options?: {
    readonly focusOrderId?: string;
  }) => {
    const nextGeneration = ++generation.current;
    abort.current?.abort();
    for (const controller of detailAbort.current.values()) controller.abort();
    detailAbort.current.clear();
    detailGeneration.current.clear();
    const controller = new AbortController();
    abort.current = controller;
    setLoading(true);
    setDetails({});
    setItems([]);
    setNextCursor(null);
    setCounts(emptyWosProductionStageCounts());
    setTotal(0);
    setUnknownStageCount(0);
    setMessage('');
    try {
      const result = await fetchWosV1({
        method: 'GET',
        query: listQuery(),
        signal: controller.signal,
      });
      if (nextGeneration !== generation.current || controller.signal.aborted) return;
      const data = result.data && typeof result.data === 'object'
        ? result.data as Record<string, unknown>
        : null;
      const capabilities = data?.capabilities && typeof data.capabilities === 'object'
        ? data.capabilities as Record<string, unknown>
        : null;
      if (!result.ok || result.code !== 'OK' || !Array.isArray(data?.items)
        || !isWosProductionStageCounts(data?.counts)
        || !Number.isSafeInteger(data?.total)
        || !Number.isSafeInteger(data?.unknownStageCount)
        || typeof capabilities?.writeEnabled !== 'boolean') {
        setItems([]);
        setWriteEnabled(false);
        setM2(null);
        setCounts(emptyWosProductionStageCounts());
        setTotal(0);
        setUnknownStageCount(0);
        setMessage('正式 Inbox 读取失败或无权限，不能显示缓存。');
        return;
      }
      const nextItems = data.items as WosInboxOrder[];
      setItems(nextItems);
      setNextCursor(typeof data.nextCursor === 'string' ? data.nextCursor : null);
      setCounts(data.counts as WosProductionStageCounts);
      setTotal(Number(data.total));
      setUnknownStageCount(Number(data.unknownStageCount));
      setWriteEnabled(capabilities.writeEnabled);
      setM2(parseWosV1M2Capability(capabilities));
      if (options?.focusOrderId) {
        const target = nextItems.find(item => item.id === options.focusOrderId);
        if (target) void openDetail(target);
      }
    } catch {
      if (!controller.signal.aborted && nextGeneration === generation.current) {
        setItems([]);
        setWriteEnabled(false);
        setM2(null);
        setCounts(emptyWosProductionStageCounts());
        setTotal(0);
        setUnknownStageCount(0);
        setMessage('正式 Inbox 网络读取失败。');
      }
    } finally {
      if (nextGeneration === generation.current) setLoading(false);
    }
  }, [listQuery, openDetail]);

  async function loadMore(): Promise<void> {
    if (!nextCursor || loading) return;
    const requestGeneration = generation.current;
    setLoading(true);
    try {
      const result = await fetchWosV1({
        method: 'GET',
        query: listQuery(nextCursor),
      });
      if (requestGeneration !== generation.current) return;
      const data = result.data && typeof result.data === 'object'
        ? result.data as Record<string, unknown>
        : null;
      if (!result.ok || result.code !== 'OK' || !Array.isArray(data?.items)) {
        setMessage('下一页 Inbox 读取失败，未合并未经验证的数据。');
        return;
      }
      setItems(current => [
        ...current,
        ...(data.items as WosInboxOrder[]).filter(candidate =>
          !current.some(row => row.id === candidate.id && row.version === candidate.version)),
      ]);
      setNextCursor(typeof data.nextCursor === 'string' ? data.nextCursor : null);
    } catch {
      setMessage('下一页 Inbox 网络读取失败。');
    } finally {
      if (requestGeneration === generation.current) setLoading(false);
    }
  }

  useEffect(() => {
    void refresh();
    return () => {
      abort.current?.abort();
      for (const controller of detailAbort.current.values()) controller.abort();
      detailAbort.current.clear();
    };
  }, [refresh]);

  return (
    <section className="space-y-4">
      <header className="flex flex-wrap items-start justify-between gap-3 rounded-lg border border-slate-300 bg-white p-4">
        <div>
          <h2 className="text-sm font-semibold text-slate-950">
            车间主管工作台 · 正式车间 Inbox
          </h2>
          <p className="mt-1 text-xs leading-5 text-slate-700">
            先看加工项目、产品、交期和物料，再展开处理；图片与签样等技术证据放在次级检查区。
          </p>
        </div>
        <button type="button" onClick={() => { void refresh(); }} disabled={loading}
          className="min-h-11 rounded-md border border-slate-300 px-3 py-2 text-xs font-medium disabled:opacity-50">
          {loading ? '读取中...' : '刷新正式 Inbox'}
        </button>
      </header>
      <section className="rounded-lg border border-slate-300 bg-white p-3">
        <div
          role="group"
          aria-label="生产订单业务阶段筛选"
          className="-mx-1 flex gap-1 overflow-x-auto px-1 pb-1"
        >
          {WOS_PRODUCTION_STAGE_FILTERS.map(filter => {
            const selected = selectedStage === filter.key;
            return (
              <button
                key={filter.key}
                type="button"
                aria-pressed={selected}
                data-stage-filter={filter.key}
                onClick={() => {
                  setSelectedStage(filter.key);
                  setActionNotices({});
                }}
                className={`min-h-11 shrink-0 rounded-md border px-3 py-2 text-xs font-semibold ${
                  selected
                    ? 'border-blue-700 bg-blue-800 text-white'
                    : 'border-slate-200 bg-white text-slate-700 hover:bg-slate-50'
                }`}
              >
                {filter.label}（{counts[filter.key]}）
              </button>
            );
          })}
        </div>
        <div className="mt-3 grid gap-2 md:grid-cols-2 xl:grid-cols-5">
          <label className="text-[11px] font-medium text-slate-700 xl:col-span-2">
            订单、客户、项目或产品
            <input
              type="search"
              value={query}
              onChange={event => setQuery(event.target.value)}
              placeholder="输入关键字"
              className="mt-1 min-h-11 w-full rounded-md border border-slate-300 px-3 text-sm"
            />
          </label>
          <label className="text-[11px] font-medium text-slate-700">
            计划交期从
            <input
              type="date"
              value={dateFrom}
              onChange={event => setDateFrom(event.target.value)}
              className="mt-1 min-h-11 w-full rounded-md border border-slate-300 px-3 text-sm"
            />
          </label>
          <label className="text-[11px] font-medium text-slate-700">
            计划交期至
            <input
              type="date"
              value={dateTo}
              onChange={event => setDateTo(event.target.value)}
              className="mt-1 min-h-11 w-full rounded-md border border-slate-300 px-3 text-sm"
            />
          </label>
          {canFilterOwner && (
            <label className="text-[11px] font-medium text-slate-700">
              业务员
              <input
                type="search"
                value={ownerQuery}
                onChange={event => setOwnerQuery(event.target.value)}
                placeholder="姓名"
                className="mt-1 min-h-11 w-full rounded-md border border-slate-300 px-3 text-sm"
              />
            </label>
          )}
        </div>
        <div className="mt-2 flex flex-wrap items-center justify-between gap-2 text-[11px] text-slate-600">
          <p>
            当前筛选匹配 <span className="font-semibold text-slate-900">{total}</span> 张订单
          </p>
          <p>统计与分页均由服务端受权限查询返回。</p>
        </div>
        {unknownStageCount > 0 && (
          <p className="mt-2 rounded-md border border-amber-200 bg-amber-50 p-2 text-[11px] text-amber-950">
            有 {unknownStageCount} 张异常订单因历史来源不足显示「阶段待确认」。
            它们仍计入「全部」，但不计入八个阶段中的任一步。
          </p>
        )}
      </section>
      {message && <p role="alert" className="rounded-md bg-red-50 p-3 text-xs text-red-800">{message}</p>}
      {!loading && !message && items.length === 0 && (
        <p className="rounded-md border border-dashed border-slate-300 p-6 text-center text-xs text-slate-600">
          当前筛选没有符合条件的正式订单。
        </p>
      )}
      <div className="space-y-3">
        {items.map(order => {
          const key = order.id + ':' + order.version;
          const detail = details[key];
          const actionNotice = actionNotices[order.id];
          const quantity = productionQuantitySummary(order);
          const delivery = deliveryDateSummary(order);
          const resources = order.resource_summary ?? [];
          const settled = detail ? workshopMaterialSettled(detail) : false;
          const overall = materialOverallStatus(order, resources, settled);
          const verifiedTypes = workshopVerifiedResourceTypes(
            resources,
            order.version_label,
          );
          const gaps = materialGapLabels(order, resources);
          const currentImages = detail?.images.filter(image =>
            image.version_label === order.version_label
            && image.image_status === 'READY'
            && image.superseded_at === null) ?? [];
          const currentBaselines = detail?.baselines.filter(baseline =>
            baseline.version_label === order.version_label) ?? [];
          const currentBaseline = currentBaselines.find(baseline =>
            baseline.status === 'CURRENT') ?? null;
          const stagePresentation = deriveWosProductionStage({
            workflowStatus: order.workflow_status,
            originStatus: order.status_origin,
          });
          return (
            <article
              key={key}
              data-order-id={order.id}
              data-workflow-status={order.workflow_status}
              data-stage-key={stagePresentation.stage?.key ?? 'UNKNOWN'}
              className="overflow-hidden rounded-lg border border-slate-200 bg-white text-xs shadow-sm"
            >
              <div className="p-4">
                <div className="flex flex-wrap items-start justify-between gap-3">
                  <div className="min-w-0 flex-1">
                    <h3 className="text-base font-semibold leading-6 text-slate-950">
                      {productionOrderTitle(order)}
                    </h3>
                    <p className="mt-1 text-sm text-slate-600">
                      {order.customer_name_snapshot} · {order.version_label} · {workflowStatusLabel(order.workflow_status)}
                    </p>
                    <div className="mt-1 flex flex-wrap items-center gap-2 text-[11px] text-slate-500">
                      <span>订单号 {order.order_number}</span>
                      <button
                        type="button"
                        title="复制订单编号"
                        aria-label="复制订单编号"
                        onClick={() => { void navigator.clipboard?.writeText(order.order_number); }}
                        className="rounded border border-slate-200 px-1.5 py-0.5 text-[11px] font-medium text-slate-600 hover:bg-slate-50"
                      >
                        复制
                      </button>
                    </div>
                  </div>
                  <span className={`shrink-0 rounded-full border px-3 py-1 text-xs font-semibold ${workflowStatusTone(order.workflow_status)}`}>
                    {workflowStatusLabel(order.workflow_status)}
                  </span>
                </div>
                <ProductionStageProgress
                  workflowStatus={order.workflow_status}
                  originStatus={order.status_origin}
                />
                {actionNotice && (
                  <section
                    role="status"
                    className={`mt-3 rounded-md border p-3 ${
                      actionNotice.tone === 'success'
                        ? 'border-emerald-200 bg-emerald-50 text-emerald-950'
                        : 'border-amber-300 bg-amber-50 text-amber-950'
                    }`}
                  >
                    <p className="text-sm font-semibold">{actionNotice.title}</p>
                    <p className="mt-1 text-xs leading-5">{actionNotice.message}</p>
                    <p className="mt-2 text-xs font-medium">
                      {actionNotice.versionLabel
                        ? `${actionNotice.versionLabel} / 事务 v${actionNotice.version}`
                        : `事务版本 v${order.version}`}
                      {' · '}最近更新 {formatDateOnly(order.updated_at)}
                    </p>
                    {actionNotice.nextStep && (
                      <p className="mt-2 rounded-md bg-white/70 px-3 py-2 text-xs font-semibold">
                        {actionNotice.nextStep}
                      </p>
                    )}
                  </section>
                )}
                <dl className="mt-4 grid gap-2 sm:grid-cols-3">
                  <div className="rounded-md border border-slate-200 bg-slate-50 p-3">
                    <dt className="text-[11px] font-medium text-slate-500">生产数量</dt>
                    <dd className="mt-1 text-sm font-semibold text-slate-950">{quantity.headline}</dd>
                    <dd className="mt-1 text-[11px] text-slate-600">{quantity.supporting}</dd>
                  </div>
                  <div className="rounded-md border border-slate-200 bg-slate-50 p-3">
                    <dt className="text-[11px] font-medium text-slate-500">计划交期</dt>
                    <dd className="mt-1 text-sm font-semibold text-slate-950">{delivery.headline}</dd>
                    <dd className="mt-1 text-[11px] text-slate-600">{delivery.supporting}</dd>
                  </div>
                  <div className={`rounded-md border p-3 ${materialOverallToneClass(overall.tone)}`}>
                    <dt className="text-[11px] font-medium">物料整体状态</dt>
                    <dd className="mt-1 text-sm font-semibold">{overall.label}</dd>
                    <dd className="mt-1 text-[11px]">办公室登记与车间验收分开记录</dd>
                  </div>
                </dl>
                <div className="mt-3 grid gap-x-4 gap-y-2 border-t border-slate-100 pt-3 sm:grid-cols-2 xl:grid-cols-4">
                  <p><span className="font-medium text-slate-800">客户来料：</span>{incomingMaterialLabel(order)}</p>
                  <p><span className="font-medium text-slate-800">花膜：</span>{filmMaterialLabel(order)}</p>
                  <p><span className="font-medium text-slate-800">夹具：</span>{fixtureMaterialLabel(order)}</p>
                  <p><span className="font-medium text-slate-800">胶轮：</span>{rollerMaterialLabel(order)}</p>
                </div>
                <div className="mt-3 grid gap-2 rounded-md bg-slate-50 p-3 sm:grid-cols-3">
                  <p>
                    <span className="font-medium text-slate-800">主生产人：</span>
                    {order.primary_worker_name || '展开订单查看人员安排'}
                  </p>
                  <p>
                    <span className="font-medium text-slate-800">最近更新：</span>
                    {formatDateOnly(order.updated_at)}
                  </p>
                  <p>
                    <span className="font-medium text-slate-800">下一步：</span>
                    {stagePresentation.nextActionLabel}
                  </p>
                </div>
                <div className="mt-3 flex flex-wrap gap-2">
                  <Link
                    href={`/workshop-orders/production/orders/${order.id}?from=inbox`}
                    className="inline-flex min-h-11 items-center rounded-md bg-slate-900 px-4 py-2 text-xs font-semibold text-white hover:bg-slate-800"
                  >
                    查看完整订单
                  </Link>
                  <button
                    type="button"
                    onClick={() => {
                      if (detail) {
                        setDetails(current => {
                          const next = { ...current };
                          delete next[key];
                          return next;
                        });
                      } else {
                        void openDetail(order);
                      }
                    }}
                    className="min-h-11 rounded-md border border-slate-300 px-4 py-2 text-xs font-semibold text-slate-800 hover:bg-slate-50"
                  >
                    {detail ? '收起处理' : order.workflow_status === 'WAITING_MATERIAL'
                      || order.workflow_status === 'READINESS_CHECK'
                      ? '展开物料验收'
                      : '展开处理'}
                  </button>
                </div>
              </div>
              {detail && (
                <section className="space-y-4 border-t border-slate-200 bg-slate-50 p-4">
                  <section className="rounded-md border border-slate-200 bg-white p-3">
                    <div className="flex flex-wrap items-start justify-between gap-2">
                      <div>
                        <h4 className="text-sm font-semibold text-slate-950">当前订单概览</h4>
                        <p className="mt-1 text-xs text-slate-600">
                          {order.version_label} / v{order.version} · 当前状态 {workflowStatusLabel(order.workflow_status)}
                        </p>
                      </div>
                      <p className="text-xs text-slate-600">
                        最近更新 {formatDateOnly(order.updated_at)}
                      </p>
                    </div>
                    <div className="mt-3 grid gap-2 sm:grid-cols-2 xl:grid-cols-4">
                      {[
                        ['加工项目', order.manufacturing_project_name || '未关联加工项目'],
                        ['产品款式', order.product_name || '未填写产品名称'],
                        ['总生产数量', `${order.requested_quantity} 件`],
                        ['计划出货', formatDateOnly(order.planned_ship_date)],
                      ].map(([label, value]) => (
                        <div key={label} className="rounded-md bg-slate-50 p-2.5">
                          <p className="text-[11px] text-slate-500">{label}</p>
                          <p className="mt-1 text-sm font-semibold text-slate-900">{value}</p>
                        </div>
                      ))}
                    </div>
                  </section>

                  <section className="rounded-md border border-slate-200 bg-white p-3">
                    <h4 className="text-sm font-semibold text-slate-950">物料情况</h4>
                    <p className="mt-1 text-xs text-slate-600">
                      “办公室报告已到位”不等于“车间验收通过”。车间状态以 M2 核验回执为准。
                    </p>
                    <div className="mt-3 grid gap-2 sm:grid-cols-2 xl:grid-cols-4">
                      {[
                        ['客户来料', 'INCOMING_MATERIAL', incomingMaterialLabel(order)],
                        ['花膜', 'FILM', filmMaterialLabel(order)],
                        ['夹具', 'FIXTURE', fixtureMaterialLabel(order)],
                        ['胶轮', 'ROLLER', rollerMaterialLabel(order)],
                      ].map(([label, type, officeText]) => (
                        <div key={type} className="rounded-md border border-slate-200 p-3">
                          <p className="text-xs font-semibold text-slate-900">{label}</p>
                          <p className="mt-1 text-xs text-slate-600">{officeText}</p>
                          <p className={`mt-2 text-[11px] font-medium ${
                            verifiedTypes.has(type)
                              ? 'text-emerald-800'
                              : 'text-amber-800'
                          }`}>
                            {type === 'ROLLER'
                              ? '车间按现场条件核验'
                              : verifiedTypes.has(type)
                                ? '车间已验收当前版本'
                                : '车间尚未验收'}
                          </p>
                        </div>
                      ))}
                    </div>
                    {gaps.length > 0 && (
                      <div className="mt-3 rounded-md border border-amber-200 bg-amber-50 p-3 text-xs text-amber-950">
                        <p className="font-semibold">当前缺口</p>
                        <ul className="mt-1 list-disc pl-4">
                          {gaps.map(gap => <li key={gap}>{gap}</li>)}
                        </ul>
                      </div>
                    )}
                    {detail.returnReasons.length > 0 && (
                      <div className="mt-3 rounded-md border border-red-200 bg-red-50 p-3 text-xs text-red-900">
                        <p className="font-semibold">资料退回原因</p>
                        <ul className="mt-1 list-disc pl-4">
                          {detail.returnReasons.map((reason, index) => (
                            <li key={reason.openedAt + ':' + index}>{reason.reason}</li>
                          ))}
                        </ul>
                      </div>
                    )}
                  </section>

                  <section className="rounded-md border border-slate-200 bg-white p-3">
                    <h4 className="text-sm font-semibold text-slate-950">交付批次</h4>
                    {detail.deliveryBatches.length === 0 ? (
                      <p className="mt-1 text-xs text-slate-600">
                        {order.split_delivery
                          ? '分批交付；当前订单尚未记录结构化批次。'
                          : '整单交付；该订单未记录结构化批次。'}
                      </p>
                    ) : (
                      <div className="mt-2 overflow-x-auto">
                        <table className="min-w-[36rem] divide-y divide-slate-200 text-left text-xs">
                          <thead className="text-slate-500">
                            <tr>
                              <th className="py-2 pr-4 font-medium">批次</th>
                              <th className="py-2 pr-4 font-medium">数量</th>
                              <th className="py-2 pr-4 font-medium">计划出货</th>
                              <th className="py-2 font-medium">版本</th>
                            </tr>
                          </thead>
                          <tbody className="divide-y divide-slate-100">
                            {detail.deliveryBatches.map(batch => (
                              <tr key={batch.batch_number + ':' + batch.version_label}>
                                <td className="py-2 pr-4">第 {batch.batch_number} 批</td>
                                <td className="py-2 pr-4">{batch.batch_quantity} 件</td>
                                <td className="py-2 pr-4">{formatDateOnly(batch.planned_ship_date)}</td>
                                <td className="py-2">{batch.version_label}</td>
                              </tr>
                            ))}
                          </tbody>
                        </table>
                      </div>
                    )}
                  </section>

                  <section className="rounded-md border border-slate-200 bg-white p-3">
                    <h4 className="text-sm font-semibold text-slate-950">当前业务操作</h4>
                    <ProductionOperatorActions
                      order={order}
                      detail={detail}
                      writeEnabled={writeEnabled}
                      onSuccess={notice => {
                        setActionNotices(current => ({
                          ...current,
                          [order.id]: notice,
                        }));
                        void refresh({ focusOrderId: order.id });
                      }}
                      onRefreshRequired={notice => {
                        setActionNotices(current => ({
                          ...current,
                          [order.id]: notice,
                        }));
                        void refresh({ focusOrderId: order.id });
                      }}
                    />
                  </section>

                  <section className="rounded-md border border-slate-200 bg-white p-3">
                    <ProductionAssignmentPanel
                      order={order}
                      surface="workshop"
                      writeEnabled={writeEnabled}
                      onChanged={() => { void refresh(); }}
                    />
                  </section>

                  {m2 && ['WAITING_MATERIAL', 'READINESS_CHECK'].includes(
                    order.workflow_status,
                  ) && (
                    <ProductionM2Workbench
                      surface="workshop"
                      order={order}
                      detail={detail}
                      writeEnabled={writeEnabled && m2.writesEnabled}
                      adapter={m2.adapter}
                      onSuccess={() => { void refresh(); }}
                    />
                  )}

                  <details className="rounded-md border border-slate-200 bg-white p-3">
                    <summary className="cursor-pointer text-sm font-semibold text-slate-950">
                      图片、签样与安全检查
                    </summary>
                    <div className="mt-3 grid gap-3 sm:grid-cols-2">
                      <div className="rounded-md bg-slate-50 p-3">
                        <p className="font-semibold text-slate-900">图片与 Proof</p>
                        <p className="mt-1 text-slate-600">
                          当前版本图片 {currentImages.length} 张 · Proof {detail.currentPrivateProofState}
                        </p>
                        <ul className="mt-2 space-y-1 text-slate-700">
                          {currentImages.map(image => (
                            <li key={image.id}>
                              {imageCategoryLabel(image.category)} · {image.image_status} · {image.version_label}
                            </li>
                          ))}
                        </ul>
                        <p className="mt-2 font-medium text-amber-800">reviewReady=false，不得视为已验证 PASS。</p>
                      </div>
                      <div className="rounded-md bg-slate-50 p-3">
                        <p className="font-semibold text-slate-900">Baseline 与双方签认</p>
                        <p className="mt-1 text-slate-600">
                          CURRENT baseline {currentBaseline ? 1 : 0} 个 · 签认记录 {detail.confirmations?.length ?? 0} 条
                        </p>
                        <p className="mt-2 text-slate-700">
                          Office：{currentBaseline?.office_confirmed_at ? '已记录' : '待完成'}
                          {' '}· Workshop：{currentBaseline?.workshop_confirmed_at ? '已记录' : '待完成'}
                        </p>
                      </div>
                    </div>
                    <div className="mt-3 rounded-md border border-red-200 bg-red-50 p-3 font-medium text-red-900">
                      canStart=false。历史 Proof 未复验，图片证据不会被视为当前有效。
                    </div>
                  </details>
                </section>
              )}
            </article>
          );
        })}
      </div>
      {nextCursor && (
        <button type="button" onClick={() => { void loadMore(); }} disabled={loading}
          className="min-h-11 rounded-md border border-slate-300 px-4 py-2 text-xs font-medium disabled:opacity-50">
          {loading ? '读取中...' : '加载更多 Inbox 订单'}
        </button>
      )}
    </section>
  );
}
