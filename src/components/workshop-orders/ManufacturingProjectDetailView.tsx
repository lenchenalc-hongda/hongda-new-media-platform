'use client';

import Link from 'next/link';
import React, { useEffect, useState } from 'react';
import {
  fetchManufacturingProject,
  wosManufacturingStatusLabel,
  type WosManufacturingProjectDetail,
} from '@/lib/workshop-orders/manufacturing-projects';
import { useCurrentUserRole } from '@/components/layout/RoleProvider';

function dateTime(value: string | null): string {
  return value ? new Date(value).toLocaleString('zh-CN') : '—';
}

export default function ManufacturingProjectDetailView({
  projectId,
}: {
  readonly projectId: string;
}) {
  const role = useCurrentUserRole();
  const canWrite = Boolean(
    role && ['admin', 'manager', 'sales'].includes(role),
  );
  const [detail, setDetail] = useState<WosManufacturingProjectDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');

  useEffect(() => {
    const controller = new AbortController();
    setLoading(true);
    setError('');
    void fetchManufacturingProject(projectId, controller.signal)
      .then(result => {
        if (controller.signal.aborted) return;
        if (!result.ok) {
          setError(
            result.code === 'FORBIDDEN' || result.code === 'PROJECT_NOT_FOUND'
              ? '项目不存在或当前账号无权查看。'
              : '项目档案读取失败，请稍后重试。',
          );
          return;
        }
        setDetail(result.data);
      })
      .finally(() => {
        if (!controller.signal.aborted) setLoading(false);
      });
    return () => controller.abort();
  }, [projectId]);

  if (loading) {
    return (
      <p role="status" className="rounded-lg border border-gray-200 bg-white p-8 text-center text-sm text-gray-600">
        正在读取项目档案…
      </p>
    );
  }
  if (error || !detail) {
    return (
      <p role="alert" className="rounded-lg border border-red-200 bg-red-50 p-8 text-center text-sm text-red-700">
        {error || '项目档案不可用。'}
      </p>
    );
  }

  const project = detail.project;
  const confirmedSpecs = detail.specRevisions.filter(spec => spec.status === 'CONFIRMED');

  return (
    <div className="space-y-4">
      <section className="rounded-lg border border-gray-200 bg-white p-4">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <p className="text-xs font-medium text-blue-800">{project.customerName}</p>
            <h2 className="mt-1 text-xl font-semibold text-gray-950">{project.projectName}</h2>
            <p className="mt-1 text-sm text-gray-600">
              {project.projectCode ?? '无项目编码'}
              {project.processingType ? ` · ${project.processingType}` : ''}
              {' · '}
              {wosManufacturingStatusLabel(project.status)}
            </p>
          </div>
          <Link
            href="/workshop-orders/production/projects"
            className="inline-flex min-h-10 items-center rounded-lg border border-gray-300 px-3 text-xs font-medium text-gray-700"
          >
            返回项目库
          </Link>
        </div>
        <div className="mt-4 grid gap-3 text-xs sm:grid-cols-2 xl:grid-cols-5">
          <div className="rounded-md bg-gray-50 p-3">
            <p className="text-gray-500">项目负责人</p>
            <p className="mt-1 font-semibold text-gray-900">{project.ownerProfile?.fullName ?? project.ownerProfileId}</p>
          </div>
          <div className="rounded-md bg-gray-50 p-3">
            <p className="text-gray-500">产品款式</p>
            <p className="mt-1 font-semibold text-gray-900">{project.variantCount}</p>
          </div>
          <div className="rounded-md bg-gray-50 p-3">
            <p className="text-gray-500">历史订单</p>
            <p className="mt-1 font-semibold text-gray-900">{project.orderCount}</p>
          </div>
          <div className="rounded-md bg-gray-50 p-3">
            <p className="text-gray-500">首次下单</p>
            <p className="mt-1 font-semibold text-gray-900">{dateTime(project.firstOrderAt)}</p>
          </div>
          <div className="rounded-md bg-gray-50 p-3">
            <p className="text-gray-500">最近订单</p>
            <p className="mt-1 font-semibold text-gray-900">
              {dateTime(project.lastOrderAt)}
              {project.lastOrderStatus ? ` · ${project.lastOrderStatus}` : ''}
            </p>
          </div>
        </div>
        {project.description && (
          <p className="mt-4 whitespace-pre-wrap text-sm leading-6 text-gray-700">{project.description}</p>
        )}
      </section>

      <section className="rounded-lg border border-gray-200 bg-white p-4">
        <h3 className="text-sm font-semibold text-gray-950">产品款式与规格</h3>
        <div className="mt-3 grid gap-3 lg:grid-cols-2">
          {detail.variants.map(variant => (
            <article key={variant.id} className="rounded-lg border border-gray-200 p-3">
              <div className="flex flex-wrap items-start justify-between gap-2">
                <div>
                  <h4 className="text-sm font-semibold text-gray-950">{variant.productName}</h4>
                  <p className="mt-1 text-xs text-gray-500">
                    {variant.skuCode ?? '无 SKU'} · {wosManufacturingStatusLabel(variant.status)}
                    {' '}· 历史订单 {variant.orderCount}
                  </p>
                </div>
                {canWrite && variant.currentSpec && project.status === 'CONFIRMED'
                  && variant.status === 'CONFIRMED' && (
                  <Link
                    href={`/workshop-orders/production/new?manufacturingProjectId=${project.id}&variantId=${variant.id}`}
                    className="inline-flex min-h-10 items-center rounded-md bg-blue-800 px-3 text-xs font-medium text-white"
                  >
                    用此款式重新下单
                  </Link>
                )}
              </div>
              {variant.currentSpec ? (
                <dl className="mt-3 grid gap-2 text-xs sm:grid-cols-2">
                  <div><dt className="text-gray-500">当前规格</dt><dd className="font-medium">V{variant.currentSpec.revisionNumber}</dd></div>
                  <div><dt className="text-gray-500">产品材质</dt><dd className="font-medium">{variant.currentSpec.productMaterial}</dd></div>
                  <div><dt className="text-gray-500">表面处理</dt><dd className="font-medium">{variant.currentSpec.surfaceTreatment ?? '—'}</dd></div>
                  <div><dt className="text-gray-500">包装方式</dt><dd className="font-medium">{variant.currentSpec.packagingMethod ?? '—'}</dd></div>
                  <div><dt className="text-gray-500">每箱数量</dt><dd className="font-medium">{variant.currentSpec.cartonQuantity ?? '—'}</dd></div>
                  <div><dt className="text-gray-500">确认时间</dt><dd className="font-medium">{dateTime(variant.currentSpec.confirmedAt)}</dd></div>
                </dl>
              ) : (
                <p className="mt-3 rounded-md bg-amber-50 p-2 text-xs text-amber-900">
                  尚无已确认生产规格，不能用于正式下单。
                </p>
              )}
            </article>
          ))}
        </div>
      </section>

      <section className="rounded-lg border border-gray-200 bg-white p-4">
        <div className="flex items-center justify-between gap-2">
          <h3 className="text-sm font-semibold text-gray-950">历史生产订单</h3>
          <p className="text-xs text-gray-500">最近 {detail.recentOrders.length} 张</p>
        </div>
        {detail.recentOrders.length === 0 ? (
          <p className="mt-3 rounded-md bg-gray-50 p-3 text-sm text-gray-600">暂无关联订单。</p>
        ) : (
          <>
          <div className="mt-3 hidden overflow-x-auto md:block">
            <table className="min-w-full text-left text-xs">
              <thead className="border-b border-gray-200 text-gray-500">
                <tr>
                  <th className="px-2 py-2">订单号</th>
                  <th className="px-2 py-2">产品</th>
                  <th className="px-2 py-2">状态</th>
                  <th className="px-2 py-2">版本</th>
                  <th className="px-2 py-2">数量</th>
                  <th className="px-2 py-2">下单 / 提交</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-gray-100">
                {detail.recentOrders.map(order => (
                  <tr key={order.id}>
                    <td className="px-2 py-2 font-medium text-gray-900">{order.orderNumber}</td>
                    <td className="px-2 py-2">{order.productName}</td>
                    <td className="px-2 py-2">{order.workflowStatus}</td>
                    <td className="px-2 py-2">{order.versionLabel} / {order.version}</td>
                    <td className="px-2 py-2">
                      {order.requestedQuantity} / {order.incomingMaterialQuantity ?? '历史未记录'}
                    </td>
                    <td className="px-2 py-2">
                      {dateTime(order.createdAt)}
                      <span className="block text-gray-500">{dateTime(order.submittedAt)}</span>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="mt-3 space-y-2 md:hidden">
            {detail.recentOrders.map(order => (
              <article key={order.id} className="rounded-md border border-gray-200 p-3 text-xs">
                <div className="flex items-start justify-between gap-2">
                  <p className="min-w-0 break-all font-semibold text-gray-950">
                    {order.orderNumber}
                  </p>
                  <span className="shrink-0 rounded-full border border-gray-200 bg-gray-50 px-2 py-0.5 text-[11px] text-gray-600">
                    {order.workflowStatus}
                  </span>
                </div>
                <p className="mt-2 font-medium text-gray-800">{order.productName}</p>
                <dl className="mt-2 grid grid-cols-2 gap-2 text-gray-600">
                  <div>
                    <dt className="text-gray-500">版本</dt>
                    <dd className="font-medium">{order.versionLabel} / {order.version}</dd>
                  </div>
                  <div>
                    <dt className="text-gray-500">批次 / 总量</dt>
                    <dd className="font-medium">
                      {order.requestedQuantity} / {order.incomingMaterialQuantity ?? '历史未记录'}
                    </dd>
                  </div>
                  <div className="col-span-2">
                    <dt className="text-gray-500">下单 / 提交</dt>
                    <dd className="font-medium">
                      {dateTime(order.createdAt)} / {dateTime(order.submittedAt)}
                    </dd>
                  </div>
                </dl>
              </article>
            ))}
          </div>
          </>
        )}
      </section>

      <section className="rounded-lg border border-gray-200 bg-white p-4">
        <h3 className="text-sm font-semibold text-gray-950">规格版本与变更记录</h3>
        <div className="mt-3 grid gap-3 lg:grid-cols-2">
          <div>
            <h4 className="text-xs font-semibold text-gray-700">规格版本（{detail.specRevisions.length}）</h4>
            <div className="mt-2 space-y-2">
              {detail.specRevisions.map(spec => (
                <div key={spec.id} className="rounded-md border border-gray-200 p-2 text-xs">
                  <div className="flex items-center justify-between gap-2">
                    <span className="font-semibold">
                      V{spec.revisionNumber} · {wosManufacturingStatusLabel(spec.status)}
                    </span>
                    <span className="text-gray-500">{dateTime(spec.createdAt)}</span>
                  </div>
                  <p className="mt-1 text-gray-700">{spec.changeReason}</p>
                  <p className="mt-1 text-gray-500">{spec.productMaterial} · {spec.packagingMethod ?? '包装未填写'}</p>
                </div>
              ))}
              {confirmedSpecs.length === 0 && (
                <p className="text-xs text-amber-800">暂无已确认规格。</p>
              )}
            </div>
          </div>
          <div>
            <h4 className="text-xs font-semibold text-gray-700">最近变更（{detail.events.length}）</h4>
            <div className="mt-2 space-y-2">
              {detail.events.map((event, index) => (
                <div key={String(event.id ?? index)} className="rounded-md border border-gray-200 p-2 text-xs">
                  <div className="flex items-center justify-between gap-2">
                    <span className="font-semibold">{String(event.entityType ?? '')} · {String(event.action ?? '')}</span>
                    <span className="text-gray-500">{dateTime(typeof event.createdAt === 'string' ? event.createdAt : null)}</span>
                  </div>
                  <p className="mt-1 text-gray-700">
                    {typeof event.changeReason === 'string' && event.changeReason
                      ? event.changeReason
                      : '未填写变更原因'}
                  </p>
                </div>
              ))}
            </div>
          </div>
        </div>
      </section>
    </div>
  );
}
