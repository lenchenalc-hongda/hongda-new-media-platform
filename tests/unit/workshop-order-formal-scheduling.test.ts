import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {
  isWosMachineSaveResult,
  isWosScheduleBoardResult,
  isWosScheduleOrderResult,
  isWosSchedulePreviewResult,
  isWosSchedulingMutationResult,
  parseWosSchedulingOperation,
  parseWosSchedulingReadQuery,
  sameWosInstant,
  shanghaiLocalToIso,
  wosSchedulingOperationRoleAllowed,
  type WosAcceptForSchedulingOperation,
  type WosPreviewScheduleOperation,
  type WosPublishScheduleOperation,
  type WosSaveMachineOperation,
} from '../../src/lib/workshop-orders/scheduling-contract';
import { deriveWosProductionStage } from '../../src/lib/workshop-orders/production-stage-presentation';

const machineRequest: WosSaveMachineOperation = {
  operation: 'SAVE_MACHINE',
  requestId: '10000000-0000-4000-8000-000000000001',
  machineId: null,
  machineName: 'QA 合成印刷机',
  machineCode: 'QA-PRESS',
  isActive: true,
  capacityPerHour: 1000,
  windows: [1, 2, 3, 4, 5].map(weekday => ({
    weekday,
    localStartTime: '09:00',
    localEndTime: '18:00',
  })),
  expectedConfigurationRevision: null,
};
assert.deepEqual(
  parseWosSchedulingOperation(machineRequest),
  machineRequest,
);
assert.equal(parseWosSchedulingOperation({
  ...machineRequest,
  windows: [
    machineRequest.windows[0],
    machineRequest.windows[0],
  ],
}), null);
assert.equal(parseWosSchedulingOperation({
  ...machineRequest,
  windows: [{
    weekday: 1,
    localStartTime: '13:00',
    localEndTime: '18:00',
  }, {
    weekday: 1,
    localStartTime: '09:00',
    localEndTime: '14:00',
  }],
}), null);

const acceptRequest: WosAcceptForSchedulingOperation = {
  operation: 'ACCEPT_FOR_SCHEDULING',
  requestId: '10000000-0000-4000-8000-000000000002',
  orderId: '20000000-0000-4000-8000-000000000001',
  expectedVersion: 15,
  baselineId: '30000000-0000-4000-8000-000000000001',
  note: '经理受理排产',
};
assert.deepEqual(parseWosSchedulingOperation(acceptRequest), acceptRequest);

const publishRequest: WosPublishScheduleOperation = {
  operation: 'PUBLISH_SCHEDULE',
  requestId: '10000000-0000-4000-8000-000000000003',
  orderId: '20000000-0000-4000-8000-000000000001',
  expectedVersion: 16,
  machineId: '40000000-0000-4000-8000-000000000001',
  expectedConfigurationRevision: 1,
  scheduleDate: '2026-12-08',
  startTime: '09:00',
  primaryWorkerId: '50000000-0000-4000-8000-000000000001',
  assistantWorkerIds: [],
  plannedQuantity: 100,
};
assert.deepEqual(parseWosSchedulingOperation(publishRequest), publishRequest);

const previewRequest: WosPreviewScheduleOperation = {
  operation: 'PREVIEW_SCHEDULE',
  requestId: publishRequest.requestId,
  orderId: publishRequest.orderId,
  expectedVersion: publishRequest.expectedVersion,
  machineId: publishRequest.machineId,
  scheduleDate: publishRequest.scheduleDate,
  startTime: publishRequest.startTime,
  primaryWorkerId: publishRequest.primaryWorkerId,
  assistantWorkerIds: publishRequest.assistantWorkerIds,
  plannedQuantity: publishRequest.plannedQuantity,
};
assert.deepEqual(parseWosSchedulingOperation(previewRequest), previewRequest);
assert.equal(parseWosSchedulingOperation({
  ...publishRequest,
  assistantWorkerIds: [publishRequest.primaryWorkerId],
}), null);
assert.equal(parseWosSchedulingOperation({
  ...publishRequest,
  scheduleDate: '2026-02-29',
}), null);
assert.equal(shanghaiLocalToIso('2026-12-08', '09:00'), '2026-12-08T01:00:00.000Z');
assert.equal(shanghaiLocalToIso('2026-02-29', '09:00'), null);
assert.equal(
  sameWosInstant('2027-02-28T23:30:00+00:00', '2027-02-28T23:30:00.000Z'),
  true,
);

assert.equal(wosSchedulingOperationRoleAllowed(acceptRequest, 'manager'), true);
assert.equal(wosSchedulingOperationRoleAllowed(acceptRequest, 'operator'), false);
assert.equal(wosSchedulingOperationRoleAllowed(publishRequest, 'operator'), true);
assert.equal(wosSchedulingOperationRoleAllowed(previewRequest, 'operator'), true);
assert.equal(wosSchedulingOperationRoleAllowed(publishRequest, 'sales'), false);
assert.equal(wosSchedulingOperationRoleAllowed(machineRequest, 'admin'), true);
assert.equal(wosSchedulingOperationRoleAllowed(machineRequest, 'operator'), false);

assert.equal(parseWosSchedulingReadQuery(
  'https://example.test/api/scheduling?view=order&orderId='
    + acceptRequest.orderId,
)?.view, 'order');
assert.equal(parseWosSchedulingReadQuery(
  'https://example.test/api/scheduling?view=order',
), null);
assert.equal(parseWosSchedulingReadQuery(
  'https://example.test/api/scheduling?view=board&orderId='
    + acceptRequest.orderId,
), null);

assert.equal(isWosMachineSaveResult({
  status: 'SAVED',
  machine: { id: '90000000-0000-4000-8000-000000000001' },
  canStart: false,
}, machineRequest), true);
assert.equal(isWosMachineSaveResult({
  status: 'SAVED',
  machine: { id: '90000000-0000-4000-8000-000000000001' },
  canStart: true,
}, machineRequest), false);

assert.equal(isWosSchedulingMutationResult({
  status: 'APPLIED',
  orderId: acceptRequest.orderId,
  requestId: acceptRequest.requestId,
  version: 16,
  workflowStatus: 'READY_TO_SCHEDULE',
  baselineId: acceptRequest.baselineId,
  productionStarted: false,
  canStart: false,
}, acceptRequest), true);

assert.equal(isWosSchedulingMutationResult({
  status: 'APPLIED',
  orderId: publishRequest.orderId,
  requestId: publishRequest.requestId,
  version: 17,
  workflowStatus: 'SCHEDULED',
  scheduleRevision: 1,
  productionStarted: false,
  canStart: false,
}, publishRequest), true);
assert.equal(isWosSchedulingMutationResult({
  status: 'APPLIED',
  orderId: publishRequest.orderId,
  requestId: publishRequest.requestId,
  version: 17,
  workflowStatus: 'SCHEDULED',
  scheduleRevision: 2,
  productionStarted: false,
  canStart: false,
}, publishRequest), true);
assert.equal(isWosSchedulingMutationResult({
  status: 'APPLIED',
  orderId: publishRequest.orderId,
  requestId: publishRequest.requestId,
  version: 18,
  workflowStatus: 'SCHEDULED',
  scheduleRevision: 2,
  productionStarted: false,
  canStart: false,
}, publishRequest), false);

assert.equal(isWosSchedulePreviewResult({
  status: 'OK',
  schedulable: true,
  orderId: publishRequest.orderId,
  expectedVersion: publishRequest.expectedVersion,
  workflowStatus: 'READY_TO_SCHEDULE',
  machine: {
    id: publishRequest.machineId,
    machineName: '19号机',
    machineCode: '19',
    configurationRevision: 1,
  },
  primaryWorkerId: publishRequest.primaryWorkerId,
  assistantWorkerIds: [],
  plannedQuantity: publishRequest.plannedQuantity,
  plan: {
    requestedStart: '2026-12-08T01:00:00.000Z',
    scheduledStart: '2026-12-08T01:00:00.000Z',
    scheduledEnd: '2026-12-08T10:00:00.000Z',
    startAdjusted: false,
    startAdjustmentReason: null,
    requiredMinutes: 540,
    effectiveMinutes: 540,
    effectiveHours: 9,
    workingDayCount: 1,
    segmentCount: 1,
    capacityPerHour: 1000,
    capacityQuantity: 9000,
    shiftCode: '2026-12-08 09:00 -> 2026-12-08 18:00',
    segments: [],
  },
  conflicts: [],
  productionStarted: false,
  canStart: false,
}, previewRequest), false);

assert.equal(isWosScheduleBoardResult({
  status: 'OK',
  items: [],
  counts: { READY_TO_SCHEDULE: 0, SCHEDULED: 0 },
  timezone: 'Asia/Shanghai',
  capabilities: {
    canManageMachines: false,
    canPublish: false,
    canStart: false,
    productionStarted: false,
  },
}), true);
assert.equal(isWosScheduleOrderResult({
  status: 'OK',
  order: {
    id: '20000000-0000-4000-8000-000000000099',
    workflowStatus: 'READY_TO_SCHEDULE',
  },
  acceptance: null,
  currentSchedule: null,
  history: [],
  assignment: [],
  blockers: [],
  capabilities: {
    canAccept: false,
    canPublish: true,
    canReschedule: false,
    canStart: false,
    productionStarted: false,
  },
}, acceptRequest.orderId), false);

assert.equal(isWosScheduleOrderResult({
  status: 'OK',
  order: {
    id: acceptRequest.orderId,
    workflowStatus: 'READY_TO_SCHEDULE',
  },
  acceptance: null,
  currentSchedule: null,
  history: [],
  assignment: [],
  blockers: [],
  capabilities: {
    canAccept: false,
    canPublish: true,
    canReschedule: false,
    canStart: false,
    productionStarted: false,
  },
}, acceptRequest.orderId), true);

assert.equal(
  deriveWosProductionStage({ workflowStatus: 'READINESS_CHECK' })
    .subStatusLabel,
  '齐套已完成，等待受理排产',
);
assert.equal(
  deriveWosProductionStage({ workflowStatus: 'READY_TO_SCHEDULE' })
    .nextActionLabel,
  '安排整单机台、生产人员和时间',
);
assert.equal(
  deriveWosProductionStage({ workflowStatus: 'SCHEDULED' })
    .subStatusLabel,
  '已排产，等待开工放行',
);
assert.equal(
  deriveWosProductionStage({ workflowStatus: 'READY_TO_START' })
    .subStatusLabel,
  '历史已放行，未关联正式排程',
);

const schedulePage = fs.readFileSync(
  path.resolve(
    process.cwd(),
    'src/app/workshop-orders/schedule/page.tsx',
  ),
  'utf8',
);
assert.match(schedulePage, /ProductionSchedulingWorkspace/);
assert.doesNotMatch(schedulePage, /SCHEDULING_PREVIEW_FIXTURE/);
assert.doesNotMatch(schedulePage, /WorkshopSchedulePreview/);

const m2Workbench = fs.readFileSync(
  path.resolve(
    process.cwd(),
    'src/components/workshop-orders/ProductionM2Workbench.tsx',
  ),
  'utf8',
);
assert.doesNotMatch(m2Workbench, /人工放行至 READY_TO_START/);
assert.doesNotMatch(m2Workbench, /wos_v1_authorize_production_start/);

const workspace = fs.readFileSync(
  path.resolve(
    process.cwd(),
    'src/components/workshop-orders/ProductionSchedulingWorkspace.tsx',
  ),
  'utf8',
);
assert.match(workspace, /!detailLoading/);
assert.match(workspace, /orderDetail\.order\.id === selectedOrderId/);
assert.match(workspace, /localStartTime\.slice\(0, 5\)/);
assert.match(workspace, /appliedFocusedOrderId/);
assert.match(workspace, /resolveWosSchedulingSelection/);

console.log('WOS_V1_FORMAL_SCHEDULING_CONTRACT=PASS');
console.log('WOS_V1_FORMAL_SCHEDULING_ROLE_MATRIX=PASS');
console.log('WOS_V1_FORMAL_SCHEDULING_PAGE_REAL_DATA=PASS');
console.log('WOS_V1_FORMAL_SCHEDULING_START_BYPASS_UI_REMOVED=PASS');
