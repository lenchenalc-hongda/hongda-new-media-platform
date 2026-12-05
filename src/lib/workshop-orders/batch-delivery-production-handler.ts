import { resolveVerifiedSupabaseIdentity } from '@/lib/auth/supabase-identity';
import { createClient } from '@/lib/supabase/server';
import { isSameOriginWosMutation } from './api-contract';
import { readBoundedRequestBody } from './bounded-request-body';
import {
  isWosBatchMutationResult,
  isWosBatchOrderView,
  isWosBatchWorkspaceResult,
  parseWosBatchProductionOperation,
  parseWosBatchProductionReadQuery,
  type WosBatchProductionOperation,
} from './batch-delivery-production-contract';

export type WosBatchProductionAdapter = 'production' | 'qa-preview';

export interface WosBatchProductionHandlerConfig {
  readonly adapter: WosBatchProductionAdapter;
  readonly readsEnabled: boolean;
  readonly writesEnabled: boolean;
}

interface WosBatchQueryResult {
  readonly data: unknown;
  readonly error: unknown;
}

interface WosBatchQueryBuilder extends PromiseLike<WosBatchQueryResult> {
  select(columns: string): WosBatchQueryBuilder;
  eq(column: string, value: unknown): WosBatchQueryBuilder;
  maybeSingle(): PromiseLike<WosBatchQueryResult>;
}

export interface WosBatchProductionDataClient {
  from(table: string): WosBatchQueryBuilder;
  rpc(
    name: string,
    args?: Record<string, unknown>,
  ): PromiseLike<WosBatchQueryResult>;
}

export interface WosBatchProductionHandlerDependencies {
  readonly client: WosBatchProductionDataClient | null;
  readonly resolveIdentity: (
    client: WosBatchProductionDataClient,
  ) => Promise<{ readonly id: string } | null>;
}

const headers = {
  'Cache-Control': 'no-store, private',
  'Content-Type': 'application/json; charset=utf-8',
} as const;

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
  adapter: WosBatchProductionAdapter,
): Response {
  const value = object(error);
  const code = typeof value?.code === 'string' ? value.code : '';
  const message = typeof value?.message === 'string' ? value.message : '';
  const details = typeof value?.details === 'string'
    ? value.details
    : typeof value?.detail === 'string'
      ? value.detail
      : '';
  const labelled = details ? `${message}: ${details}` : message;
  if (code === '42501') return answer(403, labelled || 'FORBIDDEN');
  if (code === 'PT409' || code === '23505') {
    return answer(409, labelled || 'BATCH_PRODUCTION_CONFLICT');
  }
  if (code === '22023' || code === '22P02' || code === '23514') {
    return answer(400, labelled || 'INVALID_INPUT');
  }
  if (code === 'PGRST202' || code === '42883') {
    return answer(
      503,
      adapter === 'qa-preview'
        ? 'WOS_V1_QA_BATCH_PRODUCTION_RPC_NOT_INSTALLED'
        : 'WOS_V1_BATCH_PRODUCTION_RPC_NOT_INSTALLED',
    );
  }
  return answer(
    503,
    adapter === 'qa-preview'
      ? 'WOS_V1_QA_BATCH_PRODUCTION_TRANSACTION_UNAVAILABLE'
      : 'WOS_V1_BATCH_PRODUCTION_TRANSACTION_UNAVAILABLE',
  );
}

async function authenticatedClient(
  dependencies?: WosBatchProductionHandlerDependencies,
): Promise<
  | {
      readonly ok: true;
      readonly client: WosBatchProductionDataClient;
      readonly profileId: string;
      readonly role: string;
    }
  | { readonly ok: false; readonly response: Response }
> {
  const client = dependencies
    ? dependencies.client
    : await createClient() as unknown as WosBatchProductionDataClient | null;
  if (!client) return {
    ok: false,
    response: answer(503, 'WOS_V1_DATABASE_UNAVAILABLE'),
  };
  const identity = dependencies
    ? await dependencies.resolveIdentity(client)
    : await resolveVerifiedSupabaseIdentity(
        client as unknown as NonNullable<Awaited<ReturnType<typeof createClient>>>,
      );
  if (!identity) return {
    ok: false,
    response: answer(401, 'UNAUTHENTICATED'),
  };
  const profile = await client.from('profiles')
    .select('id,org_id,role,is_active')
    .eq('user_id', identity.id)
    .eq('is_active', true)
    .maybeSingle();
  const row = object(profile.data);
  if (profile.error
    || !row
    || row.is_active !== true
    || typeof row.id !== 'string'
    || typeof row.role !== 'string'
    || typeof row.org_id !== 'string'
    || !['admin', 'manager', 'sales', 'operator'].includes(row.role)) {
    return { ok: false, response: answer(403, 'FORBIDDEN') };
  }
  return {
    ok: true,
    client,
    profileId: row.id,
    role: row.role,
  };
}

async function handleGet(
  request: Request,
  config: WosBatchProductionHandlerConfig,
  dependencies?: WosBatchProductionHandlerDependencies,
): Promise<Response> {
  if (!config.readsEnabled) {
    return answer(503, 'WOS_V1_BATCH_PRODUCTION_READS_DISABLED');
  }
  const query = parseWosBatchProductionReadQuery(request.url);
  if (!query) return answer(400, 'INVALID_BATCH_PRODUCTION_QUERY');
  const auth = await authenticatedClient(dependencies);
  if (!auth.ok) return auth.response;

  if (query.view === 'workspace') {
    const result = await auth.client.rpc('wos_v1_task_workspace', {
      p_stage: query.stage ?? 'ALL',
      p_query: query.query ?? null,
      p_limit: query.limit ?? 50,
    });
    if (result.error) return rpcFailure(result.error, config.adapter);
    if (!isWosBatchWorkspaceResult(result.data)) {
      return answer(503, 'WOS_V1_BATCH_PRODUCTION_WORKSPACE_UNVERIFIED');
    }
    return answer(200, 'OK', result.data);
  }

  const result = await auth.client.rpc('wos_v1_task_order_read', {
    p_order_id: query.orderId,
  });
  if (result.error) return rpcFailure(result.error, config.adapter);
  if (!isWosBatchOrderView(result.data, query.orderId)) {
    return answer(503, 'WOS_V1_BATCH_PRODUCTION_ORDER_UNVERIFIED');
  }
  return answer(200, 'OK', result.data);
}

function invokeRpc(
  client: WosBatchProductionDataClient,
  operation: WosBatchProductionOperation,
): PromiseLike<WosBatchQueryResult> {
  switch (operation.operation) {
    case 'CREATE_TASK':
      return client.rpc('wos_v1_task_create', {
        p_task_id: operation.taskId,
        p_request_id: operation.requestId,
        p_order_id: operation.orderId,
        p_target_quantity: operation.targetQuantity,
        p_delivery_batch_ids: operation.deliveryBatchIds,
        p_requested_start: operation.requestedStart,
        p_note: operation.note ?? null,
      });
    case 'RECEIVE_MATERIAL':
      return client.rpc('wos_v1_task_material_receive', {
        p_request_id: operation.requestId,
        p_task_id: operation.taskId,
        p_resource_type: operation.resourceType,
        p_unit: operation.unit,
        p_quantity: operation.quantity,
        p_arrived_at: operation.arrivedAt,
        p_note: operation.note ?? null,
      });
    case 'ALLOCATE_MATERIAL':
      return client.rpc('wos_v1_task_material_allocate', {
        p_request_id: operation.requestId,
        p_task_id: operation.taskId,
        p_arrival_id: operation.arrivalId,
        p_quantity: operation.quantity,
        p_note: operation.note ?? null,
      });
    case 'MATERIAL_READY':
      return client.rpc('wos_v1_task_material_ready', {
        p_request_id: operation.requestId,
        p_task_id: operation.taskId,
        p_physical_check_attested: operation.physicalCheckAttested,
        p_note: operation.note,
      });
    case 'PREVIEW_SCHEDULE':
      return client.rpc('wos_v1_task_schedule_preview', {
        p_request_id: operation.requestId,
        p_task_id: operation.taskId,
        p_machine_id: operation.machineId,
        p_expected_machine_configuration_revision:
          operation.expectedConfigurationRevision,
        p_requested_start: operation.requestedStart,
        p_primary_worker_id: operation.primaryWorkerId,
        p_assistant_worker_ids: operation.assistantWorkerIds,
        p_note: operation.note ?? null,
      });
    case 'PUBLISH_SCHEDULE':
      return client.rpc('wos_v1_task_schedule_publish', {
        p_request_id: operation.requestId,
        p_preview_request_id: operation.previewRequestId,
        p_task_id: operation.taskId,
        p_machine_id: operation.machineId,
        p_expected_machine_configuration_revision:
          operation.expectedConfigurationRevision,
        p_requested_start: operation.requestedStart,
        p_primary_worker_id: operation.primaryWorkerId,
        p_assistant_worker_ids: operation.assistantWorkerIds,
        p_note: operation.note ?? null,
      });
    case 'RELEASE_TASK':
      return client.rpc('wos_v1_task_release', {
        p_request_id: operation.requestId,
        p_task_id: operation.taskId,
        p_schedule_revision_id: operation.scheduleRevisionId,
        p_note: operation.note,
      });
    case 'START_TASK':
      return client.rpc('wos_v1_task_start', {
        p_request_id: operation.requestId,
        p_task_id: operation.taskId,
        p_release_id: operation.releaseId,
        p_started_at: operation.startedAt,
        p_note: operation.note ?? null,
      });
    case 'PAUSE_TASK':
      return client.rpc('wos_v1_task_pause', {
        p_request_id: operation.requestId,
        p_task_id: operation.taskId,
        p_run_id: operation.runId,
        p_paused_at: operation.pausedAt,
        p_reason: operation.reason,
      });
    case 'RESUME_TASK':
      return client.rpc('wos_v1_task_resume', {
        p_request_id: operation.requestId,
        p_task_id: operation.taskId,
        p_run_id: operation.runId,
        p_resumed_at: operation.resumedAt,
        p_note: operation.note ?? null,
      });
    case 'REPORT_PRODUCTION':
      return client.rpc('wos_v1_task_report', {
        p_request_id: operation.requestId,
        p_task_id: operation.taskId,
        p_run_id: operation.runId,
        p_report_kind: operation.reportKind,
        p_good_delta: operation.goodDelta,
        p_defect_delta: operation.defectDelta,
        p_actual_worker_id: operation.actualWorkerId,
        p_corrects_report_id: operation.correctsReportId,
        p_reason: operation.reason,
        p_note: operation.note ?? null,
        p_recorded_at: operation.recordedAt,
      });
    case 'FINISH_TASK':
      return client.rpc('wos_v1_task_finish', {
        p_request_id: operation.requestId,
        p_task_id: operation.taskId,
        p_run_id: operation.runId,
        p_finish_mode: operation.finishMode,
        p_reason: operation.reason,
        p_finished_at: operation.finishedAt,
      });
    case 'ALLOCATE_GOODS':
      return client.rpc('wos_v1_task_goods_allocate', {
        p_request_id: operation.requestId,
        p_task_id: operation.taskId,
        p_delivery_batch_id: operation.deliveryBatchId,
        p_quantity: operation.quantity,
        p_note: operation.note ?? null,
        p_allocated_at: operation.allocatedAt,
      });
    case 'SHIP_GOODS':
      return client.rpc('wos_v1_task_ship', {
        p_request_id: operation.requestId,
        p_order_id: operation.orderId,
        p_items: operation.items,
        p_shipped_at: operation.shippedAt,
        p_delivery_document_id: operation.deliveryDocumentId,
        p_note: operation.note ?? null,
      });
    case 'CORRECT_SHIPMENT':
      return client.rpc('wos_v1_task_shipment_correct', {
        p_request_id: operation.requestId,
        p_shipment_item_id: operation.shipmentItemId,
        p_quantity: operation.quantity,
        p_reason: operation.reason,
      });
    case 'PREPARE_INSERTION':
      return client.rpc('wos_v1_task_insertion_prepare', {
        p_request_id: operation.requestId,
        p_root_task_id: operation.rootTaskId,
        p_root_run_id: operation.rootRunId,
        p_inserted_task_id: operation.insertedTaskId,
        p_note: operation.note ?? null,
      });
    case 'START_INSERTION':
      return client.rpc('wos_v1_task_insertion_start', {
        p_request_id: operation.requestId,
        p_insertion_id: operation.insertionId,
        p_started_at: operation.startedAt,
      });
    case 'CANCEL_INSERTION':
      return client.rpc('wos_v1_task_insertion_cancel', {
        p_request_id: operation.requestId,
        p_insertion_id: operation.insertionId,
        p_reason: operation.reason,
      });
    case 'SPLIT_TASK':
      return client.rpc('wos_v1_task_split', {
        p_request_id: operation.requestId,
        p_source_task_id: operation.sourceTaskId,
        p_target_quantities: operation.targetQuantities,
        p_note: operation.note ?? null,
      });
    case 'MERGE_TASKS':
      return client.rpc('wos_v1_task_merge', {
        p_request_id: operation.requestId,
        p_source_task_ids: operation.sourceTaskIds,
        p_note: operation.note ?? null,
      });
    case 'CLOSE_ORDER':
      return client.rpc('wos_v1_task_close_order', {
        p_request_id: operation.requestId,
        p_order_id: operation.orderId,
        p_note: operation.note,
      });
  }
  throw new Error('UNREACHABLE_BATCH_PRODUCTION_OPERATION');
}

async function handlePost(
  request: Request,
  config: WosBatchProductionHandlerConfig,
  dependencies?: WosBatchProductionHandlerDependencies,
): Promise<Response> {
  if (!config.writesEnabled) {
    return answer(503, 'WOS_V1_BATCH_PRODUCTION_WRITES_DISABLED');
  }
  if (!isSameOriginWosMutation(
    request.url,
    request.headers.get('origin'),
    request.headers.get('referer'),
    request.headers.get('host'),
    request.headers.get('x-forwarded-proto'),
  )) {
    return answer(403, 'CROSS_ORIGIN_MUTATION_DENIED');
  }
  const body = await readBoundedRequestBody(request, 32768);
  if (body === null) return answer(400, 'REQUEST_BODY_INVALID');
  let parsed: unknown;
  try {
    parsed = JSON.parse(body);
  } catch {
    return answer(400, 'INVALID_JSON');
  }
  const operation = parseWosBatchProductionOperation(parsed);
  if (!operation) return answer(400, 'INVALID_BATCH_PRODUCTION_OPERATION');
  const auth = await authenticatedClient(dependencies);
  if (!auth.ok) return auth.response;
  if (['MATERIAL_READY', 'PREPARE_INSERTION'].includes(operation.operation)
    && !['admin', 'manager'].includes(auth.role)) {
    return answer(403, 'WOS_TASK_MANAGER_ACTION_REQUIRED');
  }

  const result = await invokeRpc(auth.client, operation);
  if (result.error) return rpcFailure(result.error, config.adapter);
  if (!isWosBatchMutationResult(result.data)) {
    return answer(503, 'WOS_V1_BATCH_PRODUCTION_RESULT_UNVERIFIED');
  }
  return answer(200, 'OK', result.data);
}

export async function handleWosBatchProductionRequest(
  request: Request,
  config: WosBatchProductionHandlerConfig,
  dependencies?: WosBatchProductionHandlerDependencies,
): Promise<Response> {
  if (request.method === 'GET') {
    return handleGet(request, config, dependencies);
  }
  if (request.method === 'POST') {
    return handlePost(request, config, dependencies);
  }
  return answer(405, 'METHOD_NOT_ALLOWED');
}
