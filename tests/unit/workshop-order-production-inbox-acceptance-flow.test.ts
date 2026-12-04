import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import type {
  WosInboxDetail,
  WosInboxOrder,
} from '../../src/lib/workshop-orders/production-order-presentation';
import {
  getWosOperatorActionsForStatus,
  getWosProductionInboxActions,
  validateWosOperatorActionNote,
  wosOperatorActionErrorMessage,
  wosOperatorActionOption,
  wosOperatorActionRequiresNote,
} from '../../src/lib/workshop-orders/operator-order-actions';
import {
  parseWosV1AppRequest,
  wosV1RpcInvocation,
} from '../../src/lib/workshop-orders/production-app-contract';

const order = {
  id: '11111111-1111-4111-8111-111111111111',
  organization_id: '22222222-2222-4222-8222-222222222222',
  owner_profile_id: '33333333-3333-4333-8333-333333333333',
  order_number: 'WOS-20261204-ABCDEF123456',
  customer_name_snapshot: 'Synthetic customer',
  manufacturing_project_name: 'Synthetic project',
  product_name: 'Synthetic product',
  requested_quantity: 3500,
  planned_ship_date: '2026-12-06',
  version: 2,
  version_label: 'V1',
  workflow_status: 'SUBMITTED',
  updated_at: '2026-12-04T00:00:00.000Z',
} as unknown as WosInboxOrder;

assert.deepEqual(
  getWosOperatorActionsForStatus('SUBMITTED').map(option => option.action),
  ['ACCEPT', 'RETURN_FOR_INFORMATION'],
);
assert.deepEqual(
  getWosOperatorActionsForStatus('WORKSHOP_REVIEW').map(option => option.action),
  ['REVIEW_DOCUMENTS', 'RETURN_FOR_INFORMATION'],
);
assert.deepEqual(
  getWosOperatorActionsForStatus('WORKSHOP_REVIEW', true)
    .map(option => option.action),
  ['REVIEW_CORRECTION', 'RETURN_FOR_INFORMATION'],
);
assert.deepEqual(getWosOperatorActionsForStatus('WAITING_MATERIAL'), []);

const submittedDetail = {
  order,
  history: [],
} as unknown as WosInboxDetail;
assert.deepEqual(
  getWosProductionInboxActions(order, submittedDetail)
    .map(option => option.action),
  ['ACCEPT', 'RETURN_FOR_INFORMATION'],
);

const reviewOrder = {
  ...order,
  version: 6,
  version_label: 'V2',
  workflow_status: 'WORKSHOP_REVIEW',
} as unknown as WosInboxOrder;
const correctedDetail = {
  order: reviewOrder,
  history: [{
    organization_id: order.organization_id,
    entity_type: 'PRODUCTION_ORDER',
    entity_id: order.id,
    previous_status: 'NEEDS_INFORMATION',
    next_status: 'WORKSHOP_REVIEW',
    actor_profile_id: '44444444-4444-4444-8444-444444444444',
    actor_role: 'sales',
    reason_code: 'P2_OFFICE_RESUBMIT_CORRECTION',
    created_at: '2026-12-04T01:00:00.000Z',
    metadata: {
      expectedVersion: 5,
      newVersion: 6,
      newVersionLabel: 'V2',
      requestId: '55555555-5555-4555-8555-555555555555',
    },
  }],
} as unknown as WosInboxDetail;
assert.deepEqual(
  getWosProductionInboxActions(reviewOrder, correctedDetail)
    .map(option => option.action),
  ['REVIEW_CORRECTION', 'RETURN_FOR_INFORMATION'],
);

assert.deepEqual(validateWosOperatorActionNote(''), {
  length: 0,
  remaining: 10,
  valid: false,
  message: '请填写至少 10 字的核对或退回说明。',
});
assert.deepEqual(validateWosOperatorActionNote('资料还没看完'), {
  length: 6,
  remaining: 4,
  valid: false,
  message: '已输入 6 字，还需至少 4 字。',
});
assert.deepEqual(validateWosOperatorActionNote('😀😀😀😀😀'), {
  length: 5,
  remaining: 5,
  valid: false,
  message: '已输入 5 字，还需至少 5 字。',
});
assert.equal(validateWosOperatorActionNote('😀'.repeat(500)).valid, true);
const acceptWithoutReason = parseWosV1AppRequest({
  operation: 'OPERATOR_ACTION',
  orderId: '11111111-1111-4111-8111-111111111111',
  expectedVersion: 2,
  requestId: '55555555-5555-4555-8555-555555555555',
  action: 'ACCEPT',
});
assert(acceptWithoutReason);
assert.equal(
  (wosV1RpcInvocation(acceptWithoutReason).args as Record<string, unknown>)
    .p_reason,
  null,
);
const returnRequest = (reason?: string) => parseWosV1AppRequest({
  operation: 'OPERATOR_ACTION',
  orderId: '11111111-1111-4111-8111-111111111111',
  expectedVersion: 2,
  requestId: '55555555-5555-4555-8555-555555555555',
  action: 'RETURN_FOR_INFORMATION',
  ...(reason === undefined ? {} : { reason }),
});
assert.equal(returnRequest(), null);
assert.equal(returnRequest('资料不足'), null);
assert(returnRequest('请补充客户确认样和完整印刷位置说明。'));
assert.equal(returnRequest('😀'.repeat(5)), null);
assert(returnRequest('😀'.repeat(10)));
assert.equal(returnRequest('😀'.repeat(501)), null);
const emojiRequest = (note: string) => parseWosV1AppRequest({
  operation: 'OPERATOR_ACTION',
  orderId: '11111111-1111-4111-8111-111111111111',
  expectedVersion: 2,
  requestId: '55555555-5555-4555-8555-555555555555',
  action: 'ACCEPT',
  reason: note,
});
assert(emojiRequest('😀'.repeat(5)));
assert(emojiRequest('😀'.repeat(10)));
assert(emojiRequest('😀'.repeat(300)));
assert.equal(emojiRequest('😀'.repeat(501)), null);
assert.equal(
  validateWosOperatorActionNote('已核对订单资料并确认接单').valid,
  true,
);
assert.equal(wosOperatorActionRequiresNote('ACCEPT'), false);
assert.equal(wosOperatorActionRequiresNote('RETURN_FOR_INFORMATION'), true);
assert.equal(wosOperatorActionRequiresNote('REVIEW_DOCUMENTS'), true);

assert.equal(wosOperatorActionOption('ACCEPT').confirmLabel, '确认接单');
assert.equal(
  wosOperatorActionOption('RETURN_FOR_INFORMATION').confirmLabel,
  '确认退回资料',
);
assert.match(
  wosOperatorActionErrorMessage('WOS_V1_WRITES_DISABLED'),
  /禁止提交/,
);
assert.match(
  wosOperatorActionErrorMessage('SOURCE_RECEIPT_MISMATCH'),
  /来源回执/,
);
assert.match(
  wosOperatorActionErrorMessage('VERSION_OR_IDEMPOTENCY_CONFLICT'),
  /版本可能已更新/,
);
assert.match(
  wosOperatorActionErrorMessage('WOS_V1_UNVERIFIED_TRANSACTION_RESULT'),
  /结果未通过验证/,
);
assert.match(
  wosOperatorActionErrorMessage('CURRENT_VERSION_BASELINE_REQUIRED'),
  /Baseline/,
);
assert.match(
  wosOperatorActionErrorMessage('RESUBMISSION_NOT_VERIFIED'),
  /来源回执验证/,
);
assert.match(
  wosOperatorActionErrorMessage('ORIGINAL_RECEIPT_MISSING'),
  /原始提交回执缺失/,
);
assert.match(
  wosOperatorActionErrorMessage('DOCUMENT_BLOCKER_NOT_FOUND'),
  /阻塞项不存在或已关闭/,
);
assert.doesNotMatch(
  wosOperatorActionErrorMessage('UNKNOWN_SAFE_CODE'),
  /^操作失败$/,
);

const operatorActions = readFileSync(
  'src/components/workshop-orders/ProductionOperatorActions.tsx',
  'utf8',
);
const inbox = readFileSync(
  'src/components/workshop-orders/ProductionWorkshopInbox.tsx',
  'utf8',
);
const handler = readFileSync(
  'src/lib/workshop-orders/production-app-handler.ts',
  'utf8',
);
const acceptNoteMigration = readFileSync(
  'supabase/migrations/20261204150000_wos_operator_accept_note_optional.sql',
  'utf8',
);

for (const marker of [
  'onClick={() => openOperation(option.action)}',
  'onClick={() => { void submit(); }}',
  'autoFocus',
  'maxLength={1000}',
  'aria-live="polite"',
  '{validation.message}',
  'selected.confirmLabel',
  'pending.current?.fingerprint',
  'onRefreshRequired',
  '网络中断，执行结果未知',
  'isWosV1RpcResult(body, row)',
  'Array.from(event.target.value)',
  'wosOperatorActionRequiresNote',
  'requiresNote ?',
  '接单不需要填写说明',
]) {
  assert(operatorActions.includes(marker),
    'operator confirmation panel missing ' + marker);
}
assert(!operatorActions.includes("setReason('')"),
  'repeat or cancel must not silently clear the employee note');
assert(!operatorActions.includes("['APPLIED', 'REPLAYED']"),
  'do not duplicate the RPC result contract in the UI');
assert(operatorActions.includes('reasonByAction[openAction]'),
  'each action must retain its own note draft');
assert(inbox.includes('actionNotices'),
  'success/warning receipts must survive the inbox refresh');
assert(inbox.includes('refresh({ focusOrderId: order.id })'),
  'success must reopen the latest order version');
assert(inbox.includes('<ProductionOperatorActions'));
for (const marker of [
  'SOURCE_RECEIPT_MISMATCH',
  'INVALID_TRANSITION',
  'DOCUMENT_BLOCKER_OPEN',
  'CURRENT_VERSION_IMAGE_SET_MISMATCH',
  'CURRENT_VERSION_BASELINE_REQUIRED',
  'RESUBMISSION_NOT_VERIFIED',
  'ORIGINAL_RECEIPT_MISSING',
  'DOCUMENT_BLOCKER_NOT_FOUND',
]) {
  assert(handler.includes(marker), 'handler must expose specific code ' + marker);
}
for (const marker of [
  "p_action = 'ACCEPT'",
  "p_action <> 'ACCEPT'",
  "length(btrim(p_reason, E' \\t\\n\\r\\f\\v')) NOT BETWEEN 10 AND 500",
  'v_reason := NULLIF(btrim(p_reason, E\' \\t\\n\\r\\f\\v\'), \'\')',
  "'reason', v_reason",
  'GRANT EXECUTE ON FUNCTION public.wos_operator_order_action',
  'TO authenticated',
]) {
  assert(acceptNoteMigration.includes(marker),
    'ACCEPT optional-note migration missing ' + marker);
}

console.log('workshop-order-production-inbox-acceptance-flow.test.ts: PASS');
console.log('WOS_INBOX_ACCEPT_EXPLICIT_CONFIRMATION=PASS');
console.log('WOS_INBOX_ACTION_NOTE_PRESERVED=PASS');
console.log('WOS_INBOX_ACCEPT_SUCCESS_RECEIPT=PASS');
console.log('WOS_OPERATOR_ACCEPT_NOTE_OPTIONAL=PASS');
