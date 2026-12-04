import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  isStatementSnapshot,
  statementCents,
  statementClosingCents,
  validateStatementForIssue,
} from '../../src/lib/commercial-statements/validation';

const migration = readFileSync(new URL(
  '../../supabase/migrations/20261203140000_commercial_document_unified_v2.sql',
  import.meta.url,
), 'utf8');
const amountMigration = readFileSync(new URL(
  '../../supabase/migrations/20261204100000_commercial_statement_amount_validation.sql',
  import.meta.url,
), 'utf8');
const decimalCentsMigration = readFileSync(new URL(
  '../../supabase/migrations/20261204110000_commercial_statement_decimal_cents_fix.sql',
  import.meta.url,
), 'utf8');
const library = readFileSync(new URL(
  '../../src/components/commercial-documents/CommercialDocumentLibrary.tsx',
  import.meta.url,
), 'utf8');
const quote = readFileSync(new URL(
  '../../src/components/commercial-documents/DocumentWorkbench.tsx',
  import.meta.url,
), 'utf8');
const delivery = readFileSync(new URL(
  '../../src/components/commercial-delivery-notes/DeliveryNoteWorkbench.tsx',
  import.meta.url,
), 'utf8');
const supplier = readFileSync(new URL(
  '../../src/components/commercial-documents/SupplierProductionOrderWorkbench.tsx',
  import.meta.url,
), 'utf8');
const statement = readFileSync(new URL(
  '../../src/components/commercial-documents/MonthlyStatementWorkbench.tsx',
  import.meta.url,
), 'utf8');
const statementApi = readFileSync(new URL(
  '../../src/app/api/commercial-documents/statements/route.ts',
  import.meta.url,
), 'utf8');
const preview = readFileSync(new URL(
  '../../src/components/commercial-documents/DocumentPreview.tsx',
  import.meta.url,
), 'utf8');

const sample = {
  customer: 'QA Customer',
  contact: 'QA Contact',
  month: '2026-12',
  documentNo: 'DZ-QA-001',
  issueDate: '2026-12-03',
  opening: '0',
  notes: '',
  entries: [{
    id: 'line-1',
    date: '2026-12-03',
    reference: 'DN-1',
    description: 'QA item',
    quantity: '2',
    unit: '件',
    price: '10.50',
    receipt: '5',
    remark: '',
  }],
};
assert(isStatementSnapshot(sample));
assert.deepEqual(validateStatementForIssue(sample), []);
assert.equal(statementClosingCents(sample), 1600);
for (const [input, expected] of [
  ['10', 1000],
  ['10.5', 1050],
  ['10.50', 1050],
  ['10.05', 1005],
  ['0.5', 50],
  ['0.05', 5],
  ['0.1', 10],
  ['1.9', 190],
  ['2.99', 299],
  ['-1.5', -150],
  ['-0.5', -50],
  ['0', 0],
] as const) {
  assert.equal(statementCents(input), expected, `statementCents(${input})`);
}
assert.equal(statementClosingCents({ ...sample, opening: '-100', entries: [{
  ...sample.entries[0],
  receipt: '0',
}] }), -7900, 'Negative closing balances must remain valid');
assert.deepEqual(validateStatementForIssue({ ...sample, opening: '-100' }), []);

assert(library.includes('LibraryType'));
assert(migration.includes('commercial_quotation_drafts'));
assert(migration.includes('commercial_supplier_order_drafts'));
assert(migration.includes('commercial_statement_drafts'));
assert(library.includes('退回草稿箱'));
assert(library.includes('删除'));
assert(library.includes('草稿箱') && library.includes('已开具'));
assert(library.includes('draftDetailHref') && library.includes("readonly=1"),
  'Every unified draft row must expose a distinct read-only detail link');
assert(library.indexOf("'查看详情'") > 0 && library.includes('修改'),
  'Draft rows must keep separate modify and detail actions');

assert(quote.includes('自动保存到云端草稿'));
assert(quote.includes('confirmQuote(false)'));
assert(!quote.includes('确认并保存报价</button>'),
  'The quote top bar must only expose the two primary operations');
assert(delivery.includes('自动') || delivery.includes('saveDraft();'),
  'Delivery notes must debounce-save drafts');
assert(delivery.includes('草稿箱 / 已开具'));
assert(supplier.includes('saveDraft();'), 'Supplier orders must debounce-save drafts');
assert(supplier.includes('草稿箱 / 已开具'));
assert(statement.includes('/api/commercial-documents/statements/drafts'));
assert(statement.includes('commercial_statement_issue') || statement.includes('/statements'));
assert(statement.includes('草稿 / 已开具'));

assert(preview.includes('@page { size: A4; margin: 12mm 10mm; }'));
assert(preview.includes('html, body { margin: 0 !important; padding: 0 !important;'),
  'Print reset must remove browser body margin');
assert(migration.includes('commercial_quote_return_to_draft'));
assert(migration.includes('commercial_supplier_order_return_to_draft'));
assert(migration.includes('commercial_statement_return_to_draft'));
assert(migration.includes('commercial_quote_soft_delete'));
assert(migration.includes('commercial_supplier_order_soft_delete'));
assert(migration.includes('commercial_statement_soft_delete'));
assert(migration.includes('payment_snapshot') === false,
  'Unified migration must not rewrite archived payment snapshots');
assert(migration.includes("kind','machine_contract") === false
  || migration.includes("'machine_contract'"));
assert(migration.includes('sourceConfirmedQuoteId'));
assert(migration.includes('sourceOrderId'));
assert(migration.includes('last_request_id')
  && migration.includes('commercial_quotation_drafts_request_idx'),
  'Quotation draft creation must be idempotent by organisation request key');
assert(migration.includes('QUOTE_NOT_RETURNED')
  && migration.includes('STATEMENT_NOT_RETURNED'),
  'Issued quotation and statement revisions must require return-to-draft');
assert(migration.includes('commercial_supplier_order_issue')
  && migration.includes('DRAFT_UNAVAILABLE'),
  'Supplier issue must bind the returned draft and archive atomically');
assert(migration.includes('source_insert_guard')
  && migration.includes('DRAFT_SOURCE_IMMUTABLE'),
  'Authenticated users must not forge or mutate returned-draft source links');
assert(quote.includes('draftSaveRequest')
  && quote.includes('requestId'),
  'Quote autosave must reuse an idempotency request key');
assert(quote.includes('setReadOnlyConfirmed(true);'));
assert(quote.includes('已开具历史版本') && quote.includes('openConfirmedVersion')
  && quote.includes('confirmedVersions'),
  'Quotation detail must expose all issued versions');
assert(delivery.includes("params.get('readonly') === '1'")
  && delivery.includes('detailOnly'),
  'Delivery draft details must be read-only');
assert(supplier.includes("params.get('readonly') === '1'")
  && supplier.includes('detailOnly'),
  'Supplier-order draft details must be read-only');
assert(statement.includes('source_statement_id')
  && statement.includes('setReadOnly(true);'));
assert(statement.includes('已开具对账单历史版本')
  && statement.includes('openStatementVersion'),
  'Statement detail must expose all issued versions');
assert(!supplier.includes('一键保存并打印 / PDF'),
  'Supplier order primary print action must not be duplicated in the form footer');
assert(amountMigration.includes('commercial_statement_computed_total')
  && amountMigration.includes('STATEMENT_TOTAL_MISMATCH')
  && amountMigration.includes('commercial_statement_version_amount_guard'),
  'Statement RPC and version inserts must validate the server-computed total');
assert(!amountMigration.includes('p_total_cents < 0'),
  'Valid negative closing balances must not be rejected by the database');
assert(statementApi.includes("code: amountMismatch")
  && statementApi.includes("'AMOUNT_MISMATCH'")
  && statementApi.includes('当前编辑内容已保留'),
  'Statement amount mismatches must return a clear non-destructive error');
assert(decimalCentsMigration.includes("length(v_fraction) = 1")
  && decimalCentsMigration.includes("(v_fraction || '0')::numeric")
  && decimalCentsMigration.includes("length(v_fraction) = 2"),
  'One decimal places must be converted to tens of cents');

console.log('commercial-document-unified-v2.test.ts: PASS');
