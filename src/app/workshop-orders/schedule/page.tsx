import type { Metadata } from 'next';
import Link from 'next/link';
import AppLayout from '@/components/layout/AppLayout';
import PageHeader from '@/components/layout/PageHeader';
import ProductionSchedulingWorkspace from '@/components/workshop-orders/ProductionSchedulingWorkspace';
import {
  resolveWosV1AppRuntime,
  resolveWosV1QaAppRuntime,
} from '@/lib/workshop-orders/production-app-contract';

export const metadata: Metadata = {
  title: '正式排产 | 宏达车间',
  description: '安排设备、主生产人员、协助人员和正式加工时间。',
};

export default function WorkshopSchedulePage({
  searchParams,
}: {
  readonly searchParams?: { readonly orderId?: string };
}) {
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
        title="正式排产"
        description="经理受理后，安排整单机台、主生产人员、协助人员和中国时间加工时段。"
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
        <ProductionSchedulingWorkspace
          focusedOrderId={searchParams?.orderId}
          writeEnabled={writesEnabled}
        />
      ) : (
        <section className="rounded-lg border border-amber-200 bg-amber-50 p-4 text-sm text-amber-950">
          当前环境未启用正式排产数据。
        </section>
      )}
    </AppLayout>
  );
}
