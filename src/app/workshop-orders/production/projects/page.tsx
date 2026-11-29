import type { Metadata } from 'next';
import Link from 'next/link';
import AppLayout from '@/components/layout/AppLayout';
import PageHeader from '@/components/layout/PageHeader';
import ManufacturingProjectLibrary from '@/components/workshop-orders/ManufacturingProjectLibrary';

export const metadata: Metadata = {
  title: '生产加工项目库 | 宏达车间',
  description: '按客户查看生产加工项目、产品款式、生产规格与历史生产订单。',
};

export default function ManufacturingProjectsPage() {
  return (
    <AppLayout>
      <PageHeader
        title="生产加工项目库"
        description="统一查看客户加工项目、产品款式、生产规格版本与历史订单。"
        actions={
          <Link
            href="/workshop-orders"
            className="inline-flex min-h-11 items-center rounded-lg border border-gray-300 bg-white px-3 py-2 text-xs font-medium text-gray-700 hover:bg-gray-50"
          >
            返回车间总览
          </Link>
        }
      />
      <ManufacturingProjectLibrary />
    </AppLayout>
  );
}
