import type { Metadata } from 'next';
import Link from 'next/link';
import AppLayout from '@/components/layout/AppLayout';
import PageHeader from '@/components/layout/PageHeader';
import { WorkshopRosterManager } from '@/components/workshop-orders/ProductionAssignmentPanel';
import { getCurrentUserReadOnly } from '@/lib/auth/current-user';
import {
  resolveWosV1AppRuntime,
  resolveWosV1QaAppRuntime,
} from '@/lib/workshop-orders/production-app-contract';

export const metadata: Metadata = {
  title: '车间人员管理 | 宏达车间',
  description: '维护车间人员名单、岗位和在职状态。',
};

export default async function WorkshopWorkersPage() {
  const viewer = await getCurrentUserReadOnly();
  const productionRuntime = resolveWosV1AppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    appEnabled: process.env.WOS_V1_APP_ENABLED,
    writesEnabled: process.env.WOS_V1_APP_WRITES_ENABLED,
  });
  const qaRuntime = resolveWosV1QaAppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    qaEnabled: process.env.WOS_V1_QA_APP_ENABLED,
    qaWritesEnabled: process.env.WOS_V1_QA_APP_WRITES_ENABLED,
  });
  const readsEnabled = productionRuntime.readsEnabled || qaRuntime.readsEnabled;
  const runtimeWritesEnabled = productionRuntime.readsEnabled
    ? productionRuntime.writesEnabled
    : qaRuntime.writesEnabled;
  const roleCanManage = Boolean(
    viewer && ['admin', 'manager', 'operator'].includes(viewer.role),
  );

  return (
    <AppLayout>
      <PageHeader
        title="车间人员管理"
        description="维护车间人员名单、岗位和在职状态。"
        actions={
          <Link
            href="/workshop-orders"
            className="inline-flex min-h-11 items-center rounded-lg border border-gray-300 bg-white px-3 py-2 text-xs font-medium text-gray-700 hover:bg-gray-50"
          >
            返回车间总览
          </Link>
        }
      />
      {readsEnabled ? (
        <WorkshopRosterManager
          writeEnabled={runtimeWritesEnabled && roleCanManage}
        />
      ) : (
        <section className="rounded-lg border border-amber-200 bg-amber-50 p-4 text-sm text-amber-950">
          当前环境未启用正式车间人员数据。
        </section>
      )}
    </AppLayout>
  );
}
