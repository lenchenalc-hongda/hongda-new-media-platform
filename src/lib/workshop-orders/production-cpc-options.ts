export interface WosV1CpcCustomerOption {
  readonly id: string;
  readonly name: string;
  readonly status: 'active' | 'pending_review';
}

export interface WosV1CpcProjectOption {
  readonly id: string;
  readonly customerId: string;
  readonly name: string;
  readonly ownerProfileId: string;
}

export interface WosV1CpcSelection {
  readonly customerId: string;
  readonly customerName: string;
  readonly projectId: string;
  readonly projectName: string;
  readonly projectOwnerProfileId: string;
}

export interface WosV1CpcOptionsHttpResult<T> {
  readonly ok: boolean;
  readonly status: number;
  readonly code: string;
  readonly data: T | null;
}

const WOS_CPC_OPTIONS_PATH = '/api/workshop-orders/v1/cpc-options';
const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function sanitizeWosCpcSearchQuery(value: string): string {
  return value.trim().slice(0, 80).replace(/[%_\\]/g, '');
}

export function cpcProjectOptionsForCustomer(
  projects: readonly WosV1CpcProjectOption[],
  customerId: string,
): readonly WosV1CpcProjectOption[] {
  return projects.filter(project => project.customerId === customerId);
}

export function isWosCpcSelectionConsistent(
  selection: WosV1CpcSelection | null,
): selection is WosV1CpcSelection {
  return Boolean(
    selection
    && uuidPattern.test(selection.customerId)
    && uuidPattern.test(selection.projectId)
    && uuidPattern.test(selection.projectOwnerProfileId)
    && selection.customerName.trim().length > 0
    && selection.projectName.trim().length > 0,
  );
}

function canParseUuid(value: unknown): value is string {
  return typeof value === 'string' && uuidPattern.test(value);
}

function customerOption(value: unknown): WosV1CpcCustomerOption | null {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const row = value as Record<string, unknown>;
  if (!canParseUuid(row.id)
    || typeof row.name !== 'string'
    || !row.name.trim()
    || (row.status !== 'active' && row.status !== 'pending_review')) {
    return null;
  }
  return {
    id: row.id,
    name: row.name.trim(),
    status: row.status,
  };
}

function projectOption(value: unknown): WosV1CpcProjectOption | null {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const row = value as Record<string, unknown>;
  if (!canParseUuid(row.id)
    || !canParseUuid(row.customerId)
    || !canParseUuid(row.ownerProfileId)
    || typeof row.name !== 'string'
    || !row.name.trim()) {
    return null;
  }
  return {
    id: row.id,
    customerId: row.customerId,
    name: row.name.trim(),
    ownerProfileId: row.ownerProfileId,
  };
}

async function requestOptions<T>(
  query: string,
  signal: AbortSignal | undefined,
  parse: (value: unknown) => readonly T[] | null,
): Promise<WosV1CpcOptionsHttpResult<readonly T[]>> {
  let response: Response;
  try {
    response = await fetch(WOS_CPC_OPTIONS_PATH + query, {
      method: 'GET',
      credentials: 'same-origin',
      cache: 'no-store',
      signal,
      headers: { Accept: 'application/json' },
    });
  } catch {
    return {
      ok: false,
      status: 0,
      code: 'WOS_CPC_OPTIONS_NETWORK_ERROR',
      data: null,
    };
  }
  let value: unknown;
  try {
    value = await response.json();
  } catch {
    return {
      ok: false,
      status: response.status,
      code: response.redirected || response.status === 401
        ? 'UNAUTHENTICATED'
        : 'WOS_CPC_OPTIONS_INVALID_RESPONSE',
      data: null,
    };
  }
  const row = value && typeof value === 'object' && !Array.isArray(value)
    ? value as Record<string, unknown>
    : null;
  const parsed = parse(row?.data);
  if (!response.ok || row?.ok !== true || parsed === null) {
    return {
      ok: false,
      status: response.status,
      code: typeof row?.code === 'string'
        ? row.code
        : 'WOS_CPC_OPTIONS_INVALID_RESPONSE',
      data: null,
    };
  }
  return {
    ok: true,
    status: response.status,
    code: 'OK',
    data: parsed,
  };
}

export async function searchWosV1CpcCustomers(
  query: string,
  signal?: AbortSignal,
): Promise<WosV1CpcOptionsHttpResult<readonly WosV1CpcCustomerOption[]>> {
  const sanitized = sanitizeWosCpcSearchQuery(query);
  if (!sanitized) return { ok: true, status: 200, code: 'OK', data: [] };
  return requestOptions<WosV1CpcCustomerOption>(
    '?q=' + encodeURIComponent(sanitized),
    signal,
    value => {
      if (!Array.isArray(value)) return null;
      const rows = value.map(customerOption);
      return rows.every(row => row !== null)
        ? rows as WosV1CpcCustomerOption[]
        : null;
    },
  );
}

export async function loadWosV1CpcProjects(
  customerId: string,
  signal?: AbortSignal,
): Promise<WosV1CpcOptionsHttpResult<readonly WosV1CpcProjectOption[]>> {
  if (!canParseUuid(customerId)) {
    return {
      ok: false,
      status: 400,
      code: 'INVALID_CUSTOMER_ID',
      data: null,
    };
  }
  return requestOptions<WosV1CpcProjectOption>(
    '?customerId=' + encodeURIComponent(customerId),
    signal,
    value => {
      if (!Array.isArray(value)) return null;
      const rows = value.map(projectOption);
      return rows.every(row => row !== null)
        ? rows as WosV1CpcProjectOption[]
        : null;
    },
  );
}
