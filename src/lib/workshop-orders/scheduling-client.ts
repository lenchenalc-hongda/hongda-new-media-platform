import type {
  WosAcceptForSchedulingOperation,
  WosPublishScheduleOperation,
  WosRescheduleOperation,
  WosSaveMachineOperation,
  WosSchedulingOperation,
} from './scheduling-contract';

const WOS_SCHEDULING_HTTP_PATH =
  process.env.NEXT_PUBLIC_WOS_V1_QA_PREVIEW === 'true'
    ? '/api/workshop-orders/v1-qa/scheduling'
    : '/api/workshop-orders/v1/scheduling';

export interface WosSchedulingHttpResult {
  readonly status: number;
  readonly ok: boolean;
  readonly code: string;
  readonly data: unknown;
}

export interface WosMachineWindow {
  readonly id?: string;
  readonly weekday: number;
  readonly localStartTime: string;
  readonly localEndTime: string;
}

export interface WosProductionMachine {
  readonly id: string;
  readonly organizationId: string;
  readonly machineName: string;
  readonly machineCode: string | null;
  readonly isActive: boolean;
  readonly capacityPerHour: number;
  readonly capacitySource: 'MANUAL_ESTIMATE';
  readonly capacityEnteredByProfileId: string;
  readonly capacityEnteredAt: string;
  readonly configurationRevision: number;
  readonly windows: readonly WosMachineWindow[];
}

export interface WosScheduleSegment {
  readonly id?: string;
  readonly sequence: number;
  readonly workDate: string;
  readonly weekday: number;
  readonly windowLocalStartTime: string;
  readonly windowLocalEndTime: string;
  readonly scheduledStart: string;
  readonly scheduledEnd: string;
  readonly effectiveMinutes: number;
  readonly capacityPerHour: number;
}

export interface WosSchedulingWorker {
  readonly id: string;
  readonly employeeName: string;
  readonly employeeCode: string | null;
  readonly workerRole: string;
  readonly isActive: boolean;
  readonly notes: string | null;
}

export interface WosScheduleRevision {
  readonly id: string;
  readonly orderId: string;
  readonly sourceOrderVersion: number;
  readonly orderVersion: number;
  readonly productionVersionLabel: string;
  readonly revision: number;
  readonly status: string;
  readonly machine: {
    readonly id: string;
    readonly machineName: string;
    readonly machineCode: string | null;
  };
  readonly requestedStart: string;
  readonly scheduledStart: string;
  readonly scheduledEnd: string;
  readonly startAdjusted: boolean;
  readonly startAdjustmentReason: string | null;
  readonly timezone: 'Asia/Shanghai';
  readonly shiftCode: string;
  readonly effectiveMinutes: number;
  readonly workingDayCount: number;
  readonly segmentCount: number;
  readonly primaryWorker: WosSchedulingWorker;
  readonly assistantWorkers: readonly WosSchedulingWorker[];
  readonly plannedQuantity: number;
  readonly estimatedHours: number;
  readonly capacityPerHour: number;
  readonly capacityQuantity: number;
  readonly capacitySource: 'MANUAL_ESTIMATE';
  readonly proofSetDigest: string;
  readonly baselineId: string;
  readonly acceptanceRequestId: string;
  readonly requestId: string;
  readonly previousRevisionId: string | null;
  readonly createdByProfileId: string;
  readonly note: string | null;
  readonly createdAt: string;
  readonly supersededAt: string | null;
  readonly cancelledAt: string | null;
  readonly cancelReason: string | null;
  readonly configurationSnapshot: Record<string, unknown>;
  readonly segments: readonly WosScheduleSegment[];
}

export interface WosScheduleBoardItem {
  readonly id: string;
  readonly orderNumber: string;
  readonly customerName: string;
  readonly productName: string;
  readonly requestedQuantity: number;
  readonly currentBatchQuantity: number;
  readonly workflowStatus: 'READY_TO_SCHEDULE' | 'SCHEDULED';
  readonly version: number;
  readonly versionLabel: string;
  readonly plannedShipDate: string | null;
  readonly priority: string;
  readonly isUrgent: boolean;
  readonly updatedAt: string;
  readonly schedule: {
    readonly id: string;
    readonly revision: number;
    readonly machineName: string;
    readonly scheduledStart: string;
    readonly scheduledEnd: string;
    readonly shiftCode: string;
    readonly effectiveMinutes: number;
    readonly estimatedHours: number;
    readonly workingDayCount: number;
    readonly segmentCount: number;
    readonly primaryWorkerName: string;
    readonly primaryWorkerRole: string;
    readonly assistantWorkerIds: readonly string[];
  } | null;
}

export interface WosScheduleBoardResult {
  readonly status: 'OK';
  readonly items: readonly WosScheduleBoardItem[];
  readonly counts: {
    readonly READY_TO_SCHEDULE: number;
    readonly SCHEDULED: number;
  };
  readonly timezone: 'Asia/Shanghai';
  readonly capabilities: {
    readonly canManageMachines: boolean;
    readonly canPublish: boolean;
    readonly canStart: false;
    readonly productionStarted: false;
  };
}

export interface WosScheduleOrderResult {
  readonly status: 'OK';
  readonly order: {
    readonly id: string;
    readonly orderNumber: string;
    readonly customerName: string;
    readonly productName: string;
    readonly requestedQuantity: number;
    readonly currentBatchQuantity: number;
    readonly workflowStatus: string;
    readonly version: number;
    readonly versionLabel: string;
    readonly plannedShipDate: string | null;
    readonly priority: string;
    readonly isUrgent: boolean;
  };
  readonly acceptance: {
    readonly id: string;
    readonly requestId: string;
    readonly acceptedOrderVersion: number;
    readonly resultOrderVersion: number;
    readonly productionVersionLabel: string;
    readonly baselineId: string;
    readonly m2RequestId: string;
    readonly proofSetDigest: string;
    readonly actorProfileId: string;
    readonly note: string | null;
    readonly createdAt: string;
  } | null;
  readonly currentSchedule: WosScheduleRevision | null;
  readonly history: readonly WosScheduleRevision[];
  readonly assignment: readonly {
    readonly id: string;
    readonly orderVersion: number;
    readonly versionLabel: string;
    readonly assignmentRevision: number;
    readonly primaryWorkerId: string;
    readonly assistantWorkerIds: readonly string[];
    readonly status: string;
  }[];
  readonly blockers: readonly {
    readonly code: string;
    readonly label: string;
  }[];
  readonly capabilities: {
    readonly canAccept: boolean;
    readonly canPublish: boolean;
    readonly canReschedule: boolean;
    readonly canStart: false;
    readonly productionStarted: false;
  };
}

export interface WosSchedulePreviewConflict {
  readonly sequence: number;
  readonly scheduledStart: string;
  readonly scheduledEnd: string;
  readonly resourceType: 'MACHINE' | 'WORKER';
  readonly resourceId: string;
  readonly resourceLabel: string;
  readonly conflictingOrderNumber: string;
  readonly conflictingRevision: number;
}

export interface WosSchedulePreviewPlan {
  readonly requestedStart: string;
  readonly scheduledStart: string;
  readonly scheduledEnd: string;
  readonly startAdjusted: boolean;
  readonly startAdjustmentReason: string | null;
  readonly requiredMinutes: number;
  readonly effectiveMinutes: number;
  readonly effectiveHours: number;
  readonly workingDayCount: number;
  readonly segmentCount: number;
  readonly capacityPerHour: number;
  readonly capacityQuantity: number;
  readonly shiftCode: string;
  readonly segments: readonly WosScheduleSegment[];
}

export interface WosSchedulePreviewResult {
  readonly status: 'OK';
  readonly schedulable: boolean;
  readonly orderId: string;
  readonly expectedVersion: number;
  readonly workflowStatus: string;
  readonly machine: {
    readonly id: string;
    readonly machineName: string;
    readonly machineCode: string | null;
    readonly configurationRevision: number;
  };
  readonly primaryWorkerId: string;
  readonly assistantWorkerIds: readonly string[];
  readonly plannedQuantity: number;
  readonly plan: WosSchedulePreviewPlan;
  readonly conflicts: readonly WosSchedulePreviewConflict[];
  readonly productionStarted: false;
  readonly canStart: false;
}

async function requestJson(
  options: {
    readonly method: 'GET' | 'POST';
    readonly query?: string;
    readonly body?: WosSchedulingOperation;
    readonly signal?: AbortSignal;
  },
): Promise<WosSchedulingHttpResult> {
  const response = await fetch(
    WOS_SCHEDULING_HTTP_PATH + (options.query ?? ''),
    {
      method: options.method,
      credentials: 'same-origin',
      cache: 'no-store',
      signal: options.signal,
      headers: options.method === 'POST'
        ? {
            Accept: 'application/json',
            'Content-Type': 'application/json',
            'x-wos-v1-scheduling': '1',
          }
        : { Accept: 'application/json' },
      body: options.body ? JSON.stringify(options.body) : undefined,
    },
  );
  let value: unknown;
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

export function fetchWosSchedulingResources(
  signal?: AbortSignal,
): Promise<WosSchedulingHttpResult> {
  return requestJson({ method: 'GET', query: '?view=resources', signal });
}

export function fetchWosSchedulingBoard(
  signal?: AbortSignal,
): Promise<WosSchedulingHttpResult> {
  return requestJson({ method: 'GET', query: '?view=board', signal });
}

export function fetchWosSchedulingOrder(
  orderId: string,
  signal?: AbortSignal,
): Promise<WosSchedulingHttpResult> {
  return requestJson({
    method: 'GET',
    query: '?view=order&orderId=' + encodeURIComponent(orderId),
    signal,
  });
}

export function submitWosSaveMachine(
  body: WosSaveMachineOperation,
): Promise<WosSchedulingHttpResult> {
  return requestJson({ method: 'POST', body });
}

export function submitWosAcceptForScheduling(
  body: WosAcceptForSchedulingOperation,
): Promise<WosSchedulingHttpResult> {
  return requestJson({ method: 'POST', body });
}

export function submitWosPreviewSchedule(
  body: import('./scheduling-contract').WosPreviewScheduleOperation,
): Promise<WosSchedulingHttpResult> {
  return requestJson({ method: 'POST', body });
}

export function submitWosPublishSchedule(
  body: WosPublishScheduleOperation | WosRescheduleOperation,
): Promise<WosSchedulingHttpResult> {
  return requestJson({ method: 'POST', body });
}
