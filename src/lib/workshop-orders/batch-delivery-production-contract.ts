import { z } from 'zod';

const uuid = z.string().uuid();
const timestamp = z.string().datetime({ offset: true });
const positiveInt = z.number().int().positive().max(2147483647);
const nonNegativeInt = z.number().int().nonnegative().max(2147483647);
const note = z.string().trim().max(500).nullable();
const materialType = z.enum([
  'INCOMING_MATERIAL',
  'FILM',
  'FIXTURE',
  'SIGNED_SAMPLE',
]);

export const WOS_BATCH_PRODUCTION_STAGES = [
  'ALL',
  'WAITING_MATERIAL',
  'MATERIAL_READY',
  'SCHEDULED',
  'RELEASED',
  'IN_PRODUCTION',
  'PAUSED',
  'PENDING_SHIPMENT',
  'DELIVERY_COMPLETE',
  'CLOSED',
] as const;

export type WosBatchProductionStage =
  (typeof WOS_BATCH_PRODUCTION_STAGES)[number];

const createTask = z.object({
  operation: z.literal('CREATE_TASK'),
  requestId: uuid,
  taskId: uuid,
  orderId: uuid,
  targetQuantity: positiveInt,
  deliveryBatchIds: z.array(uuid).max(20),
  requestedStart: timestamp.nullable(),
  note: note.optional(),
}).strict();

const receiveMaterial = z.object({
  operation: z.literal('RECEIVE_MATERIAL'),
  requestId: uuid,
  taskId: uuid,
  resourceType: materialType,
  unit: z.string().trim().min(1).max(24),
  quantity: z.number().positive().max(999999999.999),
  arrivedAt: timestamp,
  note: note.optional(),
}).strict();

const allocateMaterial = z.object({
  operation: z.literal('ALLOCATE_MATERIAL'),
  requestId: uuid,
  taskId: uuid,
  arrivalId: uuid,
  quantity: z.number().positive().max(999999999.999),
  note: note.optional(),
}).strict();

const materialReady = z.object({
  operation: z.literal('MATERIAL_READY'),
  requestId: uuid,
  taskId: uuid,
  physicalCheckAttested: z.literal(true),
  note: z.string().trim().min(5).max(500),
}).strict();

const previewSchedule = z.object({
  operation: z.literal('PREVIEW_SCHEDULE'),
  requestId: uuid,
  taskId: uuid,
  machineId: uuid,
  expectedConfigurationRevision: positiveInt,
  requestedStart: timestamp,
  primaryWorkerId: uuid,
  assistantWorkerIds: z.array(uuid).max(20),
  note: note.optional(),
}).strict();

const publishSchedule = previewSchedule.extend({
  operation: z.literal('PUBLISH_SCHEDULE'),
  previewRequestId: uuid,
}).strict();

const releaseTask = z.object({
  operation: z.literal('RELEASE_TASK'),
  requestId: uuid,
  taskId: uuid,
  scheduleRevisionId: uuid,
  note: z.string().trim().min(5).max(500),
}).strict();

const startTask = z.object({
  operation: z.literal('START_TASK'),
  requestId: uuid,
  taskId: uuid,
  releaseId: uuid,
  startedAt: timestamp,
  note: note.optional(),
}).strict();

const pauseTask = z.object({
  operation: z.literal('PAUSE_TASK'),
  requestId: uuid,
  taskId: uuid,
  runId: uuid,
  pausedAt: timestamp,
  reason: z.string().trim().min(5).max(500),
}).strict();

const resumeTask = z.object({
  operation: z.literal('RESUME_TASK'),
  requestId: uuid,
  taskId: uuid,
  runId: uuid,
  resumedAt: timestamp,
  note: note.optional(),
}).strict();

const reportProduction = z.object({
  operation: z.literal('REPORT_PRODUCTION'),
  requestId: uuid,
  taskId: uuid,
  runId: uuid,
  reportKind: z.enum(['REPORT', 'CORRECTION']),
  goodDelta: z.number().int().min(-2147483647).max(2147483647),
  defectDelta: z.number().int().min(-2147483647).max(2147483647),
  actualWorkerId: uuid.nullable(),
  correctsReportId: uuid.nullable(),
  reason: z.string().trim().min(5).max(500).nullable(),
  note: note.optional(),
  recordedAt: timestamp,
}).strict();

const finishTask = z.object({
  operation: z.literal('FINISH_TASK'),
  requestId: uuid,
  taskId: uuid,
  runId: uuid,
  finishMode: z.enum(['NORMAL', 'SHORT']),
  reason: z.string().trim().min(5).max(500).nullable(),
  finishedAt: timestamp,
}).strict();

const allocateGoods = z.object({
  operation: z.literal('ALLOCATE_GOODS'),
  requestId: uuid,
  taskId: uuid,
  deliveryBatchId: uuid,
  quantity: positiveInt,
  note: note.optional(),
  allocatedAt: timestamp,
}).strict();

const shipmentItem = z.object({
  allocationId: uuid,
  quantity: positiveInt,
}).strict();

const shipGoods = z.object({
  operation: z.literal('SHIP_GOODS'),
  requestId: uuid,
  orderId: uuid,
  items: z.array(shipmentItem).min(1).max(100),
  shippedAt: timestamp,
  deliveryDocumentId: uuid.nullable(),
  note: note.optional(),
}).strict();

const correctShipment = z.object({
  operation: z.literal('CORRECT_SHIPMENT'),
  requestId: uuid,
  shipmentItemId: uuid,
  quantity: positiveInt,
  reason: z.string().trim().min(5).max(500),
}).strict();

const prepareInsertion = z.object({
  operation: z.literal('PREPARE_INSERTION'),
  requestId: uuid,
  rootTaskId: uuid,
  rootRunId: uuid,
  insertedTaskId: uuid,
  note: note.optional(),
}).strict();

const startInsertion = z.object({
  operation: z.literal('START_INSERTION'),
  requestId: uuid,
  insertionId: uuid,
  startedAt: timestamp,
}).strict();

const cancelInsertion = z.object({
  operation: z.literal('CANCEL_INSERTION'),
  requestId: uuid,
  insertionId: uuid,
  reason: z.string().trim().min(5).max(500),
}).strict();

const splitTask = z.object({
  operation: z.literal('SPLIT_TASK'),
  requestId: uuid,
  sourceTaskId: uuid,
  targetQuantities: z.array(positiveInt).min(2).max(20),
  note: note.optional(),
}).strict();

const mergeTasks = z.object({
  operation: z.literal('MERGE_TASKS'),
  requestId: uuid,
  sourceTaskIds: z.array(uuid).min(2).max(20),
  note: note.optional(),
}).strict();

const closeOrder = z.object({
  operation: z.literal('CLOSE_ORDER'),
  requestId: uuid,
  orderId: uuid,
  note: z.string().trim().min(5).max(500),
}).strict();

const operation = z.discriminatedUnion('operation', [
  createTask,
  receiveMaterial,
  allocateMaterial,
  materialReady,
  previewSchedule,
  publishSchedule,
  releaseTask,
  startTask,
  pauseTask,
  resumeTask,
  reportProduction,
  finishTask,
  allocateGoods,
  shipGoods,
  correctShipment,
  prepareInsertion,
  startInsertion,
  cancelInsertion,
  splitTask,
  mergeTasks,
  closeOrder,
]).superRefine((value, context) => {
  if (value.operation === 'REPORT_PRODUCTION') {
    if (value.goodDelta === 0 && value.defectDelta === 0) {
      context.addIssue({
        code: 'custom',
        path: ['goodDelta'],
        message: 'QUANTITY_REQUIRED',
      });
    }
    if (value.reportKind === 'REPORT'
      && (value.goodDelta < 0 || value.defectDelta < 0)) {
      context.addIssue({
        code: 'custom',
        path: ['goodDelta'],
        message: 'REPORT_MUST_BE_POSITIVE',
      });
    }
    if (value.reportKind === 'CORRECTION'
      && (!value.correctsReportId || !value.reason)) {
      context.addIssue({
        code: 'custom',
        path: ['correctsReportId'],
        message: 'CORRECTION_TARGET_REQUIRED',
      });
    }
  }
  if (value.operation === 'FINISH_TASK'
    && value.finishMode === 'SHORT'
    && !value.reason) {
    context.addIssue({
      code: 'custom',
      path: ['reason'],
      message: 'SHORT_REASON_REQUIRED',
    });
  }
  if ('assistantWorkerIds' in value) {
    if (new Set(value.assistantWorkerIds).size
      !== value.assistantWorkerIds.length) {
      context.addIssue({
        code: 'custom',
        path: ['assistantWorkerIds'],
        message: 'DUPLICATE_ASSISTANT_WORKER',
      });
    }
    if (value.assistantWorkerIds.includes(value.primaryWorkerId)) {
      context.addIssue({
        code: 'custom',
        path: ['assistantWorkerIds'],
        message: 'PRIMARY_WORKER_CANNOT_BE_ASSISTANT',
      });
    }
  }
});

export type WosBatchProductionOperation = z.infer<typeof operation>;

export const wosBatchProductionReadQuerySchema = z.object({
  view: z.enum(['workspace', 'order']),
  orderId: uuid.optional(),
  stage: z.enum(WOS_BATCH_PRODUCTION_STAGES).optional(),
  query: z.string().trim().max(80).optional(),
  limit: z.coerce.number().int().min(1).max(100).optional(),
}).strict().superRefine((value, context) => {
  if (value.view === 'order' && !value.orderId) {
    context.addIssue({
      code: 'custom',
      path: ['orderId'],
      message: 'ORDER_ID_REQUIRED',
    });
  }
  if (value.view !== 'order' && value.orderId) {
    context.addIssue({
      code: 'custom',
      path: ['orderId'],
      message: 'ORDER_ID_NOT_ALLOWED',
    });
  }
});

export type WosBatchProductionReadQuery =
  z.infer<typeof wosBatchProductionReadQuerySchema>;

export function parseWosBatchProductionOperation(
  value: unknown,
): WosBatchProductionOperation | null {
  const parsed = operation.safeParse(value);
  return parsed.success ? parsed.data : null;
}

export function parseWosBatchProductionReadQuery(
  requestUrl: string,
): WosBatchProductionReadQuery | null {
  try {
    const search = new URL(requestUrl).searchParams;
    const allowed = new Set(['view', 'orderId', 'stage', 'query', 'limit']);
    const keys = Array.from(search.keys());
    if (keys.some(key => !allowed.has(key))
      || keys.length !== new Set(keys).size) return null;
    const parsed = wosBatchProductionReadQuerySchema.safeParse({
      view: search.get('view') ?? undefined,
      orderId: search.get('orderId') ?? undefined,
      stage: search.get('stage') ?? undefined,
      query: search.get('query') ?? undefined,
      limit: search.get('limit') ?? undefined,
    });
    return parsed.success ? parsed.data : null;
  } catch {
    return null;
  }
}

export interface WosBatchTaskView {
  readonly id: string;
  readonly taskNumber: string;
  readonly versionLabel: string;
  readonly targetQuantity: number;
  readonly status: string;
  readonly materialReady: boolean;
  readonly materialRevision: number;
  readonly scheduleRevision: number;
  readonly goodQuantity: number;
  readonly defectQuantity: number;
  readonly allocatedGoodQuantity: number;
  readonly unallocatedGoodQuantity: number;
  readonly netShippedQuantity: number;
  readonly remainingTargetQuantity: number;
  readonly materialRequirements: readonly {
    readonly resourceType: string;
    readonly unit: string;
    readonly requiredQuantity: number;
    readonly reservedQuantity: number;
  }[];
  readonly productionReports: readonly {
    readonly id: string;
    readonly reportKind: string;
    readonly goodDelta: number;
    readonly defectDelta: number;
    readonly reason: string | null;
    readonly note: string | null;
    readonly actualWorkerId: string | null;
    readonly createdAt: string;
  }[];
  readonly goodAllocations: readonly {
    readonly id: string;
    readonly deliveryBatchId: string;
    readonly quantity: number;
    readonly netShippedQuantity: number;
    readonly createdAt: string;
  }[];
  readonly shipmentItems: readonly {
    readonly id: string;
    readonly allocationId: string;
    readonly quantity: number;
    readonly correctedQuantity: number;
    readonly createdAt: string;
  }[];
  readonly currentSchedule: {
    readonly id: string;
    readonly revision: number;
    readonly machineId: string;
    readonly machineName: string;
    readonly machineCode: string | null;
    readonly configurationRevision: number;
    readonly scheduledStart: string;
    readonly scheduledEnd: string;
    readonly plannedQuantity: number;
    readonly effectiveMinutes: number;
    readonly workingDayCount: number;
    readonly segmentCount: number;
    readonly primaryWorkerId: string;
    readonly assistantWorkerIds: readonly string[];
  } | null;
  readonly activeRelease: {
    readonly id: string;
    readonly scheduleRevisionId: string;
    readonly machineId: string;
    readonly releasedAt: string;
  } | null;
  readonly openRun: {
    readonly id: string;
    readonly status: string;
    readonly machineId: string;
    readonly machineHeld: boolean;
    readonly startedAt: string | null;
    readonly pausedAt: string | null;
    readonly resumedAt: string | null;
  } | null;
  readonly activeInsertion: {
    readonly id: string;
    readonly status: string;
    readonly rootTaskId: string;
    readonly rootRunId: string;
    readonly insertedTaskId: string;
    readonly insertedRunId: string;
    readonly machineId: string;
  } | null;
  readonly executionSealed: boolean;
  readonly canManageMaterial: boolean;
  readonly canSchedule: boolean;
  readonly canRelease: boolean;
  readonly canPrepareInsertion: boolean;
  readonly eligibilityReason: string | null;
  readonly canStart: boolean;
  readonly canResume: boolean;
}

export interface WosBatchOrderView {
  readonly status: 'OK';
  readonly stage: WosBatchProductionStage;
  readonly order: {
    readonly id: string;
    readonly orderNumber: string;
    readonly customerName: string;
    readonly projectName: string | null;
    readonly productName: string;
    readonly versionLabel: string;
    readonly version: number;
    readonly workflowStatus: string;
    readonly plannedShipDate: string | null;
    readonly splitDelivery: boolean;
  };
  readonly batches: readonly {
    readonly id: string;
    readonly batchNumber: number;
    readonly quantity: number;
    readonly plannedShipDate: string;
    readonly versionLabel: string;
    readonly allocatedQuantity: number;
    readonly netShippedQuantity: number;
    readonly outstandingQuantity: number;
  }[];
  readonly materialArrivals: readonly {
    readonly id: string;
    readonly resourceType: string;
    readonly unit: string;
    readonly quantity: number;
    readonly remainingQuantity: number;
    readonly arrivedAt: string;
    readonly note: string | null;
  }[];
  readonly tasks: readonly WosBatchTaskView[];
  readonly totals: {
    readonly customerDemand: number;
    readonly plannedTaskTarget: number;
    readonly goodQuantity: number;
    readonly defectQuantity: number;
    readonly allocatedGoodQuantity: number;
    readonly unallocatedGoodQuantity: number;
    readonly netShippedQuantity: number;
    readonly remainingProductionQuantity: number;
    readonly unarrangedProductionQuantity: number;
    readonly customerOutstandingQuantity: number;
    readonly overproducedQuantity: number;
  };
  readonly capabilities: {
    readonly canManageTasks: boolean;
    readonly canRelease: boolean;
    readonly canExecute: boolean;
    readonly canShortClose: boolean;
    readonly canShip: boolean;
    readonly canCloseOrder: boolean;
    readonly closeReady: boolean;
  };
}

export interface WosBatchWorkspaceResult {
  readonly status: 'OK';
  readonly stage: WosBatchProductionStage;
  readonly items: readonly WosBatchOrderView[];
  readonly counts: Readonly<Record<WosBatchProductionStage, number>>;
  readonly timezone: 'Asia/Shanghai';
}

export function isWosBatchOrderView(
  value: unknown,
  expectedOrderId?: string,
): value is WosBatchOrderView {
  if (!value || typeof value !== 'object') return false;
  const row = value as Partial<WosBatchOrderView>;
  return row.status === 'OK'
    && Boolean(row.order && typeof row.order.id === 'string')
    && (expectedOrderId === undefined || row.order?.id === expectedOrderId)
    && Array.isArray(row.batches)
    && Array.isArray(row.tasks)
    && Boolean(row.totals && row.capabilities);
}

export function isWosBatchWorkspaceResult(
  value: unknown,
): value is WosBatchWorkspaceResult {
  if (!value || typeof value !== 'object') return false;
  const row = value as Partial<WosBatchWorkspaceResult>;
  return row.status === 'OK'
    && Array.isArray(row.items)
    && Boolean(row.counts)
    && row.timezone === 'Asia/Shanghai'
    && row.items.every(item => isWosBatchOrderView(item));
}

export function isWosBatchMutationResult(
  value: unknown,
): value is Record<string, unknown> & { readonly status: string } {
  return Boolean(value
    && typeof value === 'object'
    && typeof (value as Record<string, unknown>).status === 'string');
}
