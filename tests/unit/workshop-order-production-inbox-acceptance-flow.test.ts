import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import type {
  WosInboxDetail,
  WosInboxOrder,
} from '../../src/lib/workshop-orders/production-order-presentation';
import {
  getWosOperatorActionsForStatus,
  getWosProductionInboxActions,
  normalizeWosOperatorActionNote,
  toggleWosOperatorAction,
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

assert.deepEqual(validateWosOperatorActionNote('', 'RETURN_FOR_INFORMATION'), {
  length: 0,
  remaining: 10,
  valid: false,
  message: '请填写至少 10 字的退回资料原因。',
});
assert.deepEqual(validateWosOperatorActionNote('资料还没看完', 'RETURN_FOR_INFORMATION'), {
  length: 6,
  remaining: 4,
  valid: false,
  message: '已输入 6 字，还需至少 4 字。',
});
assert.deepEqual(validateWosOperatorActionNote('😀😀😀😀😀', 'RETURN_FOR_INFORMATION'), {
  length: 5,
  remaining: 5,
  valid: false,
  message: '已输入 5 字，还需至少 5 字。',
});
assert.equal(
  validateWosOperatorActionNote('😀'.repeat(500), 'RETURN_FOR_INFORMATION').valid,
  true,
);
assert.equal(
  validateWosOperatorActionNote('😀'.repeat(501), 'RETURN_FOR_INFORMATION').valid,
  false,
);
for (const action of ['ACCEPT', 'REVIEW_DOCUMENTS', 'REVIEW_CORRECTION'] as const) {
  assert.equal(wosOperatorActionRequiresNote(action), false);
  assert.equal(validateWosOperatorActionNote('', action).valid, true);
  assert.equal(validateWosOperatorActionNote('😀', action).valid, true);
  assert.equal(
    validateWosOperatorActionNote('😀'.repeat(500), action).valid,
    true,
  );
  assert.equal(
    validateWosOperatorActionNote('😀'.repeat(501), action).valid,
    false,
  );
}
assert.equal(wosOperatorActionRequiresNote('RETURN_FOR_INFORMATION'), true);
assert.equal(toggleWosOperatorAction(null, 'REVIEW_DOCUMENTS'), 'REVIEW_DOCUMENTS');
assert.equal(toggleWosOperatorAction('REVIEW_DOCUMENTS', 'REVIEW_DOCUMENTS'), null);
assert.equal(toggleWosOperatorAction('RETURN_FOR_INFORMATION', 'REVIEW_DOCUMENTS'), 'REVIEW_DOCUMENTS');
assert.equal(toggleWosOperatorAction('REVIEW_DOCUMENTS', 'RETURN_FOR_INFORMATION'), 'RETURN_FOR_INFORMATION');
assert.equal(normalizeWosOperatorActionNote('  \n\t\u0085  '), null);
assert.equal(normalizeWosOperatorActionNote('  已核对  '), '已核对');
assert.equal(validateWosOperatorActionNote('\u0085'.repeat(10), 'ACCEPT').valid, true);
assert.equal(
  validateWosOperatorActionNote('\u0085'.repeat(10), 'RETURN_FOR_INFORMATION').valid,
  false,
);

const emojiRequest = (note: string) => parseWosV1AppRequest({
  operation: 'OPERATOR_ACTION',
  orderId: '11111111-1111-4111-8111-111111111111',
  expectedVersion: 2,
  requestId: '55555555-5555-4555-8555-555555555555',
  action: 'ACCEPT',
  reason: note,
});
assert(emojiRequest(''));
assert(emojiRequest('😀'));
assert(emojiRequest('😀'.repeat(300)));
assert.equal(emojiRequest('😀'.repeat(501)), null);

const optionalAccept = parseWosV1AppRequest({
  operation: 'OPERATOR_ACTION',
  orderId: '11111111-1111-4111-8111-111111111111',
  expectedVersion: 2,
  requestId: '55555555-5555-4555-8555-555555555555',
  action: 'ACCEPT',
});
assert(optionalAccept);
assert.equal(wosV1RpcInvocation(optionalAccept).args.p_reason, null);

const optionalDocumentReview = parseWosV1AppRequest({
  operation: 'OPERATOR_ACTION',
  orderId: '11111111-1111-4111-8111-111111111111',
  expectedVersion: 3,
  requestId: '55555555-5555-4555-8555-555555555556',
  action: 'REVIEW_DOCUMENTS',
  reason: '   ',
});
assert(optionalDocumentReview);
assert.equal(wosV1RpcInvocation(optionalDocumentReview).args.p_reason, null);

const optionalCorrectionReview = parseWosV1AppRequest({
  operation: 'REVIEW_CORRECTION',
  orderId: '11111111-1111-4111-8111-111111111111',
  expectedVersion: 6,
  requestId: '55555555-5555-4555-8555-555555555557',
});
assert(optionalCorrectionReview);
assert.equal(wosV1RpcInvocation(optionalCorrectionReview).args.p_note, null);

for (const reason of [
  '',
  '   \n\t ',
  '\u0085'.repeat(10),
  '资料不完整',
  '😀'.repeat(9),
  '😀'.repeat(501),
]) {
  assert.equal(parseWosV1AppRequest({
    operation: 'OPERATOR_ACTION',
    orderId: '11111111-1111-4111-8111-111111111111',
    expectedVersion: 3,
    requestId: '55555555-5555-4555-8555-555555555558',
    action: 'RETURN_FOR_INFORMATION',
    reason,
  }), null);
}
assert(parseWosV1AppRequest({
  operation: 'OPERATOR_ACTION',
  orderId: '11111111-1111-4111-8111-111111111111',
  expectedVersion: 3,
  requestId: '55555555-5555-4555-8555-555555555559',
  action: 'RETURN_FOR_INFORMATION',
  reason: '请补充客户确认的印刷位置和图片',
}));

assert.equal(wosOperatorActionOption('ACCEPT').confirmLabel, '确认接单');
assert.equal(
  wosOperatorActionOption('RETURN_FOR_INFORMATION').confirmLabel,
  '确认退回资料',
);
assert.equal(wosOperatorActionOption('ACCEPT').noteLabel, '添加备注（选填）');
assert.equal(
  wosOperatorActionOption('REVIEW_DOCUMENTS').noteLabel,
  '核对备注（选填）',
);
assert.equal(
  wosOperatorActionOption('REVIEW_CORRECTION').noteLabel,
  '修订复核备注（选填）',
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
  wosOperatorActionErrorMessage('INVALID_INPUT', 'RETURN_FOR_INFORMATION'),
  /10 至 500 字/,
);
assert.match(
  wosOperatorActionErrorMessage('INVALID_INPUT', 'REVIEW_DOCUMENTS'),
  /可选备注/,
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
const migration = readFileSync(
  'supabase/migrations/20261204170000_wos_operator_optional_notes.sql',
  'utf8',
);
const rollback = readFileSync(
  'docs/workshop-order-system/production-readiness/sql/'
    + 'WOS_V1_OPERATOR_OPTIONAL_NOTES_ROLLBACK_NOT_AUTHORIZED.sql',
  'utf8',
);

for (const marker of [
  'onClick={() => openOperation(option.action)}',
  'onClick={() => { void submit(); }}',
  'autoFocus',
  'maxLength={WOS_OPERATOR_ACTION_NOTE_MAX * 2}',
  'aria-live="polite"',
  'aria-controls={panelId}',
  'aria-expanded={active}',
  'setOpenAction(current => toggleWosOperatorAction(current, action))',
  '已接单 · 待资料核对',
  'normalizeWosOperatorActionNote(reason)',
  'validateWosOperatorActionNote(reason, selected.action)',
  '{validation.message}',
  'selected.confirmLabel',
  'pending.current?.fingerprint',
  'onRefreshRequired',
  '网络中断，执行结果未知',
  'isWosV1RpcResult(body, row)',
  'Array.from(event.target.value)',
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
assert(!operatorActions.includes('index === 0'),
  'button highlight must only use the actual open action');
assert(!operatorActions.includes('defaultNote'),
  'the UI must not synthesize business notes');
assert(inbox.includes('actionNotices'),
  'success/warning receipts must survive the inbox refresh');
assert(inbox.includes('refresh({ focusOrderId: order.id })'),
  'success must reopen the latest order version');
assert(inbox.includes('<ProductionOperatorActions'));
assert(migration.includes("p_action = 'RETURN_FOR_INFORMATION'"));
assert(migration.includes('length(v_reason) > 500'));
assert(migration.includes('length(v_note) > 500'));
assert(migration.includes('WOS_OPERATOR_OPTIONAL_NOTES_ALREADY_INSTALLED'));
assert(migration.includes('wos_operator_optional_note_migration_snapshots'));
assert(migration.includes('wos_operator_optional_note_runtime_gate'));
assert(migration.includes('pg_advisory_xact_lock_shared'));
assert(migration.includes('WOS_OPERATOR_OPTIONAL_NOTES_RUNTIME_GATE_CLOSED'));
assert(migration.includes('wos_operator_action_receipts_action_check'));
assert(migration.includes("'REVIEW_DOCUMENTS'"));
assert(migration.includes('payload_fingerprint'));
assert(migration.includes('GRANT EXECUTE ON FUNCTION public.wos_operator_order_action'));
assert(migration.includes('GRANT EXECUTE ON FUNCTION public.wos_operator_review_correction'));
assert(!migration.includes('DELETE FROM public.wos_status_history'));
assert(!migration.includes('UPDATE public.wos_status_history'));
assert(rollback.includes('WOS_OPERATOR_OPTIONAL_NOTES_ROLLBACK_NOT_AUTHORIZED'));
assert(rollback.includes(
  'WOS_OPERATOR_OPTIONAL_NOTES_ROLLBACK_REQUIRES_DATA_RETENTION_DECISION',
));
assert(rollback.includes('LOCK TABLE'));
assert(rollback.includes('pg_advisory_xact_lock('));
assert(rollback.includes('wos_operator_optional_note_runtime_gate'));
assert(rollback.includes('SET enabled = false'));
assert(rollback.includes('ACCESS EXCLUSIVE MODE'));
assert(rollback.includes('length(history.note) NOT BETWEEN 10 AND 500'));
assert(rollback.includes('EXECUTE v_snapshot.definition'));
assert(!rollback.includes('DELETE FROM public.wos_status_history'));
assert(!rollback.includes('UPDATE public.wos_status_history'));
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

console.log('workshop-order-production-inbox-acceptance-flow.test.ts: PASS');
console.log('WOS_INBOX_ACCEPT_EXPLICIT_CONFIRMATION=PASS');
console.log('WOS_INBOX_ACTION_NOTE_PRESERVED=PASS');
console.log('WOS_INBOX_ACCEPT_SUCCESS_RECEIPT=PASS');
console.log('WOS_OPTIONAL_OPERATOR_NOTES_CONTRACT=PASS');
