import { z } from 'zod';
import {
  classifyWosSupabaseRuntime,
  WOS_QA_SUPABASE_REF,
  type WosSupabaseRuntime,
} from './production-runtime-contract';
import {
  countWosOperatorNote,
  normalizeWosOperatorNote,
  WOS_OPERATOR_NOTE_MAX,
  WOS_OPERATOR_NOTE_MIN,
} from './operator-note';
import { WOS_PRODUCTION_STAGE_FILTER_KEYS } from './production-stage-presentation';

export const WOS_V1_PRODUCTION_M2_QA_UAT_AUTHORIZATION_ID =
  'WOS-V1-PRODUCTION-M2-QA-UAT-017' as const;

export const WOS_V1_APP_OPERATIONS = [
  'CREATE_ORDER',
  'REGISTER_IMAGE',
  'CONFIRM_OFFICE',
  'SUBMIT_ORDER',
  'OPERATOR_ACTION',
  'SAVE_CORRECTION',
  'RESUBMIT_ORDER',
  'REVIEW_CORRECTION',
  'REGISTER_ADDITIONAL_IMAGE',
  'REMOVE_DRAFT_IMAGE',
] as const;

export type WosV1AppOperation = (typeof WOS_V1_APP_OPERATIONS)[number];
export const WOS_V1_IMAGE_CATEGORIES = [
  'PRODUCT',
  'FILM_PATTERN',
  'CUSTOMER_APPROVED_SAMPLE',
  'SIGNED_SAMPLE',
] as const;
export const WOS_V1_IMAGE_CATEGORY_SLUGS = {
  PRODUCT: 'product',
  FILM_PATTERN: 'film-pattern',
  CUSTOMER_APPROVED_SAMPLE: 'customer-approved-sample',
  SIGNED_SAMPLE: 'signed-sample',
} as const;
export const WOS_V1_APP_READ_ROLES = ['admin', 'manager', 'sales', 'operator'] as const;
export const WOS_V1_APP_OFFICE_ROLES = ['admin', 'manager', 'sales'] as const;
export const WOS_V1_APP_OPERATOR_ROLES = ['admin', 'manager', 'operator'] as const;

const uuid = z.string().uuid();
const version = z.number().int().positive().max(2147483646);
const versionLabel = z.string().regex(/^V[1-9][0-9]{0,20}$/);
const requiredNote = z.string()
  .transform(value => normalizeWosOperatorNote(value) ?? '')
  .refine(value => countWosOperatorNote(value) >= WOS_OPERATOR_NOTE_MIN, {
    message: 'NOTE_TOO_SHORT',
  })
  .refine(value => countWosOperatorNote(value) <= WOS_OPERATOR_NOTE_MAX, {
    message: 'NOTE_TOO_LONG',
  });
const optionalNote = z.string()
  .transform(value => normalizeWosOperatorNote(value) ?? undefined)
  .refine(
    value => value === undefined
      || countWosOperatorNote(value) <= WOS_OPERATOR_NOTE_MAX,
    { message: 'NOTE_TOO_LONG' },
  )
  .optional();
const imageCategory = z.enum(WOS_V1_IMAGE_CATEGORIES);
const arrivalStatus = z.enum(['EXPECTED', 'ARRIVED']);
const filmUnit = z.enum(['METER', 'SQUARE_METER', 'SHEET', 'ROLL']);
const followUpBatch = z.object({
  quantity: z.number().int().positive().max(2147483647),
  plannedShipDate: z.string().date(),
}).strict();

export const wosV1CreateOrderPayloadSchema = z.object({
  // Accepted only for rolling-deploy compatibility. The database ignores it.
  orderNumber: z.string().trim().max(80).optional(),
  customerId: uuid,
  customerNameSnapshot: z.string().trim().min(1).max(300),
  projectId: uuid.optional(),
  projectNameSnapshot: z.string().trim().min(1).max(300),
  manufacturingProjectId: uuid.optional(),
  manufacturingVariantId: uuid.optional(),
  manufacturingSpecRevisionId: uuid.optional(),
  productName: z.string().trim().min(1).max(300),
  priority: z.enum(['LOW', 'MEDIUM', 'HIGH', 'CRITICAL']),
  isUrgent: z.boolean().optional(),
  requestedQuantity: z.number().int().positive().max(2147483647),
  incomingMaterialQuantity: z.number().int().nonnegative().max(2147483647),
  incomingMaterialArrivalDate: z.string().date(),
  incomingMaterialArrivalStatus: arrivalStatus,
  filmQuantity: z.number().positive().max(999999999.999)
    .refine(value => Number(value.toFixed(3)) === value, 'FILM_QUANTITY_SCALE'),
  filmQuantityUnit: filmUnit,
  filmArrivalDate: z.string().date(),
  filmArrivalStatus: arrivalStatus,
  fixtureArrivalStatus: arrivalStatus,
  fixtureExpectedDate: z.string().date().nullable().optional(),
  rollerRequired: z.boolean(),
  rollerArrivalStatus: arrivalStatus.optional(),
  rollerExpectedDate: z.string().date().nullable().optional(),
  currentBatchQuantity: z.number().int().positive().max(2147483647),
  plannedShipDate: z.string().date(),
  splitDelivery: z.boolean(),
  followUpBatches: z.array(followUpBatch).max(19).optional(),
  productMaterial: z.string().trim().min(1).max(200),
  surfaceTreatment: z.string().trim().max(200).optional(),
  patternScope: z.string().trim().max(200).optional(),
  positionReference: z.string().trim().max(2000).optional(),
  customerAcceptanceStandard: z.string().trim().max(2000).optional(),
  materialNotes: z.string().trim().max(2000).optional(),
  filmSpecNotes: z.string().trim().max(2000).optional(),
  fixtureNotes: z.string().trim().max(2000).optional(),
  packagingMethod: z.string().trim().max(300).optional(),
  cartonQuantity: z.number().int().positive().max(2147483647)
    .nullable().optional(),
  labelMarkingRule: z.string().trim().max(1000).optional(),
}).strict().superRefine((payload, ctx) => {
  const manufacturingLink = Boolean(
    payload.manufacturingProjectId && payload.manufacturingVariantId,
  );
  if (!manufacturingLink && !payload.projectId) {
    ctx.addIssue({
      code: 'custom',
      path: ['manufacturingProjectId'],
      message: 'PRODUCTION_PROJECT_LINK_REQUIRED',
    });
  }
  if (payload.manufacturingSpecRevisionId && !manufacturingLink) {
    ctx.addIssue({
      code: 'custom',
      path: ['manufacturingSpecRevisionId'],
      message: 'MANUFACTURING_VARIANT_REQUIRED',
    });
  }
  if (manufacturingLink && payload.projectId) {
    ctx.addIssue({
      code: 'custom',
      path: ['projectId'],
      message: 'AMBIGUOUS_PRODUCTION_PROJECT_LINK',
    });
  }
  const followUps = payload.followUpBatches ?? [];
  if (payload.splitDelivery !== (followUps.length > 0)) {
    ctx.addIssue({
      code: 'custom',
      path: ['followUpBatches'],
      message: 'DELIVERY_PLAN_REQUIRED',
    });
  }
  let previousDate = payload.plannedShipDate;
  let followUpTotal = 0;
  followUps.forEach((batch, index) => {
    followUpTotal += batch.quantity;
    if (batch.plannedShipDate < previousDate) {
      ctx.addIssue({
        code: 'custom',
        path: ['followUpBatches', index, 'plannedShipDate'],
        message: 'BATCH_DATE_ORDER_INVALID',
      });
    }
    previousDate = batch.plannedShipDate;
  });
  const firstBatchQuantity = payload.requestedQuantity - followUpTotal;
  if (firstBatchQuantity <= 0 || !Number.isSafeInteger(firstBatchQuantity)) {
    ctx.addIssue({
      code: 'custom',
      path: ['followUpBatches'],
      message: 'FIRST_BATCH_QUANTITY_INVALID',
    });
  } else if (payload.currentBatchQuantity !== firstBatchQuantity) {
    ctx.addIssue({
      code: 'custom',
      path: ['currentBatchQuantity'],
      message: 'CURRENT_BATCH_MUST_EQUAL_COMPUTED_FIRST_BATCH',
    });
  }
  if (payload.fixtureArrivalStatus === 'EXPECTED'
    && !payload.fixtureExpectedDate) {
    ctx.addIssue({
      code: 'custom',
      path: ['fixtureExpectedDate'],
      message: 'FIXTURE_EXPECTED_DATE_REQUIRED',
    });
  }
  if (payload.rollerRequired && !payload.rollerArrivalStatus) {
    ctx.addIssue({
      code: 'custom',
      path: ['rollerArrivalStatus'],
      message: 'ROLLER_STATUS_REQUIRED',
    });
  }
  if (payload.rollerRequired && payload.rollerArrivalStatus === 'EXPECTED'
    && !payload.rollerExpectedDate) {
    ctx.addIssue({
      code: 'custom',
      path: ['rollerExpectedDate'],
      message: 'ROLLER_EXPECTED_DATE_REQUIRED',
    });
  }
});

const correctionPatch = z.object({
  productName: z.string().trim().min(1).max(300).optional(),
  productMaterial: z.string().trim().min(1).max(200).optional(),
  requestedQuantity: z.number().int().positive().max(2147483647).optional(),
  incomingMaterialQuantity: z.number().int().nonnegative().max(2147483647).optional(),
  incomingMaterialArrivalDate: z.string().date().optional(),
  incomingMaterialArrivalStatus: arrivalStatus.optional(),
  filmQuantity: z.number().positive().max(999999999.999)
    .refine(value => Number(value.toFixed(3)) === value, 'FILM_QUANTITY_SCALE')
    .optional(),
  filmQuantityUnit: filmUnit.optional(),
  filmArrivalDate: z.string().date().optional(),
  filmArrivalStatus: arrivalStatus.optional(),
  fixtureArrivalStatus: arrivalStatus.optional(),
  fixtureExpectedDate: z.string().date().optional(),
  rollerRequired: z.boolean().optional(),
  rollerArrivalStatus: arrivalStatus.optional(),
  rollerExpectedDate: z.string().date().optional(),
  currentBatchQuantity: z.number().int().positive().max(2147483647).optional(),
  priority: z.enum(['LOW', 'MEDIUM', 'HIGH', 'CRITICAL']).optional(),
  isUrgent: z.boolean().optional(),
  plannedShipDate: z.string().date().optional(),
  splitDelivery: z.boolean().optional(),
  followUpBatches: z.array(followUpBatch).max(19).optional(),
  surfaceTreatment: z.string().trim().max(200).optional(),
  patternScope: z.string().trim().max(200).optional(),
  customerAcceptanceStandard: z.string().trim().min(1).max(2000).optional(),
  positionReference: z.string().trim().min(1).max(2000).optional(),
  materialNotes: z.string().trim().max(2000).optional(),
  filmSpecNotes: z.string().trim().max(2000).optional(),
  fixtureNotes: z.string().trim().max(2000).optional(),
  packagingMethod: z.string().trim().max(300).optional(),
  cartonQuantity: z.number().int().positive().max(2147483647)
    .nullable().optional(),
  labelMarkingRule: z.string().trim().max(1000).optional(),
}).strict();

const operation = z.discriminatedUnion('operation', [
  z.object({
    operation: z.literal('CREATE_ORDER'),
    requestId: uuid,
    payload: wosV1CreateOrderPayloadSchema,
  }).strict(),
  z.object({
    operation: z.literal('REGISTER_IMAGE'),
    orderId: uuid,
    imageId: uuid,
    category: imageCategory,
    storagePath: z.string().min(1).max(600).refine(value =>
      !value.includes('..'), 'UNSAFE_STORAGE_PATH'),
  }).strict(),
  z.object({
    operation: z.literal('REGISTER_ADDITIONAL_IMAGE'),
    orderId: uuid,
    imageId: uuid,
    requestId: uuid,
    storagePath: z.string().min(1).max(600).refine(value =>
      !value.includes('..'), 'UNSAFE_STORAGE_PATH'),
    fileName: z.string().trim().min(1).max(200),
    mimeType: z.enum(['image/png', 'image/jpeg', 'image/webp']),
    fileSize: z.number().int().positive().max(10 * 1024 * 1024),
    caption: z.string().trim().max(500).optional(),
  }).strict(),
  z.object({
    operation: z.literal('REMOVE_DRAFT_IMAGE'),
    orderId: uuid,
    imageId: uuid,
    requestId: uuid,
  }).strict(),
  z.object({
    operation: z.literal('CONFIRM_OFFICE'),
    orderId: uuid,
    expectedVersion: version,
    expectedLabel: versionLabel,
    note: z.string().trim().min(10).max(2000),
  }).strict(),
  z.object({
    operation: z.literal('SUBMIT_ORDER'),
    orderId: uuid,
    expectedVersion: version,
    expectedLabel: versionLabel,
    requestId: uuid,
  }).strict(),
  z.object({
    operation: z.literal('OPERATOR_ACTION'),
    orderId: uuid,
    expectedVersion: version,
    requestId: uuid,
    action: z.enum(['ACCEPT', 'REVIEW_DOCUMENTS', 'RETURN_FOR_INFORMATION']),
    reason: optionalNote,
  }).strict(),
  z.object({
    operation: z.literal('SAVE_CORRECTION'),
    orderId: uuid,
    expectedVersion: version,
    requestId: uuid,
    reason: requiredNote,
    patch: correctionPatch,
    imageChanged: z.boolean().optional(),
  }).strict(),
  z.object({
    operation: z.literal('RESUBMIT_ORDER'),
    orderId: uuid,
    expectedVersion: version,
    requestId: uuid,
    reason: requiredNote,
  }).strict(),
  z.object({
    operation: z.literal('REVIEW_CORRECTION'),
    orderId: uuid,
    expectedVersion: version,
    requestId: uuid,
    note: optionalNote,
  }).strict(),
]).superRefine((value, ctx) => {
  if (value.operation === 'OPERATOR_ACTION'
    && value.action === 'RETURN_FOR_INFORMATION'
    && (!value.reason
      || countWosOperatorNote(value.reason) < WOS_OPERATOR_NOTE_MIN)) {
    ctx.addIssue({
      code: 'custom',
      path: ['reason'],
      message: 'NOTE_TOO_SHORT',
    });
  }
  if (value.operation === 'SAVE_CORRECTION'
    && Object.keys(value.patch).length === 0
    && value.imageChanged !== true) {
    ctx.addIssue({
      code: 'custom',
      path: ['patch'],
      message: 'AT_LEAST_ONE_CORRECTION_REQUIRED',
    });
  }
  if (value.operation === 'SAVE_CORRECTION'
    && value.patch.requestedQuantity !== undefined
    && value.patch.currentBatchQuantity !== undefined
    && value.patch.currentBatchQuantity > value.patch.requestedQuantity) {
    ctx.addIssue({
      code: 'custom',
      path: ['patch', 'currentBatchQuantity'],
      message: 'BATCH_EXCEEDS_ORDER',
    });
  }
});

export type WosV1AppRequest = z.infer<typeof operation>;

export function parseWosV1AppRequest(value: unknown): WosV1AppRequest | null {
  const parsed = operation.safeParse(value);
  return parsed.success ? parsed.data : null;
}

export const wosV1ReadQuerySchema = z.object({
  view: z.enum(['inbox', 'office', 'returned', 'detail']).default('inbox'),
  orderId: uuid.optional(),
  orderNumber: z.string().trim().min(1).max(80).optional(),
  stage: z.enum(WOS_PRODUCTION_STAGE_FILTER_KEYS).default('ALL'),
  query: z.string().trim().max(80).optional(),
  dateFrom: z.string().date().optional(),
  dateTo: z.string().date().optional(),
  ownerQuery: z.string().trim().max(80).optional(),
  cursor: z.string().max(200).optional().refine(value =>
    value === undefined || parseWosV1Cursor(value) !== null,
    'INVALID_PAGE_CURSOR'),
}).strict().superRefine((query, context) => {
  if (query.dateFrom && query.dateTo && query.dateFrom > query.dateTo) {
    context.addIssue({
      code: 'custom',
      path: ['dateTo'],
      message: 'INVALID_DATE_RANGE',
    });
  }
});

export type WosV1ReadQuery = z.infer<typeof wosV1ReadQuerySchema>;

export function parseWosV1Cursor(value: string): {
  readonly updatedAt: string;
  readonly id: string;
} | null {
  const separator = value.lastIndexOf('|');
  if (separator <= 0 || separator >= value.length - 1) return null;
  const updatedAt = value.slice(0, separator);
  const id = value.slice(separator + 1);
  return Number.isFinite(Date.parse(updatedAt)) && uuid.safeParse(id).success
    ? { updatedAt, id }
    : null;
}

export function encodeWosV1Cursor(input: {
  readonly updatedAt: string;
  readonly id: string;
}): string {
  return input.updatedAt + '|' + input.id;
}

export function parseWosV1ReadQuery(requestUrl: string): WosV1ReadQuery | null {
  try {
    const search = new URL(requestUrl).searchParams;
    const keys = Array.from(search.keys());
    if (keys.some(key => ![
      'view',
      'orderId',
      'orderNumber',
      'stage',
      'query',
      'dateFrom',
      'dateTo',
      'ownerQuery',
      'cursor',
    ].includes(key))
      || keys.length !== new Set(keys).size) return null;
    const parsed = wosV1ReadQuerySchema.safeParse({
      view: search.get('view') ?? undefined,
      orderId: search.get('orderId') ?? undefined,
      orderNumber: search.get('orderNumber') ?? undefined,
      stage: search.get('stage') ?? undefined,
      query: search.get('query') ?? undefined,
      dateFrom: search.get('dateFrom') ?? undefined,
      dateTo: search.get('dateTo') ?? undefined,
      ownerQuery: search.get('ownerQuery') ?? undefined,
      cursor: search.get('cursor') ?? undefined,
    });
    return parsed.success ? parsed.data : null;
  } catch {
    return null;
  }
}

export interface WosV1AppRuntimeInput {
  readonly vercelEnv?: string;
  readonly supabaseUrl?: string;
  readonly authMode?: string;
  readonly appEnabled?: string;
  readonly writesEnabled?: string;
}

export interface WosV1AppRuntimeState {
  readonly project: WosSupabaseRuntime;
  readonly readsEnabled: boolean;
  readonly writesEnabled: boolean;
  readonly m2Adapter?: 'production' | 'qa-uat';
  readonly m2WritesEnabled?: boolean;
}

export interface WosV1QaAppRuntimeInput {
  readonly vercelEnv?: string;
  readonly supabaseUrl?: string;
  readonly authMode?: string;
  readonly qaEnabled?: string;
  readonly qaWritesEnabled?: string;
  readonly qaUatM2Enabled?: string;
  readonly qaUatM2WritesEnabled?: string;
  readonly qaUatAuthorizationId?: string;
}

export interface WosV1QaAppRuntimeState extends WosV1AppRuntimeState {
  readonly adapter: 'qa-preview';
}

export function resolveWosV1AppRuntime(
  input: WosV1AppRuntimeInput,
): WosV1AppRuntimeState {
  const project = classifyWosSupabaseRuntime(input.supabaseUrl);
  const readsEnabled = project === 'production'
    && input.vercelEnv === 'production'
    && input.authMode === 'supabase'
    && input.appEnabled === 'true';
  return {
    project,
    readsEnabled,
    writesEnabled: readsEnabled && input.writesEnabled === 'true',
    m2Adapter: 'production',
    m2WritesEnabled: readsEnabled && input.writesEnabled === 'true',
  };
}

export function canExposeWosV1App(input: WosV1AppRuntimeInput): boolean {
  return resolveWosV1AppRuntime(input).readsEnabled;
}

export function resolveWosV1QaAppRuntime(
  input: WosV1QaAppRuntimeInput,
): WosV1QaAppRuntimeState {
  const project = classifyWosSupabaseRuntime(input.supabaseUrl);
  const qaProjectPinned = project === 'qa'
    && input.supabaseUrl === 'https://' + WOS_QA_SUPABASE_REF + '.supabase.co';
  const readsEnabled = qaProjectPinned
    && input.vercelEnv === 'preview'
    && input.authMode === 'supabase'
    && input.qaEnabled === 'true';
  const m2Enabled = readsEnabled
    && input.qaUatM2Enabled === 'true'
    && input.qaUatAuthorizationId
      === WOS_V1_PRODUCTION_M2_QA_UAT_AUTHORIZATION_ID;
  return {
    project,
    readsEnabled,
    writesEnabled: readsEnabled && input.qaWritesEnabled === 'true',
    ...(m2Enabled ? { m2Adapter: 'qa-uat' as const } : {}),
    m2WritesEnabled: m2Enabled && input.qaUatM2WritesEnabled === 'true',
    adapter: 'qa-preview',
  };
}

export interface WosV1QaM2RuntimeInput {
  readonly vercelEnv?: string;
  readonly supabaseUrl?: string;
  readonly authMode?: string;
  readonly qaEnabled?: string;
  readonly qaUatM2Enabled?: string;
  readonly qaUatM2WritesEnabled?: string;
  readonly qaUatAuthorizationId?: string;
}

export interface WosV1QaM2RuntimeState {
  readonly project: WosSupabaseRuntime;
  readonly enabled: boolean;
  readonly writesEnabled: boolean;
  readonly adapter: 'qa-uat';
  readonly authorizationId: typeof WOS_V1_PRODUCTION_M2_QA_UAT_AUTHORIZATION_ID;
}

export function resolveWosV1QaM2Runtime(
  input: WosV1QaM2RuntimeInput,
): WosV1QaM2RuntimeState {
  const project = classifyWosSupabaseRuntime(input.supabaseUrl);
  const qaProjectPinned = project === 'qa'
    && input.supabaseUrl === 'https://' + WOS_QA_SUPABASE_REF + '.supabase.co';
  const enabled = qaProjectPinned
    && input.vercelEnv === 'preview'
    && input.authMode === 'supabase'
    && input.qaEnabled === 'true'
    && input.qaUatM2Enabled === 'true'
    && input.qaUatAuthorizationId
      === WOS_V1_PRODUCTION_M2_QA_UAT_AUTHORIZATION_ID;
  return {
    project,
    enabled,
    writesEnabled: enabled && input.qaUatM2WritesEnabled === 'true',
    adapter: 'qa-uat',
    authorizationId: WOS_V1_PRODUCTION_M2_QA_UAT_AUTHORIZATION_ID,
  };
}

export function canWosV1Read(role: unknown): boolean {
  return typeof role === 'string'
    && (WOS_V1_APP_READ_ROLES as readonly string[]).includes(role);
}

export function canWosV1OfficeWrite(role: unknown): boolean {
  return typeof role === 'string'
    && (WOS_V1_APP_OFFICE_ROLES as readonly string[]).includes(role);
}

export function canWosV1OperatorWrite(role: unknown): boolean {
  return typeof role === 'string'
    && (WOS_V1_APP_OPERATOR_ROLES as readonly string[]).includes(role);
}

export function wosV1RpcInvocation(request: WosV1AppRequest): {
  readonly rpc: string;
  readonly args: Record<string, unknown>;
} {
  switch (request.operation) {
    case 'CREATE_ORDER':
      return {
        rpc: 'wos_create_production_order',
        args: { p_request_id: request.requestId, p_payload: request.payload },
      };
    case 'REGISTER_IMAGE':
      return {
        rpc: 'wos_register_uploaded_reference_image',
        args: {
          p_order_id: request.orderId,
          p_image_id: request.imageId,
          p_category: request.category,
          p_storage_path: request.storagePath,
        },
      };
    case 'REGISTER_ADDITIONAL_IMAGE':
      return {
        rpc: 'wos_v1_register_additional_image',
        args: {
          p_order_id: request.orderId,
          p_image_id: request.imageId,
          p_request_id: request.requestId,
          p_storage_path: request.storagePath,
          p_file_name: request.fileName,
          p_mime_type: request.mimeType,
          p_file_size: request.fileSize,
          p_caption: request.caption ?? null,
        },
      };
    case 'REMOVE_DRAFT_IMAGE':
      return {
        rpc: 'wos_v1_remove_draft_image',
        args: {
          p_order_id: request.orderId,
          p_image_id: request.imageId,
          p_request_id: request.requestId,
        },
      };
    case 'CONFIRM_OFFICE':
      return {
        rpc: 'wos_confirm_office_completeness',
        args: {
          p_order_id: request.orderId,
          p_expected_revision: request.expectedVersion,
          p_expected_label: request.expectedLabel,
          p_note: request.note,
        },
      };
    case 'SUBMIT_ORDER':
      return {
        rpc: 'wos_submit_production_order',
        args: {
          p_order_id: request.orderId,
          p_expected_revision: request.expectedVersion,
          p_expected_label: request.expectedLabel,
          p_idempotency_key: request.requestId,
        },
      };
    case 'OPERATOR_ACTION':
      return {
        rpc: 'wos_operator_order_action',
        args: {
          p_order_id: request.orderId,
          p_expected_version: request.expectedVersion,
          p_request_id: request.requestId,
          p_action: request.action,
          p_reason: request.reason ?? null,
        },
      };
    case 'SAVE_CORRECTION':
      return {
        rpc: 'wos_office_save_correction',
        args: {
          p_order_id: request.orderId,
          p_expected_version: request.expectedVersion,
          p_request_id: request.requestId,
          p_patch: request.patch,
          p_reason: request.reason,
          p_image_change: request.imageChanged === true,
        },
      };
    case 'RESUBMIT_ORDER':
      return {
        rpc: 'wos_office_resubmit_order',
        args: {
          p_order_id: request.orderId,
          p_expected_version: request.expectedVersion,
          p_request_id: request.requestId,
          p_reason: request.reason,
        },
      };
    case 'REVIEW_CORRECTION':
      return {
        rpc: 'wos_operator_review_correction',
        args: {
          p_order_id: request.orderId,
          p_expected_version: request.expectedVersion,
          p_request_id: request.requestId,
          p_note: request.note ?? null,
        },
      };
  }
}

function object(value: unknown): Record<string, unknown> | null {
  return value && typeof value === 'object' && !Array.isArray(value)
    ? value as Record<string, unknown>
    : null;
}

export function isWosV1RpcResult(
  request: WosV1AppRequest,
  value: unknown,
): boolean {
  if (request.operation === 'CONFIRM_OFFICE') {
    return typeof value === 'string' && uuid.safeParse(value).success;
  }
  const row = object(value);
  if (!row) return false;
  if (request.operation === 'CREATE_ORDER') {
    return ['CREATED', 'REPLAYED'].includes(String(row.status))
      && row.requestId === request.requestId
      && uuid.safeParse(row.orderId).success
      && /^WOS-\d{8}-[0-9A-F]{12}$/.test(String(row.orderNumber ?? ''))
      && row.version === 1
      && row.versionLabel === 'V1'
      && row.workflowStatus === 'DRAFT';
  }
  if (request.operation === 'REGISTER_IMAGE') {
    return ['CREATED', 'REPLAYED'].includes(String(row.status))
      && row.imageId === request.imageId
      && row.bucket === 'wos-private';
  }
  if (request.operation === 'REGISTER_ADDITIONAL_IMAGE') {
    return ['CREATED', 'REPLAYED'].includes(String(row.status))
      && row.orderId === request.orderId
      && row.imageId === request.imageId
      && row.category === 'OTHER'
      && row.bucket === 'wos-private';
  }
  if (request.operation === 'REMOVE_DRAFT_IMAGE') {
    return ['REMOVED', 'REPLAYED'].includes(String(row.status))
      && row.orderId === request.orderId
      && row.imageId === request.imageId
      && row.bucket === 'wos-private'
      && typeof row.storagePath === 'string';
  }
  if (request.operation === 'SUBMIT_ORDER') {
    return ['CREATED', 'REPLAYED'].includes(String(row.status))
      && row.orderId === request.orderId
      && uuid.safeParse(row.receiptId).success
      && uuid.safeParse(row.inboxTaskId).success
      && row.sourceRevision === request.expectedVersion
      && row.canStart === false;
  }
  if (request.operation === 'OPERATOR_ACTION') {
    return ['APPLIED', 'REPLAYED'].includes(String(row.status))
      && row.orderId === request.orderId
      && row.requestId === request.requestId
      && row.expectedVersion === request.expectedVersion
      && row.version === request.expectedVersion + 1
      && row.workflowStatus === (
        request.action === 'ACCEPT'
          ? 'WORKSHOP_REVIEW'
          : request.action === 'REVIEW_DOCUMENTS'
            ? 'WAITING_MATERIAL'
            : 'NEEDS_INFORMATION')
      && row.canStart === false;
  }
  if (request.operation === 'SAVE_CORRECTION'
    || request.operation === 'RESUBMIT_ORDER'
    || request.operation === 'REVIEW_CORRECTION') {
    if (request.operation === 'SAVE_CORRECTION'
      && row.status === 'NO_CHANGE') {
      return row.orderId === request.orderId
        && row.requestId === request.requestId
        && row.version === request.expectedVersion
        && typeof row.versionLabel === 'string'
        && row.workflowStatus === 'NEEDS_INFORMATION'
        && row.canStart === false;
    }
    const expectedStatus = request.operation === 'SAVE_CORRECTION'
      ? 'SAVED'
      : request.operation === 'RESUBMIT_ORDER' ? 'RESUBMITTED' : 'REVIEWED';
    const expectedWorkflow = request.operation === 'SAVE_CORRECTION'
      ? 'NEEDS_INFORMATION'
      : request.operation === 'RESUBMIT_ORDER' ? 'WORKSHOP_REVIEW' : 'WAITING_MATERIAL';
    return (row.status === expectedStatus || row.status === 'REPLAYED')
      && row.orderId === request.orderId
      && row.requestId === request.requestId
      && row.version === request.expectedVersion + 1
      && row.workflowStatus === expectedWorkflow
      && row.canStart === false
      && (request.operation !== 'REVIEW_CORRECTION'
        || (typeof row.resolvedBlockers === 'number'
          && Number.isInteger(row.resolvedBlockers) && row.resolvedBlockers > 0));
  }
  return false;
}

export function wosV1OperationRoleAllowed(
  request: WosV1AppRequest,
  role: unknown,
): boolean {
  return request.operation === 'OPERATOR_ACTION'
    || request.operation === 'REVIEW_CORRECTION'
    ? canWosV1OperatorWrite(role)
    : canWosV1OfficeWrite(role);
}

export function canonicalWosV1ImagePath(input: {
  readonly organizationId: string;
  readonly orderId: string;
  readonly versionLabel: string;
  readonly imageId: string;
  readonly category: (typeof WOS_V1_IMAGE_CATEGORIES)[number];
  readonly fileName: string;
}): string {
  return [
    'organizations',
    input.organizationId,
    'wos',
    'production-order',
    input.orderId,
    'images',
    WOS_V1_IMAGE_CATEGORY_SLUGS[input.category],
    'versions',
    input.versionLabel,
    input.imageId,
    input.fileName,
  ].join('/');
}
