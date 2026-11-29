import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import AppLayout from '@/components/layout/AppLayout';
import PageHeader from '@/components/layout/PageHeader';
import ManufacturingOrderOverviewDetail from '@/components/workshop-orders/ManufacturingOrderOverviewDetail';

export const metadata: Metadata = {
  title: '加工订单详情 | 宏达车间',
  description: '只读查看 WOS 加工订单、生产资料 Snapshot、时间与流程证据。',
};

const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export default function ManufacturingOrderOverviewDetailPage({
  params,
}: {
  params: { readonly orderId: string };
}) {
  if (!uuidPattern.test(params.orderId)) notFound();
  return (
    <AppLayout>
      <PageHeader
        title="加工订单详情"
        description="订单创建、提交、状态与生产资料 Snapshot 的只读视图。"
      />
      <ManufacturingOrderOverviewDetail orderId={params.orderId} />
    </AppLayout>
  );
}
