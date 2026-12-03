import { redirect } from 'next/navigation';
import AppLayout from '@/components/layout/AppLayout';
import CommercialDocumentLibrary from '@/components/commercial-documents/CommercialDocumentLibrary';
import { getCurrentUserReadOnly } from '@/lib/auth/current-user';
import { canRoleAccessPage } from '@/lib/auth/roles';

export const dynamic = 'force-dynamic';

export default async function CommercialDocumentLibraryPage({
  searchParams,
}: {
  searchParams?: { type?: string };
}) {
  const user = await getCurrentUserReadOnly();
  if (!user) redirect('/login?redirect=%2Fcommercial-documents%2Flibrary');
  if (!canRoleAccessPage(user.role, 'commercial_documents')) {
    redirect('/workspace-home');
  }
  const type = ['quotation','delivery','supplier','statement'].includes(
    searchParams?.type ?? '',
  )
    ? searchParams!.type as 'quotation' | 'delivery' | 'supplier' | 'statement'
    : 'quotation';
  return (
    <AppLayout>
      <CommercialDocumentLibrary initialType={type} />
    </AppLayout>
  );
}
