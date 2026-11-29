import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import AppLayout from '@/components/layout/AppLayout';
import PageHeader from '@/components/layout/PageHeader';
import ManufacturingProjectDetailView from '@/components/workshop-orders/ManufacturingProjectDetailView';

export const metadata: Metadata = {
  title: '生产加工项目详情 | 宏达车间',
  description: '查看加工项目、产品款式、规格历史、关联订单与变更记录。',
};

const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export default function ManufacturingProjectDetailPage({
  params,
}: {
  params: { readonly projectId: string };
}) {
  if (!uuidPattern.test(params.projectId)) notFound();
  return (
    <AppLayout>
      <PageHeader
        title="生产加工项目详情"
        description="项目资料、产品款式、规格版本和生产历史集中展示。"
      />
      <ManufacturingProjectDetailView projectId={params.projectId} />
    </AppLayout>
  );
}
