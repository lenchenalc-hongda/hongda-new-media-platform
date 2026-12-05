import { z } from 'zod';

const uuid = z.string().uuid();
const version = z.number().int().positive().max(2147483646);
const scheduleRevision = z.number().int().positive().max(2147483646);
const localTime = z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/);
const localDate = z.string()
  .regex(/^\d{4}-\d{2}-\d{2}$/)
  .refine(value => {
    const parsed = new Date(value + 'T00:00:00Z');
    return Number.isFinite(parsed.getTime())
      && parsed.toISOString().slice(0, 10) === value;
  }, 'INVALID_CALENDAR_DATE');
const note = z.string().trim().max(500);
const isoDateTime = z.string().datetime({ offset: true });

export const WOS_SCHEDULING_OPERATIONS = [
  'SAVE_MACHINE',
  'ACCEPT_FOR_SCHEDULING',
  'PUBLISH_SCHEDULE',
  'RESCHEDULE_SCHEDULE',
] as const;

export type WosSchedulingOperationName =
  (typeof WOS_SCHEDULING_OPERATIONS)[number];

const saveMachine = z.object({
  operation: z.literal('SAVE_MACHINE'),
  requestId: uuid,
  machineId: uuid.nullable(),
  machineName: z.string().trim().min(1).max(120),
  machineCode: z.string().trim().max(60).nullable(),
  isActive: z.boolean(),
  capacityPerHour: z.number().int().positive().max(1000000),
  weekdays: z.array(z.number().int().min(1).max(7)).min(1).max(7),
  localStartTime: localTime,
  localEndTime: localTime,
}).strict();

const acceptForScheduling = z.object({
  operation: z.literal('ACCEPT_FOR_SCHEDULING'),
  requestId: uuid,
  orderId: uuid,
  expectedVersion: version,
  baselineId: uuid,
  note: note.optional(),
}).strict();

const publishSchedule = z.object({
  operation: z.literal('PUBLISH_SCHEDULE'),
  requestId: uuid,
  orderId: uuid,
  expectedVersion: version,
  machineId: uuid,
  scheduleDate: localDate,
  startTime: localTime,
  endTime: localTime,
  primaryWorkerId: uuid,
  assistantWorkerIds: z.array(uuid).max(20),
  plannedQuantity: z.number().int().positive().max(2147483647),
  note: note.optional(),
}).strict();

const reschedule = z.object({
  operation: z.literal('RESCHEDULE_SCHEDULE'),
  requestId: uuid,
  orderId: uuid,
  expectedVersion: version,
  expectedScheduleRevision: scheduleRevision,
  machineId: uuid,
  scheduleDate: localDate,
  startTime: localTime,
  endTime: localTime,
  primaryWorkerId: uuid,
  assistantWorkerIds: z.array(uuid).max(20),
  plannedQuantity: z.number().int().positive().max(2147483647),
  note: note.min(5),
}).strict();

const operation = z.discriminatedUnion('operation', [
  saveMachine,
  acceptForScheduling,
  publishSchedule,
  reschedule,
]).superRefine((value, context) => {
  if (value.operation === 'SAVE_MACHINE') {
    if (new Set(value.weekdays).size !== value.weekdays.length) {
      context.addIssue({
        code: 'custom',
        path: ['weekdays'],
        message: 'DUPLICATE_WEEKDAY',
      });
    }
    if (value.localStartTime >= value.localEndTime) {
      context.addIssue({
        code: 'custom',
        path: ['localEndTime'],
        message: 'WORK_WINDOW_ORDER_INVALID',
      });
    }
    return;
  }
  if (value.operation === 'ACCEPT_FOR_SCHEDULING') return;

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
  if (value.startTime >= value.endTime) {
    context.addIssue({
      code: 'custom',
      path: ['endTime'],
      message: 'SCHEDULE_INTERVAL_INVALID',
    });
  }
});

export type WosSaveMachineOperation = z.infer<typeof saveMachine>;
export type WosAcceptForSchedulingOperation =
  z.infer<typeof acceptForScheduling>;
export type WosPublishScheduleOperation = z.infer<typeof publishSchedule>;
export type WosRescheduleOperation = z.infer<typeof reschedule>;
export type WosSchedulingOperation = z.infer<typeof operation>;

export const wosSchedulingReadQuerySchema = z.object({
  view: z.enum(['board', 'order', 'resources']).default('board'),
  orderId: uuid.optional(),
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

export type WosSchedulingReadQuery =
  z.infer<typeof wosSchedulingReadQuerySchema>;

export function parseWosSchedulingOperation(
  value: unknown,
): WosSchedulingOperation | null {
  const parsed = operation.safeParse(value);
  return parsed.success ? parsed.data : null;
}

export function parseWosSchedulingReadQuery(
  requestUrl: string,
): WosSchedulingReadQuery | null {
  try {
    const search = new URL(requestUrl).searchParams;
    const keys = Array.from(search.keys());
    if (keys.some(key => !['view', 'orderId'].includes(key))
      || keys.length !== new Set(keys).size) return null;
    const parsed = wosSchedulingReadQuerySchema.safeParse({
      view: search.get('view') ?? undefined,
      orderId: search.get('orderId') ?? undefined,
    });
    return parsed.success ? parsed.data : null;
  } catch {
    return null;
  }
}

function object(value: unknown): Record<string, unknown> | null {
  return value && typeof value === 'object' && !Array.isArray(value)
    ? value as Record<string, unknown>
    : null;
}

export function isWosMachineListResult(value: unknown): boolean {
  const row = object(value);
  return Boolean(row
    && row.status === 'OK'
    && Array.isArray(row.machines)
    && typeof row.canManage === 'boolean'
    && row.timezone === 'Asia/Shanghai');
}

export function isWosScheduleWorkerListResult(value: unknown): boolean {
  const row = object(value);
  return Boolean(row && row.status === 'OK' && Array.isArray(row.workers));
}

export function isWosScheduleBoardResult(value: unknown): boolean {
  const row = object(value);
  const counts = object(row?.counts);
  const capabilities = object(row?.capabilities);
  return Boolean(row
    && row.status === 'OK'
    && Array.isArray(row.items)
    && counts
    && Number.isSafeInteger(counts.READY_TO_SCHEDULE)
    && Number.isSafeInteger(counts.SCHEDULED)
    && capabilities
    && capabilities.canStart === false
    && capabilities.productionStarted === false
    && row.timezone === 'Asia/Shanghai');
}

export function isWosScheduleOrderResult(
  value: unknown,
  expectedOrderId?: string,
): boolean {
  const row = object(value);
  const order = object(row?.order);
  const capabilities = object(row?.capabilities);
  return Boolean(row
    && row.status === 'OK'
    && order
    && typeof order.id === 'string'
    && (expectedOrderId === undefined || order.id === expectedOrderId)
    && typeof order.workflowStatus === 'string'
    && Array.isArray(row.history)
    && Array.isArray(row.blockers)
    && capabilities
    && capabilities.canStart === false
    && capabilities.productionStarted === false);
}

export function isWosMachineSaveResult(
  value: unknown,
  request: WosSaveMachineOperation,
): boolean {
  const row = object(value);
  const machine = object(row?.machine);
  if (!row
    || !['SAVED', 'REPLAYED'].includes(String(row.status))
    || !machine
    || typeof machine.id !== 'string'
    || row.canStart !== false) return false;
  return request.machineId === null || machine.id === request.machineId;
}

export function isWosSchedulingMutationResult(
  value: unknown,
  request:
    | WosAcceptForSchedulingOperation
    | WosPublishScheduleOperation
    | WosRescheduleOperation,
): boolean {
  const row = object(value);
  if (!row
    || !['APPLIED', 'REPLAYED'].includes(String(row.status))
    || row.orderId !== request.orderId
    || row.requestId !== request.requestId
    || row.canStart !== false
    || row.productionStarted !== false) return false;

  if (request.operation === 'ACCEPT_FOR_SCHEDULING') {
    return row.version === request.expectedVersion + 1
      && row.workflowStatus === 'READY_TO_SCHEDULE'
      && row.baselineId === request.baselineId;
  }

  return row.workflowStatus === 'SCHEDULED'
    && row.version === request.expectedVersion + 1
    && Number.isSafeInteger(row.scheduleRevision)
    && (
      request.operation === 'PUBLISH_SCHEDULE'
        ? Number(row.scheduleRevision) >= 1
        : row.scheduleRevision === request.expectedScheduleRevision + 1
    );
}

export function wosSchedulingOperationRoleAllowed(
  request: WosSchedulingOperation,
  role: unknown,
): boolean {
  if (request.operation === 'SAVE_MACHINE'
    || request.operation === 'ACCEPT_FOR_SCHEDULING') {
    return role === 'admin' || role === 'manager';
  }
  return role === 'admin' || role === 'manager' || role === 'operator';
}

export function shanghaiLocalToIso(date: string, time: string): string | null {
  const value = new Date(`${date}T${time}:00+08:00`);
  if (!Number.isFinite(value.getTime())) return null;
  const local = new Date(value.getTime() + 8 * 60 * 60 * 1000);
  return local.toISOString().slice(0, 10) === date
    && local.toISOString().slice(11, 16) === time
    ? value.toISOString()
    : null;
}
