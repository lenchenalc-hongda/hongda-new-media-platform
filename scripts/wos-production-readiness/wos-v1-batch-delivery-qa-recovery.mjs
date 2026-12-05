#!/usr/bin/env node

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdirSync, writeFileSync } from 'node:fs';
import { createClient } from '@supabase/supabase-js';

const PROJECT_REF = 'xulmpqaknlwqqculbsek';
const SUPABASE_URL = `https://${PROJECT_REF}.supabase.co`;
const ORDER_NUMBER = 'WOS-QA-AUTOFILL-V1-20261205';
const EVIDENCE_PATH = new URL(
  '../../output/uat/WOS_V1_BATCH_DELIVERY_CORRECTIVE_QA_RECOVERY_20261205.json',
  import.meta.url,
);

function keychainValue(service) {
  return execFileSync(
    'security',
    ['find-generic-password', '-s', service, '-w'],
    { encoding: 'utf8' },
  ).trim();
}

function keychainSession(service) {
  return JSON.parse(
    Buffer.from(keychainValue(service), 'hex').toString('utf8'),
  );
}

function projectApiKeys() {
  const parsed = JSON.parse(execFileSync(
    'supabase',
    [
      'projects',
      'api-keys',
      '--project-ref',
      PROJECT_REF,
      '--output',
      'json',
    ],
    { encoding: 'utf8' },
  ));
  const anon = parsed.find(key => key.id === 'anon' || key.name === 'anon');
  const service = parsed.find(
    key => key.id === 'service_role' || key.name === 'service_role',
  );
  assert(anon?.api_key, 'QA_ANON_KEY_UNAVAILABLE');
  assert(service?.api_key, 'QA_SERVICE_ROLE_KEY_UNAVAILABLE');
  return {
    anonKey: anon.api_key,
    serviceKey: service.api_key,
  };
}

function clientOptions(accessToken) {
  return {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
    global: accessToken
      ? { headers: { Authorization: `Bearer ${accessToken}` } }
      : undefined,
  };
}

async function refreshIdentity(serviceAdmin, anonKey, serviceName) {
  const stored = keychainSession(serviceName);
  const authClient = createClient(
    SUPABASE_URL,
    anonKey,
    clientOptions(),
  );
  let refreshed = await authClient.auth.refreshSession({
    refresh_token: stored.refresh_token,
  });
  if (refreshed.error) {
    const link = await serviceAdmin.auth.admin.generateLink({
      type: 'magiclink',
      email: stored.email,
    });
    if (link.error || !link.data.properties?.hashed_token) {
      throw new Error(`WOS_QA_IDENTITY_LINK_FAILED:${serviceName}`);
    }
    refreshed = await authClient.auth.verifyOtp({
      token_hash: link.data.properties.hashed_token,
      type: 'magiclink',
    });
  }
  assert(
    !refreshed.error && refreshed.data.session?.access_token,
    `WOS_QA_IDENTITY_REFRESH_FAILED:${serviceName}`,
  );
  const session = refreshed.data.session;
  const client = createClient(
    SUPABASE_URL,
    anonKey,
    clientOptions(session.access_token),
  );
  const profile = await client.from('profiles')
    .select('id,org_id,role,is_active,full_name')
    .eq('user_id', session.user.id)
    .eq('is_active', true)
    .maybeSingle();
  assert(
    !profile.error && profile.data,
    `WOS_QA_IDENTITY_PROFILE_FAILED:${serviceName}`,
  );
  return {
    serviceName,
    client,
    profile: profile.data,
  };
}

async function rpc(client, name, args) {
  const result = await client.rpc(name, args);
  if (result.error) {
    const error = new Error(result.error.message || name);
    error.code = result.error.code;
    error.details = result.error.details;
    throw error;
  }
  return result.data;
}

async function expectDenied(client, name, args, reason) {
  const result = await client.rpc(name, args);
  assert(result.error, reason);
  return {
    function: name,
    code: result.error.code || 'UNKNOWN',
  };
}

async function single(query, reason) {
  const result = await query;
  assert(!result.error, `${reason}:${result.error?.message || 'UNKNOWN'}`);
  assert(result.data, reason);
  return result.data;
}

async function rows(query, reason) {
  const result = await query;
  assert(!result.error, `${reason}:${result.error?.message || 'UNKNOWN'}`);
  return result.data ?? [];
}

const { anonKey, serviceKey } = projectApiKeys();
const service = createClient(
  SUPABASE_URL,
  serviceKey,
  clientOptions(),
);
const manager = await refreshIdentity(
  service,
  anonKey,
  'WOS_V1_QA_IDENTITY_INDEPENDENT_MANAGER',
);
const operator = await refreshIdentity(
  service,
  anonKey,
  'WOS_V1_QA_IDENTITY_OPERATOR',
);
const viewer = await refreshIdentity(
  service,
  anonKey,
  'WOS_V1_QA_IDENTITY_VIEWER',
);
const crossOrg = await refreshIdentity(
  service,
  anonKey,
  'WOS_V1_QA_IDENTITY_CROSS_ORG_MANAGER',
);

assert.equal(manager.profile.role, 'manager');
assert.equal(operator.profile.role, 'operator');
assert.equal(viewer.profile.role, 'viewer');
assert.equal(manager.profile.org_id, operator.profile.org_id);
assert.equal(manager.profile.org_id, viewer.profile.org_id);
assert.notEqual(manager.profile.org_id, crossOrg.profile.org_id);

const order = await single(
  service.from('wos_production_orders')
    .select('*')
    .eq('order_number', ORDER_NUMBER)
    .maybeSingle(),
  'WOS_QA_ORDER_NOT_FOUND',
);
const tasks = await rows(
  service.from('wos_production_tasks')
    .select('*')
    .eq('order_id', order.id)
    .order('task_number'),
  'WOS_QA_TASKS_UNAVAILABLE',
);
const runs = await rows(
  service.from('wos_task_runs')
    .select('*')
    .eq('order_id', order.id)
    .order('run_number'),
  'WOS_QA_RUNS_UNAVAILABLE',
);
const releases = await rows(
  service.from('wos_task_releases')
    .select('*')
    .eq('order_id', order.id)
    .order('created_at'),
  'WOS_QA_RELEASES_UNAVAILABLE',
);
const reports = await rows(
  service.from('wos_task_production_reports')
    .select('*')
    .eq('order_id', order.id)
    .order('created_at'),
  'WOS_QA_REPORTS_UNAVAILABLE',
);
const insertions = await rows(
  service.from('wos_task_insertions')
    .select('*')
    .eq('order_id', order.id)
    .order('started_at'),
  'WOS_QA_INSERTIONS_UNAVAILABLE',
);

const pausedTask = tasks.find(task =>
  runs.some(run =>
    run.task_id === task.id
    && run.status === 'PAUSED'
    && run.ended_at === null
  ));
assert(pausedTask, 'WOS_QA_PAUSED_TASK_NOT_FOUND');
const originalRun = runs.find(run =>
  run.task_id === pausedTask.id
  && run.status === 'PAUSED'
  && run.ended_at === null
);
assert(originalRun, 'WOS_QA_ORIGINAL_PAUSED_RUN_NOT_FOUND');
assert.equal(pausedTask.status, 'PAUSED');
assert.equal(originalRun.machine_held, true);
assert(originalRun.started_at, 'WOS_QA_ORIGINAL_START_TIME_MISSING');
const originalStartedAt = originalRun.started_at;
const originalTaskCount = tasks.length;
const originalRunCount = runs.length;
const originalReportCount = reports.length;
const originalGoodQuantity = reports.reduce(
  (total, report) => total + Number(report.good_delta || 0),
  0,
);
const originalInsertionCount = insertions.length;

const activeInitialRelease = releases.find(release =>
  release.task_id === pausedTask.id
  && release.status === 'ACTIVE'
);
assert(activeInitialRelease, 'WOS_QA_ACTIVE_RELEASE_NOT_FOUND');

const allocations = await rows(
  service.from('wos_task_material_allocations')
    .select('*')
    .eq('task_id', pausedTask.id)
    .eq('resource_type', 'SIGNED_SAMPLE')
    .order('created_at'),
  'WOS_QA_SIGNED_SAMPLE_ALLOCATION_NOT_FOUND',
);
const allocation = allocations.find(candidate =>
  Number(candidate.allocated_quantity) - Number(candidate.returned_quantity) > 0
);
assert(allocation, 'WOS_QA_SIGNED_SAMPLE_ALLOCATION_NOT_FOUND');
const outstanding =
  Number(allocation.allocated_quantity) - Number(allocation.returned_quantity);
assert(outstanding > 0, 'WOS_QA_SIGNED_SAMPLE_NOT_OUTSTANDING');

const denialRequestIds = {
  materialReady: randomUUID(),
  prepareInsertion: randomUUID(),
};
const operatorDenials = [];
operatorDenials.push(await expectDenied(
  operator.client,
  'wos_v1_task_material_ready',
  {
    p_request_id: denialRequestIds.materialReady,
    p_task_id: pausedTask.id,
    p_physical_check_attested: true,
    p_note: 'Operator material readiness must be denied.',
  },
  'OPERATOR_MATERIAL_READY_ALLOWED',
));
const insertionCandidate = tasks.find(task => task.id !== pausedTask.id);
assert(insertionCandidate, 'WOS_QA_INSERTION_CANDIDATE_NOT_FOUND');
operatorDenials.push(await expectDenied(
  operator.client,
  'wos_v1_task_insertion_prepare',
  {
    p_request_id: denialRequestIds.prepareInsertion,
    p_root_task_id: pausedTask.id,
    p_root_run_id: originalRun.id,
    p_inserted_task_id: insertionCandidate.id,
    p_note: 'Operator insertion preparation must be denied.',
  },
  'OPERATOR_INSERTION_PREPARE_ALLOWED',
));
await expectDenied(
  viewer.client,
  'wos_v1_task_order_read',
  { p_order_id: order.id },
  'VIEWER_TASK_ORDER_READ_ALLOWED',
);
await expectDenied(
  crossOrg.client,
  'wos_v1_task_order_read',
  { p_order_id: order.id },
  'CROSS_ORG_TASK_ORDER_READ_ALLOWED',
);

const deniedReceipts = await rows(
  service.from('wos_v1_batch_delivery_receipts')
    .select('request_id,operation')
    .in('request_id', Object.values(denialRequestIds)),
  'WOS_QA_DENIAL_RECEIPT_QUERY_FAILED',
);
assert.equal(
  deniedReceipts.length,
  0,
  'OPERATOR_DENIED_ACTION_CREATED_RECEIPT',
);

const managerReadBefore = await rpc(
  manager.client,
  'wos_v1_task_order_read',
  { p_order_id: order.id },
);
assert.equal(managerReadBefore.status, 'OK');
assert.equal(managerReadBefore.stage, 'PAUSED');
const operatorReadBefore = await rpc(
  operator.client,
  'wos_v1_task_order_read',
  { p_order_id: order.id },
);
assert.equal(operatorReadBefore.status, 'OK');
assert.equal(operatorReadBefore.stage, 'PAUSED');

const returnResult = await rpc(
  manager.client,
  'wos_v1_task_material_event',
  {
    p_request_id: randomUUID(),
    p_allocation_id: allocation.id,
    p_event_type: 'RETURN',
    p_quantity: outstanding,
    p_reason: 'QA corrective recovery: return signed sample to create a gap.',
  },
);
assert(returnResult, 'WOS_QA_MATERIAL_RETURN_EMPTY');

const afterReturnTask = await single(
  service.from('wos_production_tasks')
    .select('*')
    .eq('id', pausedTask.id)
    .maybeSingle(),
  'WOS_QA_TASK_AFTER_RETURN_UNAVAILABLE',
);
assert.equal(afterReturnTask.material_ready, false);
assert.equal(afterReturnTask.status, 'PAUSED');
const afterReturnReleases = await rows(
  service.from('wos_task_releases')
    .select('*')
    .eq('task_id', pausedTask.id)
    .eq('status', 'ACTIVE'),
  'WOS_QA_RELEASES_AFTER_RETURN_UNAVAILABLE',
);
assert.equal(afterReturnReleases.length, 0);

const receiveResult = await rpc(
  manager.client,
  'wos_v1_task_material_receive',
  {
    p_request_id: randomUUID(),
    p_task_id: pausedTask.id,
    p_resource_type: 'SIGNED_SAMPLE',
    p_unit: allocation.unit,
    p_quantity: outstanding,
    p_arrived_at: new Date().toISOString(),
    p_note: 'QA corrective recovery: replacement signed sample received.',
  },
);
const replacementArrivalId =
  receiveResult?.arrivalId || receiveResult?.arrival_id;
assert(replacementArrivalId, 'WOS_QA_REPLACEMENT_ARRIVAL_ID_MISSING');

const allocateResult = await rpc(
  manager.client,
  'wos_v1_task_material_allocate',
  {
    p_request_id: randomUUID(),
    p_task_id: pausedTask.id,
    p_arrival_id: replacementArrivalId,
    p_quantity: outstanding,
    p_note: 'QA corrective recovery: replacement signed sample allocated.',
  },
);
assert(allocateResult, 'WOS_QA_REPLACEMENT_ALLOCATION_EMPTY');

const readyResult = await rpc(
  manager.client,
  'wos_v1_task_material_ready',
  {
    p_request_id: randomUUID(),
    p_task_id: pausedTask.id,
    p_physical_check_attested: true,
    p_note: 'QA corrective recovery: manager rechecked replacement material.',
  },
);
assert.notEqual(readyResult?.taskStatus, 'RELEASED');

const currentSchedule = await single(
  service.from('wos_task_schedule_revisions')
    .select('*')
    .eq('task_id', pausedTask.id)
    .eq('status', 'CURRENT')
    .maybeSingle(),
  'WOS_QA_CURRENT_SCHEDULE_NOT_FOUND',
);
const recoveryRelease = await rpc(
  manager.client,
  'wos_v1_task_release',
  {
    p_request_id: randomUUID(),
    p_task_id: pausedTask.id,
    p_schedule_revision_id: currentSchedule.id,
    p_note: 'QA corrective recovery: manager authorizes the original run.',
  },
);
assert.equal(recoveryRelease.status, 'RECOVERY_AUTHORIZED');
assert.equal(recoveryRelease.releaseKind, 'RECOVERY');
assert.equal(recoveryRelease.canResume, true);
assert.equal(recoveryRelease.productionStarted, false);

const resumeResult = await rpc(
  operator.client,
  'wos_v1_task_resume',
  {
    p_request_id: randomUUID(),
    p_task_id: pausedTask.id,
    p_run_id: originalRun.id,
    p_resumed_at: new Date().toISOString(),
    p_note: 'QA corrective recovery: operator resumes the original run.',
  },
);
assert.equal(resumeResult.releaseKind, 'RECOVERY');
assert.equal(resumeResult.actualWorkersHeld, true);

const resumedRun = await single(
  service.from('wos_task_runs')
    .select('*')
    .eq('id', originalRun.id)
    .maybeSingle(),
  'WOS_QA_RESUMED_RUN_UNAVAILABLE',
);
assert.equal(resumedRun.status, 'RUNNING');
assert.equal(resumedRun.started_at, originalStartedAt);
assert.equal(resumedRun.actual_workers_held, true);
assert.equal(resumedRun.resume_release_id, recoveryRelease.releaseId);
assert.equal(resumedRun.resume_schedule_revision_id, currentSchedule.id);

const pauseResult = await rpc(
  operator.client,
  'wos_v1_task_pause',
  {
    p_request_id: randomUUID(),
    p_task_id: pausedTask.id,
    p_run_id: originalRun.id,
    p_paused_at: new Date().toISOString(),
    p_reason: 'QA corrective recovery complete; release actual worker hold.',
  },
);
assert.equal(pauseResult.actualWorkersHeld, false);

const finalRun = await single(
  service.from('wos_task_runs')
    .select('*')
    .eq('id', originalRun.id)
    .maybeSingle(),
  'WOS_QA_FINAL_RUN_UNAVAILABLE',
);
assert.equal(finalRun.status, 'PAUSED');
assert.equal(finalRun.started_at, originalStartedAt);
assert.equal(finalRun.machine_held, true);
assert.equal(finalRun.actual_workers_held, false);
assert.equal(finalRun.resume_release_id, recoveryRelease.releaseId);

const finalTasks = await rows(
  service.from('wos_production_tasks')
    .select('*')
    .eq('order_id', order.id),
  'WOS_QA_FINAL_TASKS_UNAVAILABLE',
);
const finalRuns = await rows(
  service.from('wos_task_runs')
    .select('*')
    .eq('order_id', order.id),
  'WOS_QA_FINAL_RUNS_UNAVAILABLE',
);
const finalReports = await rows(
  service.from('wos_task_production_reports')
    .select('*')
    .eq('order_id', order.id),
  'WOS_QA_FINAL_REPORTS_UNAVAILABLE',
);
const finalInsertions = await rows(
  service.from('wos_task_insertions')
    .select('*')
    .eq('order_id', order.id),
  'WOS_QA_FINAL_INSERTIONS_UNAVAILABLE',
);
const finalReleases = await rows(
  service.from('wos_task_releases')
    .select('*')
    .eq('task_id', pausedTask.id),
  'WOS_QA_FINAL_RELEASES_UNAVAILABLE',
);

assert.equal(finalTasks.length, originalTaskCount);
assert.equal(finalRuns.length, originalRunCount);
assert.equal(finalReports.length, originalReportCount);
assert.equal(
  finalReports.reduce(
    (total, report) => total + Number(report.good_delta || 0),
    0,
  ),
  originalGoodQuantity,
);
assert.equal(finalInsertions.length, originalInsertionCount);
assert(finalReleases.some(release =>
  release.id === activeInitialRelease.id
  && release.status === 'REVOKED'
));
assert(finalReleases.some(release =>
  release.id === recoveryRelease.releaseId
  && release.release_kind === 'RECOVERY'
));

const evidence = {
  status: 'PASS',
  generatedAt: new Date().toISOString(),
  projectRef: PROJECT_REF,
  orderNumber: ORDER_NUMBER,
  orderId: order.id,
  taskId: pausedTask.id,
  originalRun: {
    id: originalRun.id,
    runNumber: originalRun.run_number,
    originalStartedAt,
    preservedStartedAt: finalRun.started_at,
    finalStatus: finalRun.status,
    machineHeld: finalRun.machine_held,
    actualWorkersHeld: finalRun.actual_workers_held,
  },
  roleDenials: {
    operatorMaterialReady: operatorDenials[0],
    operatorPrepareInsertion: operatorDenials[1],
    denialReceiptCount: deniedReceipts.length,
    viewerReadDenied: true,
    crossOrgReadDenied: true,
  },
  materialRecovery: {
    returnedQuantity: outstanding,
    replacementArrivalId,
    materialReadyRestored: true,
  },
  recoveryRelease: {
    id: recoveryRelease.releaseId,
    kind: recoveryRelease.releaseKind,
    status: recoveryRelease.status,
    scheduleRevisionId: currentSchedule.id,
  },
  preserved: {
    taskCount: finalTasks.length,
    runCount: finalRuns.length,
    reportCount: finalReports.length,
    goodQuantity: finalReports.reduce(
      (total, report) => total + Number(report.good_delta || 0),
      0,
    ),
    insertionCount: finalInsertions.length,
  },
  finalRunState: 'PAUSED_AFTER_VERIFIED_RESUME_TO_RELEASE_ACTUAL_WORKERS',
  productionStarted: false,
  productionTouched: false,
};

mkdirSync(new URL('.', EVIDENCE_PATH), { recursive: true });
writeFileSync(EVIDENCE_PATH, `${JSON.stringify(evidence, null, 2)}\n`);

console.log('WOS_V1_BATCH_DELIVERY_QA_IDENTITIES=PASS');
console.log('WOS_V1_BATCH_DELIVERY_QA_OPERATOR_MATERIAL_READY_DENIED=PASS');
console.log('WOS_V1_BATCH_DELIVERY_QA_OPERATOR_INSERTION_PREPARE_DENIED=PASS');
console.log('WOS_V1_BATCH_DELIVERY_QA_VIEWER_CROSS_ORG_DENIED=PASS');
console.log('WOS_V1_BATCH_DELIVERY_QA_MATERIAL_RECOVERY=PASS');
console.log('WOS_V1_BATCH_DELIVERY_QA_RECOVERY_RELEASE=PASS');
console.log(`WOS_V1_BATCH_DELIVERY_QA_ORIGINAL_RUN_RECOVERED=${originalRun.id}`);
console.log('WOS_V1_BATCH_DELIVERY_QA_RUN_ID_AND_START_TIME_PRESERVED=PASS');
console.log('WOS_V1_BATCH_DELIVERY_QA_ACTUAL_WORKERS_RESTORED_TO_HELD=PASS');
console.log('WOS_V1_BATCH_DELIVERY_QA_EVIDENCE=PASS');
