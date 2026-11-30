import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import AppLayout from '@/components/layout/AppLayout';
import PageHeader from '@/components/layout/PageHeader';
import ProductionOrderDetailView from '@/components/workshop-orders/ProductionOrderDetailView';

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
  return (
    <AppLayout>
      <PageHeader
        title="加工订单详情"
        description="完整查看办公室下达要求、物料计划、图片、版本历史与车间执行回执。"
      />
      <ProductionOrderDetailView orderId={params.orderId} from={from} />
    </AppLayout>
  );
}
