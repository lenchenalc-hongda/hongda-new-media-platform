import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import type { WosInboxItem } from '../../src/lib/workshop-orders/api-contract';
import {
  getWosOperatorWorkflowActions,
} from '../../src/lib/workshop-orders/operator-order-actions';
import {
  isWosV1RpcResult,
  parseWosV1AppRequest,
  wosV1OperationRoleAllowed,
  wosV1RpcInvocation,
} from '../../src/lib/workshop-orders/production-app-contract';

const orderId = '11111111-1111-4111-8111-111111111111';
const organizationId = '22222222-2222-4222-8222-222222222222';
const requestId = '33333333-3333-4333-8333-333333333333';

const item: WosInboxItem = {
  entityType: 'PRODUCTION_ORDER',
  id: orderId,
  organizationId,
  projectOwnerProfileId: '44444444-4444-4444-8444-444444444444',
  customerNameSnapshot: 'Synthetic customer',
  productName: 'Synthetic product',
  workflowStatus: 'WORKSHOP_REVIEW',
  version: 3,
  versionLabel: 'V1',
  submittedAt: '2026-12-01T00:00:00.000Z',
  priority: 'MEDIUM',
  isUrgent: false,
  orderNumber: 'WOS-20261201-ABCDEF123456',
};

assert.deepEqual(
  getWosOperatorWorkflowActions(item, {
    item,
    history: [],
  }).map(option => option.action),
  ['REVIEW_DOCUMENTS', 'RETURN_FOR_INFORMATION'],
);

const revisedItem = {
  ...item,
  version: 6,
  versionLabel: 'V2',
};
assert.deepEqual(
  getWosOperatorWorkflowActions(revisedItem, {
    item: revisedItem,
    history: [{
      organization_id: organizationId,
      entity_type: 'PRODUCTION_ORDER',
      entity_id: orderId,
      previous_status: 'NEEDS_INFORMATION',
      next_status: 'WORKSHOP_REVIEW',
      actor_profile_id: '55555555-5555-4555-8555-555555555555',
      actor_role: 'sales',
      reason_code: 'QA_P2_OFFICE_RESUBMIT_CORRECTION',
      created_at: '2026-12-01T01:00:00.000Z',
      metadata: {
        expectedVersion: 5,
        newVersion: 6,
        newVersionLabel: 'V2',
        requestId,
      },
    }],
  }).map(option => option.action),
  ['REVIEW_CORRECTION', 'RETURN_FOR_INFORMATION'],
  'office revision keeps its dedicated review path',
);

const reviewDocuments = parseWosV1AppRequest({
  operation: 'OPERATOR_ACTION',
  orderId,
  expectedVersion: 3,
  requestId,
  action: 'REVIEW_DOCUMENTS',
  reason: '已核对当前版本订单资料，确认进入物料验收。',
});
assert(reviewDocuments);
assert.equal(wosV1RpcInvocation(reviewDocuments).rpc, 'wos_operator_order_action');
assert.deepEqual(
  (wosV1RpcInvocation(reviewDocuments).args as Record<string, unknown>).p_action,
  'REVIEW_DOCUMENTS',
);
for (const role of ['operator', 'admin', 'manager']) {
  assert.equal(wosV1OperationRoleAllowed(reviewDocuments, role), true);
}
for (const role of ['sales', 'viewer', 'technician']) {
  assert.equal(wosV1OperationRoleAllowed(reviewDocuments, role), false);
}
assert.equal(isWosV1RpcResult(reviewDocuments, {
  status: 'APPLIED',
  orderId,
  requestId,
  expectedVersion: 3,
  version: 4,
  versionLabel: 'V1',
  workflowStatus: 'WAITING_MATERIAL',
  canStart: false,
}), true);
assert.equal(isWosV1RpcResult(reviewDocuments, {
  status: 'APPLIED',
  orderId,
  requestId,
  expectedVersion: 3,
  version: 4,
  versionLabel: 'V1',
  workflowStatus: 'READY_TO_START',
  canStart: false,
}), false);

const inbox = readFileSync(
  'src/components/workshop-orders/ProductionWorkshopInbox.tsx',
  'utf8',
);
const m2 = readFileSync(
  'src/components/workshop-orders/ProductionM2Workbench.tsx',
  'utf8',
);
const operatorActions = readFileSync(
  'src/components/workshop-orders/ProductionOperatorActions.tsx',
  'utf8',
);
const schedulingPanel = readFileSync(
  'src/components/workshop-orders/ProductionSchedulingPanel.tsx',
  'utf8',
);

assert(inbox.includes('<ProductionOperatorActions'));
assert(operatorActions.includes('getWosProductionInboxActions'));
assert(operatorActions.includes('selected.confirmLabel'));
assert(operatorActions.includes('operator-action-confirmation'));
assert(operatorActions.includes('fetchWosV1'));
assert(operatorActions.includes('onRefreshRequired'));
assert(inbox.includes("m2 && ['WAITING_MATERIAL', 'READINESS_CHECK'].includes("));
assert(m2.includes("order.workflow_status === 'WAITING_MATERIAL'"));
assert(m2.includes("'FINAL_READINESS_CONFIRM'"));
assert(!m2.includes("'START_RELEASE'"));
assert(schedulingPanel.includes("'ACCEPT_FOR_SCHEDULING'"));
assert(schedulingPanel.includes('受理排产'));

console.log('workshop-order-workshop-review-material-entry.test.ts: PASS');
console.log('WOS_WORKSHOP_REVIEW_DOCUMENTS_ENTRY=PASS');
console.log('WOS_WORKSHOP_REVIEW_M2_HANDOFF=PASS');
console.log('WOS_WORKSHOP_REVIEW_REVISION_COMPAT=PASS');
