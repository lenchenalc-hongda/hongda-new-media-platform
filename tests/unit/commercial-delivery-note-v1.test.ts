import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  deliveryLineAmountThousandths,
  deliveryPhotoPath,
  deliveryQuantitySummaries,
  deliveryTotalThousandths,
  formatDeliveryMoney,
  initialDeliveryNote,
  isDeliveryNoteSnapshot,
  validateDeliveryNote,
} from '../../src/lib/commercial-delivery-notes/contract';

const snapshot = initialDeliveryNote('Synthetic Sales');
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

assert.notEqual(
  deliveryPhotoPath('org-a', 'profile-a', 'item-a', 'upload-a'),
  deliveryPhotoPath('org-a', 'profile-a', 'item-a', 'upload-b'),
);
assert.equal(isDeliveryNoteSnapshot(snapshot), true);
assert.equal(isDeliveryNoteSnapshot({
  ...snapshot,
  items: [{ ...snapshot.items[0], name: undefined }],
}), false);

snapshot.showAmounts = false;
snapshot.items[0].unitPrice = '';
assert.equal(deliveryTotalThousandths(snapshot), null);
assert.deepEqual(validateDeliveryNote(snapshot), []);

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
  '关联报价编号',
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
]) assert(workbench.includes(marker), 'delivery workbench missing ' + marker);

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
  '签收确认',
]) assert(preview.includes(marker), 'delivery preview missing ' + marker);

console.log('commercial-delivery-note-v1.test.ts: PASS');
console.log('DELIVERY_NOTE_AMOUNT_AND_UNIT_MATH=PASS');
console.log('DELIVERY_NOTE_CPC_AND_CLOUD_FLOW=PASS');
console.log('DELIVERY_NOTE_QUOTATION_VISUAL_REUSE=PASS');
