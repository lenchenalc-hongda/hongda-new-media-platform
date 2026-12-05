import assert from 'node:assert/strict';
import {
  handleWosSchedulingRequest,
  type WosSchedulingDataClient,
  type WosSchedulingHandlerDependencies,
} from '../../src/lib/workshop-orders/scheduling-handler';

type Row = Record<string, unknown>;
interface RpcResult { readonly data: unknown; readonly error: unknown }

const managerUser = '10000000-0000-4000-8000-000000000001';
const operatorUser = '10000000-0000-4000-8000-000000000002';
const salesUser = '10000000-0000-4000-8000-000000000003';
const missingUser = '10000000-0000-4000-8000-000000000004';
const managerProfile = '20000000-0000-4000-8000-000000000001';
const operatorProfile = '20000000-0000-4000-8000-000000000002';
const salesProfile = '20000000-0000-4000-8000-000000000003';
const organizationId = '30000000-0000-4000-8000-000000000001';
const orderId = '40000000-0000-4000-8000-000000000001';
const baselineId = '50000000-0000-4000-8000-000000000001';
const machineId = '60000000-0000-4000-8000-000000000001';
const workerId = '70000000-0000-4000-8000-000000000001';

class ProfileQuery {
  private userId: string | null = null;
  private active: boolean | null = null;
  constructor(private readonly profiles: readonly Row[]) {}
  select(): this { return this; }
  eq(column: string, value: unknown): this {
    if (column === 'user_id') this.userId = String(value);
    if (column === 'is_active') this.active = value === true;
    return this;
  }
  async maybeSingle(): Promise<RpcResult> {
    const row = this.profiles.find(profile =>
      (this.userId === null || profile.user_id === this.userId)
      && (this.active === null || profile.is_active === this.active));
    return { data: row ?? null, error: null };
  }
  then<TResult1 = RpcResult, TResult2 = never>(
    onfulfilled?: ((value: RpcResult) => TResult1 | PromiseLike<TResult1>) | null,
    onrejected?: ((reason: unknown) => TResult2 | PromiseLike<TResult2>) | null,
  ): PromiseLike<TResult1 | TResult2> {
    return this.maybeSingle().then(onfulfilled, onrejected);
  }
}

class FakeClient implements WosSchedulingDataClient {
  identityUser = managerUser;
  rpcError: { code: string; message: string } | null = null;
  invalidMutationResult = false;
  readonly calls: Array<{ name: string; args: Record<string, unknown> }> = [];
  readonly profiles: readonly Row[] = [
    {
      id: managerProfile,
      user_id: managerUser,
      org_id: organizationId,
      role: 'manager',
      is_active: true,
    },
    {
      id: operatorProfile,
      user_id: operatorUser,
      org_id: organizationId,
      role: 'operator',
      is_active: true,
    },
    {
      id: salesProfile,
      user_id: salesUser,
      org_id: organizationId,
      role: 'sales',
      is_active: true,
    },
  ];

  from(table: string): ProfileQuery {
    assert.equal(table, 'profiles');
    return new ProfileQuery(this.profiles);
  }

  async rpc(
    name: string,
    args: Record<string, unknown> = {},
  ): Promise<RpcResult> {
    this.calls.push({ name, args });
    if (this.rpcError) return { data: null, error: this.rpcError };
    if (name === 'wos_v1_schedule_machine_list') {
      return {
        data: {
          status: 'OK',
          machines: [],
          canManage: true,
          capacitySource: 'MANUAL_ESTIMATE',
          timezone: 'Asia/Shanghai',
        },
        error: null,
      };
    }
    if (name === 'wos_v1_schedule_worker_list') {
      return {
        data: { status: 'OK', workers: [] },
        error: null,
      };
    }
    if (name === 'wos_v1_schedule_board') {
      return {
        data: {
          status: 'OK',
          items: [],
          counts: { READY_TO_SCHEDULE: 0, SCHEDULED: 0 },
          timezone: 'Asia/Shanghai',
          capabilities: {
            canManageMachines: true,
            canPublish: true,
            canStart: false,
            productionStarted: false,
          },
        },
        error: null,
      };
    }
    if (name === 'wos_v1_schedule_order_get') {
      return {
        data: {
          status: 'OK',
          order: {
            id: orderId,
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
        },
        error: null,
      };
    }
    if (name === 'wos_v1_accept_for_scheduling') {
      return {
        data: this.invalidMutationResult ? {} : {
          status: 'APPLIED',
          orderId,
          requestId: args.p_request_id,
          expectedVersion: args.p_expected_version,
          version: Number(args.p_expected_version) + 1,
          workflowStatus: 'READY_TO_SCHEDULE',
          baselineId,
          productionStarted: false,
          canStart: false,
        },
        error: null,
      };
    }
    if (name === 'wos_v1_preview_schedule_revision') {
      return {
        data: {
          status: 'OK',
          schedulable: true,
          orderId,
          expectedVersion: args.p_expected_version,
          workflowStatus: 'READY_TO_SCHEDULE',
          machine: {
            id: machineId,
            machineName: '19号机',
            machineCode: '19',
            configurationRevision: 1,
          },
          primaryWorkerId: workerId,
          assistantWorkerIds: [],
          plannedQuantity: args.p_planned_quantity,
          plan: {
            requestedStart: args.p_requested_start,
            scheduledStart: args.p_requested_start,
            scheduledEnd: '2026-12-08T02:00:00.000Z',
            startAdjusted: false,
            startAdjustmentReason: null,
            requiredMinutes: 60,
            effectiveMinutes: 60,
            effectiveHours: 1,
            workingDayCount: 1,
            segmentCount: 1,
            capacityPerHour: 100,
            capacityQuantity: 100,
            shiftCode: '2026-12-08 09:00 -> 2026-12-08 10:00',
            segments: [{
              sequence: 1,
              workDate: '2026-12-08',
              weekday: 2,
              scheduledStart: args.p_requested_start,
              scheduledEnd: '2026-12-08T02:00:00.000Z',
              effectiveMinutes: 60,
              capacityPerHour: 100,
            }],
          },
          conflicts: [],
          productionStarted: false,
          canStart: false,
        },
        error: null,
      };
    }
    if (name === 'wos_v1_publish_schedule_revision_v3'
      || name === 'wos_v1_reschedule_schedule_revision_v3') {
      return {
        data: this.invalidMutationResult ? {} : {
          status: 'APPLIED',
          orderId,
          requestId: args.p_request_id,
          expectedVersion: args.p_expected_version,
          version: Number(args.p_expected_version) + 1,
          workflowStatus: 'SCHEDULED',
          scheduleRevision: 1,
          productionStarted: false,
          canStart: false,
        },
        error: null,
      };
    }
    throw new Error('UNEXPECTED_RPC_' + name);
  }
}

function dependencies(client: FakeClient): WosSchedulingHandlerDependencies {
  return {
    client,
    resolveIdentity: async () => ({ id: client.identityUser }),
  };
}

function request(
  method: 'GET' | 'POST',
  options: {
    readonly query?: string;
    readonly body?: unknown;
    readonly origin?: string | null;
    readonly header?: string | null;
  } = {},
): Request {
  const headers = new Headers({
    Accept: 'application/json',
  });
  if (options.origin !== null) {
    headers.set('Origin', options.origin ?? 'https://app.example.test');
  }
  if (method === 'POST') {
    headers.set('Content-Type', 'application/json');
    headers.set(
      'x-wos-v1-scheduling',
      options.header ?? '1',
    );
  }
  return new Request(
    'https://app.example.test/api/workshop-orders/v1/scheduling'
      + (options.query ?? ''),
    {
      method,
      headers,
      body: method === 'POST' ? JSON.stringify(options.body) : undefined,
    },
  );
}

async function body(response: Response): Promise<Row> {
  return await response.json() as Row;
}

const config = {
  adapter: 'production' as const,
  readsEnabled: true,
  writesEnabled: true,
};

const client = new FakeClient();

const resources = await handleWosSchedulingRequest(
  request('GET', { query: '?view=resources' }),
  config,
  dependencies(client),
);
assert.equal(resources.status, 200);
assert.equal((await body(resources)).code, 'OK');
assert.deepEqual(
  client.calls.map(call => call.name),
  ['wos_v1_schedule_machine_list', 'wos_v1_schedule_worker_list'],
);

client.calls.length = 0;
client.identityUser = salesUser;
const salesResources = await handleWosSchedulingRequest(
  request('GET', { query: '?view=resources' }),
  config,
  dependencies(client),
);
assert.equal(salesResources.status, 200);
const salesResourcesBody = await body(salesResources);
assert.deepEqual(
  client.calls.map(call => call.name),
  ['wos_v1_schedule_machine_list'],
);
assert.deepEqual(
  (salesResourcesBody as {
    data?: { workers?: { workers?: unknown[] } };
  }).data?.workers?.workers,
  [],
);

client.identityUser = managerUser;
client.calls.length = 0;
const board = await handleWosSchedulingRequest(
  request('GET', { query: '?view=board' }),
  config,
  dependencies(client),
);
assert.equal(board.status, 200);
assert.equal((await body(board)).code, 'OK');

client.calls.length = 0;
const accept = await handleWosSchedulingRequest(
  request('POST', {
    body: {
      operation: 'ACCEPT_FOR_SCHEDULING',
      requestId: '80000000-0000-4000-8000-000000000001',
      orderId,
      expectedVersion: 15,
      baselineId,
    },
  }),
  config,
  dependencies(client),
);
assert.equal(accept.status, 200);
assert.equal(
  (await body(accept)).code,
  'ACCEPT_FOR_SCHEDULING_VERIFIED',
);
assert.equal(client.calls[0].name, 'wos_v1_accept_for_scheduling');

client.calls.length = 0;
client.identityUser = operatorUser;
const operatorAccept = await handleWosSchedulingRequest(
  request('POST', {
    body: {
      operation: 'ACCEPT_FOR_SCHEDULING',
      requestId: '80000000-0000-4000-8000-000000000002',
      orderId,
      expectedVersion: 15,
      baselineId,
    },
  }),
  config,
  dependencies(client),
);
assert.equal(operatorAccept.status, 403);
assert.equal(client.calls.length, 0);

const publish = await handleWosSchedulingRequest(
  request('POST', {
    body: {
      operation: 'PUBLISH_SCHEDULE',
      requestId: '80000000-0000-4000-8000-000000000003',
      orderId,
      expectedVersion: 16,
      machineId,
      expectedConfigurationRevision: 1,
      scheduleDate: '2026-12-08',
      startTime: '09:00',
      primaryWorkerId: workerId,
      assistantWorkerIds: [],
      plannedQuantity: 100,
    },
  }),
  config,
  dependencies(client),
);
assert.equal(publish.status, 200);
assert.equal((await body(publish)).code, 'PUBLISH_SCHEDULE_VERIFIED');
assert.equal(client.calls[0].name, 'wos_v1_publish_schedule_revision_v3');
assert.equal(
  client.calls[0].args.p_expected_configuration_revision,
  1,
);

client.calls.length = 0;
const preview = await handleWosSchedulingRequest(
  request('POST', {
    body: {
      operation: 'PREVIEW_SCHEDULE',
      requestId: '80000000-0000-4000-8000-000000000007',
      orderId,
      expectedVersion: 16,
      machineId,
      scheduleDate: '2026-12-08',
      startTime: '09:00',
      primaryWorkerId: workerId,
      assistantWorkerIds: [],
      plannedQuantity: 100,
    },
  }),
  config,
  dependencies(client),
);
assert.equal(preview.status, 200);
assert.equal((await body(preview)).code, 'PREVIEW_SCHEDULE_VERIFIED');
assert.equal(client.calls[0].name, 'wos_v1_preview_schedule_revision');

client.identityUser = managerUser;
client.calls.length = 0;
const missingOrigin = await handleWosSchedulingRequest(
  request('POST', {
    origin: null,
    body: {
      operation: 'ACCEPT_FOR_SCHEDULING',
      requestId: '80000000-0000-4000-8000-000000000004',
      orderId,
      expectedVersion: 15,
      baselineId,
    },
  }),
  config,
  dependencies(client),
);
assert.equal(missingOrigin.status, 403);
assert.equal(client.calls.length, 0);

client.rpcError = {
  code: 'PT409',
  message: 'WOS_V1_SCHEDULE_MACHINE_TIME_CONFLICT',
};
const conflict = await handleWosSchedulingRequest(
  request('POST', {
    body: {
      operation: 'PUBLISH_SCHEDULE',
      requestId: '80000000-0000-4000-8000-000000000005',
      orderId,
      expectedVersion: 16,
      machineId,
      expectedConfigurationRevision: 1,
      scheduleDate: '2026-12-08',
      startTime: '09:00',
      primaryWorkerId: workerId,
      assistantWorkerIds: [],
      plannedQuantity: 100,
    },
  }),
  config,
  dependencies(client),
);
assert.equal(conflict.status, 409);
assert.equal(
  (await body(conflict)).code,
  'WOS_V1_SCHEDULE_MACHINE_TIME_CONFLICT',
);

client.rpcError = null;
client.invalidMutationResult = true;
const invalidResult = await handleWosSchedulingRequest(
  request('POST', {
    body: {
      operation: 'PUBLISH_SCHEDULE',
      requestId: '80000000-0000-4000-8000-000000000006',
      orderId,
      expectedVersion: 16,
      machineId,
      expectedConfigurationRevision: 1,
      scheduleDate: '2026-12-08',
      startTime: '09:00',
      primaryWorkerId: workerId,
      assistantWorkerIds: [],
      plannedQuantity: 100,
    },
  }),
  config,
  dependencies(client),
);
assert.equal(invalidResult.status, 503);
assert.equal(
  (await body(invalidResult)).code,
  'WOS_V1_SCHEDULING_RESULT_UNVERIFIED',
);

client.identityUser = missingUser;
const unauthenticatedProfile = await handleWosSchedulingRequest(
  request('GET', { query: '?view=board' }),
  config,
  dependencies(client),
);
assert.equal(unauthenticatedProfile.status, 403);

console.log('WOS_V1_FORMAL_SCHEDULING_HTTP_CONTRACT=PASS');
console.log('WOS_V1_FORMAL_SCHEDULING_HTTP_ROLE_DENIAL=PASS');
console.log('WOS_V1_FORMAL_SCHEDULING_HTTP_CONFLICT_MAPPING=PASS');
