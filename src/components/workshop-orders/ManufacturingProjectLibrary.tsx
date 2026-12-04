'use client';

import Link from 'next/link';
import React, { useEffect, useState } from 'react';
import { useCurrentUserRole } from '@/components/layout/RoleProvider';
import {
  fetchManufacturingOrders,
  fetchManufacturingProjects,
  sanitizeManufacturingSearchQuery,
  type WosManufacturingOrderList,
  type WosManufacturingProject,
  type WosManufacturingProjectList,
} from '@/lib/workshop-orders/manufacturing-projects';
import { workflowStatusLabel } from '@/lib/workshop-orders/production-order-presentation';
import ProductionStageProgress from './ProductionStageProgress';

const PAGE_SIZE = 20;
type LibraryTab = 'PROJECTS' | 'ORDERS';

function statusLabel(status: string): string {
  if (status === 'CONFIRMED') return '已确认';
  if (status === 'ARCHIVED') return '已归档';
  if (status === 'DRAFT') return '草稿';
  if (status === 'SUBMITTED') return '待车间接单';
  if (status === 'WORKSHOP_REVIEW') return '车间复核';
  if (status === 'NEEDS_INFORMATION') return '需补充资料';
  if (status === 'WAITING_MATERIAL') return '等待物料';
  if (status === 'READINESS_CHECK') return '齐套检查';
  return workflowStatusLabel(status);
}

function statusClassName(status: string): string {
  if ([
    'CONFIRMED',
    'READY_TO_START',
    'PRODUCTION_COMPLETED',
    'READY_FOR_SHIPMENT',
    'CLOSED',
  ].includes(status)) {
    return 'border-emerald-200 bg-emerald-50 text-emerald-800';
  }
  if ([
    'DRAFT',
    'NEEDS_INFORMATION',
    'WAITING_MATERIAL',
    'READINESS_CHECK',
    'PAUSED',
    'CANCELLED',
  ].includes(status)) {
    return 'border-amber-200 bg-amber-50 text-amber-800';
  }
  if (status === 'BLOCKED') {
    return 'border-red-200 bg-red-50 text-red-800';
  }
  if (status === 'ARCHIVED') {
    return 'border-gray-300 bg-gray-100 text-gray-600';
  }
  return 'border-blue-200 bg-blue-50 text-blue-800';
}

function dateOnly(value: string | null): string {
  return value ? new Date(value).toLocaleDateString('zh-CN') : '—';
}

function dateTime(value: string | null): string {
  return value ? new Date(value).toLocaleString('zh-CN') : '—';
}

export default function ManufacturingProjectLibrary() {
  const role = useCurrentUserRole();
  const canWrite = Boolean(
    role && ['admin', 'manager', 'sales'].includes(role),
  );
  const [tab, setTab] = useState<LibraryTab>('PROJECTS');

  const [projectQuery, setProjectQuery] = useState('');
  const [projectStatus, setProjectStatus] = useState('');
  const [projectOffset, setProjectOffset] = useState(0);
  const [projects, setProjects] = useState<WosManufacturingProjectList | null>(
    null,
  );
  const [projectsLoading, setProjectsLoading] = useState(true);
  const [projectsError, setProjectsError] = useState('');

  const [orderQuery, setOrderQuery] = useState('');
  const [orderStatus, setOrderStatus] = useState('');
  const [dateFrom, setDateFrom] = useState('');
  const [dateTo, setDateTo] = useState('');
  const [ownerQuery, setOwnerQuery] = useState('');
  const [orderOffset, setOrderOffset] = useState(0);
  const [orders, setOrders] = useState<WosManufacturingOrderList | null>(null);
  const [ordersLoading, setOrdersLoading] = useState(false);
  const [ordersError, setOrdersError] = useState('');

  useEffect(() => {
    if (tab !== 'PROJECTS') return;
    const controller = new AbortController();
    const timer = window.setTimeout(() => {
      setProjectsLoading(true);
      setProjectsError('');
      void fetchManufacturingProjects({
        query: sanitizeManufacturingSearchQuery(projectQuery),
        status: projectStatus || undefined,
        limit: PAGE_SIZE,
        offset: projectOffset,
        signal: controller.signal,
      }).then(result => {
        if (controller.signal.aborted) return;
        if (!result.ok) {
          setProjects(null);
          setProjectsError(
            result.code === 'FORBIDDEN' || result.code === 'UNAUTHENTICATED'
              ? '登录已失效或当前账号无权读取加工项目。'
              : '加工项目读取失败，请稍后重试。',
          );
          return;
        }
        setProjects(result.data);
      }).finally(() => {
        if (!controller.signal.aborted) setProjectsLoading(false);
      });
    }, projectQuery ? 250 : 0);
    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [projectOffset, projectQuery, projectStatus, tab]);

  useEffect(() => {
    if (tab !== 'ORDERS') return;
    const controller = new AbortController();
    const timer = window.setTimeout(() => {
      setOrdersLoading(true);
      setOrdersError('');
      void fetchManufacturingOrders({
        query: sanitizeManufacturingSearchQuery(orderQuery),
        status: orderStatus || undefined,
        dateFrom: dateFrom || undefined,
        dateTo: dateTo || undefined,
        ownerQuery: sanitizeManufacturingSearchQuery(ownerQuery),
        limit: PAGE_SIZE,
        offset: orderOffset,
        signal: controller.signal,
      }).then(result => {
        if (controller.signal.aborted) return;
        if (!result.ok) {
          setOrders(null);
          setOrdersError(
            result.code === 'FORBIDDEN' || result.code === 'UNAUTHENTICATED'
              ? '登录已失效或当前账号无权读取加工订单。'
              : '加工订单读取失败，请稍后重试。',
          );
          return;
        }
        setOrders(result.data);
      }).finally(() => {
        if (!controller.signal.aborted) setOrdersLoading(false);
      });
    }, orderQuery || ownerQuery ? 250 : 0);
    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [dateFrom, dateTo, orderOffset, orderQuery, orderStatus, ownerQuery, tab]);

  return (
    <div className="space-y-4">
      <section className="rounded-lg border border-gray-200 bg-white p-2">
        <div className="flex flex-wrap gap-1">
          <button
            type="button"
            aria-pressed={tab === 'PROJECTS'}
            onClick={() => setTab('PROJECTS')}
            className={
              'min-h-11 rounded-md px-4 text-sm font-medium '
              + (tab === 'PROJECTS'
                ? 'bg-gray-900 text-white'
                : 'text-gray-600 hover:bg-gray-100')
            }
          >
            加工项目总览
          </button>
          <button
            type="button"
            aria-pressed={tab === 'ORDERS'}
            onClick={() => setTab('ORDERS')}
            className={
              'min-h-11 rounded-md px-4 text-sm font-medium '
              + (tab === 'ORDERS'
                ? 'bg-gray-900 text-white'
                : 'text-gray-600 hover:bg-gray-100')
            }
          >
            加工订单总览
          </button>
        </div>
      </section>

      {tab === 'PROJECTS' && (
        <>
          <section className="rounded-lg border border-gray-200 bg-white p-4">
            <div className="grid gap-3 md:grid-cols-[minmax(0,1fr)_180px_auto]">
              <label className="text-xs font-medium text-gray-700">
                搜索客户、项目、编码或产品款式
                <input
                  type="search"
                  value={projectQuery}
                  onChange={event => {
                    setProjectQuery(event.target.value);
                    setProjectOffset(0);
                  }}
                  placeholder="例如：Riverside、牙刷 TB315、海绵宝宝"
                  className="mt-1 min-h-11 w-full rounded-lg border border-gray-300 px-3 text-sm"
                />
              </label>
              <label className="text-xs font-medium text-gray-700">
                项目状态
                <select
                  value={projectStatus}
                  onChange={event => {
                    setProjectStatus(event.target.value);
                    setProjectOffset(0);
                  }}
                  className="mt-1 min-h-11 w-full rounded-lg border border-gray-300 bg-white px-3 text-sm"
                >
                  <option value="">全部状态</option>
                  <option value="CONFIRMED">已确认</option>
                  <option value="DRAFT">草稿</option>
                  <option value="ARCHIVED">已归档</option>
                </select>
              </label>
              {canWrite ? (
                <Link
                  href="/workshop-orders/production/new"
                  className="mt-5 inline-flex min-h-11 items-center justify-center rounded-lg bg-blue-800 px-4 text-xs font-semibold text-white hover:bg-blue-900"
                >
                  新建加工项目并下单
                </Link>
              ) : (
                <div className="mt-5 hidden min-h-11 items-center justify-center rounded-lg border border-gray-200 bg-gray-50 px-4 text-xs text-gray-500 md:flex">
                  当前账号只读
                </div>
              )}
            </div>
          </section>

          <section className="overflow-hidden rounded-lg border border-gray-200 bg-white">
            <div className="flex flex-wrap items-center justify-between gap-2 border-b border-gray-200 px-4 py-3">
              <div>
                <h2 className="text-sm font-semibold text-gray-950">生产加工项目档案</h2>
                <p className="mt-1 text-xs text-gray-500">
                  客户来自唯一 CPC 客户池；加工项目、产品款式和生产规格在 WOS 共享。
                </p>
              </div>
              <p className="text-xs text-gray-500">
                {projects ? `共 ${projects.total} 个项目` : '正在读取'}
              </p>
            </div>

            {projectsLoading && (
              <p role="status" className="px-4 py-10 text-center text-sm text-gray-600">
                正在读取生产加工项目…
              </p>
            )}
            {!projectsLoading && projectsError && (
              <p role="alert" className="px-4 py-10 text-center text-sm text-red-700">
                {projectsError}
              </p>
            )}
            {!projectsLoading && !projectsError && projects?.projects.length === 0 && (
              <div className="px-4 py-10 text-center text-sm text-gray-600">
                <p>没有匹配的生产加工项目。</p>
                {canWrite && (
                  <Link
                    href="/workshop-orders/production/new"
                    className="mt-2 inline-block font-medium text-blue-700 hover:underline"
                  >
                    从生产下单页新建第一个加工项目
                  </Link>
                )}
              </div>
            )}
            {!projectsLoading && !projectsError && projects
              && projects.projects.length > 0 && (
              <div className="divide-y divide-gray-100">
                {projects.projects.map(project => (
                  <article
                    key={project.id}
                    className="grid gap-3 px-4 py-4 md:grid-cols-[minmax(0,1.5fr)_minmax(0,1fr)_auto] md:items-center"
                  >
                    <div className="min-w-0">
                      <div className="flex flex-wrap items-center gap-2">
                        <Link
                          href={`/workshop-orders/production/projects/${project.id}`}
                          className="truncate text-sm font-semibold text-gray-950 hover:text-blue-800"
                        >
                          {project.projectName}
                        </Link>
                        <span className={`rounded-full border px-2 py-0.5 text-[11px] font-medium ${statusClassName(project.status)}`}>
                          {statusLabel(project.status)}
                        </span>
                      </div>
                      <p className="mt-1 text-xs text-gray-600">
                        {project.customerName}
                        {project.projectCode ? ` · ${project.projectCode}` : ''}
                        {project.processingType ? ` · ${project.processingType}` : ''}
                      </p>
                    </div>
                    <div className="grid grid-cols-2 gap-3 text-xs text-gray-600 sm:grid-cols-4 md:grid-cols-2">
                      <p>
                        <span className="block text-gray-500">产品款式</span>
                        <span className="font-medium text-gray-900">{project.variantCount}</span>
                      </p>
                      <p>
                        <span className="block text-gray-500">加工订单</span>
                        <span className="font-medium text-gray-900">{project.orderCount}</span>
                      </p>
                      <p>
                        <span className="block text-gray-500">首次下单</span>
                        <span className="font-medium text-gray-900">{dateOnly(project.firstOrderAt)}</span>
                      </p>
                      <p>
                        <span className="block text-gray-500">最近订单</span>
                        <span className="font-medium text-gray-900">
                          {dateOnly(project.lastOrderAt)}
                          {project.lastOrderStatus
                            ? ` · ${statusLabel(project.lastOrderStatus)}`
                            : ''}
                        </span>
                      </p>
                    </div>
                    <Link
                      href={`/workshop-orders/production/projects/${project.id}`}
                      className="inline-flex min-h-10 items-center justify-center rounded-lg border border-gray-300 bg-white px-3 text-xs font-medium text-gray-800 hover:bg-gray-50"
                    >
                      查看档案
                    </Link>
                  </article>
                ))}
              </div>
            )}

            {projects && projects.total > PAGE_SIZE && (
              <div className="flex items-center justify-between border-t border-gray-200 px-4 py-3">
                <button
                  type="button"
                  disabled={projectOffset === 0 || projectsLoading}
                  onClick={() => setProjectOffset(Math.max(0, projectOffset - PAGE_SIZE))}
                  className="min-h-10 rounded-md border border-gray-300 px-3 text-xs disabled:opacity-40"
                >
                  上一页
                </button>
                <p className="text-xs text-gray-500">
                  {projectOffset + 1}–{Math.min(projectOffset + PAGE_SIZE, projects.total)} / {projects.total}
                </p>
                <button
                  type="button"
                  disabled={projectOffset + PAGE_SIZE >= projects.total || projectsLoading}
                  onClick={() => setProjectOffset(projectOffset + PAGE_SIZE)}
                  className="min-h-10 rounded-md border border-gray-300 px-3 text-xs disabled:opacity-40"
                >
                  下一页
                </button>
              </div>
            )}
          </section>
        </>
      )}

      {tab === 'ORDERS' && (
        <>
          <section className="rounded-lg border border-gray-200 bg-white p-4">
            <div className="grid gap-3 md:grid-cols-2 xl:grid-cols-6">
              <label className="text-xs font-medium text-gray-700 xl:col-span-2">
                搜索客户、项目、产品或订单号
                <input
                  type="search"
                  value={orderQuery}
                  onChange={event => {
                    setOrderQuery(event.target.value);
                    setOrderOffset(0);
                  }}
                  placeholder="例如：Riverside、牙刷 TB315、海绵宝宝"
                  className="mt-1 min-h-11 w-full rounded-lg border border-gray-300 px-3 text-sm"
                />
              </label>
              <label className="text-xs font-medium text-gray-700">
                订单状态
                <select
                  value={orderStatus}
                  onChange={event => {
                    setOrderStatus(event.target.value);
                    setOrderOffset(0);
                  }}
                  className="mt-1 min-h-11 w-full rounded-lg border border-gray-300 bg-white px-3 text-sm"
                >
                  <option value="">全部状态</option>
                  <option value="DRAFT">草稿</option>
                  <option value="SUBMITTED">待车间接单</option>
                  <option value="WORKSHOP_REVIEW">车间复核</option>
                  <option value="NEEDS_INFORMATION">需补充资料</option>
                  <option value="WAITING_MATERIAL">等待物料</option>
                  <option value="READINESS_CHECK">齐套检查</option>
                  <option value="READY_TO_SCHEDULE">待排产</option>
                  <option value="SCHEDULED">已排产</option>
                  <option value="READY_TO_START">已放行未开工</option>
                  <option value="IN_PRODUCTION">生产中</option>
                  <option value="PAUSED">生产暂停</option>
                  <option value="BLOCKED">已阻断</option>
                  <option value="PRODUCTION_COMPLETED">生产已完成</option>
                  <option value="READY_FOR_SHIPMENT">待出货</option>
                  <option value="CLOSED">已完成</option>
                  <option value="CANCELLED">已取消</option>
                </select>
              </label>
              <label className="text-xs font-medium text-gray-700">
                下单日期从
                <input
                  type="date"
                  value={dateFrom}
                  onChange={event => {
                    setDateFrom(event.target.value);
                    setOrderOffset(0);
                  }}
                  className="mt-1 min-h-11 w-full rounded-lg border border-gray-300 px-3 text-sm"
                />
              </label>
              <label className="text-xs font-medium text-gray-700">
                下单日期至
                <input
                  type="date"
                  value={dateTo}
                  onChange={event => {
                    setDateTo(event.target.value);
                    setOrderOffset(0);
                  }}
                  className="mt-1 min-h-11 w-full rounded-lg border border-gray-300 px-3 text-sm"
                />
              </label>
              <label className="text-xs font-medium text-gray-700">
                业务员
                <input
                  type="search"
                  value={ownerQuery}
                  onChange={event => {
                    setOwnerQuery(event.target.value);
                    setOrderOffset(0);
                  }}
                  placeholder="姓名"
                  className="mt-1 min-h-11 w-full rounded-lg border border-gray-300 px-3 text-sm"
                />
              </label>
            </div>
          </section>

          <section className="overflow-hidden rounded-lg border border-gray-200 bg-white">
            <div className="flex flex-wrap items-center justify-between gap-2 border-b border-gray-200 px-4 py-3">
              <div>
                <h2 className="text-sm font-semibold text-gray-950">加工订单总览</h2>
                <p className="mt-1 text-xs text-gray-500">
                  订单时间为创建时间；提交时间单独展示。未记录实际完工日期时不伪造生产完成时间。
                </p>
              </div>
              <p className="text-xs text-gray-500">
                {orders ? `共 ${orders.total} 张订单` : '正在读取'}
              </p>
            </div>

            {ordersLoading && (
              <p role="status" className="px-4 py-10 text-center text-sm text-gray-600">
                正在读取加工订单…
              </p>
            )}
            {!ordersLoading && ordersError && (
              <p role="alert" className="px-4 py-10 text-center text-sm text-red-700">
                {ordersError}
              </p>
            )}
            {!ordersLoading && !ordersError && orders?.orders.length === 0 && (
              <p className="px-4 py-10 text-center text-sm text-gray-600">
                没有匹配的加工订单。旧试点订单不会自动归入新加工项目。
              </p>
            )}
            {!ordersLoading && !ordersError && orders && orders.orders.length > 0 && (
              <>
                <div className="hidden overflow-x-auto md:block">
                  <table className="min-w-full text-left text-xs">
                    <thead className="border-b border-gray-200 bg-gray-50 text-gray-500">
                      <tr>
                        <th className="px-3 py-3">订单 / 客户</th>
                        <th className="px-3 py-3">加工项目 / 产品</th>
                        <th className="px-3 py-3">数量</th>
                        <th className="px-3 py-3">交期</th>
                        <th className="px-3 py-3">状态</th>
                        <th className="px-3 py-3">流程进度</th>
                        <th className="px-3 py-3">下单 / 提交</th>
                        <th className="px-3 py-3">业务员</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-gray-100">
                      {orders.orders.map(order => (
                        <tr key={order.id}>
                          <td className="px-3 py-3">
                            <Link
                              href={`/workshop-orders/production/orders/${order.id}`}
                              className="font-semibold text-blue-800 hover:underline"
                            >
                              {order.orderNumber}
                            </Link>
                            <p className="mt-1 text-gray-500">{order.customerName}</p>
                          </td>
                          <td className="px-3 py-3">
                            <p className="font-medium text-gray-900">{order.projectName}</p>
                            <p className="mt-1 text-gray-500">{order.productName}</p>
                          </td>
                          <td className="px-3 py-3">
                            {order.requestedQuantity} / {order.incomingMaterialQuantity ?? '历史未记录'}
                          </td>
                          <td className="px-3 py-3">{order.plannedShipDate ?? '—'}</td>
                          <td className="px-3 py-3">
                            <span className={`inline-flex rounded-full border px-2 py-0.5 ${statusClassName(order.workflowStatus)}`}>
                              {statusLabel(order.workflowStatus)}
                            </span>
                          </td>
                          <td className="min-w-[22rem] px-3 py-3">
                            <ProductionStageProgress
                              workflowStatus={order.workflowStatus}
                              originStatus={order.statusOrigin}
                              compact
                            />
                          </td>
                          <td className="px-3 py-3">
                            <p>{dateTime(order.createdAt)}</p>
                            <p className="mt-1 text-gray-500">{dateTime(order.submittedAt)}</p>
                          </td>
                          <td className="px-3 py-3">{order.salesOwnerProfile?.fullName ?? '—'}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
                <div className="space-y-3 p-3 md:hidden">
                  {orders.orders.map(order => (
                    <article key={order.id} className="rounded-lg border border-gray-200 p-3 text-xs">
                      <div className="flex items-start justify-between gap-2">
                        <Link
                          href={`/workshop-orders/production/orders/${order.id}`}
                          className="min-w-0 break-all font-semibold text-blue-800"
                        >
                          {order.orderNumber}
                        </Link>
                        <span className={`shrink-0 rounded-full border px-2 py-0.5 ${statusClassName(order.workflowStatus)}`}>
                          {statusLabel(order.workflowStatus)}
                        </span>
                      </div>
                      <p className="mt-2 text-gray-900">{order.customerName}</p>
                      <p className="mt-1 font-medium text-gray-800">{order.projectName} · {order.productName}</p>
                      <ProductionStageProgress
                        workflowStatus={order.workflowStatus}
                        originStatus={order.statusOrigin}
                        compact
                      />
                      <dl className="mt-2 grid grid-cols-2 gap-2 text-gray-600">
                        <div>
                          <dt className="text-gray-500">订单 / 来料</dt>
                          <dd>
                            {order.requestedQuantity} / {order.incomingMaterialQuantity ?? '历史未记录'}
                          </dd>
                        </div>
                        <div><dt className="text-gray-500">计划交期</dt><dd>{order.plannedShipDate ?? '—'}</dd></div>
                        <div className="col-span-2"><dt className="text-gray-500">下单 / 提交</dt><dd>{dateTime(order.createdAt)} / {dateTime(order.submittedAt)}</dd></div>
                        <div className="col-span-2"><dt className="text-gray-500">业务员</dt><dd>{order.salesOwnerProfile?.fullName ?? '—'}</dd></div>
                      </dl>
                    </article>
                  ))}
                </div>
              </>
            )}

            {orders && orders.total > PAGE_SIZE && (
              <div className="flex items-center justify-between border-t border-gray-200 px-4 py-3">
                <button
                  type="button"
                  disabled={orderOffset === 0 || ordersLoading}
                  onClick={() => setOrderOffset(Math.max(0, orderOffset - PAGE_SIZE))}
                  className="min-h-10 rounded-md border border-gray-300 px-3 text-xs disabled:opacity-40"
                >
                  上一页
                </button>
                <p className="text-xs text-gray-500">
                  {orderOffset + 1}–{Math.min(orderOffset + PAGE_SIZE, orders.total)} / {orders.total}
                </p>
                <button
                  type="button"
                  disabled={orderOffset + PAGE_SIZE >= orders.total || ordersLoading}
                  onClick={() => setOrderOffset(orderOffset + PAGE_SIZE)}
                  className="min-h-10 rounded-md border border-gray-300 px-3 text-xs disabled:opacity-40"
                >
                  下一页
                </button>
              </div>
            )}
          </section>
        </>
      )}
    </div>
  );
}
