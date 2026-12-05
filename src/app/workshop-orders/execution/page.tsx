import type { Metadata } from 'next';
import Link from 'next/link';
import AppLayout from '@/components/layout/AppLayout';
import PageHeader from '@/components/layout/PageHeader';
import BatchProductionWorkspace from '@/components/workshop-orders/BatchProductionWorkspace';
import {
  resolveWosV1AppRuntime,
  resolveWosV1QaAppRuntime,
} from '@/lib/workshop-orders/production-app-contract';

export const metadata: Metadata = {
  title: '分批生产执行 | 宏达车间',
  description: '按生产任务管理交付、物料、排程、放行、报数、出货和结案。',
};

export default function WorkshopExecutionPage() {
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
    qaUatM2Enabled: process.env.WOS_V1_QA_UAT_M2_ENABLED,
    qaUatM2WritesEnabled: process.env.WOS_V1_QA_UAT_M2_WRITES_ENABLED,
    qaUatAuthorizationId: process.env.WOS_V1_QA_UAT_AUTHORIZATION_ID,
  });
  const readsEnabled = productionRuntime.readsEnabled || qaRuntime.readsEnabled;
  const writesEnabled = productionRuntime.readsEnabled
    ? productionRuntime.writesEnabled
    : qaRuntime.writesEnabled;

  return (
    <AppLayout>
      <PageHeader
        title="分批生产执行"
        description="父订单、交付批次、生产任务、任务物料、排程、放行、报数、分批出货与结案。"
        actions={(
          <Link
            href="/workshop-orders"
            className="inline-flex min-h-11 items-center rounded-lg border border-gray-300 bg-white px-3 py-2 text-xs font-medium text-gray-700 hover:bg-gray-50"
          >
            返回车间总览
          </Link>
        )}
      />

      {readsEnabled ? (
        <BatchProductionWorkspace writeEnabled={writesEnabled} />
      ) : (
        <section className="rounded-lg border border-amber-200 bg-amber-50 p-4 text-sm text-amber-950">
          当前环境未启用分批生产执行数据。
        </section>
      )}
    </AppLayout>
  );
}
