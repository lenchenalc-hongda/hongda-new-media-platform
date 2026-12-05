'use client';

import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import { createClient } from '@/lib/supabase/client';
import {
  fetchWosV1,
} from '@/lib/workshop-orders/production-app-client';
import {
  fetchManufacturingOrderDetail,
  type WosManufacturingOrderDetail,
} from '@/lib/workshop-orders/manufacturing-projects';
import { calculateProductionSpareRate } from '@/lib/workshop-orders/production-quantity';
import {
  deliveryDateSummary,
  filmMaterialLabel,
  fixtureMaterialLabel,
  formatDateOnly,
  formatDateTime,
  imageCategoryLabel,
  incomingMaterialLabel,
  isAllowedWosPrivateImagePath,
  materialGapLabels,
  materialOverallStatus,
  materialOverallToneClass,
  productionOrderTitle,
  productionQuantitySummary,
  currentStartRelease,
  rollerMaterialLabel,
  workflowStatusLabel,
  workflowStatusTone,
  workshopMaterialSettled,
  workshopVerifiedResourceTypes,
  type WosInboxDetail,
  type WosInboxImage,
} from '@/lib/workshop-orders/production-order-presentation';
import ProductionAssignmentPanel from './ProductionAssignmentPanel';
import ProductionSchedulingPanel from './ProductionSchedulingPanel';
import ProductionSpareRateNotice from './ProductionSpareRateNotice';
import ProductionStageProgress from './ProductionStageProgress';

function text(value: string | number | null | undefined): string {
  return value === null || value === undefined || value === ''
    ? '未填写'
    : String(value);
}

function displayProject(
  operational: WosInboxDetail,
  manufacturing: WosManufacturingOrderDetail | null,
): string {
  return manufacturing?.projectName
    || operational.order.manufacturing_project_name
    || '未关联加工项目';
}

function displayProduct(
  operational: WosInboxDetail,
  manufacturing: WosManufacturingOrderDetail | null,
): string {
  return operational.order.product_name?.trim()
    || manufacturing?.productName?.trim()
    || '未填写产品名称';
}

function errorMessage(code: string): string {
  if (code === 'UNAUTHENTICATED') return '登录已失效，请重新登录。';
  if (code === 'FORBIDDEN' || code === 'ORDER_NOT_FOUND') {
    return '订单不存在，或当前账号无权查看。';
  }
  if (code === 'WOS_V1_DETAIL_VERSION_CHANGED') {
    return '订单版本刚刚发生变化，请返回收件箱刷新后重试。';
  }
  return '订单详情读取失败，请稍后刷新。';
}

function CopyOrderNumber({ orderNumber }: { readonly orderNumber: string }) {
  const [copied, setCopied] = useState(false);
  return (
    <div className="flex flex-wrap items-center gap-2 text-xs text-slate-500">
      <span>订单编号：{orderNumber}</span>
      <button
        type="button"
        title="复制订单编号"
        aria-label="复制订单编号"
        onClick={() => {
          const clipboard = navigator.clipboard;
          if (!clipboard) return;
          void clipboard.writeText(orderNumber).then(() => {
            setCopied(true);
            window.setTimeout(() => setCopied(false), 1500);
          });
        }}
        className="min-h-8 rounded border border-slate-200 px-2 font-medium text-slate-600 hover:bg-slate-50"
      >
        {copied ? '已复制' : '复制'}
      </button>
    </div>
  );
}

function StatusBadge({ status }: { readonly status: string }) {
  return (
    <span className={`rounded-full border px-3 py-1 text-xs font-semibold ${workflowStatusTone(status)}`}>
      {workflowStatusLabel(status)}
    </span>
  );
}

function Section({
  title,
  description,
  children,
}: {
  readonly title: string;
  readonly description?: string;
  readonly children: React.ReactNode;
}) {
  return (
    <section className="rounded-lg border border-slate-200 bg-white p-4">
      <h2 className="text-sm font-semibold text-slate-950">{title}</h2>
      {description && <p className="mt-1 text-xs leading-5 text-slate-600">{description}</p>}
      <div className="mt-3">{children}</div>
    </section>
  );
}

function FactGrid({
  values,
}: {
  readonly values: readonly (readonly [string, string])[];
}) {
  return (
    <dl className="grid gap-2 sm:grid-cols-2 xl:grid-cols-4">
      {values.map(([label, value]) => (
        <div key={label} className="rounded-md border border-slate-200 bg-slate-50 p-3">
          <dt className="text-[11px] text-slate-500">{label}</dt>
          <dd className="mt-1 whitespace-pre-wrap text-sm font-medium text-slate-900">{value}</dd>
        </div>
      ))}
    </dl>
  );
}

function ImageCard({
  image,
  url,
}: {
  readonly image: WosInboxImage;
  readonly url: string | null;
}) {
  return (
    <figure className="overflow-hidden rounded-md border border-slate-200 bg-slate-50">
      <div className="flex aspect-[4/3] items-center justify-center bg-slate-100">
        {url ? (
          <img
            src={url}
            alt={image.caption || imageCategoryLabel(image.category)}
            className="h-full w-full object-contain"
          />
        ) : (
          <p className="px-4 text-center text-xs text-slate-500">图片预览暂不可用</p>
        )}
      </div>
      <figcaption className="border-t border-slate-200 p-3 text-xs">
        <p className="font-semibold text-slate-900">{imageCategoryLabel(image.category)}</p>
        <p className="mt-1 text-slate-600">{image.caption || '未填写图片说明'}</p>
        <p className="mt-1 text-slate-500">{image.version_label} · {image.image_status}</p>
      </figcaption>
    </figure>
  );
}

export default function ProductionOrderDetailView({
  orderId,
  from,
  writeEnabled,
}: {
  readonly orderId: string;
  readonly from: 'inbox' | 'projects';
  readonly writeEnabled: boolean;
}) {
  const [operational, setOperational] = useState<WosInboxDetail | null>(null);
  const [manufacturing, setManufacturing] =
    useState<WosManufacturingOrderDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [manufacturingWarning, setManufacturingWarning] = useState('');
  const [imageUrls, setImageUrls] = useState<Record<string, string>>({});

  useEffect(() => {
    const controller = new AbortController();
    setLoading(true);
    setError('');
    setManufacturing(null);
    setManufacturingWarning('');
    void Promise.all([
      fetchWosV1({
        method: 'GET',
        query: `?view=detail&orderId=`
          + encodeURIComponent(orderId),
        signal: controller.signal,
      }),
      fetchManufacturingOrderDetail(orderId, controller.signal),
    ]).then(([operationalResult, manufacturingResult]) => {
      if (controller.signal.aborted) return;
      const data = operationalResult.data
        && typeof operationalResult.data === 'object'
        ? operationalResult.data as Record<string, unknown>
        : null;
      const detail = data?.detail && typeof data.detail === 'object'
        ? data.detail as WosInboxDetail
        : null;
      if (!operationalResult.ok
        || operationalResult.code !== 'OK'
        || !detail
        || detail.order.id !== orderId) {
        setError(errorMessage(operationalResult.code));
        return;
      }
      setOperational(detail);
      if (manufacturingResult.ok) {
        setManufacturing(manufacturingResult.data.order);
        setManufacturingWarning('');
      } else {
        setManufacturingWarning(
          manufacturingResult.code === 'ORDER_NOT_FOUND'
            || manufacturingResult.code === 'FORBIDDEN'
            ? '加工项目档案暂不可读取，本页仍显示订单业务资料。'
            : '加工项目档案读取失败，本页仍显示订单业务资料。',
        );
      }
    }).finally(() => {
      if (!controller.signal.aborted) setLoading(false);
    });
    return () => controller.abort();
  }, [from, orderId]);

  const currentImages = useMemo(() => {
    if (!operational) return [];
    return operational.images.filter(image =>
      image.version_label === operational.order.version_label
      && image.image_status === 'READY'
      && image.superseded_at === null);
  }, [operational]);

  useEffect(() => {
    if (!operational || currentImages.length === 0) {
      setImageUrls({});
      return;
    }
    let active = true;
    const client = createClient();
    if (!client) return () => { active = false; };
    void Promise.all(currentImages.map(async image => {
      if (!isAllowedWosPrivateImagePath(operational.order, image)) {
        return [image.id, ''] as const;
      }
      const signed = await client.storage
        .from(image.storage_bucket)
        .createSignedUrl(image.storage_path, 10 * 60);
      return [image.id, signed.error ? '' : signed.data.signedUrl] as const;
    })).then(entries => {
      if (!active) return;
      setImageUrls(Object.fromEntries(entries.filter(([, url]) => Boolean(url))));
    });
    return () => { active = false; };
  }, [currentImages, operational]);

  if (loading) {
    return (
      <p role="status" className="rounded-lg border border-slate-200 bg-white p-8 text-center text-sm text-slate-600">
        正在读取完整加工订单…
      </p>
    );
  }
  if (error || !operational) {
    return (
      <div className="space-y-3">
        <p role="alert" className="rounded-lg border border-red-200 bg-red-50 p-6 text-center text-sm text-red-800">
          {error || '订单详情不可用。'}
        </p>
        <div className="text-center">
          <Link
            href={from === 'inbox' ? '/workshop-orders/inbox' : '/workshop-orders/production/projects'}
            className="inline-flex min-h-11 items-center rounded-md border border-slate-300 bg-white px-4 text-xs font-medium text-slate-700"
          >
            {from === 'inbox' ? '返回车间收件箱' : '返回加工订单总览'}
          </Link>
        </div>
      </div>
    );
  }

  const order = operational.order;
  const projectName = displayProject(operational, manufacturing);
  const productName = displayProduct(operational, manufacturing);
  const resources = operational.resources;
  const verifiedTypes = workshopVerifiedResourceTypes(resources, order.version_label);
  const settled = workshopMaterialSettled(operational);
  const overall = materialOverallStatus(order, resources, settled);
  const gaps = materialGapLabels(order, resources);
  const quantity = productionQuantitySummary(order);
  const delivery = deliveryDateSummary(order);
  const spareRate = calculateProductionSpareRate(
    order.requested_quantity,
    order.incoming_material_quantity,
  );
  const currentBaseline = operational.baselines.find(baseline =>
    baseline.version_label === order.version_label
    && baseline.status === 'CURRENT') ?? null;
  const startRelease = currentStartRelease(operational);
  const versionHistory = operational.history.filter(event =>
    typeof event.metadata?.newVersion === 'number'
    || event.reason_code.includes('REVISION')
    || event.reason_code.includes('RESUBMIT'));
  const requiredImages = currentImages.filter(image =>
    ['PRODUCT', 'FILM_PATTERN', 'CUSTOMER_APPROVED_SAMPLE', 'SIGNED_SAMPLE']
      .includes(image.category));
  const additionalImages = currentImages.filter(image => image.category === 'OTHER');

  return (
    <div className="space-y-4">
      <section className="rounded-lg border border-slate-200 bg-white p-4">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div className="min-w-0">
            <p className="text-xs font-medium text-blue-800">{order.customer_name_snapshot}</p>
            <h2 className="mt-1 text-xl font-semibold leading-8 text-slate-950">
              {projectName} · {productName}
            </h2>
            <div className="mt-2">
              <CopyOrderNumber orderNumber={order.order_number} />
            </div>
            <p className="mt-1 text-xs text-slate-500">
              {order.version_label} / v{order.version} · 最近更新 {formatDateTime(order.updated_at)}
            </p>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <StatusBadge status={order.workflow_status} />
            <Link
              href={from === 'inbox' ? '/workshop-orders/inbox' : '/workshop-orders/production/projects'}
              className="inline-flex min-h-10 items-center rounded-md border border-slate-300 px-3 text-xs font-medium text-slate-700 hover:bg-slate-50"
            >
              {from === 'inbox' ? '返回车间收件箱' : '返回加工订单总览'}
            </Link>
          </div>
        </div>
        <ProductionStageProgress
          workflowStatus={order.workflow_status}
          originStatus={order.status_origin}
        />
        {manufacturingWarning && (
          <p role="status" className="mt-3 rounded-md border border-amber-200 bg-amber-50 p-3 text-xs text-amber-950">
            {manufacturingWarning}
          </p>
        )}
      </section>

      <Section title="01 基本信息">
        <FactGrid values={[
          ['客户名称', order.customer_name_snapshot],
          ['加工项目', projectName],
          ['产品款式', productName],
          ['业务负责人', manufacturing?.salesOwnerProfile?.fullName || '未记录'],
          ['创建时间', formatDateTime(order.created_at || order.updated_at)],
          ['提交时间', formatDateTime(order.submitted_at)],
          ['当前状态', workflowStatusLabel(order.workflow_status)],
          ['当前生产版本', `${order.version_label} / v${order.version}`],
        ]} />
      </Section>

      <Section
        title="02 数量与交付"
        description={`${quantity.headline} · ${quantity.supporting} · 计划交期 ${delivery.headline}`}
      >
        {operational.deliveryBatches.length === 0 ? (
          <div className="rounded-md border border-slate-200 bg-slate-50 p-3 text-sm text-slate-800">
            <p className="font-semibold">
              {order.split_delivery ? '分批交付 · 批次待记录' : '整单交付'}
            </p>
            <p className="mt-1 text-xs text-slate-600">
              总数量 {order.requested_quantity} 件 · 计划出货 {formatDateOnly(order.planned_ship_date)}
            </p>
          </div>
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-slate-200 text-left text-xs">
              <thead className="text-slate-500">
                <tr>
                  <th className="py-2 pr-4 font-medium">批次</th>
                  <th className="py-2 pr-4 font-medium">数量</th>
                  <th className="py-2 pr-4 font-medium">计划出货</th>
                  <th className="py-2 font-medium">版本</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-slate-100">
                {operational.deliveryBatches.map(batch => (
                  <tr key={batch.batch_number + ':' + batch.version_label}>
                    <td className="py-2 pr-4 font-medium text-slate-900">第 {batch.batch_number} 批</td>
                    <td className="py-2 pr-4">{batch.batch_quantity} 件</td>
                    <td className="py-2 pr-4">{formatDateOnly(batch.planned_ship_date)}</td>
                    <td className="py-2">{batch.version_label}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Section>

      <Section
        title="03 来料情况"
        description="办公室预计或登记状态与车间实际验收分别展示。"
      >
        <div className="grid gap-2 lg:grid-cols-2 xl:grid-cols-4">
          {[
            ['客户来料', 'INCOMING_MATERIAL', incomingMaterialLabel(order)],
            ['花膜', 'FILM', filmMaterialLabel(order)],
            ['夹具', 'FIXTURE', fixtureMaterialLabel(order)],
            ['胶轮', 'ROLLER', rollerMaterialLabel(order)],
          ].map(([label, type, officeText]) => (
            <div key={type} className="rounded-md border border-slate-200 p-3">
              <p className="text-sm font-semibold text-slate-900">{label}</p>
              <p className="mt-2 text-xs text-slate-600">办公室登记：{officeText}</p>
              <p className={`mt-2 text-xs font-medium ${
                type !== 'ROLLER' && verifiedTypes.has(type)
                  ? 'text-emerald-800'
                  : 'text-amber-800'
              }`}>
                车间验收：{type === 'ROLLER'
                  ? '按现场条件核验'
                  : verifiedTypes.has(type)
                    ? '当前版本已验收'
                    : '尚未验收'}
              </p>
            </div>
          ))}
        </div>
        <div className={`mt-3 rounded-md border p-3 ${materialOverallToneClass(overall.tone)}`}>
          <p className="text-sm font-semibold">{overall.label}</p>
          <p className="mt-1 text-xs">
            {settled
              ? '当前版本物料资源已完成 M2 核验，并存在 Office / Workshop 双方签认。'
              : '办公室报告不能替代车间实际核验；未完成项继续按缺口显示。'}
          </p>
        </div>
        <div className="mt-3">
          <ProductionSpareRateNotice result={spareRate} />
        </div>
        {gaps.length > 0 && (
          <div className="mt-3 rounded-md border border-amber-200 bg-amber-50 p-3 text-xs text-amber-950">
            <p className="font-semibold">物料缺口</p>
            <ul className="mt-1 list-disc pl-4">
              {gaps.map(gap => <li key={gap}>{gap}</li>)}
            </ul>
          </div>
        )}
      </Section>

      <Section title="04 生产细节">
        <FactGrid values={[
          ['产品材质', text(order.product_material)],
          ['表面处理', text(order.surface_treatment)],
          ['印刷工艺 / 图案范围', text(order.pattern_scope)],
          ['印刷位置', text(order.position_reference)],
          ['客户验收要求', text(order.customer_acceptance_standard)],
          ['其他生产说明', text(order.material_notes)],
          ['花膜规格说明', text(order.film_spec_notes)],
          ['夹具要求', text(order.fixture_notes)],
        ]} />
      </Section>

      <Section title="05 包装与标识">
        <FactGrid values={[
          ['包装方式', text(order.packaging_method)],
          ['装箱量', order.carton_quantity === null ? '未填写' : `${order.carton_quantity} 件/箱`],
          ['唛头 / 标签规则', text(order.label_marking_rule)],
          ['交付方式', order.split_delivery ? `分批交付 · ${operational.deliveryBatches.length || '待记录'} 批` : '整单交付'],
        ]} />
      </Section>

      <Section
        title="06 图片资料"
        description={`当前生产版本 ${order.version_label}；图片通过私有 Storage 临时签名读取，不展示底层文件路径。`}
      >
        <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
          {requiredImages.map(image => (
            <ImageCard key={image.id} image={image} url={imageUrls[image.id] ?? null} />
          ))}
        </div>
        {requiredImages.length < 4 && (
          <p className="mt-3 rounded-md border border-amber-200 bg-amber-50 p-3 text-xs text-amber-950">
            当前版本正式图片仅登记 {requiredImages.length}/4 张。
          </p>
        )}
        <div className="mt-4">
          <h3 className="text-xs font-semibold text-slate-800">其他说明图片</h3>
          {additionalImages.length === 0 ? (
            <p className="mt-2 text-xs text-slate-500">未上传其他说明图片。</p>
          ) : (
            <div className="mt-2 grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
              {additionalImages.map(image => (
                <ImageCard key={image.id} image={image} url={imageUrls[image.id] ?? null} />
              ))}
            </div>
          )}
        </div>
        <p className="mt-3 rounded-md border border-red-200 bg-red-50 p-3 text-xs font-medium text-red-900">
          历史图片 Proof 当前为 {operational.currentPrivateProofState}，reviewReady=false；不得显示为通过。
        </p>
      </Section>

      <Section
        title="07 历史规格与版本"
        description="长期产品模板版本与本张生产订单业务版本独立记录。"
      >
        <FactGrid values={[
          ['长期规格模板', manufacturing?.manufacturingSpecRevision
            ? `V${manufacturing.manufacturingSpecRevision.revisionNumber} · ${manufacturing.manufacturingSpecRevision.status}`
            : '未记录'],
          ['当前订单版本', `${order.version_label} / v${order.version}`],
          ['规格确认时间', manufacturing?.manufacturingSpecRevision
            ? formatDateTime(manufacturing.manufacturingSpecRevision.confirmedAt)
            : '未记录'],
          ['Office 修订记录', `${versionHistory.length} 条`],
        ]} />
        {versionHistory.length > 0 && (
          <div className="mt-3 overflow-x-auto">
            <table className="min-w-full divide-y divide-slate-200 text-left text-xs">
              <thead className="text-slate-500">
                <tr>
                  <th className="py-2 pr-4 font-medium">动作</th>
                  <th className="py-2 pr-4 font-medium">版本</th>
                  <th className="py-2 pr-4 font-medium">原因</th>
                  <th className="py-2 font-medium">时间</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-slate-100">
                {versionHistory.map((revision, index) => (
                  <tr key={revision.created_at + ':' + index}>
                    <td className="py-2 pr-4">{revision.reason_code}</td>
                    <td className="py-2 pr-4">
                      {typeof revision.metadata?.newVersion === 'number'
                        ? `v${revision.metadata.previousVersion ?? '?'} → v${revision.metadata.newVersion}`
                        : `${revision.previous_status || '开始'} → ${revision.next_status}`}
                    </td>
                    <td className="py-2 pr-4">{revision.note || '未填写'}</td>
                    <td className="py-2">{formatDateTime(revision.created_at)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Section>

      <ProductionSchedulingPanel
        orderId={order.id}
        orderVersion={order.version}
        workflowStatus={order.workflow_status}
        baselineId={currentBaseline?.id ?? null}
        writeEnabled={writeEnabled}
        onChanged={() => window.location.reload()}
      />

      <Section
        title="08 车间执行与核验"
        description="人员安排、物料验收、图片 Baseline、双签、Manager 放行与操作历史均按真实回执展示。"
      >
        <div className="grid gap-2 sm:grid-cols-2 xl:grid-cols-4">
          {[
            ['接单 / 退回', `${operational.history.length} 条状态记录`],
            ['物料齐套', settled ? '当前版本已验收' : '尚未完成'],
            ['Office 签认', currentBaseline?.office_confirmed_at ? formatDateTime(currentBaseline.office_confirmed_at) : '待完成'],
            ['Workshop 签认', currentBaseline?.workshop_confirmed_at ? formatDateTime(currentBaseline.workshop_confirmed_at) : '待完成'],
            ['M2 物料核验', settled ? '当前版本已核验' : '尚未完成'],
            ['Manager 放行', startRelease
              ? formatDateTime(startRelease.created_at)
              : '未记录 START_RELEASE 回执'],
            ['CURRENT Baseline', currentBaseline ? '已建立' : '未建立'],
            ['开工状态', '未自动开工 · canStart=false'],
          ].map(([label, value]) => (
            <div key={label} className="rounded-md border border-slate-200 bg-slate-50 p-3">
              <p className="text-[11px] text-slate-500">{label}</p>
              <p className="mt-1 text-xs font-semibold text-slate-900">{value}</p>
            </div>
          ))}
        </div>
        {operational.viewerCanReadAssignment === false ? (
          <p className="mt-4 rounded-md border border-slate-200 bg-slate-50 p-3 text-xs text-slate-700">
            当前账号可查看共享加工订单，但没有读取本订单车间人员分派的权限。
          </p>
        ) : (
          <div className="mt-4 rounded-md border border-slate-200">
            <ProductionAssignmentPanel
              order={order}
              surface="workshop"
              writeEnabled={false}
              onChanged={() => {}}
            />
          </div>
        )}
        <details className="mt-3 rounded-md border border-slate-200 bg-white p-3">
          <summary className="cursor-pointer text-xs font-semibold text-slate-800">
            查看操作历史与确认回执
          </summary>
          <div className="mt-3 space-y-3">
            {operational.history.length === 0 ? (
              <p className="text-xs text-slate-500">暂无状态历史。</p>
            ) : (
              <ol className="space-y-2">
                {operational.history.map((event, index) => (
                  <li key={event.created_at + ':' + index} className="rounded border border-slate-100 bg-slate-50 p-2 text-xs">
                    <p className="font-medium text-slate-900">
                      {event.previous_status
                        ? workflowStatusLabel(event.previous_status)
                        : '开始'} → {workflowStatusLabel(event.next_status)}
                    </p>
                    <p className="mt-1 text-slate-600">
                      {formatDateTime(event.created_at)} · {event.reason_code}
                      {event.actor_role ? ` · ${event.actor_role}` : ''}
                    </p>
                    {event.note && <p className="mt-1 text-slate-700">{event.note}</p>}
                  </li>
                ))}
              </ol>
            )}
            <div className="grid gap-2 sm:grid-cols-2">
              <div className="rounded-md border border-slate-200 p-3 text-xs">
                <p className="font-semibold text-slate-900">确认记录</p>
                <p className="mt-1 text-slate-600">{operational.confirmations?.length ?? 0} 条</p>
              </div>
              <div className="rounded-md border border-slate-200 p-3 text-xs">
                <p className="font-semibold text-slate-900">M2 / Manager 回执</p>
                <p className="mt-1 text-slate-600">
                  M2 与放行内部回执表不向浏览器直读；本页以当前订单状态、Baseline 与双方签认字段为准。
                </p>
              </div>
            </div>
          </div>
        </details>
      </Section>
    </div>
  );
}
