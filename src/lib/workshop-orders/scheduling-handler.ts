import { createClient } from '@/lib/supabase/server';
import { resolveVerifiedSupabaseIdentity } from '@/lib/auth/supabase-identity';
import { readBoundedRequestBody } from './bounded-request-body';
import { isSameOriginWosMutation } from './api-contract';
import {
  isWosMachineListResult,
  isWosMachineSaveResult,
  isWosScheduleBoardResult,
  isWosScheduleOrderResult,
  isWosSchedulePreviewResult,
  isWosScheduleWorkerListResult,
  isWosSchedulingMutationResult,
  parseWosSchedulingOperation,
  parseWosSchedulingReadQuery,
  shanghaiLocalToIso,
  wosSchedulingOperationRoleAllowed,
  type WosSchedulingOperation,
} from './scheduling-contract';

export type WosSchedulingAdapter = 'production' | 'qa-preview';

export interface WosSchedulingHandlerConfig {
  readonly adapter: WosSchedulingAdapter;
  readonly readsEnabled: boolean;
  readonly writesEnabled: boolean;
}

interface WosSchedulingQueryResult {
  readonly data: unknown;
  readonly error: unknown;
}

interface WosSchedulingQueryBuilder extends PromiseLike<WosSchedulingQueryResult> {
  select(columns: string): WosSchedulingQueryBuilder;
  eq(column: string, value: unknown): WosSchedulingQueryBuilder;
  maybeSingle(): PromiseLike<WosSchedulingQueryResult>;
}

export interface WosSchedulingDataClient {
  from(table: string): WosSchedulingQueryBuilder;
  rpc(
    name: string,
    args?: Record<string, unknown>,
  ): PromiseLike<WosSchedulingQueryResult>;
}

export interface WosSchedulingVerifiedIdentity {
  readonly id: string;
}

export interface WosSchedulingHandlerDependencies {
  readonly client: WosSchedulingDataClient | null;
  readonly resolveIdentity: (
    client: WosSchedulingDataClient,
  ) => Promise<WosSchedulingVerifiedIdentity | null>;
}

const headers = {
  'Cache-Control': 'no-store, private',
  'Content-Type': 'application/json; charset=utf-8',
} as const;
const MAX_BODY_BYTES = 16384;

function answer(status: number, code: string, data: unknown = null): Response {
  return Response.json(
    { ok: status === 200, code, data },
    { status, headers },
  );
}

function object(value: unknown): Record<string, unknown> | null {
  return value && typeof value === 'object' && !Array.isArray(value)
    ? value as Record<string, unknown>
    : null;
}

function rpcFailure(
  error: unknown,
  adapter: WosSchedulingAdapter,
): Response {
  const value = object(error);
  const code = typeof value?.code === 'string' ? value.code : '';
  const message = typeof value?.message === 'string' ? value.message : '';
  const detail = typeof value?.details === 'string'
    ? value.details
    : typeof value?.detail === 'string'
      ? value.detail
      : '';
  const labelledMessage = detail ? `${message}: ${detail}` : message;
  if (code === '42501') return answer(403, labelledMessage || 'FORBIDDEN');
  if (code === 'PT409' || code === '23505') {
    return answer(409, labelledMessage || 'SCHEDULING_CONFLICT');
  }
  if (code === '22023' || code === '22P02' || code === '23514') {
    return answer(400, labelledMessage || 'INVALID_INPUT');
  }
  if (code === 'PGRST202' || code === '42883') {
    return answer(
      503,
      adapter === 'qa-preview'
        ? 'WOS_V1_QA_SCHEDULING_RPC_NOT_INSTALLED'
        : 'WOS_V1_SCHEDULING_RPC_NOT_INSTALLED',
    );
  }
  return answer(
    503,
    adapter === 'qa-preview'
      ? 'WOS_V1_QA_SCHEDULING_TRANSACTION_UNAVAILABLE'
      : 'WOS_V1_SCHEDULING_TRANSACTION_UNAVAILABLE',
  );
}

async function authenticatedClient(
  dependencies?: WosSchedulingHandlerDependencies,
): Promise<
  | {
      readonly ok: true;
      readonly client: WosSchedulingDataClient;
      readonly role: string;
      readonly profileId: string;
    }
  | { readonly ok: false; readonly response: Response }
> {
  const client = dependencies
    ? dependencies.client
    : await createClient() as unknown as WosSchedulingDataClient | null;
  if (!client) {
    return {
      ok: false,
      response: answer(503, 'WOS_V1_DATABASE_UNAVAILABLE'),
    };
  }
  const identity = dependencies
    ? await dependencies.resolveIdentity(client)
    : await resolveVerifiedSupabaseIdentity(
        client as unknown as NonNullable<Awaited<ReturnType<typeof createClient>>>,
      );
  if (!identity) {
    return { ok: false, response: answer(401, 'UNAUTHENTICATED') };
  }
  const profile = await client.from('profiles')
    .select('id,org_id,role,is_active')
    .eq('user_id', identity.id)
    .eq('is_active', true)
    .maybeSingle();
  const profileData = object(profile.data);
  if (profile.error
    || !profileData
    || profileData.is_active !== true
    || typeof profileData.id !== 'string'
    || typeof profileData.role !== 'string'
    || typeof profileData.org_id !== 'string') {
    return { ok: false, response: answer(403, 'FORBIDDEN') };
  }
  return {
    ok: true,
    client,
    role: profileData.role,
    profileId: profileData.id,
  };
}

async function handleGet(
  request: Request,
  config: WosSchedulingHandlerConfig,
  dependencies?: WosSchedulingHandlerDependencies,
): Promise<Response> {
  if (!config.readsEnabled) {
    return answer(503, 'WOS_V1_SCHEDULING_READS_DISABLED');
  }
  const query = parseWosSchedulingReadQuery(request.url);
  if (!query) return answer(400, 'INVALID_SCHEDULING_QUERY');
  const auth = await authenticatedClient(dependencies);
  if (!auth.ok) return auth.response;

  if (query.view === 'resources') {
    const machines = await auth.client.rpc('wos_v1_schedule_machine_list');
    if (machines.error) return rpcFailure(machines.error, config.adapter);
    const workers = auth.role === 'sales'
      ? { data: { status: 'OK', workers: [] }, error: null }
      : await auth.client.rpc('wos_v1_schedule_worker_list');
    if (workers.error) return rpcFailure(workers.error, config.adapter);
    if (!isWosMachineListResult(machines.data)
      || !isWosScheduleWorkerListResult(workers.data)) {
      return answer(503, 'WOS_V1_SCHEDULING_RESOURCES_UNVERIFIED');
    }
    return answer(200, 'OK', {
      machines: machines.data,
      workers: workers.data,
    });
  }

  if (query.view === 'board') {
    const result = await auth.client.rpc('wos_v1_schedule_board');
    if (result.error) return rpcFailure(result.error, config.adapter);
    if (!isWosScheduleBoardResult(result.data)) {
      return answer(503, 'WOS_V1_SCHEDULING_BOARD_UNVERIFIED');
    }
    return answer(200, 'OK', result.data);
  }

  const result = await auth.client.rpc('wos_v1_schedule_order_get', {
    p_order_id: query.orderId,
  });
  if (result.error) return rpcFailure(result.error, config.adapter);
  if (!isWosScheduleOrderResult(result.data, query.orderId)) {
    return answer(503, 'WOS_V1_SCHEDULING_ORDER_UNVERIFIED');
  }
  return answer(200, 'OK', result.data);
}

function validateMutationResult(
  operation: WosSchedulingOperation,
  value: unknown,
): boolean {
  if (operation.operation === 'PREVIEW_SCHEDULE') {
    return isWosSchedulePreviewResult(value, operation);
  }
  return operation.operation === 'SAVE_MACHINE'
    ? isWosMachineSaveResult(value, operation)
    : isWosSchedulingMutationResult(value, operation);
}

async function invokeOperation(
  client: WosSchedulingDataClient,
  operation: WosSchedulingOperation,
): Promise<{ readonly data: unknown; readonly error: unknown }> {
  if (operation.operation === 'SAVE_MACHINE') {
    return client.rpc('wos_v1_schedule_save_machine_v2', {
      p_machine_id: operation.machineId,
      p_machine_name: operation.machineName,
      p_machine_code: operation.machineCode,
      p_is_active: operation.isActive,
      p_capacity_per_hour: operation.capacityPerHour,
      p_windows: operation.windows.map(window => ({
        weekday: window.weekday,
        localStartTime: window.localStartTime + ':00',
        localEndTime: window.localEndTime + ':00',
      })),
      p_expected_configuration_revision:
        operation.expectedConfigurationRevision,
      p_request_id: operation.requestId,
    });
  }

  if (operation.operation === 'ACCEPT_FOR_SCHEDULING') {
    return client.rpc('wos_v1_accept_for_scheduling', {
      p_order_id: operation.orderId,
      p_expected_version: operation.expectedVersion,
      p_request_id: operation.requestId,
      p_baseline_id: operation.baselineId,
      p_note: operation.note ?? null,
    });
  }

  const scheduledStart = shanghaiLocalToIso(
    operation.scheduleDate,
    operation.startTime,
  );
  if (!scheduledStart) {
    return { data: null, error: { code: '22023', message: 'INVALID_INPUT' } };
  }

  if (operation.operation === 'PREVIEW_SCHEDULE') {
    return client.rpc('wos_v1_preview_schedule_revision', {
      p_order_id: operation.orderId,
      p_expected_version: operation.expectedVersion,
      p_machine_id: operation.machineId,
      p_requested_start: scheduledStart,
      p_primary_worker_id: operation.primaryWorkerId,
      p_assistant_worker_ids: operation.assistantWorkerIds,
      p_planned_quantity: operation.plannedQuantity,
    });
  }

  if (operation.operation === 'PUBLISH_SCHEDULE') {
    return client.rpc('wos_v1_publish_schedule_revision_v3', {
      p_order_id: operation.orderId,
      p_expected_version: operation.expectedVersion,
      p_request_id: operation.requestId,
      p_machine_id: operation.machineId,
      p_expected_configuration_revision:
        operation.expectedConfigurationRevision,
      p_requested_start: scheduledStart,
      p_primary_worker_id: operation.primaryWorkerId,
      p_assistant_worker_ids: operation.assistantWorkerIds,
      p_planned_quantity: operation.plannedQuantity,
      p_note: operation.note ?? null,
    });
  }

  return client.rpc('wos_v1_reschedule_schedule_revision_v3', {
    p_order_id: operation.orderId,
    p_expected_version: operation.expectedVersion,
    p_expected_schedule_revision: operation.expectedScheduleRevision,
    p_request_id: operation.requestId,
    p_machine_id: operation.machineId,
    p_expected_configuration_revision:
      operation.expectedConfigurationRevision,
    p_requested_start: scheduledStart,
    p_primary_worker_id: operation.primaryWorkerId,
    p_assistant_worker_ids: operation.assistantWorkerIds,
    p_planned_quantity: operation.plannedQuantity,
    p_note: operation.note,
  });
}

async function handlePost(
  request: Request,
  config: WosSchedulingHandlerConfig,
  dependencies?: WosSchedulingHandlerDependencies,
): Promise<Response> {
  if (!config.readsEnabled) {
    return answer(503, 'WOS_V1_SCHEDULING_READS_DISABLED');
  }
  if (!isSameOriginWosMutation(
    request.url,
    request.headers.get('origin'),
    request.headers.get('referer'),
    request.headers.get('host'),
    request.headers.get('x-forwarded-proto'),
  )
    || request.headers.get('x-wos-v1-scheduling') !== '1'
    || !request.headers.get('content-type')?.startsWith('application/json')) {
    return answer(403, 'ORIGIN_OR_HEADER_DENIED');
  }
  const declared = Number(request.headers.get('content-length') ?? '0');
  if (!Number.isFinite(declared) || declared < 0 || declared > MAX_BODY_BYTES) {
    return answer(400, 'INVALID_INPUT');
  }
  let raw: unknown;
  try {
    const text = await readBoundedRequestBody(request, MAX_BODY_BYTES);
    if (text === null) return answer(400, 'INVALID_INPUT');
    raw = JSON.parse(text);
  } catch {
    return answer(400, 'INVALID_INPUT');
  }
  const operation = parseWosSchedulingOperation(raw);
  if (!operation) return answer(400, 'INVALID_INPUT');
  if (operation.operation !== 'PREVIEW_SCHEDULE'
    && !config.writesEnabled) {
    return answer(503, 'WOS_V1_SCHEDULING_WRITES_DISABLED');
  }
  const auth = await authenticatedClient(dependencies);
  if (!auth.ok) return auth.response;
  if (!wosSchedulingOperationRoleAllowed(operation, auth.role)) {
    return answer(403, 'FORBIDDEN');
  }

  const result = await invokeOperation(auth.client, operation);
  if (result.error) return rpcFailure(result.error, config.adapter);
  if (!validateMutationResult(operation, result.data)) {
    return answer(503, 'WOS_V1_SCHEDULING_RESULT_UNVERIFIED');
  }
  return answer(
    200,
    operation.operation === 'SAVE_MACHINE'
      ? 'WOS_V1_MACHINE_SAVED'
      : operation.operation + '_VERIFIED',
    result.data,
  );
}

export async function handleWosSchedulingRequest(
  request: Request,
  config: WosSchedulingHandlerConfig,
  dependencies?: WosSchedulingHandlerDependencies,
): Promise<Response> {
  if (request.method === 'GET') return handleGet(request, config, dependencies);
  if (request.method === 'POST') return handlePost(request, config, dependencies);
  return answer(405, 'METHOD_NOT_ALLOWED');
}
