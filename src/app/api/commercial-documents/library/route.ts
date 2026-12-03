import { NextRequest, NextResponse } from 'next/server';
import {
  draftContext,
  privateHeaders,
} from '@/lib/commercial-documents/cloud-drafts';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

type LibraryType = 'quotation' | 'delivery' | 'supplier' | 'statement';
type LibraryTab = 'drafts' | 'issued';

type LibraryRow = {
  type: LibraryType;
  kind: string;
  recordId: string;
  documentNo: string;
  title: string;
  subtitle: string;
  ownerProfileId: string;
  version: number;
  updatedAt: string;
  status: string;
  amountThousandths?: number;
  currency?: string;
};

const reply = (body: Record<string, unknown>, status = 200) =>
  NextResponse.json(body, { status, headers: privateHeaders });

function safeType(value: string | null): LibraryType {
  return ['quotation','delivery','supplier','statement'].includes(value ?? '')
    ? value as LibraryType
    : 'quotation';
}

function safeTab(value: string | null): LibraryTab {
  return value === 'issued' ? 'issued' : 'drafts';
}

function matches(row: LibraryRow, query: string) {
  if (!query) return true;
  const text = [
    row.documentNo,
    row.title,
    row.subtitle,
    row.kind,
    row.status,
  ].join(' ').toLocaleLowerCase();
  return text.includes(query.toLocaleLowerCase());
}

async function quotationRows(
  ctx: NonNullable<Awaited<ReturnType<typeof draftContext>>>,
  tab: LibraryTab,
): Promise<LibraryRow[]> {
  if (tab === 'drafts') {
    let query = ctx.db.from('commercial_quotation_drafts')
      .select('id,owner_profile_id,document_no,draft_json,revision,updated_at')
      .eq('org_id', ctx.profile.org_id)
      .eq('status', 'active')
      .order('updated_at', { ascending: false })
      .limit(200);
    if (!['admin','manager'].includes(ctx.profile.role)) {
      query = query.eq('owner_profile_id', ctx.profile.id);
    }
    const result = await query;
    if (result.error) throw result.error;
    return (result.data ?? []).map(row => {
      const snapshot = (row.draft_json ?? {}) as Record<string, unknown>;
      return {
        type: 'quotation',
        kind: String(snapshot.kind ?? 'quotation'),
        recordId: row.id,
        documentNo: row.document_no,
        title: String(snapshot.buyerName ?? ''),
        subtitle: String(snapshot.projectName ?? ''),
        ownerProfileId: row.owner_profile_id,
        version: row.revision,
        updatedAt: row.updated_at,
        status: 'DRAFT',
      };
    });
  }

  let quoteQuery = ctx.db.from('commercial_confirmed_quotes')
    .select('id,owner_profile_id,document_no,latest_version,status,created_at')
    .eq('org_id', ctx.profile.org_id)
    .eq('status', 'ISSUED')
    .order('created_at', { ascending: false })
    .limit(200);
  if (!['admin','manager'].includes(ctx.profile.role)) {
    quoteQuery = quoteQuery.eq('owner_profile_id', ctx.profile.id);
  }
  const quotes = await quoteQuery;
  if (quotes.error) throw quotes.error;
  if (!quotes.data?.length) return [];
  const ids = quotes.data.map(row => row.id);
  const versions = await ctx.db.from('commercial_confirmed_quote_versions')
    .select('quote_id,version,snapshot,amount_thousandths,currency,confirmed_at')
    .eq('org_id', ctx.profile.org_id)
    .in('quote_id', ids)
    .order('confirmed_at', { ascending: false })
    .limit(1000);
  if (versions.error) throw versions.error;
  const latest = new Map<string, Record<string, unknown>>();
  for (const version of versions.data ?? []) {
    const quote = quotes.data.find(row => row.id === version.quote_id);
    if (quote && quote.latest_version === version.version) {
      latest.set(version.quote_id, version);
    }
  }
  return quotes.data.flatMap(quote => {
    const version = latest.get(quote.id);
    if (!version) return [];
    const snapshot = (version.snapshot ?? {}) as Record<string, unknown>;
    return [{
      type: 'quotation' as const,
      kind: String(snapshot.kind ?? 'quotation'),
      recordId: quote.id,
      documentNo: quote.document_no,
      title: String(snapshot.buyerName ?? ''),
      subtitle: String(snapshot.projectName ?? ''),
      ownerProfileId: quote.owner_profile_id,
      version: quote.latest_version,
      updatedAt: String(version.confirmed_at ?? quote.created_at),
      status: quote.status,
      amountThousandths: Number(version.amount_thousandths ?? 0),
      currency: String(version.currency ?? 'CNY'),
    }];
  });
}

async function deliveryRows(
  ctx: NonNullable<Awaited<ReturnType<typeof draftContext>>>,
  tab: LibraryTab,
): Promise<LibraryRow[]> {
  if (tab === 'drafts') {
    let query = ctx.db.from('commercial_delivery_drafts')
      .select('id,owner_profile_id,draft_json,customer_name_snapshot,project_name_snapshot,revision,updated_at')
      .eq('org_id', ctx.profile.org_id)
      .eq('status', 'active')
      .order('updated_at', { ascending: false })
      .limit(150);
    if (!['admin','manager'].includes(ctx.profile.role)) {
      query = query.eq('owner_profile_id', ctx.profile.id);
    }
    const result = await query;
    if (result.error) throw result.error;
    return (result.data ?? []).map(row => {
      const snapshot = (row.draft_json ?? {}) as Record<string, unknown>;
      return {
        type: 'delivery',
        kind: 'delivery_note',
        recordId: row.id,
        documentNo: String(snapshot.documentNo ?? ''),
        title: row.customer_name_snapshot,
        subtitle: row.project_name_snapshot,
        ownerProfileId: row.owner_profile_id,
        version: row.revision,
        updatedAt: row.updated_at,
        status: 'DRAFT',
      };
    });
  }
  let query = ctx.db.from('commercial_delivery_notes')
    .select('id,owner_profile_id,document_no,latest_version,status,customer_name_snapshot,project_name_snapshot,updated_at')
    .eq('org_id', ctx.profile.org_id)
    .eq('status', 'ISSUED')
    .order('updated_at', { ascending: false })
    .limit(150);
  if (!['admin','manager'].includes(ctx.profile.role)) {
    query = query.eq('owner_profile_id', ctx.profile.id);
  }
  const result = await query;
  if (result.error) throw result.error;
  return (result.data ?? []).map(row => ({
    type: 'delivery',
    kind: 'delivery_note',
    recordId: row.id,
    documentNo: row.document_no,
    title: row.customer_name_snapshot,
    subtitle: row.project_name_snapshot,
    ownerProfileId: row.owner_profile_id,
    version: row.latest_version,
    updatedAt: row.updated_at,
    status: row.status,
  }));
}

async function supplierRows(
  ctx: NonNullable<Awaited<ReturnType<typeof draftContext>>>,
  tab: LibraryTab,
): Promise<LibraryRow[]> {
  if (tab === 'drafts') {
    let query = ctx.db.from('commercial_supplier_order_drafts')
      .select('id,owner_profile_id,supplier_name,revision,updated_at,source_order_id')
      .eq('org_id', ctx.profile.org_id)
      .eq('status', 'active')
      .order('updated_at', { ascending: false })
      .limit(150);
    if (!['admin','manager'].includes(ctx.profile.role)) {
      query = query.eq('owner_profile_id', ctx.profile.id);
    }
    const result = await query;
    if (result.error) throw result.error;
    return (result.data ?? []).map(row => ({
      type: 'supplier',
      kind: 'supplier_production_order',
      recordId: row.id,
      documentNo: '',
      title: row.supplier_name,
      subtitle: row.source_order_id ? '由已开具单据退回' : '新建草稿',
      ownerProfileId: row.owner_profile_id,
      version: row.revision,
      updatedAt: row.updated_at,
      status: 'DRAFT',
    }));
  }
  let query = ctx.db.from('commercial_supplier_orders')
    .select('id,owner_profile_id,order_no,latest_version,status,created_at')
    .eq('org_id', ctx.profile.org_id)
    .eq('status', 'ISSUED')
    .order('created_at', { ascending: false })
    .limit(150);
  if (!['admin','manager'].includes(ctx.profile.role)) {
    query = query.eq('owner_profile_id', ctx.profile.id);
  }
  const result = await query;
  if (result.error) throw result.error;
  if (!result.data?.length) return [];
  const versions = await ctx.db.from('commercial_supplier_order_versions')
    .select('order_id,version,supplier_name')
    .eq('org_id', ctx.profile.org_id)
    .in('order_id', result.data.map(row => row.id));
  if (versions.error) throw versions.error;
  const latest = new Map(
    (versions.data ?? []).map(row => [row.order_id + ':' + row.version, row]),
  );
  return result.data.map(row => {
    const version = latest.get(row.id + ':' + row.latest_version);
    return {
      type: 'supplier',
      kind: 'supplier_production_order',
      recordId: row.id,
      documentNo: row.order_no,
      title: version?.supplier_name || '外协布产单',
      subtitle: '',
      ownerProfileId: row.owner_profile_id,
      version: row.latest_version,
      updatedAt: row.created_at,
      status: row.status,
    };
  });
}

async function statementRows(
  ctx: NonNullable<Awaited<ReturnType<typeof draftContext>>>,
  tab: LibraryTab,
): Promise<LibraryRow[]> {
  if (tab === 'drafts') {
    let query = ctx.db.from('commercial_statement_drafts')
      .select('id,owner_profile_id,document_no,customer_name,statement_month,revision,updated_at')
      .eq('org_id', ctx.profile.org_id)
      .eq('status', 'active')
      .order('updated_at', { ascending: false })
      .limit(150);
    if (!['admin','manager'].includes(ctx.profile.role)) {
      query = query.eq('owner_profile_id', ctx.profile.id);
    }
    const result = await query;
    if (result.error) throw result.error;
    return (result.data ?? []).map(row => ({
      type: 'statement',
      kind: 'monthly_statement',
      recordId: row.id,
      documentNo: row.document_no,
      title: row.customer_name,
      subtitle: row.statement_month,
      ownerProfileId: row.owner_profile_id,
      version: row.revision,
      updatedAt: row.updated_at,
      status: 'DRAFT',
    }));
  }
  let query = ctx.db.from('commercial_statements')
    .select('id,owner_profile_id,document_no,latest_version,status,created_at,updated_at')
    .eq('org_id', ctx.profile.org_id)
    .eq('status', 'ISSUED')
    .order('created_at', { ascending: false })
    .limit(150);
  if (!['admin','manager'].includes(ctx.profile.role)) {
    query = query.eq('owner_profile_id', ctx.profile.id);
  }
  const result = await query;
  if (result.error) throw result.error;
  if (!result.data?.length) return [];
  const versions = await ctx.db.from('commercial_statement_versions')
    .select('statement_id,version,customer_name,statement_month')
    .eq('org_id', ctx.profile.org_id)
    .in('statement_id', result.data.map(row => row.id));
  if (versions.error) throw versions.error;
  const latest = new Map(
    (versions.data ?? []).map(row => [row.statement_id + ':' + row.version, row]),
  );
  return result.data.map(row => {
    const version = latest.get(row.id + ':' + row.latest_version);
    return {
      type: 'statement',
      kind: 'monthly_statement',
      recordId: row.id,
      documentNo: row.document_no,
      title: version?.customer_name || '月度对账单',
      subtitle: version?.statement_month || '',
      ownerProfileId: row.owner_profile_id,
      version: row.latest_version,
      updatedAt: row.updated_at ?? row.created_at,
      status: row.status,
    };
  });
}

export async function GET(request: NextRequest) {
  const ctx = await draftContext();
  if (!ctx) return reply({ ok: false, message: '请重新登录' }, 403);
  const type = safeType(request.nextUrl.searchParams.get('type'));
  const tab = safeTab(request.nextUrl.searchParams.get('tab'));
  const query = (request.nextUrl.searchParams.get('q') ?? '').trim().slice(0, 100);
  const subtype = (request.nextUrl.searchParams.get('subtype') ?? '').trim();
  try {
    const rows = type === 'quotation'
      ? await quotationRows(ctx, tab)
      : type === 'delivery'
        ? await deliveryRows(ctx, tab)
        : type === 'supplier'
          ? await supplierRows(ctx, tab)
          : await statementRows(ctx, tab);
    const filtered = rows.filter(row =>
      matches(row, query)
      && (!subtype || row.kind === subtype));
    return reply({ ok: true, rows: filtered, type, tab });
  } catch {
    return reply({ ok: false, message: '单据列表读取失败' }, 503);
  }
}
