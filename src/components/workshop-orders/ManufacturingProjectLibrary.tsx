'use client';

import Link from 'next/link';
import React, { useEffect, useState } from 'react';
import {
  fetchManufacturingProjects,
  sanitizeManufacturingSearchQuery,
  type WosManufacturingProject,
  type WosManufacturingProjectList,
} from '@/lib/workshop-orders/manufacturing-projects';
import { useCurrentUserRole } from '@/components/layout/RoleProvider';

const PAGE_SIZE = 20;

function statusLabel(status: WosManufacturingProject['status']): string {
  if (status === 'CONFIRMED') return '已确认';
  if (status === 'ARCHIVED') return '已归档';
  return '草稿';
}

function statusClassName(status: WosManufacturingProject['status']): string {
  if (status === 'CONFIRMED') {
    return 'border-emerald-200 bg-emerald-50 text-emerald-800';
  }
  if (status === 'ARCHIVED') {
    return 'border-gray-300 bg-gray-100 text-gray-600';
  }
  return 'border-amber-200 bg-amber-50 text-amber-800';
}

export default function ManufacturingProjectLibrary() {
  const role = useCurrentUserRole();
  const canWrite = Boolean(
    role && ['admin', 'manager', 'sales'].includes(role),
  );
  const [query, setQuery] = useState('');
  const [status, setStatus] = useState('');
  const [offset, setOffset] = useState(0);
  const [result, setResult] = useState<WosManufacturingProjectList | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');

  useEffect(() => {
    const controller = new AbortController();
    const timer = window.setTimeout(() => {
      setLoading(true);
      setError('');
      void fetchManufacturingProjects({
        query: sanitizeManufacturingSearchQuery(query),
        status: status || undefined,
        limit: PAGE_SIZE,
        offset,
        signal: controller.signal,
      }).then(next => {
        if (controller.signal.aborted) return;
        if (!next.ok) {
          setResult(null);
          setError(
            next.code === 'UNAUTHENTICATED'
              ? '登录已失效，请重新登录。'
              : next.code === 'FORBIDDEN'
                ? '当前账号无权读取生产加工项目。'
                : '生产加工项目读取失败，请稍后重试。',
          );
          return;
        }
        setResult(next.data);
      }).finally(() => {
        if (!controller.signal.aborted) setLoading(false);
      });
    }, query ? 250 : 0);
    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [offset, query, status]);

  return (
    <div className="space-y-4">
      <section className="rounded-lg border border-gray-200 bg-white p-4">
        <div className="grid gap-3 md:grid-cols-[minmax(0,1fr)_180px_auto]">
          <label className="text-xs font-medium text-gray-700">
            搜索项目、编码或产品款式
            <input
              type="search"
              value={query}
              onChange={event => {
                setQuery(event.target.value);
                setOffset(0);
              }}
              placeholder="例如：牙刷 TB315、海绵宝宝"
              className="mt-1 min-h-11 w-full rounded-lg border border-gray-300 px-3 text-sm text-gray-900 outline-none focus:border-blue-500 focus:ring-1 focus:ring-blue-500"
            />
          </label>
          <label className="text-xs font-medium text-gray-700">
            项目状态
            <select
              value={status}
              onChange={event => {
                setStatus(event.target.value);
                setOffset(0);
              }}
              className="mt-1 min-h-11 w-full rounded-lg border border-gray-300 bg-white px-3 text-sm text-gray-900"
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
              客户来自 CPC 客户池；加工项目、产品款式和生产规格独立维护。
            </p>
          </div>
          <p className="text-xs text-gray-500">
            {result ? `共 ${result.total} 个项目` : '正在读取'}
          </p>
        </div>

        {loading && (
          <p role="status" className="px-4 py-10 text-center text-sm text-gray-600">
            正在读取生产加工项目…
          </p>
        )}
        {!loading && error && (
          <p role="alert" className="px-4 py-10 text-center text-sm text-red-700">
            {error}
          </p>
        )}
        {!loading && !error && result?.projects.length === 0 && (
          <div className="px-4 py-10 text-center text-sm text-gray-600">
            <p>没有匹配的生产加工项目。</p>
            <Link
              href="/workshop-orders/production/new"
              className="mt-2 inline-block font-medium text-blue-700 hover:underline"
            >
              从生产下单页新建第一个加工项目
            </Link>
          </div>
        )}
        {!loading && !error && result && result.projects.length > 0 && (
          <div className="divide-y divide-gray-100">
            {result.projects.map(project => (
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
                    <span className="block text-gray-500">历史订单</span>
                    <span className="font-medium text-gray-900">{project.orderCount}</span>
                  </p>
                  <p>
                    <span className="block text-gray-500">最近生产</span>
                    <span className="font-medium text-gray-900">
                      {project.lastOrderAt
                        ? new Date(project.lastOrderAt).toLocaleDateString('zh-CN')
                        : '暂无'}
                    </span>
                  </p>
                  <p>
                    <span className="block text-gray-500">负责人</span>
                    <span className="font-medium text-gray-900">
                      {project.ownerProfile?.fullName ?? '当前账号'}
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

        {result && result.total > PAGE_SIZE && (
          <div className="flex items-center justify-between border-t border-gray-200 px-4 py-3">
            <button
              type="button"
              disabled={offset === 0 || loading}
              onClick={() => setOffset(Math.max(0, offset - PAGE_SIZE))}
              className="min-h-10 rounded-md border border-gray-300 px-3 text-xs disabled:opacity-40"
            >
              上一页
            </button>
            <p className="text-xs text-gray-500">
              {offset + 1}–{Math.min(offset + PAGE_SIZE, result.total)} / {result.total}
            </p>
            <button
              type="button"
              disabled={offset + PAGE_SIZE >= result.total || loading}
              onClick={() => setOffset(offset + PAGE_SIZE)}
              className="min-h-10 rounded-md border border-gray-300 px-3 text-xs disabled:opacity-40"
            >
              下一页
            </button>
          </div>
        )}
      </section>
    </div>
  );
}
