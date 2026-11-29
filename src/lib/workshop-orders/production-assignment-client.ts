import type {
  WosAssignmentOperation,
  WosWorkshopAssignmentStatus,
  WosWorkshopWorkerRole,
} from './production-assignment-contract';

const ASSIGNMENT_HTTP_PATH =
  process.env.NEXT_PUBLIC_WOS_V1_QA_PREVIEW === 'true'
    ? '/api/workshop-orders/v1-qa/assignment'
    : '/api/workshop-orders/v1/assignment';

export interface WosAssignmentHttpResult {
  readonly status: number;
  readonly ok: boolean;
  readonly code: string;
  readonly data: unknown;
}

export interface WosWorkshopWorker {
  readonly id: string;
  readonly employeeName: string;
  readonly employeeCode: string | null;
  readonly workerRole: WosWorkshopWorkerRole;
  readonly isActive: boolean;
  readonly notes: string | null;
}

export interface WosProductionAssignment {
  readonly id: string;
  readonly orderVersion: number;
  readonly versionLabel: string;
  readonly primaryWorker: WosWorkshopWorker;
  readonly assistantWorkers: readonly WosWorkshopWorker[];
  readonly assignmentRevision: number;
  readonly assignedAt: string;
  readonly assignedByProfileId: string;
  readonly assignedByProfile: {
    readonly id: string;
    readonly fullName: string | null;
    readonly role: string;
  } | null;
  readonly changeReason: string | null;
}

export interface WosAssignmentView {
  readonly status: WosWorkshopAssignmentStatus;
  readonly order: {
    readonly id: string;
    readonly orderNumber: string;
    readonly productName: string;
    readonly workflowStatus: string;
    readonly orderVersion: number;
    readonly versionLabel: string;
    readonly currentBatchQuantity: number;
  };
  readonly assignment: WosProductionAssignment | null;
  readonly staleAssignment: WosProductionAssignment | null;
  readonly workers: readonly WosWorkshopWorker[];
  readonly history: readonly {
    readonly id: string;
    readonly orderVersion: number;
    readonly versionLabel: string;
    readonly previousPrimaryWorker: WosWorkshopWorker | null;
    readonly newPrimaryWorker: WosWorkshopWorker;
    readonly previousAssistantWorkers: readonly WosWorkshopWorker[];
    readonly newAssistantWorkers: readonly WosWorkshopWorker[];
    readonly actorProfileId: string;
    readonly actorProfile: {
      readonly id: string;
      readonly fullName: string | null;
      readonly role: string;
    } | null;
    readonly changeReason: string | null;
    readonly requestId: string;
    readonly createdAt: string;
  }[];
  readonly canEdit: boolean;
  readonly canManageRoster: boolean;
  readonly canStart: false;
  readonly productionStarted: false;
}

async function readResponse(response: Response): Promise<WosAssignmentHttpResult> {
  let value: unknown = null;
  try {
    value = await response.json();
  } catch {
    return {
      status: response.status,
      ok: false,
      code: 'INVALID_JSON_RESPONSE',
      data: null,
    };
  }
  const row = value && typeof value === 'object' && !Array.isArray(value)
    ? value as Record<string, unknown>
    : null;
  return {
    status: response.status,
    ok: response.ok && row?.ok === true,
    code: typeof row?.code === 'string' ? row.code : 'UNKNOWN_RESPONSE',
    data: row?.data ?? null,
  };
}

export async function fetchWosAssignment(
  orderId: string,
  signal?: AbortSignal,
): Promise<WosAssignmentHttpResult> {
  const response = await fetch(
    ASSIGNMENT_HTTP_PATH + '?view=assignment&orderId=' + encodeURIComponent(orderId),
    {
      method: 'GET',
      credentials: 'same-origin',
      cache: 'no-store',
      signal,
      headers: { Accept: 'application/json' },
    },
  );
  return readResponse(response);
}

export async function fetchWosWorkshopRoster(
  search?: string,
  signal?: AbortSignal,
): Promise<WosAssignmentHttpResult> {
  const suffix = search?.trim()
    ? '&search=' + encodeURIComponent(search.trim())
    : '';
  const response = await fetch(
    ASSIGNMENT_HTTP_PATH + '?view=roster' + suffix,
    {
      method: 'GET',
      credentials: 'same-origin',
      cache: 'no-store',
      signal,
      headers: { Accept: 'application/json' },
    },
  );
  return readResponse(response);
}

export async function submitWosAssignment(
  operation: WosAssignmentOperation,
): Promise<WosAssignmentHttpResult> {
  const response = await fetch(ASSIGNMENT_HTTP_PATH, {
    method: 'POST',
    credentials: 'same-origin',
    cache: 'no-store',
    headers: {
      Accept: 'application/json',
      'Content-Type': 'application/json',
      'x-wos-v1-assignment': '1',
    },
    body: JSON.stringify(operation),
  });
  return readResponse(response);
}
