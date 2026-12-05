import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import {
  handleWosBatchProductionRequest,
  type WosBatchProductionDataClient,
} from '../../src/lib/workshop-orders/batch-delivery-production-handler';
import {
  parseWosBatchProductionOperation,
  parseWosBatchProductionReadQuery,
} from '../../src/lib/workshop-orders/batch-delivery-production-contract';

const userId = '10000000-0000-4000-8000-000000000001';
const profileId = '20000000-0000-4000-8000-000000000001';
const orgId = '30000000-0000-4000-8000-000000000001';
const orderId = '40000000-0000-4000-8000-000000000001';
const taskId = '50000000-0000-4000-8000-000000000001';
const requestId = '60000000-0000-4000-8000-000000000001';

type Row = Record<string, unknown>;
interface RpcResult { readonly data: unknown; readonly error: unknown }

class ProfileQuery {
  private queryUserId: string | null = null;
  private queryActive: boolean | null = null;
  constructor(private readonly profile: Row) {}
  select(): this { return this; }
  eq(column: string, value: unknown): this {
    if (column === 'user_id') this.queryUserId = String(value);
    if (column === 'is_active') this.queryActive = value === true;
    return this;
  }
  async maybeSingle(): Promise<RpcResult> {
    return {
      data: (this.queryUserId === null
          || this.queryUserId === this.profile.user_id)
        && (this.queryActive === null
          || this.queryActive === this.profile.is_active)
        ? this.profile
        : null,
      error: null,
    };
  }
  then<T1 = RpcResult, T2 = never>(
    onfulfilled?: ((value: RpcResult) => T1 | PromiseLike<T1>) | null,
    onrejected?: ((reason: unknown) => T2 | PromiseLike<T2>) | null,
  ): PromiseLike<T1 | T2> {
    return this.maybeSingle().then(onfulfilled, onrejected);
  }
}

class FakeClient implements WosBatchProductionDataClient {
  readonly calls: Array<{ name: string; args: Record<string, unknown> }> = [];
  constructor(private readonly role = 'manager') {}
  from(table: string): ProfileQuery {
    assert.equal(table, 'profiles');
    return new ProfileQuery({
      id: profileId,
      user_id: userId,
      org_id: orgId,
      role: this.role,
      is_active: true,
    });
  }
  async rpc(
    name: string,
    args: Record<string, unknown> = {},
  ): Promise<RpcResult> {
    this.calls.push({ name, args });
    if (name === 'wos_v1_task_create') {
      return {
        data: {
          status: 'CREATED',
          taskId,
          orderId,
          targetQuantity: 1000,
          canStart: false,
        },
        error: null,
      };
    }
    return {
      data: {
        status: 'OK',
        stage: 'ALL',
        items: [],
        counts: {
          ALL: 0,
          WAITING_MATERIAL: 0,
          MATERIAL_READY: 0,
          SCHEDULED: 0,
          RELEASED: 0,
          IN_PRODUCTION: 0,
          PAUSED: 0,
          PENDING_SHIPMENT: 0,
          DELIVERY_COMPLETE: 0,
          CLOSED: 0,
        },
        timezone: 'Asia/Shanghai',
      },
      error: null,
    };
  }
}

const createOperation = {
  operation: 'CREATE_TASK',
  requestId,
  taskId,
  orderId,
  targetQuantity: 1000,
  deliveryBatchIds: [
    '70000000-0000-4000-8000-000000000001',
  ],
  requestedStart: null,
  note: null,
} as const;

assert.deepEqual(parseWosBatchProductionOperation(createOperation), createOperation);
assert.equal(parseWosBatchProductionOperation({
  ...createOperation,
  targetQuantity: 0,
}), null);
assert.equal(parseWosBatchProductionOperation({
  ...createOperation,
  operation: 'REPORT_PRODUCTION',
  runId: '80000000-0000-4000-8000-000000000001',
  reportKind: 'REPORT',
  goodDelta: -1,
  defectDelta: 0,
  actualWorkerId: null,
  correctsReportId: null,
  reason: null,
  recordedAt: '2026-12-05T10:00:00.000Z',
}), null);

const parsedRead = parseWosBatchProductionReadQuery(
  'https://example.test/api/workshop-orders/v1/execution?view=workspace&stage=ALL&limit=20',
);
assert.equal(parsedRead?.view, 'workspace');
assert.equal(parsedRead?.stage, 'ALL');
assert.equal(parsedRead?.limit, 20);
assert.equal(parseWosBatchProductionReadQuery(
  'https://example.test/api/workshop-orders/v1/execution?view=order',
), null);

const client = new FakeClient();
const config = {
  adapter: 'production' as const,
  readsEnabled: true,
  writesEnabled: true,
};
const dependencies = {
  client,
  resolveIdentity: async () => ({ id: userId }),
};

const workspace = await handleWosBatchProductionRequest(
  new Request('https://example.test/api/workshop-orders/v1/execution?view=workspace&stage=ALL'),
  config,
  dependencies,
);
assert.equal(workspace.status, 200);
assert.equal(client.calls.at(-1)?.name, 'wos_v1_task_workspace');

const created = await handleWosBatchProductionRequest(
  new Request('https://example.test/api/workshop-orders/v1/execution', {
    method: 'POST',
    headers: {
      origin: 'https://example.test',
      'content-type': 'application/json',
    },
    body: JSON.stringify(createOperation),
  }),
  config,
  dependencies,
);
assert.equal(created.status, 200);
assert.equal(client.calls.at(-1)?.name, 'wos_v1_task_create');
assert.equal(client.calls.at(-1)?.args.p_target_quantity, 1000);

const blocked = await handleWosBatchProductionRequest(
  new Request('https://example.test/api/workshop-orders/v1/execution', {
    method: 'POST',
    headers: {
      origin: 'https://evil.example',
      'content-type': 'application/json',
    },
    body: JSON.stringify(createOperation),
  }),
  config,
  dependencies,
);
assert.equal(blocked.status, 403);

const materialReadyOperation = {
  operation: 'MATERIAL_READY',
  requestId,
  taskId,
  physicalCheckAttested: true,
  note: 'Manager-only material readiness check.',
} as const;
const operatorClient = new FakeClient('operator');
const operatorBlocked = await handleWosBatchProductionRequest(
  new Request('https://example.test/api/workshop-orders/v1/execution', {
    method: 'POST',
    headers: {
      origin: 'https://example.test',
      'content-type': 'application/json',
    },
    body: JSON.stringify(materialReadyOperation),
  }),
  config,
  {
    client: operatorClient,
    resolveIdentity: async () => ({ id: userId }),
  },
);
assert.equal(operatorBlocked.status, 403);
assert.equal(
  (
    await operatorBlocked.json() as { readonly code?: unknown }
  ).code,
  'WOS_TASK_MANAGER_ACTION_REQUIRED',
);
assert.equal(operatorClient.calls.length, 0);

const prepareInsertionOperation = {
  operation: 'PREPARE_INSERTION',
  requestId,
  rootTaskId: taskId,
  rootRunId: taskId,
  insertedTaskId: taskId,
  note: 'Manager-only insertion preparation.',
} as const;
const operatorInsertionClient = new FakeClient('operator');
const operatorInsertionBlocked = await handleWosBatchProductionRequest(
  new Request('https://example.test/api/workshop-orders/v1/execution', {
    method: 'POST',
    headers: {
      origin: 'https://example.test',
      'content-type': 'application/json',
    },
    body: JSON.stringify(prepareInsertionOperation),
  }),
  config,
  {
    client: operatorInsertionClient,
    resolveIdentity: async () => ({ id: userId }),
  },
);
assert.equal(operatorInsertionBlocked.status, 403);
assert.equal(
  (
    await operatorInsertionBlocked.json() as { readonly code?: unknown }
  ).code,
  'WOS_TASK_MANAGER_ACTION_REQUIRED',
);
assert.equal(operatorInsertionClient.calls.length, 0);

const workspaceSource = await readFile(
  new URL(
    '../../src/components/workshop-orders/BatchProductionWorkspace.tsx',
    import.meta.url,
  ),
  'utf8',
);
assert.match(
  workspaceSource,
  /operation\.operation === 'PREPARE_INSERTION'[\s\S]*setInsertionId\(preparedInsertionId\)/,
);
assert.match(
  workspaceSource,
  /result\.data\.tasks\.flatMap\(task =>[\s\S]*task\.activeInsertion \? \[task\.activeInsertion\] : \[\]\)[\s\S]*setInsertionId\(current => activeInsertions\.some/,
);
assert.match(
  workspaceSource,
  /activeInsertion\?\.status !== 'SCHEDULED'/,
);
assert.match(
  workspaceSource,
  /activeInsertions\.length > 1[\s\S]*onChange=\{event => setInsertionId\(event\.target\.value\)\}/,
);
assert.match(
  workspaceSource,
  /function canEditTaskSchedule\(task: WosBatchTaskView\): boolean \{[\s\S]*return task\.canSchedule && !task\.activeRelease/,
);
assert.match(
  workspaceSource,
  /task\.currentSchedule && task\.canRelease/,
);
assert.match(
  workspaceSource,
  /detail\.capabilities\.canExecute && task\.openRun/,
);
assert.match(
  workspaceSource,
  /detail\.capabilities\.canManageTasks \? \(/,
);
assert.match(
  workspaceSource,
  /!task\.materialReady[\s\S]*!task\.canManageMaterial/,
);

console.log('WOS_V1_BATCH_DELIVERY_PRODUCTION_CONTRACT=PASS');
console.log('WOS_V1_BATCH_DELIVERY_INSERTION_ID_AUTOFILL=PASS');
console.log('WOS_V1_BATCH_DELIVERY_INSERTION_CROSS_SESSION_AUTOFILL=PASS');
console.log('WOS_V1_BATCH_DELIVERY_CAPABILITY_UI_PARITY=PASS');
