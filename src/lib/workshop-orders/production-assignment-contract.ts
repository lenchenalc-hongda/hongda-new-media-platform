import { z } from 'zod';

export const WOS_WORKSHOP_WORKER_ROLES = [
  'MACHINE_OPERATOR',
  'PRODUCTION_WORKER',
  'TECHNICIAN',
  'TEMPORARY',
  'WORKSHOP_SUPERVISOR',
  'QC_SUPERVISOR',
  'QUALITY_INSPECTOR',
] as const;

export type WosWorkshopWorkerRole =
  (typeof WOS_WORKSHOP_WORKER_ROLES)[number];

export const WOS_WORKSHOP_ASSIGNMENT_STATUSES = [
  'CURRENT',
  'REASSIGNMENT_REQUIRED',
  'UNASSIGNED',
] as const;

export type WosWorkshopAssignmentStatus =
  (typeof WOS_WORKSHOP_ASSIGNMENT_STATUSES)[number];

export const WOS_WORKSHOP_ASSIGNMENT_EDITABLE_ORDER_STATUSES = [
  'WORKSHOP_REVIEW',
  'WAITING_MATERIAL',
  'READINESS_CHECK',
  'READY_TO_START',
] as const;

const uuid = z.string().uuid();
const versionLabel = z.string().regex(/^V[1-9][0-9]{0,20}$/);

export const wosAssignmentReadQuerySchema = z.object({
  view: z.enum(['assignment', 'roster']).default('assignment'),
  orderId: uuid.optional(),
  search: z.string().trim().max(80).optional(),
}).strict().superRefine((value, context) => {
  if (value.view === 'assignment' && !value.orderId) {
    context.addIssue({
      code: 'custom',
      path: ['orderId'],
      message: 'ORDER_ID_REQUIRED',
    });
  }
  if (value.view === 'roster' && value.orderId) {
    context.addIssue({
      code: 'custom',
      path: ['orderId'],
      message: 'ORDER_ID_NOT_ALLOWED_FOR_ROSTER',
    });
  }
});

export type WosAssignmentReadQuery =
  z.infer<typeof wosAssignmentReadQuerySchema>;

const saveWorker = z.object({
  action: z.literal('SAVE_WORKER'),
  requestId: uuid,
  workerId: uuid.nullable(),
  employeeName: z.string().trim().min(1).max(80),
  employeeCode: z.string().trim().max(40).nullable(),
  workerRole: z.enum(WOS_WORKSHOP_WORKER_ROLES),
  isActive: z.boolean(),
  notes: z.string().trim().max(500).nullable(),
}).strict();

const saveAssignment = z.object({
  action: z.literal('SAVE_ASSIGNMENT'),
  requestId: uuid,
  orderId: uuid,
  expectedOrderVersion: z.number().int().positive().max(2147483646),
  expectedVersionLabel: versionLabel,
  expectedAssignmentRevision: z.number().int().nonnegative().max(2147483646),
  primaryWorkerId: uuid,
  assistantWorkerIds: z.array(uuid).max(20),
  changeReason: z.string().trim().max(500).nullable(),
}).strict().superRefine((value, context) => {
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
});

export const wosAssignmentOperationSchema = z.union([
  saveWorker,
  saveAssignment,
]);

export type WosSaveWorkerOperation = z.infer<typeof saveWorker>;
export type WosSaveAssignmentOperation = z.infer<typeof saveAssignment>;
export type WosAssignmentOperation =
  | WosSaveWorkerOperation
  | WosSaveAssignmentOperation;

export function parseWosAssignmentReadQuery(
  requestUrl: string,
): WosAssignmentReadQuery | null {
  try {
    const search = new URL(requestUrl).searchParams;
    const keys = Array.from(search.keys());
    if (keys.some(key => !['view', 'orderId', 'search'].includes(key))
      || keys.length !== new Set(keys).size) return null;
    const parsed = wosAssignmentReadQuerySchema.safeParse({
      view: search.get('view') ?? undefined,
      orderId: search.get('orderId') ?? undefined,
      search: search.get('search') ?? undefined,
    });
    return parsed.success ? parsed.data : null;
  } catch {
    return null;
  }
}

export function parseWosAssignmentOperation(
  value: unknown,
): WosAssignmentOperation | null {
  const parsed = wosAssignmentOperationSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}

export function wosExecutorProfileLabel(role: string | null | undefined): string {
  if (role === 'operator') return '车间主管';
  if (role === 'admin') return '管理员';
  if (role === 'manager') return '经理';
  return '员工';
}

export function wosWorkerRoleLabel(role: unknown): string {
  switch (role) {
    case 'MACHINE_OPERATOR': return '机长';
    case 'PRODUCTION_WORKER': return '普工';
    case 'TECHNICIAN': return '技术员';
    case 'TEMPORARY': return '临时工';
    case 'WORKSHOP_SUPERVISOR': return '车间主管';
    case 'QC_SUPERVISOR': return 'QC 主管';
    case 'QUALITY_INSPECTOR': return '品质员';
    default: return '未知岗位';
  }
}

export function isWosPrimaryWorkerRoleEligible(role: unknown): boolean {
  return typeof role === 'string'
    && (WOS_WORKSHOP_WORKER_ROLES as readonly string[]).includes(role);
}

function object(value: unknown): Record<string, unknown> | null {
  return value && typeof value === 'object' && !Array.isArray(value)
    ? value as Record<string, unknown>
    : null;
}

function workerShape(value: unknown): boolean {
  const row = object(value);
  return Boolean(row
    && uuid.safeParse(row.id).success
    && typeof row.employeeName === 'string'
    && typeof row.workerRole === 'string'
    && typeof row.isActive === 'boolean');
}

export function isWosAssignmentGetResult(value: unknown): boolean {
  const row = object(value);
  if (!row
    || !(WOS_WORKSHOP_ASSIGNMENT_STATUSES as readonly string[])
      .includes(String(row.status))
    || typeof row.canEdit !== 'boolean'
    || typeof row.canManageRoster !== 'boolean'
    || row.canStart !== false
    || row.productionStarted !== false
    || !Array.isArray(row.workers)
    || !Array.isArray(row.history)
    || !row.workers.every(workerShape)) return false;
  return row.assignment === null || object(row.assignment) !== null;
}

export function isWosWorkerListResult(value: unknown): boolean {
  const row = object(value);
  return Boolean(row
    && row.status === 'OK'
    && row.canManage === true
    && Array.isArray(row.workers)
    && row.workers.every(workerShape));
}

export function isWosWorkerSaveResult(value: unknown): boolean {
  const row = object(value);
  return Boolean(row
    && ['SAVED', 'REPLAYED'].includes(String(row.status))
    && workerShape(row.worker)
    && row.canStart === false);
}

export function isWosAssignmentSaveResult(
  value: unknown,
  request: WosSaveAssignmentOperation,
): boolean {
  const row = object(value);
  return Boolean(row
    && ['SAVED', 'REPLAYED', 'UNCHANGED'].includes(String(row.status))
    && row.orderId === request.orderId
    && row.orderVersion === request.expectedOrderVersion
    && row.versionLabel === request.expectedVersionLabel
    && Number.isInteger(row.assignmentRevision)
    && Number(row.assignmentRevision) >= 1
    && row.productionStarted === false
    && row.canStart === false);
}
