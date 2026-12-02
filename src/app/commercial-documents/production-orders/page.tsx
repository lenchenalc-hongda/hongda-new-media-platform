import { redirect, notFound } from 'next/navigation';
import { supplierOrdersEnabled } from '@/lib/commercial-supplier-orders/availability';
import AppLayout from '@/components/layout/AppLayout';
import SupplierProductionOrderWorkbench from '@/components/commercial-documents/SupplierProductionOrderWorkbench';
import { getCurrentUserReadOnly } from '@/lib/auth/current-user';
import { canRoleAccessPage } from '@/lib/auth/roles';
import { createClient } from '@/lib/supabase/server';

export const dynamic = 'force-dynamic';
export default async function SupplierProductionOrderPage() {
  if (!supplierOrdersEnabled()) notFound();
  const user = await getCurrentUserReadOnly();
  if (!user) redirect('/login');
  if (!canRoleAccessPage(user.role, 'commercial_documents')) redirect('/workspace-home');
  const db = await createClient();
  if (!db) redirect('/login?error=auth_config_missing');
  const profile = await db.from('profiles')
    .select('id,org_id,role,is_active')
    .eq('user_id', user.id)
    .maybeSingle();
  if (profile.error
    || !profile.data?.is_active
    || profile.data.role !== user.role
    || !['admin','manager','operator','sales'].includes(profile.data.role)) {
    redirect('/workspace-home?error=supplier_order_access_denied');
  }
  return (
    <AppLayout>
      <SupplierProductionOrderWorkbench
        userName={user.name}
        userRole={profile.data.role}
        profileId={profile.data.id}
        orgId={profile.data.org_id}
      />
    </AppLayout>
  );
}
