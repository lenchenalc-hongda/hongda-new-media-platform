#!/usr/bin/env node

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { writeFileSync, mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { createClient } from '@supabase/supabase-js';

const PROJECT_REF = 'xulmpqaknlwqqculbsek';
const SUPABASE_URL = `https://${PROJECT_REF}.supabase.co`;
const ANON_KEY = process.env.WOS_QA_ANON_KEY || '';
const SERVICE_ROLE_KEY = process.env.WOS_QA_SERVICE_ROLE_KEY || '';
const ORDER_A_ID = process.env.WOS_SCHEDULING_QA_ORDER_A || '';
const ORDER_B_ID = process.env.WOS_SCHEDULING_QA_ORDER_B || '';
const EVIDENCE_PATH =
  process.env.WOS_SCHEDULING_QA_EVIDENCE
  || 'output/uat/WOS_V1_FORMAL_SCHEDULING_QA_UAT_20261205.json';
const SCHEDULE_DAY_OFFSET = Number(
  process.env.WOS_SCHEDULING_QA_DAY_OFFSET || '60',
);
const PREPARE_ONLY =
  process.env.WOS_SCHEDULING_QA_PREPARE_ONLY === 'true';
const PREPARE_ORDER_A_ONLY =
  process.env.WOS_SCHEDULING_QA_PREPARE_ORDER_A_ONLY === 'true';
const START_VERSION_A = Number(
  process.env.WOS_SCHEDULING_QA_START_VERSION_A || '7',
);
const START_VERSION_B = Number(
  process.env.WOS_SCHEDULING_QA_START_VERSION_B || '7',
);

if (!ANON_KEY || !SERVICE_ROLE_KEY) {
  throw new Error('WOS_SCHEDULING_QA_KEYS_REQUIRED');
}
assert.match(ORDER_A_ID, /^[0-9a-f-]{36}$/i);
assert.match(ORDER_B_ID, /^[0-9a-f-]{36}$/i);
assert.notEqual(ORDER_A_ID, ORDER_B_ID);

function keychainSession(service) {
  const hex = execFileSync(
    'security',
    ['find-generic-password', '-s', service, '-w'],
    { encoding: 'utf8' },
  ).trim();
  return JSON.parse(Buffer.from(hex, 'hex').toString('utf8'));
}

async function refreshIdentity(serviceAdmin, service) {
  const stored = keychainSession(service);
  const client = createClient(SUPABASE_URL, ANON_KEY, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  });
  let refreshed = await client.auth.refreshSession({
    refresh_token: stored.refresh_token,
  });
  if (refreshed.error) {
    const link = await serviceAdmin.auth.admin.generateLink({
      type: 'magiclink',
      email: stored.email,
    });
    if (link.error || !link.data.properties?.hashed_token) {
      throw new Error('WOS_SCHEDULING_QA_MAGIC_LINK_FAILED:' + service);
    }
    refreshed = await client.auth.verifyOtp({
      token_hash: link.data.properties.hashed_token,
      type: 'magiclink',
    });
  }
  if (refreshed.error || !refreshed.data.session?.access_token) {
    throw new Error('WOS_SCHEDULING_QA_IDENTITY_REFRESH_FAILED:' + service);
  }
  const session = refreshed.data.session;
  const actorClient = createClient(SUPABASE_URL, ANON_KEY, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
    global: {
      headers: {
        Authorization: `Bearer ${session.access_token}`,
      },
    },
  });
  const profile = await actorClient.from('profiles')
    .select('id,org_id,role,is_active,full_name')
    .eq('user_id', session.user.id)
    .eq('is_active', true)
    .maybeSingle();
  if (profile.error || !profile.data) {
    throw new Error('WOS_SCHEDULING_QA_PROFILE_UNAVAILABLE:' + service);
  }
  return {
    service,
    client: actorClient,
    profile: profile.data,
    accessToken: session.access_token,
  };
}

function requestId(seed) {
  return randomUUID();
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

async function expectDenied(client, name, args) {
  const result = await client.rpc(name, args);
  assert(result.error, `${name} unexpectedly succeeded`);
  assert(
    result.error.code === '42501'
      || result.error.code === 'PT409'
      || /FORBIDDEN|NOT_AUTHORIZED|NOT_FOUND/i.test(result.error.message),
    `${name} returned an unexpected denial: ${result.error.message}`,
  );
}

function note(label) {
  return `QA synthetic formal scheduling ${label}.`;
}

async function completeM2(
  officeActor,
  operatorActor,
  orderId,
  startVersion,
  excludedImageIds = [],
) {
  let version = startVersion;
  const materials = [
    ['FILM', 'ARRIVED'],
    ['FIXTURE', 'ARRIVED'],
    ['INCOMING_MATERIAL', 'ARRIVED'],
    ['SIGNED_SAMPLE', 'PHYSICAL_SAMPLE_RECEIVED'],
  ];
  for (const [resourceType, resourceStatus] of materials) {
    const payload = {
      productionVersionLabel: 'V2',
      note: note(`${resourceType} arrival`),
      resourceType,
      resourceStatus,
      arrivedAt: new Date(Date.now() - 120_000).toISOString(),
      physicalCheckAttested: true,
    };
    if (resourceType === 'INCOMING_MATERIAL') {
      payload.quantityExpected = 120;
      payload.quantityArrived = 120;
    }
    const result = await rpc(operatorActor, 'wos_v1_m2_action', {
      p_order_id: orderId,
      p_expected_version: version,
      p_request_id: requestId('material'),
      p_action: 'MATERIAL_RECORD',
      p_payload: payload,
    });
    assert.equal(result.status, 'APPLIED');
    version += 1;
  }

  const images = await officeActor.from('wos_reference_images')
    .select('id,category,version_label,image_status,superseded_at')
    .eq('entity_id', orderId)
    .eq('version_label', 'V2')
    .eq('image_status', 'READY');
  assert(!images.error, 'QA image list failed');
  const excluded = new Set(excludedImageIds);
  const selectedImages = [];
  for (const category of [
    'PRODUCT',
    'FILM_PATTERN',
    'CUSTOMER_APPROVED_SAMPLE',
    'SIGNED_SAMPLE',
  ]) {
    const image = images.data
      ?.filter(row => row.category === category && !excluded.has(row.id))
      .sort((left, right) => String(left.id).localeCompare(String(right.id)))[0];
    assert(image, `QA replacement image missing for ${category}`);
    selectedImages.push(image);
  }
  const selected = await rpc(officeActor, 'wos_v1_m2_action', {
    p_order_id: orderId,
    p_expected_version: version,
    p_request_id: requestId('baseline-select'),
    p_action: 'BASELINE_SELECT',
    p_payload: {
      productionVersionLabel: 'V2',
      note: note('baseline selection'),
      imageIds: selectedImages.map(image => image.id),
    },
  });
  assert.equal(selected.status, 'APPLIED');
  version += 1;

  const office = await rpc(officeActor, 'wos_v1_m2_action', {
    p_order_id: orderId,
    p_expected_version: version,
    p_request_id: requestId('baseline-office'),
    p_action: 'BASELINE_OFFICE_CONFIRM',
    p_payload: {
      productionVersionLabel: 'V2',
      note: note('Office baseline confirmation'),
      baselineId: selected.baselineId,
    },
  });
  assert.equal(office.status, 'APPLIED');
  version += 1;

  const workshop = await rpc(operatorActor, 'wos_v1_m2_action', {
    p_order_id: orderId,
    p_expected_version: version,
    p_request_id: requestId('baseline-workshop'),
    p_action: 'BASELINE_WORKSHOP_CONFIRM',
    p_payload: {
      productionVersionLabel: 'V2',
      note: note('Workshop baseline confirmation'),
      baselineId: selected.baselineId,
    },
  });
  assert.equal(workshop.status, 'APPLIED');
  version += 1;

  const final = await rpc(operatorActor, 'wos_v1_m2_action', {
    p_order_id: orderId,
    p_expected_version: version,
    p_request_id: requestId('final-readiness'),
    p_action: 'FINAL_READINESS_CONFIRM',
    p_payload: {
      productionVersionLabel: 'V2',
      note: note('final readiness confirmation'),
      baselineId: selected.baselineId,
      physicalCheckAttested: true,
      filmArrivedAt: new Date(Date.now() - 360_000).toISOString(),
      fixtureArrivedAt: new Date(Date.now() - 300_000).toISOString(),
      incomingArrivedAt: new Date(Date.now() - 240_000).toISOString(),
      signedSampleArrivedAt: new Date(Date.now() - 180_000).toISOString(),
      quantityExpected: 120,
      quantityArrived: 120,
    },
  });
  assert.equal(final.status, 'APPLIED');
  assert.equal(final.workflowStatus, 'READINESS_CHECK');
  assert.equal(final.canStart, false);

  return {
    baselineId: selected.baselineId,
    version: final.version,
    finalRequestId: final.requestId,
    selectedImageIds: selectedImages.map(image => image.id),
  };
}

function futureShanghaiAt(dayOffset, hour) {
  const local = new Date(Date.now() + 8 * 60 * 60 * 1000);
  local.setUTCDate(local.getUTCDate() + dayOffset);
  return new Date(
    Date.UTC(
      local.getUTCFullYear(),
      local.getUTCMonth(),
      local.getUTCDate(),
      hour - 8,
      0,
      0,
    ),
  ).toISOString();
}

const evidence = {
  status: 'RUNNING',
  projectRef: PROJECT_REF,
  startedAt: new Date().toISOString(),
  orderA: ORDER_A_ID,
  orderB: ORDER_B_ID,
  checks: {},
};

try {
  const service = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  });
  const admin = await refreshIdentity(
    service,
    'WOS_V1_QA_IDENTITY_OFFICE_ADMIN',
  );
  const operator = await refreshIdentity(
    service,
    'WOS_V1_QA_IDENTITY_OPERATOR',
  );
  const manager = await refreshIdentity(
    service,
    'WOS_V1_QA_IDENTITY_INDEPENDENT_MANAGER',
  );
  const viewer = await refreshIdentity(
    service,
    'WOS_V1_QA_IDENTITY_VIEWER',
  );
  const crossOrg = await refreshIdentity(
    service,
    'WOS_V1_QA_IDENTITY_CROSS_ORG_MANAGER',
  );

  assert.equal(admin.profile.org_id, operator.profile.org_id);
  assert.equal(admin.profile.org_id, manager.profile.org_id);
  assert.equal(admin.profile.org_id, viewer.profile.org_id);
  assert.notEqual(admin.profile.org_id, crossOrg.profile.org_id);
  evidence.checks.identities = 'PASS';

  const m2A = await completeM2(
    admin.client,
    operator.client,
    ORDER_A_ID,
    START_VERSION_A,
  );
  const m2B = PREPARE_ORDER_A_ONLY
    ? null
    : await completeM2(
        admin.client,
        operator.client,
        ORDER_B_ID,
        START_VERSION_B,
      );
  evidence.checks.m2BusinessFlow = 'PASS';

  if (!PREPARE_ONLY) {
    const receiptA = await service.from('wos_v1_m2_receipts')
    .select('request_id,receipt_digest,result_json')
    .eq('request_id', m2A.finalRequestId)
    .single();
  assert(!receiptA.error);
  const receiptDigestBefore = receiptA.data.receipt_digest;

  await expectDenied(operator.client, 'wos_v1_accept_for_scheduling', {
    p_order_id: ORDER_A_ID,
    p_expected_version: m2A.version,
    p_request_id: requestId('operator-accept-denied'),
    p_baseline_id: m2A.baselineId,
    p_note: null,
  });
  evidence.checks.operatorAcceptDenied = 'PASS';

  const acceptA = await rpc(manager.client, 'wos_v1_accept_for_scheduling', {
    p_order_id: ORDER_A_ID,
    p_expected_version: m2A.version,
    p_request_id: requestId('accept-a'),
    p_baseline_id: m2A.baselineId,
    p_note: 'N'.repeat(500),
  });
  const acceptB = await rpc(manager.client, 'wos_v1_accept_for_scheduling', {
    p_order_id: ORDER_B_ID,
    p_expected_version: m2B.version,
    p_request_id: requestId('accept-b'),
    p_baseline_id: m2B.baselineId,
    p_note: null,
  });
  assert.equal(acceptA.workflowStatus, 'READY_TO_SCHEDULE');
  assert.equal(acceptB.workflowStatus, 'READY_TO_SCHEDULE');
  evidence.checks.managerAcceptance = 'PASS';

  const machine = await rpc(manager.client, 'wos_v1_schedule_save_machine', {
    p_machine_id: null,
    p_machine_name: `QA Formal Scheduling ${Date.now()}`,
    p_machine_code: `QA-FORMAL-${Date.now()}`,
    p_is_active: true,
    p_capacity_per_hour: 500,
    p_weekdays: [1, 2, 3, 4, 5, 6, 7],
    p_local_start_time: '09:00:00',
    p_local_end_time: '18:00:00',
    p_request_id: requestId('machine'),
  });
  assert.equal(machine.status, 'SAVED');
  evidence.machineId = machine.machine.id;
  evidence.checks.machineConfiguration = 'PASS';
  await expectDenied(operator.client, 'wos_v1_schedule_save_machine', {
    p_machine_id: null,
    p_machine_name: 'QA Operator Forbidden Machine',
    p_machine_code: 'QA-OPERATOR-DENIED',
    p_is_active: true,
    p_capacity_per_hour: 100,
    p_weekdays: [1, 2, 3, 4, 5, 6, 7],
    p_local_start_time: '09:00:00',
    p_local_end_time: '18:00:00',
    p_request_id: requestId('operator-machine-denied'),
  });
  evidence.checks.operatorMachineConfigDenied = 'PASS';

  const workers = await rpc(manager.client, 'wos_v1_schedule_worker_list');
  assert(workers.workers.length >= 2);
  const workerA = workers.workers[0].id;
  const workerB = workers.workers[1].id;

  const startA = futureShanghaiAt(SCHEDULE_DAY_OFFSET, 9);
  const endA = futureShanghaiAt(SCHEDULE_DAY_OFFSET, 10);
  const publishA = await rpc(
    operator.client,
    'wos_v1_publish_schedule_revision',
    {
      p_order_id: ORDER_A_ID,
      p_expected_version: acceptA.version,
      p_request_id: requestId('publish-a'),
      p_machine_id: machine.machine.id,
      p_scheduled_start: startA,
      p_scheduled_end: endA,
      p_primary_worker_id: workerA,
      p_assistant_worker_ids: [],
      p_planned_quantity: 120,
      p_note: null,
    },
  );
  assert.equal(publishA.workflowStatus, 'SCHEDULED');
  assert.equal(publishA.scheduleRevision, 1);
  evidence.checks.operatorPublish = 'PASS';

  await assert.rejects(
    rpc(operator.client, 'wos_v1_publish_schedule_revision', {
      p_order_id: ORDER_B_ID,
      p_expected_version: acceptB.version,
      p_request_id: requestId('machine-conflict'),
      p_machine_id: machine.machine.id,
      p_scheduled_start: startA,
      p_scheduled_end: endA,
      p_primary_worker_id: workerB,
      p_assistant_worker_ids: [],
      p_planned_quantity: 120,
      p_note: null,
    }),
    /MACHINE_TIME_CONFLICT|CONCURRENT_CONFLICT/,
  );
  evidence.checks.crossOrderMachineConflict = 'PASS';

  const reschedule = await rpc(
    operator.client,
    'wos_v1_reschedule_schedule_revision',
    {
      p_order_id: ORDER_A_ID,
      p_expected_version: publishA.version,
      p_expected_schedule_revision: 1,
      p_request_id: requestId('reschedule-a'),
      p_machine_id: machine.machine.id,
      p_scheduled_start: futureShanghaiAt(SCHEDULE_DAY_OFFSET, 10),
      p_scheduled_end: futureShanghaiAt(SCHEDULE_DAY_OFFSET, 11),
      p_primary_worker_id: workerA,
      p_assistant_worker_ids: [],
      p_planned_quantity: 120,
      p_note: 'QA synthetic reschedule reason.',
    },
  );
  assert.equal(reschedule.scheduleRevision, 2);

  const adjacent = await rpc(
    operator.client,
    'wos_v1_publish_schedule_revision',
    {
      p_order_id: ORDER_B_ID,
      p_expected_version: acceptB.version,
      p_request_id: requestId('adjacent-b'),
      p_machine_id: machine.machine.id,
      p_scheduled_start: futureShanghaiAt(SCHEDULE_DAY_OFFSET, 11),
      p_scheduled_end: futureShanghaiAt(SCHEDULE_DAY_OFFSET, 12),
      p_primary_worker_id: workerB,
      p_assistant_worker_ids: [],
      p_planned_quantity: 120,
      p_note: null,
    },
  );
  assert.equal(adjacent.workflowStatus, 'SCHEDULED');
  evidence.checks.rescheduleAndAdjacent = 'PASS';

  await expectDenied(viewer.client, 'wos_v1_accept_for_scheduling', {
    p_order_id: ORDER_A_ID,
    p_expected_version: reschedule.version,
    p_request_id: requestId('viewer-accept-denied'),
    p_baseline_id: m2A.baselineId,
    p_note: null,
  });
  await expectDenied(crossOrg.client, 'wos_v1_accept_for_scheduling', {
    p_order_id: ORDER_A_ID,
    p_expected_version: reschedule.version,
    p_request_id: requestId('cross-org-accept-denied'),
    p_baseline_id: m2A.baselineId,
    p_note: null,
  });
  evidence.checks.viewerAndCrossOrgDenied = 'PASS';

  const invalidated = await service.from('wos_verified_image_proofs')
    .update({
      verified_sha256: 'f'.repeat(64),
      verified_at: new Date(Date.now() - 60_000).toISOString(),
      expires_at: new Date(Date.now() + 10 * 60_000).toISOString(),
    })
    .eq('image_id', m2A.selectedImageIds[0]);
  assert(
    !invalidated.error,
    invalidated.error?.message || 'QA proof invalidation failed',
  );

  const orderAAfter = await rpc(manager.client, 'wos_v1_schedule_order_get', {
    p_order_id: ORDER_A_ID,
  });
  assert.equal(orderAAfter.order.workflowStatus, 'WAITING_MATERIAL');
  assert.equal(orderAAfter.currentSchedule, null);
  assert(
    orderAAfter.history.some(revision =>
      revision.revision === 2 && revision.status === 'CANCELLED'),
  );
  const activeResources = await service
    .from('wos_production_schedule_resources')
    .select('id', { count: 'exact', head: true })
    .eq('order_id', ORDER_A_ID)
    .eq('status', 'ACTIVE');
  assert.equal(activeResources.count, 0);
  const cancelledAcceptance = await service
    .from('wos_v1_scheduling_acceptances')
    .select('note,cancel_reason,status')
    .eq('order_id', ORDER_A_ID)
    .eq('status', 'CANCELLED')
    .order('created_at', { ascending: false })
    .limit(1)
    .single();
  assert(!cancelledAcceptance.error);
  assert.equal(cancelledAcceptance.data.note.length, 500);
  assert.equal(typeof cancelledAcceptance.data.cancel_reason, 'string');
  evidence.checks.longAcceptanceNotePreserved = 'PASS';
  evidence.checks.invalidationReleasesResources = 'PASS';

  const receiptAfter = await service.from('wos_v1_m2_receipts')
    .select('receipt_digest')
    .eq('request_id', m2A.finalRequestId)
    .single();
  assert.equal(receiptAfter.data?.receipt_digest, receiptDigestBefore);
  evidence.checks.m2EvidenceContinuity = 'PASS';

  const assignment = await operator.client.rpc(
    'wos_v1_workshop_assignment_get',
    { p_order_id: ORDER_B_ID },
  );
  assert(!assignment.error);
  assert.equal(assignment.data.status, 'CURRENT');
  evidence.checks.assignmentContinuity = 'PASS';

  const orderAAfterInvalidation = await rpc(
    manager.client,
    'wos_v1_schedule_order_get',
    { p_order_id: ORDER_A_ID },
  );
  const recoveredM2 = await completeM2(
    admin.client,
    operator.client,
    ORDER_A_ID,
    orderAAfterInvalidation.order.version,
    m2A.selectedImageIds,
  );
  const reaccept = await rpc(manager.client, 'wos_v1_accept_for_scheduling', {
    p_order_id: ORDER_A_ID,
    p_expected_version: recoveredM2.version,
    p_request_id: requestId('reaccept-a'),
    p_baseline_id: recoveredM2.baselineId,
    p_note: null,
  });
  const republish = await rpc(
    operator.client,
    'wos_v1_publish_schedule_revision',
    {
      p_order_id: ORDER_A_ID,
      p_expected_version: reaccept.version,
      p_request_id: requestId('republish-a'),
      p_machine_id: machine.machine.id,
      p_scheduled_start: futureShanghaiAt(SCHEDULE_DAY_OFFSET + 1, 9),
      p_scheduled_end: futureShanghaiAt(SCHEDULE_DAY_OFFSET + 1, 10),
      p_primary_worker_id: workerA,
      p_assistant_worker_ids: [],
      p_planned_quantity: 120,
      p_note: null,
    },
  );
  const recoveredDetail = await rpc(
    manager.client,
    'wos_v1_schedule_order_get',
    { p_order_id: ORDER_A_ID },
  );
  assert.equal(republish.workflowStatus, 'SCHEDULED');
  assert.equal(recoveredDetail.currentSchedule?.id, republish.schedule.id);
  assert.equal(
    recoveredDetail.history.filter(revision =>
      revision.status === 'CURRENT').length,
    1,
  );
  assert.equal(
    recoveredDetail.history.some(revision =>
      revision.revision === 2 && revision.status === 'CANCELLED'),
    true,
  );
  assert.equal(
    recoveredDetail.history.some(revision =>
      revision.revision === republish.scheduleRevision
      && revision.status === 'CURRENT'),
    true,
  );
  evidence.checks.invalidateRecoverReacceptRepublish = 'PASS';

    evidence.receiptDigestSha256 = createHash('sha256')
      .update(receiptDigestBefore)
      .digest('hex');
  }
  evidence.status = 'PASS';
  evidence.finishedAt = new Date().toISOString();
} catch (error) {
  evidence.status = 'FAIL';
  evidence.finishedAt = new Date().toISOString();
  evidence.error = {
    message: error instanceof Error ? error.message : String(error),
    code: error?.code ?? null,
  };
  throw error;
} finally {
  mkdirSync(dirname(EVIDENCE_PATH), { recursive: true });
  writeFileSync(EVIDENCE_PATH, JSON.stringify(evidence, null, 2));
}

console.log(JSON.stringify({
  status: evidence.status,
  orderA: evidence.orderA,
  orderB: evidence.orderB,
  machineId: evidence.machineId,
  checks: evidence.checks,
}, null, 2));
