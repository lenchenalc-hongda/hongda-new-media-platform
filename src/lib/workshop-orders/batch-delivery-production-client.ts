import type {
  WosBatchProductionOperation,
  WosBatchProductionReadQuery,
} from './batch-delivery-production-contract';

const WOS_BATCH_PRODUCTION_HTTP_PATH =
  process.env.NEXT_PUBLIC_WOS_V1_QA_PREVIEW === 'true'
    ? '/api/workshop-orders/v1-qa/execution'
    : '/api/workshop-orders/v1/execution';

export interface WosBatchProductionHttpResult {
  readonly status: number;
  readonly ok: boolean;
  readonly code: string;
  readonly data: unknown;
}

export async function fetchWosBatchProduction(
  query: WosBatchProductionReadQuery,
  signal?: AbortSignal,
): Promise<WosBatchProductionHttpResult> {
  const search = new URLSearchParams({ view: query.view });
  if (query.orderId) search.set('orderId', query.orderId);
  if (query.stage) search.set('stage', query.stage);
  if (query.query) search.set('query', query.query);
  if (query.limit) search.set('limit', String(query.limit));
  return request(`${WOS_BATCH_PRODUCTION_HTTP_PATH}?${search}`, {
    method: 'GET',
    signal,
  });
}

export async function submitWosBatchProduction(
  operation: WosBatchProductionOperation,
  signal?: AbortSignal,
): Promise<WosBatchProductionHttpResult> {
  return request(WOS_BATCH_PRODUCTION_HTTP_PATH, {
    method: 'POST',
    signal,
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(operation),
  });
}

async function request(
  url: string,
  init: RequestInit,
): Promise<WosBatchProductionHttpResult> {
  try {
    const response = await fetch(url, {
      ...init,
      cache: 'no-store',
      credentials: 'same-origin',
    });
    const payload = await response.json().catch(() => null) as {
      readonly ok?: unknown;
      readonly code?: unknown;
      readonly data?: unknown;
    } | null;
    return {
      status: response.status,
      ok: payload?.ok === true,
      code: typeof payload?.code === 'string'
        ? payload.code
        : `HTTP_${response.status}`,
      data: payload?.data ?? null,
    };
  } catch (error) {
    if (error instanceof DOMException && error.name === 'AbortError') {
      throw error;
    }
    return {
      status: 0,
      ok: false,
      code: 'NETWORK_ERROR',
      data: null,
    };
  }
}
