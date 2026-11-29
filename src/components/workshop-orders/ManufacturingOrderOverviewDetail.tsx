'use client';

import Link from 'next/link';
import React, { useEffect, useState } from 'react';
import {
  fetchManufacturingOrderDetail,
  type WosManufacturingOrderDetail,
} from '@/lib/workshop-orders/manufacturing-projects';

function valueText(value: string | number | null): string {
  return value === null || value === '' ? '—' : String(value);
}

function dateTime(value: string | null): string {
  return value ? new Date(value).toLocaleString('zh-CN') : '—';
}

export default function ManufacturingOrderOverviewDetail({
  orderId,
}: {
  readonly orderId: string;
}) {
  const [order, setOrder] = useState<WosManufacturingOrderDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');

  useEffect(() => {
    const controller = new AbortController();
    setLoading(true);
    setError('');
    void fetchManufacturingOrderDetail(orderId, controller.signal)
      .then(result => {
        if (controller.signal.aborted) return;
        if (!result.ok) {
          setError(
            result.code === 'ORDER_NOT_FOUND'
              || result.code === 'FORBIDDEN'
              || result.code === 'UNAUTHENTICATED'
              ? '订单不存在或当前账号无权查看。'
              : '订单详情读取失败，请稍后重试。',
          );
          return;
        }
        setOrder(result.data.order);
      })
      .finally(() => {
        if (!controller.signal.aborted) setLoading(false);
      });
    return () => controller.abort();
  }, [orderId]);

  if (loading) {
    return (
      <p role="status" className="rounded-lg border border-gray-200 bg-white p-8 text-center text-sm text-gray-600">
        正在读取加工订单…
      </p>
    );
  }
  if (error || !order) {
    return (
      <p role="alert" className="rounded-lg border border-red-200 bg-red-50 p-8 text-center text-sm text-red-700">
        {error || '订单详情不可用。'}
      </p>
    );
  }

  return (
    <div className="space-y-4">
      <section className="rounded-lg border border-gray-200 bg-white p-4">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <p className="text-xs font-medium text-blue-800">{order.customerName}</p>
            <h2 className="mt-1 text-xl font-semibold text-gray-950">
              {order.orderNumber}
            </h2>
            <p className="mt-1 text-sm text-gray-600">
              {order.projectName} · {order.productName}
            </p>
          </div>
          <Link
            href="/workshop-orders/production/projects"
            className="inline-flex min-h-10 items-center rounded-lg border border-gray-300 px-3 text-xs font-medium text-gray-700"
          >
            返回加工订单总览
          </Link>
        </div>
        <dl className="mt-4 grid gap-3 text-xs sm:grid-cols-2 xl:grid-cols-4">
          <div className="rounded-md bg-gray-50 p-3">
            <dt className="text-gray-500">当前状态</dt>
            <dd className="mt-1 font-semibold text-gray-900">{order.workflowStatus}</dd>
          </div>
          <div className="rounded-md bg-gray-50 p-3">
            <dt className="text-gray-500">版本</dt>
            <dd className="mt-1 font-semibold text-gray-900">
              {order.versionLabel} / {order.version}
            </dd>
          </div>
          <div className="rounded-md bg-gray-50 p-3">
            <dt className="text-gray-500">批次 / 总量</dt>
            <dd className="mt-1 font-semibold text-gray-900">
              {order.requestedQuantity} / {order.incomingMaterialQuantity ?? '历史未记录'}
            </dd>
          </div>
          <div className="rounded-md bg-gray-50 p-3">
            <dt className="text-gray-500">计划交期</dt>
            <dd className="mt-1 font-semibold text-gray-900">{valueText(order.plannedShipDate)}</dd>
          </div>
          <div className="rounded-md bg-gray-50 p-3">
            <dt className="text-gray-500">下单时间</dt>
            <dd className="mt-1 font-semibold text-gray-900">{dateTime(order.createdAt)}</dd>
          </div>
          <div className="rounded-md bg-gray-50 p-3">
            <dt className="text-gray-500">提交时间</dt>
            <dd className="mt-1 font-semibold text-gray-900">{dateTime(order.submittedAt)}</dd>
          </div>
          <div className="rounded-md bg-gray-50 p-3">
            <dt className="text-gray-500">最近更新</dt>
            <dd className="mt-1 font-semibold text-gray-900">{dateTime(order.updatedAt)}</dd>
          </div>
          <div className="rounded-md bg-gray-50 p-3">
            <dt className="text-gray-500">实际完工时间</dt>
            <dd className="mt-1 font-semibold text-gray-900">尚未记录</dd>
          </div>
        </dl>
      </section>

      <section className="rounded-lg border border-gray-200 bg-white p-4">
        <h3 className="text-sm font-semibold text-gray-950">生产资料 Snapshot</h3>
        <dl className="mt-3 grid gap-3 text-xs sm:grid-cols-2 xl:grid-cols-3">
          {[
            ['产品材质', order.productMaterial],
            ['表面处理', order.surfaceTreatment],
            ['图案范围', order.patternScope],
            ['接缝限距', order.seamTolerance],
            ['位置基准', order.positionReference],
            ['客户验收标准', order.customerAcceptanceStandard],
            ['包装方式', order.packagingMethod],
            ['装箱量', order.cartonQuantity],
            ['标签规则', order.labelMarkingRule],
            ['材料说明', order.materialNotes],
            ['花膜说明', order.filmSpecNotes],
            ['夹具要求', order.fixtureNotes],
          ].map(([label, value]) => (
            <div key={String(label)} className="rounded-md border border-gray-200 p-3">
              <dt className="text-gray-500">{String(label)}</dt>
              <dd className="mt-1 whitespace-pre-wrap font-medium text-gray-900">
                {valueText(value as string | number | null)}
              </dd>
            </div>
          ))}
        </dl>
      </section>

      <section className="rounded-lg border border-gray-200 bg-white p-4">
        <h3 className="text-sm font-semibold text-gray-950">当前流程证据</h3>
        <div className="mt-3 grid gap-3 text-xs sm:grid-cols-2 xl:grid-cols-5">
          <div className="rounded-md bg-gray-50 p-3"><p className="text-gray-500">图片记录</p><p className="mt-1 font-semibold">{order.imageCount}</p></div>
          <div className="rounded-md bg-gray-50 p-3"><p className="text-gray-500">物料记录</p><p className="mt-1 font-semibold">{order.resourceCount}</p></div>
          <div className="rounded-md bg-gray-50 p-3"><p className="text-gray-500">Baseline</p><p className="mt-1 font-semibold">{order.baselineCount}</p></div>
          <div className="rounded-md bg-gray-50 p-3"><p className="text-gray-500">确认记录</p><p className="mt-1 font-semibold">{order.confirmationCount}</p></div>
          <div className="rounded-md bg-gray-50 p-3"><p className="text-gray-500">状态历史</p><p className="mt-1 font-semibold">{order.historyCount}</p></div>
        </div>
        <p className="mt-3 rounded-md border border-amber-200 bg-amber-50 p-3 text-xs text-amber-900">
          本页只读展示现有订单证据；不会复用旧图片 Proof、物料齐套、双方签认或 Manager 放行到新订单。
        </p>
      </section>
    </div>
  );
}
