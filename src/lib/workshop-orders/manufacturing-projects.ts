import { z } from 'zod';
import type { WosV1CpcCustomerOption } from './production-cpc-options';

const uuid = z.string().uuid();
const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function sanitizeManufacturingSearchQuery(value: string): string {
  return value.trim().slice(0, 80).replace(/[%_\\]/g, '');
}

export const MANUFACTURING_PROJECT_STATUSES = [
  'DRAFT',
  'CONFIRMED',
  'ARCHIVED',
] as const;

export const WOS_MANUFACTURING_PROJECT_PATH =
  '/api/workshop-orders/v1/manufacturing-projects';

export interface WosManufacturingSpec {
  readonly id: string;
  readonly variantId: string;
  readonly revisionNumber: number;
  readonly status: 'DRAFT' | 'CONFIRMED' | 'SUPERSEDED';
  readonly productMaterial: string;
  readonly surfaceTreatment: string | null;
  readonly patternScope: string | null;
  readonly seamTolerance: string | null;
  readonly positionReference: string | null;
  readonly customerAcceptanceStandard: string | null;
  readonly packagingMethod: string | null;
  readonly cartonQuantity: number | null;
  readonly labelMarkingRule: string | null;
  readonly materialNotes: string | null;
  readonly filmSpecNotes: string | null;
  readonly fixtureNotes: string | null;
  readonly changeReason: string;
  readonly confirmedAt: string | null;
  readonly createdAt: string;
}

export interface WosManufacturingVariant {
  readonly id: string;
  readonly projectId: string;
  readonly productName: string;
  readonly skuCode: string | null;
  readonly status: 'DRAFT' | 'CONFIRMED' | 'ARCHIVED';
  readonly revision: number;
  readonly currentSpecRevisionId: string | null;
  readonly currentSpec: WosManufacturingSpec | null;
  readonly orderCount: number;
  readonly lastOrderAt: string | null;
  readonly createdAt: string;
  readonly updatedAt: string;
}

export interface WosManufacturingProject {
  readonly id: string;
  readonly organizationId: string;
  readonly customerId: string;
  readonly customerName: string;
  readonly projectName: string;
  readonly projectCode: string | null;
  readonly processingType: string | null;
  readonly ownerProfileId: string;
  readonly ownerProfile: {
    readonly id: string;
    readonly fullName: string | null;
    readonly role: string;
  } | null;
  readonly status: 'DRAFT' | 'CONFIRMED' | 'ARCHIVED';
  readonly description: string | null;
  readonly sourceKind:
    | 'MANUAL'
    | 'WOS_ORDER'
    | 'LEGACY_PRODUCTION_RECORD'
    | 'PRODUCTION_SHEET'
    | 'EXCEL'
    | 'OWNER_CONFIRMED'
    | 'OTHER';
  readonly sourceReference: string | null;
  readonly verificationStatus: 'VERIFIED' | 'PENDING' | 'REJECTED';
  readonly importedByProfileId: string | null;
  readonly importedAt: string | null;
  readonly revision: number;
  readonly createdAt: string;
  readonly updatedAt: string;
  readonly archivedAt: string | null;
  readonly variantCount: number;
  readonly orderCount: number;
  readonly lastOrderAt: string | null;
}

export interface WosManufacturingProjectDetail {
  readonly status: 'OK';
  readonly project: WosManufacturingProject;
  readonly variants: readonly WosManufacturingVariant[];
  readonly specRevisions: readonly WosManufacturingSpec[];
  readonly recentOrders: readonly {
    readonly id: string;
    readonly orderNumber: string;
    readonly workflowStatus: string;
    readonly version: number;
    readonly versionLabel: string;
    readonly requestedQuantity: number;
    readonly currentBatchQuantity: number;
    readonly variantId: string | null;
    readonly productName: string;
    readonly specRevisionId: string | null;
    readonly createdAt: string;
    readonly updatedAt: string;
  }[];
  readonly events: readonly Record<string, unknown>[];
}

export interface WosManufacturingProjectList {
  readonly status: 'OK';
  readonly projects: readonly WosManufacturingProject[];
  readonly count: number;
  readonly total: number;
  readonly limit: number;
  readonly offset: number;
}

export interface WosManufacturingProjectSelection {
  readonly customerId: string;
  readonly customerName: string;
  readonly projectId: string;
  readonly projectName: string;
  readonly projectOwnerProfileId: string;
  readonly variantId: string;
  readonly variantName: string;
  readonly specRevisionId: string;
  readonly specRevisionNumber: number;
  readonly template: WosManufacturingSpec | null;
}

export interface WosManufacturingBindingState {
  readonly customer: WosV1CpcCustomerOption | null;
  readonly project: WosManufacturingProject | null;
  readonly variant: WosManufacturingVariant | null;
  readonly selection: WosManufacturingProjectSelection | null;
}

export function isWosManufacturingSelectionConsistent(
  selection: WosManufacturingProjectSelection | null,
): selection is WosManufacturingProjectSelection {
  return Boolean(
    selection
    && uuidPattern.test(selection.customerId)
    && uuidPattern.test(selection.projectId)
    && uuidPattern.test(selection.projectOwnerProfileId)
    && uuidPattern.test(selection.variantId)
    && uuidPattern.test(selection.specRevisionId)
    && selection.customerName.trim().length > 0
    && selection.projectName.trim().length > 0
    && selection.variantName.trim().length > 0
    && Number.isSafeInteger(selection.specRevisionNumber)
    && selection.specRevisionNumber > 0
    && selection.template?.status === 'CONFIRMED',
  );
}

export function manufacturingSpecFormValues(
  spec: WosManufacturingSpec | null,
): Readonly<{
  productMaterial: string;
  surfaceTreatment: string;
  patternScope: string;
  seamTolerance: string;
  positionReference: string;
  customerAcceptanceStandard: string;
  packagingMethod: string;
  cartonQuantity: string;
  labelMarkingRule: string;
  materialNotes: string;
  filmSpecNotes: string;
  fixtureNotes: string;
}> {
  return {
    productMaterial: spec?.productMaterial ?? '',
    surfaceTreatment: spec?.surfaceTreatment ?? '',
    patternScope: spec?.patternScope ?? '',
    seamTolerance: spec?.seamTolerance ?? '',
    positionReference: spec?.positionReference ?? '',
    customerAcceptanceStandard: spec?.customerAcceptanceStandard ?? '',
    packagingMethod: spec?.packagingMethod ?? '',
    cartonQuantity: spec?.cartonQuantity == null
      ? ''
      : String(spec.cartonQuantity),
    labelMarkingRule: spec?.labelMarkingRule ?? '',
    materialNotes: spec?.materialNotes ?? '',
    filmSpecNotes: spec?.filmSpecNotes ?? '',
    fixtureNotes: spec?.fixtureNotes ?? '',
  };
}

export const manufacturingProjectSaveSchema = z.object({
  action: z.literal('SAVE_PROJECT'),
  requestId: uuid,
  projectId: uuid.nullable(),
  customerId: uuid,
  projectName: z.string().trim().min(1).max(160),
  projectCode: z.string().trim().max(80).nullable(),
  processingType: z.string().trim().max(120).nullable(),
  ownerProfileId: uuid.nullable(),
  status: z.enum(['DRAFT', 'CONFIRMED', 'ARCHIVED']),
  description: z.string().trim().max(2000).nullable(),
  sourceKind: z.enum([
    'MANUAL',
    'WOS_ORDER',
    'LEGACY_PRODUCTION_RECORD',
    'PRODUCTION_SHEET',
    'EXCEL',
    'OWNER_CONFIRMED',
    'OTHER',
  ]),
  sourceReference: z.string().trim().max(500).nullable(),
  verificationStatus: z.enum(['VERIFIED', 'PENDING', 'REJECTED']),
  expectedRevision: z.number().int().nonnegative().max(2147483646),
  changeReason: z.string().trim().max(500).nullable(),
}).strict();

export const manufacturingVariantSaveSchema = z.object({
  action: z.literal('SAVE_VARIANT'),
  requestId: uuid,
  variantId: uuid.nullable(),
  projectId: uuid,
  productName: z.string().trim().min(1).max(160),
  skuCode: z.string().trim().max(80).nullable(),
  status: z.enum(['DRAFT', 'CONFIRMED', 'ARCHIVED']),
  expectedRevision: z.number().int().nonnegative().max(2147483646),
  changeReason: z.string().trim().max(500).nullable(),
}).strict();

export const manufacturingSpecSaveSchema = z.object({
  action: z.literal('SAVE_SPEC'),
  requestId: uuid,
  variantId: uuid,
  expectedRevision: z.number().int().nonnegative().max(2147483646),
  confirm: z.boolean(),
  productMaterial: z.string().trim().min(1).max(200),
  surfaceTreatment: z.string().trim().max(200).nullable(),
  patternScope: z.string().trim().max(200).nullable(),
  seamTolerance: z.string().trim().max(200).nullable(),
  positionReference: z.string().trim().max(2000).nullable(),
  customerAcceptanceStandard: z.string().trim().max(2000).nullable(),
  packagingMethod: z.string().trim().max(300).nullable(),
  cartonQuantity: z.number().int().positive().nullable(),
  labelMarkingRule: z.string().trim().max(1000).nullable(),
  materialNotes: z.string().trim().max(2000).nullable(),
  filmSpecNotes: z.string().trim().max(2000).nullable(),
  fixtureNotes: z.string().trim().max(2000).nullable(),
  changeReason: z.string().trim().min(5).max(500),
}).strict();

export const manufacturingProjectOperationSchema = z.union([
  manufacturingProjectSaveSchema,
  manufacturingVariantSaveSchema,
  manufacturingSpecSaveSchema,
]);

export type WosManufacturingProjectOperation =
  z.infer<typeof manufacturingProjectOperationSchema>;

export function isWosManufacturingProject(value: unknown): value is WosManufacturingProject {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false;
  const row = value as Record<string, unknown>;
  return uuid.safeParse(row.id).success
    && uuid.safeParse(row.customerId).success
    && typeof row.projectName === 'string'
    && (MANUFACTURING_PROJECT_STATUSES as readonly string[])
      .includes(String(row.status));
}

export function isWosManufacturingProjectList(
  value: unknown,
): value is WosManufacturingProjectList {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false;
  const row = value as Record<string, unknown>;
  return row.status === 'OK'
    && Array.isArray(row.projects)
    && row.projects.every(isWosManufacturingProject);
}

export function isWosManufacturingProjectDetail(
  value: unknown,
): value is WosManufacturingProjectDetail {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false;
  const row = value as Record<string, unknown>;
  return row.status === 'OK'
    && isWosManufacturingProject(row.project)
    && Array.isArray(row.variants)
    && Array.isArray(row.specRevisions)
    && Array.isArray(row.recentOrders)
    && Array.isArray(row.events);
}

async function requestJson<T>(
  input: {
    readonly method: 'GET' | 'POST';
    readonly query?: string;
    readonly body?: WosManufacturingProjectOperation;
    readonly signal?: AbortSignal;
  },
): Promise<
  | { readonly ok: true; readonly data: T }
  | { readonly ok: false; readonly code: string }
> {
  try {
    const response = await fetch(
      WOS_MANUFACTURING_PROJECT_PATH + (input.query ?? ''),
      {
        method: input.method,
        credentials: 'same-origin',
        cache: 'no-store',
        signal: input.signal,
        headers: input.method === 'POST'
          ? {
              Accept: 'application/json',
              'Content-Type': 'application/json',
              'x-wos-v1-manufacturing': '1',
            }
          : { Accept: 'application/json' },
        body: input.body ? JSON.stringify(input.body) : undefined,
      },
    );
    const value: unknown = await response.json();
    const row = value && typeof value === 'object' && !Array.isArray(value)
      ? value as Record<string, unknown>
      : null;
    if (!response.ok || row?.ok !== true) {
      return {
        ok: false,
        code: typeof row?.code === 'string'
          ? row.code
          : 'MANUFACTURING_REQUEST_FAILED',
      };
    }
    return { ok: true, data: row.data as T };
  } catch {
    return { ok: false, code: 'MANUFACTURING_NETWORK_ERROR' };
  }
}

export async function fetchManufacturingProjects(input: {
  readonly customerId?: string;
  readonly query?: string;
  readonly status?: string;
  readonly limit?: number;
  readonly offset?: number;
  readonly signal?: AbortSignal;
}): Promise<
  | { readonly ok: true; readonly data: WosManufacturingProjectList }
  | { readonly ok: false; readonly code: string }
> {
  const search = new URLSearchParams({ view: 'list' });
  if (input.customerId) search.set('customerId', input.customerId);
  if (input.query?.trim()) search.set('q', input.query.trim());
  if (input.status) search.set('status', input.status);
  search.set('limit', String(input.limit ?? 50));
  search.set('offset', String(input.offset ?? 0));
  const result = await requestJson<WosManufacturingProjectList>({
    method: 'GET',
    query: '?' + search.toString(),
    signal: input.signal,
  });
  return result.ok && isWosManufacturingProjectList(result.data)
    ? result
    : { ok: false, code: result.ok ? 'MANUFACTURING_LIST_INVALID' : result.code };
}

export async function fetchManufacturingProject(
  projectId: string,
  signal?: AbortSignal,
): Promise<
  | { readonly ok: true; readonly data: WosManufacturingProjectDetail }
  | { readonly ok: false; readonly code: string }
> {
  const result = await requestJson<WosManufacturingProjectDetail>({
    method: 'GET',
    query: '?view=detail&projectId=' + encodeURIComponent(projectId),
    signal,
  });
  return result.ok && isWosManufacturingProjectDetail(result.data)
    ? result
    : { ok: false, code: result.ok ? 'MANUFACTURING_DETAIL_INVALID' : result.code };
}

export async function submitManufacturingOperation<T>(
  operation: WosManufacturingProjectOperation,
): Promise<
  | { readonly ok: true; readonly data: T }
  | { readonly ok: false; readonly code: string }
> {
  return requestJson<T>({ method: 'POST', body: operation });
}
