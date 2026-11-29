import 'server-only';

import { createClient } from '@/lib/supabase/server';
import { resolveVerifiedSupabaseIdentity } from '@/lib/auth/supabase-identity';
import { readBoundedRequestBody } from './bounded-request-body';
import { isSameOriginWosMutation } from './api-contract';
import {
  isWosAssignmentGetResult,
  isWosAssignmentSaveResult,
  isWosWorkerListResult,
  isWosWorkerSaveResult,
  parseWosAssignmentOperation,
  parseWosAssignmentReadQuery,
  type WosAssignmentOperation,
} from './production-assignment-contract';

export type WosAssignmentAdapter = 'production' | 'qa-preview';

export interface WosAssignmentHandlerConfig {
  readonly adapter: WosAssignmentAdapter;
  readonly readsEnabled: boolean;
  readonly writesEnabled: boolean;
}

const headers = {
  'Cache-Control': 'no-store, private',
  'Content-Type': 'application/json; charset=utf-8',
} as const;
const MAX_BODY_BYTES = 8192;

function answer(status: number, code: string, data: unknown = null): Response {
  return Response.json(
    { ok: status === 200, code, data },
    { status, headers },
  );
}

function rpcFailure(
  error: unknown,
  adapter: WosAssignmentAdapter,
): Response {
  const value = error && typeof error === 'object'
    ? error as Record<string, unknown>
    : null;
  const code = typeof value?.code === 'string' ? value.code : '';
  const message = typeof value?.message === 'string' ? value.message : '';
  if (code === '42501') return answer(403, message || 'FORBIDDEN');
  if (code === 'PT409' || code === '23505') {
    return answer(409, message || 'ASSIGNMENT_VERSION_OR_IDEMPOTENCY_CONFLICT');
  }
  if (code === '22023' || code === '22P02' || code === '23514') {
    return answer(400, message || 'INVALID_INPUT');
  }
  if (code === 'PGRST202' || code === '42883') {
    return answer(
      503,
      adapter === 'qa-preview'
        ? 'WOS_V1_QA_ASSIGNMENT_RPC_NOT_INSTALLED'
        : 'WOS_V1_ASSIGNMENT_RPC_NOT_INSTALLED',
    );
  }
  return answer(
    503,
    adapter === 'qa-preview'
      ? 'WOS_V1_QA_ASSIGNMENT_TRANSACTION_UNAVAILABLE'
      : 'WOS_V1_ASSIGNMENT_TRANSACTION_UNAVAILABLE',
  );
}

function rpcResultCode(
  operation: WosAssignmentOperation,
  value: unknown,
): string | null {
  if (operation.action === 'SAVE_WORKER') {
    return isWosWorkerSaveResult(value) ? null : 'WOS_V1_WORKER_RESULT_INVALID';
  }
  return isWosAssignmentSaveResult(value, operation)
    ? null
    : 'WOS_V1_ASSIGNMENT_RESULT_INVALID';
}

async function authenticatedClient(): Promise<
  | {
      readonly ok: true;
      readonly client: NonNullable<Awaited<ReturnType<typeof createClient>>>;
    }
  | { readonly ok: false; readonly response: Response }
> {
  const client = await createClient();
  if (!client) return { ok: false, response: answer(503, 'WOS_V1_DATABASE_UNAVAILABLE') };
  const identity = await resolveVerifiedSupabaseIdentity(client);
  if (!identity) return { ok: false, response: answer(401, 'UNAUTHENTICATED') };
  return { ok: true, client };
}

async function handleGet(
  request: Request,
  config: WosAssignmentHandlerConfig,
): Promise<Response> {
  if (!config.readsEnabled) {
    return answer(503, 'WOS_V1_ASSIGNMENT_READS_DISABLED');
  }
  const query = parseWosAssignmentReadQuery(request.url);
  if (!query) return answer(400, 'INVALID_ASSIGNMENT_QUERY');
  const auth = await authenticatedClient();
  if (!auth.ok) return auth.response;

  const result = await auth.client.rpc(
    query.view === 'roster'
      ? 'wos_v1_workshop_roster_list'
      : 'wos_v1_workshop_assignment_get',
    query.view === 'roster'
      ? {
          p_search: query.search ?? null,
          p_include_inactive: true,
        }
      : { p_order_id: query.orderId },
  );
  if (result.error) return rpcFailure(result.error, config.adapter);
  const valid = query.view === 'roster'
    ? isWosWorkerListResult(result.data)
    : isWosAssignmentGetResult(result.data);
  if (!valid) return answer(503, 'WOS_V1_ASSIGNMENT_READ_UNVERIFIED');
  return answer(200, 'OK', result.data);
}

async function handlePost(
  request: Request,
  config: WosAssignmentHandlerConfig,
): Promise<Response> {
  if (!config.writesEnabled) {
    return answer(503, 'WOS_V1_ASSIGNMENT_WRITES_DISABLED');
  }
  if (!isSameOriginWosMutation(
    request.url,
    request.headers.get('origin'),
    request.headers.get('referer'),
    request.headers.get('host'),
    request.headers.get('x-forwarded-proto'),
  )
    || request.headers.get('x-wos-v1-assignment') !== '1'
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
  const operation = parseWosAssignmentOperation(raw);
  if (!operation) return answer(400, 'INVALID_INPUT');
  const auth = await authenticatedClient();
  if (!auth.ok) return auth.response;

  const result = operation.action === 'SAVE_WORKER'
    ? await auth.client.rpc('wos_v1_workshop_worker_save', {
        p_worker_id: operation.workerId,
        p_employee_name: operation.employeeName,
        p_employee_code: operation.employeeCode,
        p_worker_role: operation.workerRole,
        p_is_active: operation.isActive,
        p_notes: operation.notes,
        p_request_id: operation.requestId,
      })
    : await auth.client.rpc('wos_v1_workshop_assignment_save', {
        p_order_id: operation.orderId,
        p_expected_order_version: operation.expectedOrderVersion,
        p_expected_version_label: operation.expectedVersionLabel,
        p_expected_assignment_revision: operation.expectedAssignmentRevision,
        p_primary_worker_id: operation.primaryWorkerId,
        p_assistant_worker_ids: operation.assistantWorkerIds,
        p_change_reason: operation.changeReason,
        p_request_id: operation.requestId,
      });
  if (result.error) return rpcFailure(result.error, config.adapter);
  const invalidCode = rpcResultCode(operation, result.data);
  if (invalidCode) return answer(503, invalidCode);
  return answer(
    200,
    operation.action === 'SAVE_WORKER'
      ? 'WOS_V1_WORKER_SAVED'
      : 'WOS_V1_ASSIGNMENT_SAVED',
    result.data,
  );
}

export async function handleWosAssignmentRequest(
  request: Request,
  config: WosAssignmentHandlerConfig,
): Promise<Response> {
  if (request.method === 'GET') return handleGet(request, config);
  if (request.method === 'POST') return handlePost(request, config);
  return answer(405, 'METHOD_NOT_ALLOWED');
}
