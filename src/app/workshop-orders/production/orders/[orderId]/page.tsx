import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import AppLayout from '@/components/layout/AppLayout';
import PageHeader from '@/components/layout/PageHeader';
import ProductionOrderDetailView from '@/components/workshop-orders/ProductionOrderDetailView';
import {
  resolveWosV1AppRuntime,
  resolveWosV1QaAppRuntime,
} from '@/lib/workshop-orders/production-app-contract';

export const metadata: Metadata = {
  title: '加工订单详情 | 宏达车间',
  description: '只读查看 WOS 加工订单的完整生产、物料、图片、版本与执行回执。',
};

const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export default function ManufacturingOrderOverviewDetailPage({
  params,
  searchParams,
}: {
  params: { readonly orderId: string };
  searchParams?: { readonly from?: string };
}) {
  if (!uuidPattern.test(params.orderId)) notFound();
  const from = searchParams?.from === 'inbox' ? 'inbox' : 'projects';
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
  const writeEnabled = productionRuntime.readsEnabled
    ? productionRuntime.writesEnabled
    : qaRuntime.writesEnabled;

  return (
    <AppLayout>
      <PageHeader
        title="加工订单详情"
        description="完整查看办公室下达要求、物料计划、图片、版本历史与车间执行回执。"
      />
      <ProductionOrderDetailView
        orderId={params.orderId}
        from={from}
        writeEnabled={writeEnabled}
      />
    </AppLayout>
  );
}
