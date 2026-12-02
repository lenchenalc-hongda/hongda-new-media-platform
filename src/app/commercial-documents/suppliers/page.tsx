import { redirect, notFound } from 'next/navigation';
import AppLayout from '@/components/layout/AppLayout';
import SupplierManagementWorkbench from '@/components/commercial-documents/SupplierManagementWorkbench';
import { getCurrentUserReadOnly } from '@/lib/auth/current-user';
import { canRoleAccessPage } from '@/lib/auth/roles';
import { supplierManagementEnabled } from '@/lib/commercial-supplier-orders/availability';
import { createClient } from '@/lib/supabase/server';

export const dynamic = 'force-dynamic';

export default async function SupplierManagementPage() {
  if (!supplierManagementEnabled()) notFound();
  const user = await getCurrentUserReadOnly();
  if (!user) redirect('/login?redirect=%2Fcommercial-documents%2Fsuppliers');
  if (!canRoleAccessPage(user.role, 'commercial_documents')) {
    redirect('/workspace-home');
  }
  if (!['admin', 'manager'].includes(user.role)) {
    redirect('/workspace-home?error=supplier_management_access_denied');
  }
  const db = await createClient();
  if (!db) redirect('/login?error=auth_config_missing');
  const profile = await db.from('profiles')
    .select('id,org_id,role,is_active')
    .eq('user_id', user.id)
    .maybeSingle();
  if (profile.error
    || !profile.data?.is_active
    || profile.data.role !== user.role) {
    redirect('/workspace-home?error=supplier_management_access_denied');
  }
  return (
    <AppLayout>
      <SupplierManagementWorkbench
        userName={user.name}
        userRole={profile.data.role}
        profileId={profile.data.id}
        orgId={profile.data.org_id}
      />
    </AppLayout>
  );
}
