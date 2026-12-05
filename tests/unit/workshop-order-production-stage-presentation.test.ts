import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import {
  deriveWosProductionStage,
  emptyWosProductionStageCounts,
  isWosProductionStageCounts,
  WOS_PRODUCTION_STAGE_DEFINITIONS,
  WOS_PRODUCTION_STAGE_FILTERS,
} from '../../src/lib/workshop-orders/production-stage-presentation';

assert.deepEqual(
  WOS_PRODUCTION_STAGE_DEFINITIONS.map(stage => stage.label),
  ['待接单', '资料核对', '待物料', '待排产', '待开工', '生产中', '待出货', '已完成'],
);
assert.deepEqual(
  WOS_PRODUCTION_STAGE_FILTERS.map(filter => filter.label),
  ['全部', '待接单', '资料核对', '待物料', '待排产', '待开工', '生产中', '待出货', '已完成'],
);

const normalCases = [
  ['SUBMITTED', 'PENDING_ACCEPTANCE', 1],
  ['WORKSHOP_REVIEW', 'DOCUMENT_REVIEW', 2],
  ['WAITING_MATERIAL', 'MATERIAL_PREPARATION', 3],
  ['READINESS_CHECK', 'MATERIAL_PREPARATION', 3],
  ['READY_TO_SCHEDULE', 'PENDING_SCHEDULING', 4],
  ['SCHEDULED', 'PENDING_START', 5],
  ['READY_TO_START', 'PENDING_START', 5],
  ['IN_PRODUCTION', 'PRODUCTION', 6],
  ['PRODUCTION_COMPLETED', 'PENDING_SHIPMENT', 7],
  ['READY_FOR_SHIPMENT', 'PENDING_SHIPMENT', 7],
  ['CLOSED', 'COMPLETED', 8],
] as const;

for (const [workflowStatus, stageKey, stageNumber] of normalCases) {
  const result = deriveWosProductionStage({ workflowStatus });
  assert.equal(result.stage?.key, stageKey);
  assert.equal(result.stageNumber, stageNumber);
  assert.equal(result.activeOrderList, workflowStatus !== 'CLOSED');
  assert.equal(result.completedOrderList, workflowStatus === 'CLOSED');
  assert.equal(result.needsStageConfirmation, false);
}

assert.equal(
  deriveWosProductionStage({ workflowStatus: 'READINESS_CHECK' }).subStatusLabel,
  '齐套已完成，等待受理排产',
);
assert.equal(
  deriveWosProductionStage({ workflowStatus: 'SCHEDULED' }).subStatusLabel,
  '已排产，等待开工放行',
);
assert.equal(
  deriveWosProductionStage({ workflowStatus: 'READY_TO_START' }).subStatusLabel,
  '历史已放行，未关联正式排程',
);
assert.equal(
  deriveWosProductionStage({
    workflowStatus: 'PRODUCTION_COMPLETED',
  }).subStatusLabel,
  '生产已完成',
);

for (const [originStatus, stageKey] of [
  ['SUBMITTED', 'PENDING_ACCEPTANCE'],
  ['WORKSHOP_REVIEW', 'DOCUMENT_REVIEW'],
  ['WAITING_MATERIAL', 'MATERIAL_PREPARATION'],
] as const) {
  const result = deriveWosProductionStage({
    workflowStatus: 'NEEDS_INFORMATION',
    originStatus,
  });
  assert.equal(result.stage?.key, stageKey);
  assert.equal(result.exceptionLabel, '资料退回 · 待补充');
  assert.equal(result.activeOrderList, true);
}

const unresolvedNeedsInformation = deriveWosProductionStage({
  workflowStatus: 'NEEDS_INFORMATION',
});
assert.equal(unresolvedNeedsInformation.stage, null);
assert.equal(unresolvedNeedsInformation.stageLabel, '阶段待确认');
assert.equal(unresolvedNeedsInformation.activeOrderList, true);
assert.equal(unresolvedNeedsInformation.needsStageConfirmation, true);

for (const [originStatus, stageKey] of [
  ['READINESS_CHECK', 'MATERIAL_PREPARATION'],
  ['READY_TO_START', 'PENDING_START'],
  ['IN_PRODUCTION', 'PRODUCTION'],
] as const) {
  const result = deriveWosProductionStage({
    workflowStatus: 'BLOCKED',
    originStatus,
  });
  assert.equal(result.stage?.key, stageKey);
  assert.equal(result.exceptionLabel, '已阻断');
  assert.equal(result.activeOrderList, true);
}

const unresolvedBlocked = deriveWosProductionStage({
  workflowStatus: 'BLOCKED',
  originStatus: 'UNKNOWN_SOURCE',
});
assert.equal(unresolvedBlocked.stage, null);
assert.equal(unresolvedBlocked.needsStageConfirmation, true);

const paused = deriveWosProductionStage({ workflowStatus: 'PAUSED' });
assert.equal(paused.stage?.key, 'PRODUCTION');
assert.equal(paused.exceptionLabel, '暂停生产');
assert.equal(paused.activeOrderList, true);
for (const workflowStatus of ['BLOCKED', 'NEEDS_INFORMATION']) {
  const pausedOrigin = deriveWosProductionStage({
    workflowStatus,
    originStatus: 'PAUSED',
  });
  assert.equal(pausedOrigin.stage?.key, 'PRODUCTION');
  assert.equal(pausedOrigin.stageNumber, 6);
  assert.equal(
    pausedOrigin.exceptionLabel,
    workflowStatus === 'BLOCKED'
      ? '已阻断'
      : '资料退回 · 待补充',
  );
}

const cancelled = deriveWosProductionStage({ workflowStatus: 'CANCELLED' });
assert.equal(cancelled.stage, null);
assert.equal(cancelled.activeOrderList, false);
assert.equal(cancelled.cancelledHistory, true);

const draft = deriveWosProductionStage({ workflowStatus: 'DRAFT' });
assert.equal(draft.stage, null);
assert.equal(draft.activeOrderList, false);

const unknown = deriveWosProductionStage({ workflowStatus: 'UNRECOGNIZED' });
assert.equal(unknown.stage, null);
assert.equal(unknown.activeOrderList, true);
assert.equal(unknown.needsStageConfirmation, true);

const zeroCounts = emptyWosProductionStageCounts();
assert.equal(Object.keys(zeroCounts).length, 11);
assert.equal(isWosProductionStageCounts(zeroCounts), true);
assert.equal(isWosProductionStageCounts({ ...zeroCounts, ALL: -1 }), false);
assert.equal(isWosProductionStageCounts({ ...zeroCounts, ALL: 1.5 }), false);

const migration = readFileSync(
  'supabase/migrations/20261204180000_workshop_order_system_production_stage_workspace.sql',
  'utf8',
);
const correctiveMigration = readFileSync(
  'supabase/migrations/20261205100000_workshop_order_system_production_stage_origin_fix.sql',
  'utf8',
);
const rollback = readFileSync(
  'docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_NOT_AUTHORIZED.sql',
  'utf8',
);
assert.equal(
  createHash('sha256').update(migration).digest('hex'),
  '9298e216d17605ecc0f65b1f77a8b48e6ee84f553a7b2902a031551b6cc080be',
);
assert.equal(
  createHash('sha256').update(correctiveMigration).digest('hex'),
  'a5c82cdcf6cdad4b9634d44b2e04c9ab4d44a2016062bf53679ce749ff3b0145',
);
assert.equal(
  createHash('sha256').update(rollback).digest('hex'),
  '31f2c7ed9513196be3b5776ed3a9014931c67e8562dee92c9b9e269c6694e1fe',
);
assert(migration.includes('SECURITY INVOKER'));
assert(!migration.includes('SECURITY DEFINER'));
assert(!/\b(UPDATE|DELETE|INSERT)\s+public\./i.test(migration));
assert(migration.includes("p_stage = 'ALL'"));
assert(migration.includes(
  "workflow_status NOT IN ('DRAFT', 'CLOSED', 'CANCELLED')",
));
assert(migration.includes("p_stage = 'COMPLETED'"));
assert(migration.includes("history.next_status = production_order.workflow_status"));
assert(migration.includes("v_role NOT IN ('admin', 'manager')"));
assert(migration.includes('OWNER_FILTER_FORBIDDEN'));
assert(migration.includes('GRANT EXECUTE ON FUNCTION public.wos_v1_production_order_workspace'));
assert(correctiveMigration.includes('SECURITY INVOKER'));
assert(!correctiveMigration.includes('SECURITY DEFINER'));
assert(!/\b(UPDATE|DELETE|INSERT)\s+public\./i.test(correctiveMigration));
assert.equal(
  (correctiveMigration.match(
    /history\.previous_status IS DISTINCT FROM history\.next_status/g,
  ) || []).length,
  2,
);
assert(!correctiveMigration.includes(
  "NULLIF(btrim(history.previous_status), '') IS NOT NULL",
));
assert(rollback.includes(
  "current_setting(\n    'wos_v1.production_stage_workspace_rollback_authorized',\n    true\n  ) IS DISTINCT FROM 'yes'",
));

const component = readFileSync(
  'src/components/workshop-orders/ProductionStageProgress.tsx',
  'utf8',
);
assert(component.includes('aria-label="订单业务流程阶段"'));
assert(component.includes('aria-valuetext'));
assert(component.includes('第 ${currentNumber} / 8 阶段'));
assert(!component.includes('生产完成率'));

const inbox = readFileSync(
  'src/components/workshop-orders/ProductionWorkshopInbox.tsx',
  'utf8',
);
const office = readFileSync(
  'src/components/workshop-orders/ProductionOfficeOrders.tsx',
  'utf8',
);
const projectLibrary = readFileSync(
  'src/components/workshop-orders/ManufacturingProjectLibrary.tsx',
  'utf8',
);
const manufacturingRoute = readFileSync(
  'src/app/api/workshop-orders/v1/manufacturing-projects/route.ts',
  'utf8',
);
assert(inbox.includes('WOS_PRODUCTION_STAGE_FILTERS'));
assert(inbox.includes('setSelectedStage'));
assert(inbox.includes('ProductionStageProgress'));
assert(inbox.includes('unknownStageCount'));
assert(office.includes('ProductionStageProgress'));
assert(projectLibrary.includes('ProductionStageProgress'));
assert(manufacturingRoute.includes('wos_v1_production_stage_origins'));
assert(manufacturingRoute.includes('resolveWosV1QaAppRuntime'));

console.log('WOS_PRODUCTION_STAGE_MAPPING=PASS');
console.log('WOS_PRODUCTION_STAGE_EXCEPTIONS=PASS');
console.log('WOS_PRODUCTION_STAGE_RPC_SECURITY=PASS');
