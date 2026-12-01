import { redirect } from 'next/navigation';
import AppLayout from '@/components/layout/AppLayout';
import DeliveryNoteWorkbench from '@/components/commercial-delivery-notes/DeliveryNoteWorkbench';
import { getCurrentUserReadOnly } from '@/lib/auth/current-user';
import { canRoleAccessPage } from '@/lib/auth/roles';
import { createClient } from '@/lib/supabase/server';

export const dynamic = 'force-dynamic';

export default async function DeliveryNotesPage() {
  const user = await getCurrentUserReadOnly();
  if (!user) redirect('/login?redirect=%2Fcommercial-documents%2Fdelivery-notes');
  if (!canRoleAccessPage(user.role, 'commercial_documents')) {
    redirect('/workspace-home');
  }
  const db = await createClient();
  if (!db) redirect('/login?error=auth_config_missing');
  const profile = await db.from('profiles')
    .select('id,org_id,role,is_active')
    .eq('user_id', user.id)
    .maybeSingle();
  if (profile.error
    || !profile.data?.is_active
    || !['admin', 'manager', 'sales'].includes(profile.data.role)) {
    redirect('/workspace-home?error=delivery_note_access_denied');
  }
  return (
    <AppLayout>
      <DeliveryNoteWorkbench
        userName={user.name}
        userRole={profile.data.role}
        profileId={profile.data.id}
        orgId={profile.data.org_id}
      />
    </AppLayout>
  );
}
