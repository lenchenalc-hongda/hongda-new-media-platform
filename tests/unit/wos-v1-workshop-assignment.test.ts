import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  isWosAssignmentGetResult,
  isWosAssignmentSaveResult,
  isWosWorkerListResult,
  parseWosAssignmentOperation,
  parseWosAssignmentReadQuery,
} from '../../src/lib/workshop-orders/production-assignment-contract';

const migration = readFileSync(
  'supabase/migrations/20261129110000_wos_workshop_worker_assignment.sql',
  'utf8',
);
const rollback = readFileSync(
  'docs/workshop-order-system/production-readiness/sql/'
    + 'WOS_V1_WORKSHOP_ASSIGNMENT_ROLLBACK_NOT_AUTHORIZED.sql',
  'utf8',
);
const concurrency = readFileSync(
  'tests/sql/run-wos-v1-workshop-assignment-concurrency-pg17.sh',
  'utf8',
);
const inbox = readFileSync(
  'src/components/workshop-orders/ProductionWorkshopInbox.tsx',
  'utf8',
);
const office = readFileSync(
  'src/components/workshop-orders/ProductionOfficeOrders.tsx',
  'utf8',
);
const panel = readFileSync(
  'src/components/workshop-orders/ProductionAssignmentPanel.tsx',
  'utf8',
);

assert(parseWosAssignmentReadQuery(
  'https://app.example/api/workshop-orders/v1/assignment'
    + '?view=assignment&orderId=33333333-3333-4333-8333-333333333333',
));
assert.equal(parseWosAssignmentReadQuery(
  'https://app.example/api/workshop-orders/v1/assignment?view=roster',
)?.view, 'roster');
assert.equal(parseWosAssignmentReadQuery(
  'https://app.example/api/workshop-orders/v1/assignment',
), null);

const validWorker = parseWosAssignmentOperation({
  action: 'SAVE_WORKER',
  requestId: '81000000-0000-4000-8000-000000000001',
  workerId: null,
  employeeName: '合成机长',
  employeeCode: 'W-001',
  workerRole: 'MACHINE_OPERATOR',
  isActive: true,
  notes: null,
});
assert(validWorker);

const duplicateAssistant = parseWosAssignmentOperation({
  action: 'SAVE_ASSIGNMENT',
  requestId: '81000000-0000-4000-8000-000000000002',
  orderId: '33333333-3333-4333-8333-333333333333',
  expectedOrderVersion: 7,
  expectedVersionLabel: 'V1',
  expectedAssignmentRevision: 0,
  primaryWorkerId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  assistantWorkerIds: [
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
  ],
  changeReason: null,
});
assert.equal(duplicateAssistant, null);

assert.equal(isWosAssignmentGetResult({
  status: 'UNASSIGNED',
  order: {},
  assignment: null,
  staleAssignment: null,
  workers: [],
  history: [],
  canEdit: true,
  canManageRoster: true,
  canStart: false,
  productionStarted: false,
}), true);
assert.equal(isWosWorkerListResult({
  status: 'OK',
  canManage: true,
  workers: [{
    id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    employeeName: '合成机长',
    employeeRole: 'MACHINE_OPERATOR',
    workerRole: 'MACHINE_OPERATOR',
    isActive: true,
  }],
}), true);
assert.equal(isWosAssignmentSaveResult({
  status: 'SAVED',
  orderId: '33333333-3333-4333-8333-333333333333',
  orderVersion: 7,
  versionLabel: 'V1',
  assignmentRevision: 1,
  productionStarted: false,
  canStart: false,
}, {
  action: 'SAVE_ASSIGNMENT',
  requestId: '81000000-0000-4000-8000-000000000003',
  orderId: '33333333-3333-4333-8333-333333333333',
  expectedOrderVersion: 7,
  expectedVersionLabel: 'V1',
  expectedAssignmentRevision: 0,
  primaryWorkerId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  assistantWorkerIds: [],
  changeReason: null,
}), true);

assert(migration.includes('wos_workshop_workers'));
assert(migration.includes('wos_production_assignments'));
assert(migration.includes('wos_production_assignment_history'));
assert(migration.includes('wos_workshop_worker_events'));
assert(migration.includes('SECURITY DEFINER'));
assert(migration.includes('SET search_path = \'\''));
assert(migration.includes('WOS_ASSIGNMENT_REVISION_CONFLICT'));
assert(migration.includes('WOS_ASSIGNMENT_WORKER_STILL_ASSIGNED'));
assert(migration.includes("pg_advisory_xact_lock"));
assert(migration.includes("wos-workshop-worker-request"));
assert(migration.includes("wos-workshop-assignment-request"));
assert(migration.includes('FOR SHARE'));
assert(concurrency.includes('DEACTIVATION_FIRST_LOCK_ORDER_FAILED'));
assert(concurrency.includes('IDEMPOTENCY_CONFLICT_NOT_OBSERVED'));
assert(concurrency.includes('BOTH_CAS_REQUESTS_SUCCEEDED'));
assert(!migration.includes('UPDATE public.wos_production_orders'));
assert(!migration.includes('UPDATE public.wos_v1_m2_receipts'));
assert(!migration.includes('UPDATE public.wos_v1_start_releases'));
assert(!migration.includes('DROP TABLE'));
assert(rollback.includes('DROP FUNCTION IF EXISTS'));
assert(!rollback.includes('DROP TABLE'));
assert(inbox.includes('WorkshopRosterManager'));
assert(inbox.includes('ProductionAssignmentPanel'));
assert(inbox.includes('车间主管工作台'));
assert(office.includes('ProductionAssignmentPanel'));
assert(panel.includes('生产人员分派'));
assert(panel.includes('查看分派历史'));
assert(panel.includes('canStart=false'));

console.log('wos-v1-workshop-assignment.test.ts: PASS');
