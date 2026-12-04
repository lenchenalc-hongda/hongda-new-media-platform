import assert from 'node:assert/strict';
// Register the supplier-order safety suite in the existing commercial CI gate.
import './commercial-supplier-order-validation.test';
import './commercial-standard-product-catalog.test';
import {readFileSync} from 'node:fs';
import { initialDraft, blankItem, documentAmount, validateForPrint, type CommercialDocumentDraft } from '../../src/lib/commercial-documents/template';
const migration=readFileSync(new URL('../../supabase/migrations/20261027095000_commercial_confirmed_quotes.sql',import.meta.url),'utf8');
const guard=readFileSync(new URL('../../supabase/migrations/20261027100000_commercial_confirmed_guard.sql',import.meta.url),'utf8');
const fourDigitGuard=readFileSync(new URL('../../supabase/migrations/20261103065800_commercial_quote_unit_price_four_decimals.sql',import.meta.url),'utf8');
const payment=readFileSync(new URL('../../supabase/migrations/20261027101000_commercial_confirmed_payment_snapshot.sql',import.meta.url),'utf8');
const api=readFileSync(new URL('../../src/app/api/commercial-documents/confirmed/route.ts',import.meta.url),'utf8');
const history=readFileSync(new URL('../../src/app/api/commercial-documents/confirmed/[id]/route.ts',import.meta.url),'utf8');
const editor=readFileSync(new URL('../../src/components/commercial-documents/DocumentWorkbench.tsx',import.meta.url),'utf8');
const preview=readFileSync(new URL('../../src/components/commercial-documents/DocumentPreview.tsx',import.meta.url),'utf8');
const library=readFileSync(new URL('../../src/components/commercial-documents/ConfirmedQuoteLibrary.tsx',import.meta.url),'utf8');
const menu=readFileSync(new URL('../../src/lib/constants/navigation.ts',import.meta.url),'utf8');
const e:CommercialDocumentDraft=initialDraft('Sales');
e.buyerName='Test buyer';e.documentNo='QA-001';
e.sections=[{id:'film',title:'Heat transfer film',items:[{...blankItem('line'),name:'Film',unitPrice:'3.605',quantity:'2'}]}];
assert.deepEqual(validateForPrint(e),[]);
assert.equal(documentAmount(e).amountMinor,7210);
e.sections[0].items[0].unitPrice='3.550';
assert.equal(documentAmount(e).amountMinor,7100);
assert(migration.includes('unique(org_id, document_no)') && migration.includes('unique(quote_id, version)'));
assert(migration.includes('unique(org_id,request_id)') && migration.includes('pg_advisory_xact_lock'));
assert(migration.includes('VERSION_CONFLICT') && migration.includes("owner_profile_id<>v_profile.id"));
assert(migration.includes("auth.uid()") && migration.includes('enable row level security'));
assert(guard.includes('CONFIRMED_VERSIONS_ARE_IMMUTABLE'));
assert(guard.includes('AMOUNT_MISMATCH') && guard.includes('v_total*1000<>new.amount_thousandths'));
assert(payment.includes('payment_snapshot') && payment.includes('PAYMENT_METHOD_NOT_APPROVED'));
assert(api.includes('validateForPrint(draft)') && api.includes("confirm_commercial_quote"));
assert(api.includes('requestId') && api.includes('expectedVersion'));
assert(history.includes('confirmed_quote_versions') && history.includes('canEdit'));
assert(history.includes('payment_snapshot'), 'History must return frozen account data');
assert(editor.includes('historicalPaymentSnapshot') && editor.includes('archivedQrChanged'),
  'Archived bank metadata and QR hashes must be respected');
assert(editor.includes('sourceConfirmedQuoteId') && editor.includes('sourceConfirmedVersion'),
  'Modification drafts must retain their original confirmed quote link');
assert(editor.includes('打印 / 保存为 PDF') && editor.includes("params.get('confirmedId')"));
assert(editor.includes('confirmQuote(false)'), 'Printing must issue without a second confirmation dialog');
assert(editor.includes('setConfirmedVersion') && editor.includes('crypto.randomUUID()'));
assert(library.includes('已保存报价') && library.includes('编辑修改'));
assert(menu.includes("label: '草稿 / 已开具'"));
assert(fourDigitGuard.includes("v_price !~ '^[0-9]{1,11}([.][0-9]{1,4})?$'"),
  'Cloud confirmed quote guard must permit 4-digit unit prices');
assert(fourDigitGuard.includes("v_qty !~ '^[0-9]{1,9}([.][0-9]{1,3})?$'"),
  'Quantity precision remains at 3 decimals');
assert(fourDigitGuard.includes('CONFIRMED_VERSIONS_ARE_IMMUTABLE'),
  'Four-decimal guard retains historical version immutability');
assert(fourDigitGuard.includes('v_total:=v_total+round(v_price::numeric*v_qty::numeric,3)'),
  'Archive must match integer thousandths line amount calculation');
assert(editor.includes('Unit price (up to 4 decimals)') && editor.includes('单价（最多4位小数）'));
assert(preview.includes('unitPriceToTenThousandths(item.unitPrice)'),
  'Preview must display exact four-decimal unit-price text instead of an em dash');
console.log('commercial-confirmed-quotes.test.ts: PASS');
