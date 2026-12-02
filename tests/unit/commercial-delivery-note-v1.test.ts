import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  createDeliveryDocumentNo,
  DELIVERY_DOCUMENT_NO_MAX_LENGTH,
  deliveryLineAmountThousandths,
  deliveryPhotoPath,
  deliveryQuantitySummaries,
  deliveryTotalThousandths,
  formatDeliveryMoney,
  initialDeliveryNote,
  isValidDeliveryDocumentNo,
  isDeliveryNoteSnapshot,
  normalizeDeliveryDocumentNo,
  shouldIssueBeforeDeliveryPrint,
  validateDeliveryNote,
} from '../../src/lib/commercial-delivery-notes/contract';

const generatedDocumentNo = createDeliveryDocumentNo(
  '11111111-1111-4111-8111-111111111111',
);
const snapshot = initialDeliveryNote('Synthetic Sales', generatedDocumentNo);
assert.match(snapshot.documentNo, /^HD-DN-[0-9]{4}-[A-Z0-9]{8}$/);
assert.notEqual(
  createDeliveryDocumentNo('11111111-1111-4111-8111-111111111111'),
  createDeliveryDocumentNo('22222222-2222-4222-8222-222222222222'),
);
assert.equal(normalizeDeliveryDocumentNo('  CUSTOM/2026-001  '), 'CUSTOM/2026-001');
assert.equal(isValidDeliveryDocumentNo('CUSTOM/2026-001'), true);
assert.equal(isValidDeliveryDocumentNo(''), false);
assert.equal(isValidDeliveryDocumentNo('X'.repeat(DELIVERY_DOCUMENT_NO_MAX_LENGTH + 1)), false);
snapshot.customerName = 'Synthetic Customer';
snapshot.deliveryAddress = 'Synthetic delivery address';
snapshot.items = [{
  ...snapshot.items[0],
  name: 'Heat transfer film',
  quantity: '500000',
  unit: 'pcs',
  unitPrice: '0.0064',
}];
snapshot.showAmounts = true;
snapshot.currency = 'USD';

assert.equal(deliveryLineAmountThousandths(snapshot.items[0]), 3_200_000);
assert.equal(formatDeliveryMoney(3_200_000, 'USD'), 'US$3,200.00');
assert.equal(deliveryTotalThousandths(snapshot), 3_200_000);
assert.deepEqual(deliveryQuantitySummaries([
  snapshot.items[0],
  { ...snapshot.items[0], id: 'two', quantity: '3000' },
]), [{ unit: 'pcs', quantity: '503000' }]);
assert.deepEqual(deliveryQuantitySummaries([
  snapshot.items[0],
  { ...snapshot.items[0], id: 'three', quantity: '20', unit: '卷' },
]), [
  { unit: 'pcs', quantity: '500000' },
  { unit: '卷', quantity: '20' },
]);
assert.deepEqual(validateDeliveryNote(snapshot), []);
assert.equal(shouldIssueBeforeDeliveryPrint({
  noteId: '', noteVersion: 0, revising: false, unsaved: false, noteStatus: '',
}), true);
assert.equal(shouldIssueBeforeDeliveryPrint({
  noteId: '', noteVersion: 0, revising: false, unsaved: true, noteStatus: '',
}), true);
assert.equal(shouldIssueBeforeDeliveryPrint({
  noteId: 'note-id', noteVersion: 1, revising: false, unsaved: false, noteStatus: 'ISSUED',
}), false);
assert.equal(shouldIssueBeforeDeliveryPrint({
  noteId: 'note-id', noteVersion: 1, revising: true, unsaved: true, noteStatus: 'ISSUED',
}), true);
assert.equal(shouldIssueBeforeDeliveryPrint({
  noteId: 'note-id', noteVersion: 2, revising: false, unsaved: false, noteStatus: 'RECEIPT_RECORDED',
}), false);

assert.notEqual(
  deliveryPhotoPath('org-a', 'profile-a', 'item-a', 'upload-a'),
  deliveryPhotoPath('org-a', 'profile-a', 'item-a', 'upload-b'),
);
assert.equal(isDeliveryNoteSnapshot(snapshot), true);
assert.equal(isDeliveryNoteSnapshot({
  ...snapshot,
  templateVersion: undefined,
}), true);
assert.equal(isDeliveryNoteSnapshot({
  ...snapshot,
  items: [{ ...snapshot.items[0], name: undefined }],
}), false);

snapshot.showAmounts = false;
snapshot.items[0].unitPrice = '';
assert.equal(deliveryTotalThousandths(snapshot), null);
assert.deepEqual(validateDeliveryNote(snapshot), []);

snapshot.logistics.method = 'pickup';
snapshot.logistics.carrier = 'legacy carrier';
snapshot.logistics.trackingNo = 'legacy tracking';
assert.deepEqual(
  validateDeliveryNote(snapshot),
  [],
  'hidden legacy logistics values must not block editing or issuing',
);

snapshot.customerName = '';
snapshot.deliveryAddress = '';
snapshot.items[0].quantity = '-1';
assert(validateDeliveryNote(snapshot).some(error => error.includes('客户名称')));
assert(validateDeliveryNote(snapshot).some(error => error.includes('送货地址')));
assert(validateDeliveryNote(snapshot).some(error => error.includes('数量必须大于零')));

const workbench = readFileSync(
  'src/components/commercial-delivery-notes/DeliveryNoteWorkbench.tsx',
  'utf8',
);
const preview = readFileSync(
  'src/components/commercial-delivery-notes/DeliveryNotePreview.tsx',
  'utf8',
);
const migration = readFileSync(
  'supabase/migrations/20261201110000_commercial_delivery_notes.sql',
  'utf8',
);
const editableDocumentNoMigration = readFileSync(
  'supabase/migrations/20261202110000_commercial_delivery_editable_document_no.sql',
  'utf8',
);
const draftActionsMigration = readFileSync(
  'supabase/migrations/20261202160000_commercial_delivery_draft_actions.sql',
  'utf8',
);
const issueRoute = readFileSync(
  'src/app/api/commercial-documents/delivery-notes/route.ts',
  'utf8',
);
const noteActionRoute = readFileSync(
  'src/app/api/commercial-documents/delivery-notes/[id]/route.ts',
  'utf8',
);

for (const marker of [
  'commercial_delivery_save_draft',
  'commercial_delivery_issue_note',
  'commercial_delivery_void_note',
  'commercial_delivery_record_receipt',
  'commercial_delivery_number_sequences',
  'HD-DN-',
  'commercial-delivery-note-item-images',
  'commercial_delivery_note_versions_immutable',
  'commercial_delivery_draft_revisions_immutable',
  'commercial_delivery_note_events_immutable',
  'commercial-delivery-request:',
  'p_issue_ready',
  'CUSTOMER_REFERENCE_MISMATCH',
  'PROJECT_REFERENCE_MISMATCH',
  'RECEIPTED_NOTE_REQUIRES_MANAGER',
  'commercial_delivery_assert_photo_paths',
  'DELIVERY_PHOTO_REFERENCE_INVALID',
  'V1 intentionally has no authenticated DELETE policy',
]) assert(migration.includes(marker), 'delivery migration missing ' + marker);

for (const marker of [
  'CPC 客户',
  '客户订单编号',
  '显示单价及金额',
  '保存云端草稿',
  '确认开具送货单',
  '创建修订版本',
  '内部签收登记',
  '登记内部签收',
  '草稿修订历史',
  'Escape',
  '请填写正确的实际签收时间',
  'deliveryPhotoPath',
  'DELIVERY_DOCUMENT_NO_MAX_LENGTH',
  'createDeliveryDocumentNo()',
  "'delivery_note_v2' as const",
  'disabled={Boolean(noteId || sourceNoteId)}',
  "onChange={value => patch('documentNo', value)}",
  '送货信息',
  '包装方式',
  '箱/件数',
  '历史版本',
  '打印 / PDF',
  'printDocument',
  'waitForPrintReady',
  'sourceNoteId',
  '退回草稿箱',
  '确定将这张已开具送货单退回草稿箱吗？退回后可以继续修改，原开具记录和历史版本将保留。',
  'deleteIssuedNote',
]) assert(workbench.includes(marker), 'delivery workbench missing ' + marker);

assert(
  !workbench.includes("onClick={() => window.print()}")
    && workbench.includes('void printDocument()')
    && workbench.includes("action: 'RETURN_TO_DRAFT'")
    && workbench.includes("method: 'DELETE'"),
  'print must persist first; returned/deleted notes must use protected APIs',
);

for (const hiddenField of [
  '关联报价编号',
  '收货联系人',
  '物流公司',
  '物流单号',
  '车牌号',
  '送货人 / 司机',
  '预计到货日期',
  '特殊要求',
  '补充说明',
]) assert(!workbench.includes(hiddenField), 'obsolete delivery form field remains: ' + hiddenField);

for (const marker of [
  'hongda-quotation-header-zh.png',
  'hongda-quotation-header-en.jpg',
  'commercialPrintStyles',
  'deliveryPrintStyles',
  '.commercial-status',
  '.commercial-pane-switch',
  'commercial-delivery-signoff',
  '送货单',
  'DELIVERY NOTE',
  '送货/签收确认',
  'DELIVERY / RECEIPT CONFIRMATION',
  'data-signoff-party="delivering"',
  'data-signoff-party="receiving"',
  "label('送货方', 'Delivering Party')",
  "label('收货方', 'Receiving Party')",
  'commercial-delivery-signoff-grid',
  "snapshot.templateVersion === 'delivery_note_v2'",
  '备注说明',
  '请收货方在签收时核对产品名称、规格及数量，如有差异，请在送货单上注明。',
  '本送货单作为货物交接凭证，产品质量验收及其他事项以双方约定为准。',
  'NOTES',
  'Please check the product name, specifications and quantity upon receipt. Any discrepancies should be noted on this delivery note.',
  "This delivery note serves as proof of handover. Product quality acceptance and other matters shall be subject to the parties' agreement.",
  'commercial-delivery-logistics',
  "label('送货信息', 'DELIVERY DETAILS')",
  "label('包装方式', 'Packaging')",
  "label('箱/件数', 'Packages')",
  'data-delivery-field',
  "label('单价', 'Unit Price')}</th>",
  "label('金额', 'Amount')}</th>",
]) assert(preview.includes(marker), 'delivery preview missing ' + marker);

for (const removedMarker of [
  "label('客户', 'Customer')",
  "label('联系人', 'Contact Person')",
  "label('报价单号', 'Quotation No.')",
  '送货及物流信息',
  "label('送货方式', 'Delivery Method')",
  "label('物流公司', 'Carrier')",
  "label('物流单号', 'Tracking No.')",
  "label('车牌号', 'Vehicle No.')",
  "label('送货人 / 司机', 'Delivered By')",
  "label('预计到货日期', 'Expected Arrival')",
  "label('特殊要求', 'Special Requirements')",
  "label('备注', 'Remarks')",
  '________________',
  'commercial-delivery-signoff-column',
  'border-t border-gray-400',
  'min-h-[34mm]',
]) assert(!preview.includes(removedMarker), 'obsolete delivery preview content remains: ' + removedMarker);

assert(
  !preview.includes('草稿预览 · 未正式开具')
    && !preview.includes('DRAFT PREVIEW · NOT ISSUED')
    && preview.includes("{version ? (")
    && preview.includes("label('版本 V' + version, 'VERSION V' + version)")
    && preview.includes('className="ml-auto"'),
  'draft preview must omit the unissued footer, retain issued version and right-aligned copy label',
);

assert(
  preview.includes('key={tableMode}')
    && preview.includes('data-delivery-amount-mode={tableMode}')
    && preview.includes("const tableMode = snapshot.showAmounts ? 'with-amounts' : 'without-amounts';"),
  'delivery product table must remount when switching between 7 and 5 columns',
);

for (const marker of [
  'commercial_delivery_notes_document_no_check',
  'char_length(document_no) BETWEEN 1 AND 80',
  "p_snapshot->>'documentNo'",
  'DOCUMENT_NO_CONFLICT',
  "'commercial-delivery-document:'",
  'CREATE OR REPLACE FUNCTION public.commercial_delivery_issue_note',
  'GRANT EXECUTE ON FUNCTION public.commercial_delivery_issue_note',
]) {
  assert(
    editableDocumentNoMigration.includes(marker),
    'editable document number migration missing ' + marker,
  );
}
assert(issueRoute.includes('DOCUMENT_NO_CONFLICT'));
assert(
  issueRoute.includes("rpc('commercial_delivery_reissue_note'")
    && issueRoute.includes('expectedNoteVersion')
    && issueRoute.includes('ISSUE_CONFIRMATION_UNAVAILABLE')
    && issueRoute.includes("'RETURNED_TO_DRAFT','DELETED'") === false,
  'issue route must support protected reissue and return the confirmed snapshot',
);

for (const marker of [
  'commercial_delivery_return_note_to_draft',
  'commercial_delivery_delete_note',
  'commercial_delivery_reissue_note',
  'RETURNED_TO_DRAFT',
  'DELETED',
  'source_note_id',
  'source_note_version',
  'commercial_delivery_drafts_active_source_note_idx',
  'commercial_delivery_guard_note_transition',
  'commercial_delivery_guard_returned_draft',
  'DOCUMENT_NO_LOCKED',
  'RECEIPTED_NOTE_LOCKED',
]) {
  assert(
    draftActionsMigration.includes(marker),
    'delivery draft actions migration missing ' + marker,
  );
}

for (const marker of [
  "action === 'RETURN_TO_DRAFT'",
  'export async function DELETE',
  "rpc('commercial_delivery_delete_note'",
  "note.data.status === 'ISSUED'",
  ".in('status', ['ISSUED', 'RECEIPT_RECORDED', 'VOID'])",
]) {
  assert(noteActionRoute.includes(marker), 'delivery note action route missing ' + marker);
}

console.log('commercial-delivery-note-v1.test.ts: PASS');
console.log('DELIVERY_NOTE_AMOUNT_AND_UNIT_MATH=PASS');
console.log('DELIVERY_NOTE_CPC_AND_CLOUD_FLOW=PASS');
console.log('DELIVERY_NOTE_QUOTATION_VISUAL_REUSE=PASS');
console.log('DELIVERY_NOTE_SIMPLIFIED_LAYOUT=PASS');
console.log('DELIVERY_NOTE_EDITABLE_RANDOM_DOCUMENT_NO=PASS');
console.log('DELIVERY_NOTE_PRINT_SAVE_RETURN_DELETE=PASS');
