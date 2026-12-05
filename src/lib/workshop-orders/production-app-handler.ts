import { isSameOriginWosMutation } from './api-contract';
import {
  canWosV1Read,
  encodeWosV1Cursor,
  isWosV1RpcResult,
  parseWosV1Cursor,
  parseWosV1AppRequest,
  parseWosV1ReadQuery,
  wosV1OperationRoleAllowed,
  wosV1RpcInvocation,
  type WosV1AppRuntimeState,
  type WosV1ReadQuery,
} from './production-app-contract';
import { isWosProductionStageCounts } from './production-stage-presentation';

const responseHeaders = {
  'Cache-Control': 'no-store, private',
  'Content-Type': 'application/json; charset=utf-8',
} as const;
const MAX_POST_BYTES = 16384;
const BODY_READ_TIMEOUT_MS = 10000;
const LIST_PAGE_SIZE = 50;
const PRODUCTION_WORKFLOW_STATUSES = [
  'DRAFT',
  'SUBMITTED',
  'WORKSHOP_REVIEW',
  'NEEDS_INFORMATION',
  'WAITING_MATERIAL',
  'READINESS_CHECK',
  'READY_TO_SCHEDULE',
  'SCHEDULED',
  'READY_TO_START',
  'IN_PRODUCTION',
  'PAUSED',
  'BLOCKED',
  'PRODUCTION_COMPLETED',
  'READY_FOR_SHIPMENT',
  'CLOSED',
  'CANCELLED',
] as const;
const ACTIVE_ORDER_STATUSES = [
  'SUBMITTED',
  'WORKSHOP_REVIEW',
  'NEEDS_INFORMATION',
  'WAITING_MATERIAL',
  'READINESS_CHECK',
  'READY_TO_SCHEDULE',
  'SCHEDULED',
  'READY_TO_START',
  'IN_PRODUCTION',
  'PAUSED',
  'BLOCKED',
  'PRODUCTION_COMPLETED',
  'READY_FOR_SHIPMENT',
] as const;

interface QueryResult {
  readonly data: unknown;
  readonly error: unknown;
}

interface WosV1QueryBuilder extends PromiseLike<QueryResult> {
  select(columns: string): WosV1QueryBuilder;
  eq(column: string, value: unknown): WosV1QueryBuilder;
  in(column: string, values: readonly unknown[]): WosV1QueryBuilder;
  or(expression: string): WosV1QueryBuilder;
  order(column: string, options?: {
    readonly ascending?: boolean;
    readonly nullsFirst?: boolean;
  }): WosV1QueryBuilder;
  limit(count: number): WosV1QueryBuilder;
  range(from: number, to: number): WosV1QueryBuilder;
  maybeSingle(): PromiseLike<QueryResult>;
}

export interface WosV1DataClient {
  from(table: string): WosV1QueryBuilder;
  rpc(name: string, args?: Record<string, unknown>): PromiseLike<QueryResult>;
}

export interface WosV1VerifiedIdentity {
  readonly id: string;
}

export interface WosV1HandlerDependencies {
  readonly runtime: WosV1AppRuntimeState;
  readonly client: WosV1DataClient | null;
  readonly resolveIdentity: (
    client: WosV1DataClient,
  ) => Promise<WosV1VerifiedIdentity | null>;
}

interface WosV1Actor {
  readonly profileId: string;
  readonly userId: string;
  readonly organizationId: string;
  readonly role: string;
}

interface OrderRow {
  readonly id: string;
  readonly organization_id: string;
  readonly created_by_profile_id: string;
  readonly sales_owner_profile_id: string;
  readonly project_owner_profile_id: string;
  readonly manufacturing_project_id?: string | null;
  readonly manufacturing_variant_id?: string | null;
  readonly manufacturing_spec_revision_id?: string | null;
  readonly manufacturing_project_name?: string | null;
  readonly order_number: string;
  readonly customer_name_snapshot: string;
  readonly project_name_snapshot: string | null;
  readonly product_name: string;
  readonly product_material: string;
  readonly material_notes?: string | null;
  readonly film_spec_notes?: string | null;
  readonly fixture_notes?: string | null;
  readonly requested_quantity: number;
  readonly incoming_material_quantity: number | null;
  readonly incoming_material_arrival_date: string | null;
  readonly incoming_material_arrival_status: string | null;
  readonly film_quantity: number | null;
  readonly film_quantity_unit: string | null;
  readonly film_arrival_date: string | null;
  readonly film_arrival_status: string | null;
  readonly fixture_arrival_status: string | null;
  readonly fixture_expected_date: string | null;
  readonly roller_required: boolean;
  readonly roller_arrival_status: string | null;
  readonly roller_expected_date: string | null;
  readonly current_batch_quantity: number;
  readonly planned_ship_date: string | null;
  readonly split_delivery: boolean;
  readonly priority: string;
  readonly is_urgent: boolean;
  readonly version: number;
  readonly version_label: string;
  readonly workflow_status: string;
  readonly status_origin?: string | null;
  readonly stage_key?: string | null;
  readonly primary_worker_id?: string | null;
  readonly primary_worker_name?: string | null;
  readonly primary_worker_role?: string | null;
  readonly created_at: string | null;
  readonly submitted_at: string | null;
  readonly updated_at: string;
  readonly delivery_batches?: readonly {
    readonly id: string;
    readonly batch_number: number;
    readonly batch_quantity: number;
    readonly planned_ship_date: string;
    readonly version_label: string;
  }[];
  readonly resource_summary?: readonly {
    readonly resource_type: string;
    readonly status: string;
    readonly version_label: string | null;
    readonly quantity_expected: number | null;
    readonly quantity_arrived: number | null;
    readonly expected_at: string | null;
    readonly arrived_at: string | null;
    readonly confirmed_at: string | null;
  }[];
  readonly schedule_summary?: {
    readonly scheduleId: string;
    readonly revision: number;
    readonly machineName: string;
    readonly scheduledStart: string;
    readonly scheduledEnd: string;
    readonly shiftCode: string;
    readonly effectiveMinutes: number;
    readonly estimatedHours: number;
    readonly workingDayCount: number;
    readonly segmentCount: number;
    readonly primaryWorkerId: string;
    readonly primaryWorkerName: string;
    readonly primaryWorkerRole: string;
    readonly plannedQuantity: number;
    readonly current: boolean;
  } | null;
}

function json(status: number, code: string, data: unknown = null): Response {
  return new Response(JSON.stringify({ ok: status === 200, code, data }), {
    status,
    headers: responseHeaders,
  });
}

async function readWithDeadline(
  reader: ReadableStreamDefaultReader<Uint8Array>,
  remainingMs: number,
): Promise<ReadableStreamReadResult<Uint8Array>> {
  let timer: ReturnType<typeof setTimeout> | null = null;
  try {
    return await Promise.race([
      reader.read(),
      new Promise<never>((_, reject) => {
        timer = setTimeout(() => reject(new Error('BODY_READ_TIMEOUT')), remainingMs);
      }),
    ]);
  } finally {
    if (timer) clearTimeout(timer);
  }
}

async function readBoundedRequestBody(
  request: Request,
  maxBytes: number,
): Promise<string | null> {
  if (!request.body) return '';
  const reader = request.body.getReader();
  const decoder = new TextDecoder();
  const deadline = Date.now() + BODY_READ_TIMEOUT_MS;
  let bytesRead = 0;
  let text = '';
  try {
    while (true) {
      const remaining = deadline - Date.now();
      if (remaining <= 0) {
        await reader.cancel();
        return null;
      }
      const read = await readWithDeadline(reader, remaining);
      if (read.done) {
        text += decoder.decode();
        return text;
      }
      bytesRead += read.value.byteLength;
      if (bytesRead > maxBytes) {
        await reader.cancel();
        return null;
      }
      text += decoder.decode(read.value, { stream: true });
    }
  } catch {
    await reader.cancel().catch(() => undefined);
    return null;
  }
}

function object(value: unknown): Record<string, unknown> | null {
  return value && typeof value === 'object' && !Array.isArray(value)
    ? value as Record<string, unknown>
    : null;
}

function orderRow(value: unknown): OrderRow | null {
  const row = object(value);
  const incomingMaterialQuantity = row?.incoming_material_quantity ?? null;
  if (!row
    || typeof row.id !== 'string'
    || typeof row.organization_id !== 'string'
    || typeof row.created_by_profile_id !== 'string'
    || typeof row.sales_owner_profile_id !== 'string'
    || typeof row.project_owner_profile_id !== 'string'
    || typeof row.order_number !== 'string'
    || typeof row.customer_name_snapshot !== 'string'
    || typeof row.product_name !== 'string'
    || typeof row.product_material !== 'string'
    || !Number.isSafeInteger(row.requested_quantity)
    || (incomingMaterialQuantity !== null
      && (!Number.isSafeInteger(incomingMaterialQuantity)
        || Number(incomingMaterialQuantity) < 0))
    || !Number.isSafeInteger(row.current_batch_quantity)
    || typeof row.priority !== 'string'
    || typeof row.is_urgent !== 'boolean'
    || !Number.isSafeInteger(row.version)
    || typeof row.version_label !== 'string'
    || typeof row.workflow_status !== 'string'
    || typeof row.updated_at !== 'string') return null;
  const statusOrigin = row.status_origin !== undefined
    ? row.status_origin
    : row.origin_status;
  return {
    ...row,
    created_at: typeof row.created_at === 'string' ? row.created_at : null,
    incoming_material_quantity: incomingMaterialQuantity,
    status_origin: typeof statusOrigin === 'string'
      ? statusOrigin
      : null,
    stage_key: typeof row.stage_key === 'string' ? row.stage_key : null,
  } as unknown as OrderRow;
}

function salesOwnsOrder(actor: WosV1Actor, order: OrderRow): boolean {
  return actor.role !== 'sales'
    || actor.profileId === order.created_by_profile_id
    || actor.profileId === order.sales_owner_profile_id;
}

function profileFrom(
  identity: WosV1VerifiedIdentity,
  value: unknown,
): WosV1Actor | null {
  const profile = object(value);
  if (!profile
    || profile.user_id !== identity.id
    || profile.is_active !== true
    || typeof profile.id !== 'string'
    || typeof profile.org_id !== 'string'
    || typeof profile.role !== 'string'
    || !canWosV1Read(profile.role)) return null;
  return {
    profileId: profile.id,
    userId: identity.id,
    organizationId: profile.org_id,
    role: profile.role,
  };
}

async function authenticatedActor(
  deps: WosV1HandlerDependencies,
): Promise<
  | { readonly ok: true; readonly client: WosV1DataClient; readonly actor: WosV1Actor }
  | { readonly ok: false; readonly response: Response }
> {
  if (!deps.runtime.readsEnabled) {
    return { ok: false, response: json(503, 'WOS_V1_APP_DISABLED') };
  }
  if (!deps.client) {
    return { ok: false, response: json(503, 'WOS_V1_DATABASE_UNAVAILABLE') };
  }
  let identity: WosV1VerifiedIdentity | null;
  try {
    identity = await deps.resolveIdentity(deps.client);
  } catch {
    return { ok: false, response: json(503, 'WOS_V1_AUTH_UNAVAILABLE') };
  }
  if (!identity) {
    return { ok: false, response: json(401, 'UNAUTHENTICATED') };
  }
  const profile = await deps.client.from('profiles')
    .select('id,user_id,org_id,role,is_active')
    .eq('user_id', identity.id)
    .eq('is_active', true)
    .maybeSingle();
  const actor = profile.error ? null : profileFrom(identity, profile.data);
  if (!actor) {
    return { ok: false, response: json(403, 'FORBIDDEN') };
  }
  return { ok: true, client: deps.client, actor };
}

async function queryRows(
  client: WosV1DataClient,
  table: string,
  columns: string,
  configure: (query: WosV1QueryBuilder) => WosV1QueryBuilder,
): Promise<{ readonly rows: readonly unknown[] } | null> {
  const result = await configure(client.from(table).select(columns)).limit(101);
  if (result.error || !Array.isArray(result.data) || result.data.length > 100) {
    return null;
  }
  return { rows: result.data };
}

async function queryRowsLimited(
  client: WosV1DataClient,
  table: string,
  columns: string,
  configure: (query: WosV1QueryBuilder) => WosV1QueryBuilder,
  maximumRows: number,
): Promise<readonly unknown[] | null> {
  const result = await configure(client.from(table).select(columns))
    .limit(maximumRows + 1);
  if (result.error || !Array.isArray(result.data)
    || result.data.length > maximumRows) {
    return null;
  }
  return result.data;
}

async function enrichOrderRows(
  client: WosV1DataClient,
  actor: WosV1Actor,
  orders: readonly OrderRow[],
  originResolvedByWorkspace = false,
): Promise<readonly OrderRow[] | null> {
  if (orders.length === 0) return orders;
  const orderIds = [...new Set(orders.map(order => order.id))];
  const manufacturingRows = await Promise.all(orders.map(async order => {
    if (order.manufacturing_project_name) return [order.id, null] as const;
    const result = await client.rpc('wos_v1_manufacturing_order_list', {
      p_customer_id: null,
      p_project_id: null,
      p_query: order.order_number,
      p_status: null,
      p_date_from: null,
      p_date_to: null,
      p_owner_query: null,
      p_limit: 1,
      p_offset: 0,
    });
    const data = object(result.data);
    const matches = Array.isArray(data?.orders) ? data.orders : [];
    const match = matches
      .map(object)
      .find(row => row?.id === order.id
        && row.orderNumber === order.order_number
        && typeof row.projectName === 'string');
    return [order.id, match ?? null] as const;
  }));
  const manufacturingByOrderId = new Map(manufacturingRows);
  const batches = await queryRowsLimited(
    client,
    'wos_production_order_batches',
    'id,organization_id,order_id,version_label,batch_number,batch_quantity,planned_ship_date',
    query => query.eq('organization_id', actor.organizationId)
      .in('order_id', orderIds),
    2000,
  );
  const resources = await queryRowsLimited(
    client,
    'wos_resource_readiness',
    'organization_id,entity_type,entity_id,resource_type,status,version_label,quantity_expected,quantity_arrived,expected_at,arrived_at,confirmed_at',
    query => query.eq('organization_id', actor.organizationId)
      .eq('entity_type', 'PRODUCTION_ORDER')
      .in('entity_id', orderIds),
    2000,
  );
  let statusOrigins: Record<string, string> = {};
  const exceptionOrderIds = originResolvedByWorkspace
    ? []
    : orders
      .filter(order =>
        (order.workflow_status === 'NEEDS_INFORMATION'
          || order.workflow_status === 'BLOCKED')
        && !order.status_origin)
      .map(order => order.id);
  if (exceptionOrderIds.length > 0) {
    const originResult = await client.rpc(
      'wos_v1_production_stage_origins',
      { p_order_ids: exceptionOrderIds },
    );
    const originData = object(originResult.data);
    if (originResult.error || !originData) return null;
    statusOrigins = Object.fromEntries(
      Object.entries(originData).filter(
        (entry): entry is [string, string] => typeof entry[1] === 'string',
      ),
    );
  }
  let scheduleSummaries: Record<string, Record<string, unknown>> | null = null;
  try {
    const scheduleSummaryResult = await client.rpc(
      'wos_v1_schedule_summaries',
      { p_order_ids: orderIds },
    );
    if (!scheduleSummaryResult.error && object(scheduleSummaryResult.data)) {
      scheduleSummaries =
        scheduleSummaryResult.data as Record<string, Record<string, unknown>>;
    }
  } catch {
    // The schedule summary is supplementary during rolling deployment.
    scheduleSummaries = null;
  }

  return orders.map(order => {
    const projectName = manufacturingByOrderId.get(order.id)?.projectName;
    const schedule = object(scheduleSummaries?.[order.id]);
    return {
      ...order,
      manufacturing_project_name:
        order.manufacturing_project_name
        || (typeof projectName === 'string' ? projectName : null),
      status_origin: order.status_origin
        || statusOrigins[order.id]
        || null,
      delivery_batches: (batches ?? [])
        .map(object)
        .filter((row): row is Record<string, unknown> =>
          row?.organization_id === actor.organizationId
          && row.order_id === order.id
          && row.version_label === order.version_label
          && typeof row.id === 'string'
          && typeof row.batch_number === 'number'
          && typeof row.batch_quantity === 'number'
          && typeof row.planned_ship_date === 'string'
          && typeof row.version_label === 'string')
        .map(row => ({
          id: row.id as string,
          batch_number: row.batch_number as number,
          batch_quantity: row.batch_quantity as number,
          planned_ship_date: row.planned_ship_date as string,
          version_label: row.version_label as string,
        }))
        .sort((a, b) => a.batch_number - b.batch_number),
      resource_summary: (resources ?? [])
        .map(object)
        .filter((row): row is Record<string, unknown> =>
          row?.organization_id === actor.organizationId
          && row.entity_id === order.id
          && row.entity_type === 'PRODUCTION_ORDER'
          && row.version_label === order.version_label
          && typeof row.resource_type === 'string'
          && typeof row.status === 'string')
        .map(row => ({
          resource_type: row.resource_type as string,
          status: row.status as string,
          version_label: row.version_label as string,
          quantity_expected: row.quantity_expected as number | null,
          quantity_arrived: row.quantity_arrived as number | null,
          expected_at: row.expected_at as string | null,
          arrived_at: row.arrived_at as string | null,
          confirmed_at: row.confirmed_at as string | null,
        })),
      schedule_summary: schedule
        && typeof schedule.scheduleId === 'string'
        && Number.isSafeInteger(schedule.revision)
        && typeof schedule.machineName === 'string'
        && typeof schedule.scheduledStart === 'string'
        && typeof schedule.scheduledEnd === 'string'
        && typeof schedule.shiftCode === 'string'
        && Number.isSafeInteger(schedule.effectiveMinutes)
        && typeof schedule.estimatedHours === 'number'
        && Number.isSafeInteger(schedule.workingDayCount)
        && Number.isSafeInteger(schedule.segmentCount)
        && typeof schedule.primaryWorkerId === 'string'
        && typeof schedule.primaryWorkerName === 'string'
        && typeof schedule.primaryWorkerRole === 'string'
        && Number.isSafeInteger(schedule.plannedQuantity)
        && schedule.current === true
        ? {
            scheduleId: schedule.scheduleId,
            revision: Number(schedule.revision),
            machineName: schedule.machineName,
            scheduledStart: schedule.scheduledStart,
            scheduledEnd: schedule.scheduledEnd,
            shiftCode: schedule.shiftCode,
            effectiveMinutes: Number(schedule.effectiveMinutes),
            estimatedHours: Number(schedule.estimatedHours),
            workingDayCount: Number(schedule.workingDayCount),
            segmentCount: Number(schedule.segmentCount),
            primaryWorkerId: schedule.primaryWorkerId,
            primaryWorkerName: schedule.primaryWorkerName,
            primaryWorkerRole: schedule.primaryWorkerRole,
            plannedQuantity: Number(schedule.plannedQuantity),
            current: true,
          }
        : null,
    };
  });
}

async function verifySharedSalesOrderRead(
  client: WosV1DataClient,
  order: OrderRow,
): Promise<'ALLOWED' | 'DENIED' | 'UNAVAILABLE'> {
  if (!order.manufacturing_project_id) return 'DENIED';
  const result = await client.rpc('wos_v1_manufacturing_order_get', {
    p_order_id: order.id,
  });
  const value = object(result.error);
  const code = typeof value?.code === 'string' ? value.code : '';
  const message = typeof value?.message === 'string' ? value.message : '';
  if (result.error) {
    if (code === '42501'
      || message === 'ORDER_NOT_FOUND'
      || message === 'FORBIDDEN') {
      return 'DENIED';
    }
    return 'UNAVAILABLE';
  }
  const data = object(result.data);
  const manufacturingOrder = object(data?.order);
  return data?.status === 'OK'
    && manufacturingOrder?.id === order.id
    && manufacturingOrder?.orderNumber === order.order_number
    ? 'ALLOWED'
    : 'UNAVAILABLE';
}

function orderScope(query: WosV1ReadQuery): readonly string[] {
  if (query.view === 'returned') return ['NEEDS_INFORMATION'];
  if (query.view === 'office') return PRODUCTION_WORKFLOW_STATUSES;
  return ACTIVE_ORDER_STATUSES;
}

async function readOrderDetail(
  client: WosV1DataClient,
  actor: WosV1Actor,
  order: OrderRow,
  runtime: WosV1AppRuntimeState,
): Promise<Response> {
  const [blockers, images, resources, baselines, history, confirmations, deliveryBatches] =
    await Promise.all([
      queryRows(client, 'wos_blockers',
        'id,organization_id,entity_type,entity_id,blocker_code,blocker_category,description,status,opened_at,resolved_at,resolution_note',
        query => query.eq('organization_id', actor.organizationId)
          .eq('entity_type', 'PRODUCTION_ORDER')
          .eq('entity_id', order.id)
          .order('opened_at', { ascending: false })),
      queryRows(client, 'wos_reference_images',
        'id,organization_id,entity_type,entity_id,category,file_name,mime_type,file_size,storage_bucket,storage_path,caption,version_label,image_status,superseded_at,uploaded_at',
        query => query.eq('organization_id', actor.organizationId)
          .eq('entity_type', 'PRODUCTION_ORDER')
          .eq('entity_id', order.id)
          .order('uploaded_at', { ascending: false })),
      queryRows(client, 'wos_resource_readiness',
        'organization_id,entity_type,entity_id,resource_type,status,version_label,quantity_expected,quantity_arrived,expected_at,arrived_at,confirmed_at,note',
        query => query.eq('organization_id', actor.organizationId)
          .eq('entity_type', 'PRODUCTION_ORDER')
          .eq('entity_id', order.id)),
      queryRows(client, 'wos_visual_baselines',
        '*',
        query => query.eq('organization_id', actor.organizationId)
          .eq('entity_type', 'PRODUCTION_ORDER')
          .eq('entity_id', order.id)),
      queryRows(client, 'wos_status_history',
        'organization_id,entity_type,entity_id,previous_status,next_status,actor_profile_id,actor_role,reason_code,note,created_at,metadata',
        query => query.eq('organization_id', actor.organizationId)
          .eq('entity_type', 'PRODUCTION_ORDER')
          .eq('entity_id', order.id)
          .order('created_at', { ascending: true })),
      queryRows(client, 'wos_confirmations',
        'organization_id,entity_type,entity_id,confirmation_type,decision,role_snapshot,note,confirmed_at',
        query => query.eq('organization_id', actor.organizationId)
          .eq('entity_type', 'PRODUCTION_ORDER')
          .eq('entity_id', order.id)),
      queryRows(client, 'wos_production_order_batches',
        'id,organization_id,order_id,version_label,batch_number,batch_quantity,planned_ship_date,created_at',
        query => query.eq('organization_id', actor.organizationId)
          .eq('order_id', order.id)
          .eq('version_label', order.version_label)
          .order('batch_number', { ascending: true })),
    ]);
  if (!blockers || !images || !resources || !baselines || !history
    || !confirmations || !deliveryBatches) {
    return json(503, 'WOS_V1_DETAIL_READ_UNAVAILABLE');
  }
  const entityRows = [
    ...blockers.rows,
    ...images.rows,
    ...resources.rows,
    ...baselines.rows,
    ...history.rows,
    ...confirmations.rows,
  ];
  if (entityRows.some(value => {
    const row = object(value);
    return !row || row.organization_id !== actor.organizationId
      || row.entity_type !== 'PRODUCTION_ORDER' || row.entity_id !== order.id;
  })) {
    return json(409, 'WOS_V1_DETAIL_SCOPE_MISMATCH');
  }
  for (const value of deliveryBatches.rows) {
    const row = object(value);
    if (!row || row.organization_id !== actor.organizationId
      || row.order_id !== order.id
      || row.version_label !== order.version_label) {
      return json(409, 'WOS_V1_DETAIL_SCOPE_MISMATCH');
    }
  }
  const currentVersion = await client.from('wos_production_orders')
    .select('id,organization_id,version,version_label,workflow_status')
    .eq('id', order.id)
    .eq('organization_id', actor.organizationId)
    .maybeSingle();
  const current = object(currentVersion.data);
  if (currentVersion.error
    || current?.version !== order.version
    || current.version_label !== order.version_label
    || current.workflow_status !== order.workflow_status) {
    return json(409, 'WOS_V1_DETAIL_VERSION_CHANGED');
  }
  const returnReasons = blockers.rows
    .map(object)
    .filter((row): row is Record<string, unknown> =>
      row?.blocker_code === 'P2_DOCUMENTS_INCOMPLETE'
      && row.blocker_category === 'DOCUMENT'
      && row.status === 'OPEN')
    .map(row => ({
      reason: row.description,
      code: row.blocker_code,
      openedAt: row.opened_at,
      operatorProfileId: null,
    }));
  const viewerCanReadAssignment = actor.role !== 'sales'
    || salesOwnsOrder(actor, order);
  return json(200, 'OK', {
    mode: 'WOS_V1_PRODUCTION_READ',
    source: 'SUPABASE_RLS',
    detail: {
      order,
      blockers: blockers.rows,
      returnReasons,
      images: images.rows,
      resources: resources.rows,
      baselines: baselines.rows,
      history: history.rows,
      confirmations: confirmations.rows,
      deliveryBatches: deliveryBatches.rows,
      currentPrivateProofState: 'UNVERIFIED',
      reviewReady: false,
      canStart: false,
      viewerCanReadAssignment,
    },
    capabilities: {
      officeWriteEnabled: runtime.writesEnabled
        && ['admin', 'manager', 'sales'].includes(actor.role),
      operatorWriteEnabled: runtime.writesEnabled
        && ['admin', 'manager', 'operator'].includes(actor.role),
      m2Adapter: runtime.m2Adapter ?? null,
      m2WriteEnabled: runtime.m2WritesEnabled === true,
      canStart: false,
    },
  });
}

async function handleGet(
  request: Request,
  deps: WosV1HandlerDependencies,
): Promise<Response> {
  const auth = await authenticatedActor(deps);
  if (!auth.ok) return auth.response;
  const query = parseWosV1ReadQuery(request.url);
  if (!query) return json(400, 'INVALID_READ_QUERY');
  if (query.view === 'detail' && !query.orderId) {
    return json(400, 'INVALID_READ_QUERY');
  }
  if (query.view === 'office' || query.view === 'returned') {
    if (!['admin', 'manager', 'sales'].includes(auth.actor.role)) {
      return json(403, 'FORBIDDEN');
    }
  } else if (query.view !== 'detail'
    && !['admin', 'manager', 'operator'].includes(auth.actor.role)) {
    return json(403, 'FORBIDDEN');
  }

  if (query.view === 'inbox' && !query.orderId && !query.orderNumber) {
    const cursor = query.cursor ? parseWosV1Cursor(query.cursor) : null;
    const workspace = await auth.client.rpc(
      'wos_v1_production_order_workspace',
      {
        p_stage: query.stage,
        p_query: query.query || null,
        p_date_from: query.dateFrom || null,
        p_date_to: query.dateTo || null,
        p_owner_query: query.ownerQuery || null,
        p_cursor_updated_at: cursor?.updatedAt ?? null,
        p_cursor_id: cursor?.id ?? null,
        p_limit: LIST_PAGE_SIZE,
      },
    );
    const workspaceData = object(workspace.data);
    const workspaceError = object(workspace.error);
    if (workspace.error && workspaceError?.code === '42501') {
      return json(403, 'FORBIDDEN');
    }
    if (workspace.error && workspaceError?.code === '22023') {
      return json(400, 'INVALID_READ_QUERY');
    }
    if (workspace.error || !workspaceData
      || !Array.isArray(workspaceData.items)
      || !isWosProductionStageCounts(workspaceData.counts)
      || !Number.isSafeInteger(workspaceData.total)
      || Number(workspaceData.total) < 0
      || !Number.isSafeInteger(workspaceData.unknownStageCount)
      || Number(workspaceData.unknownStageCount) < 0) {
      return json(503, 'WOS_V1_ORDER_READ_UNAVAILABLE');
    }
    const rows = workspaceData.items.map(orderRow);
    if (rows.some(row => !row)) return json(409, 'WOS_V1_ORDER_ROW_INVALID');
    const scopedOrders = (rows as OrderRow[]).filter(row =>
      row.organization_id === auth.actor.organizationId
      && salesOwnsOrder(auth.actor, row));
    if (scopedOrders.length !== rows.length) {
      return json(409, 'WOS_V1_ORDER_SCOPE_MISMATCH');
    }
    const orders = await enrichOrderRows(
      auth.client,
      auth.actor,
      scopedOrders,
      true,
    );
    if (!orders) return json(503, 'WOS_V1_ORDER_READ_UNAVAILABLE');
    const nextCursor = typeof workspaceData.nextCursor === 'string'
      && parseWosV1Cursor(workspaceData.nextCursor)
      ? workspaceData.nextCursor
      : null;
    return json(200, 'OK', {
      mode: 'WOS_V1_PRODUCTION_LIST',
      source: 'SUPABASE_RLS',
      view: query.view,
      stage: query.stage,
      items: orders,
      count: orders.length,
      total: workspaceData.total,
      counts: workspaceData.counts,
      unknownStageCount: workspaceData.unknownStageCount,
      nextCursor,
      capabilities: {
        writeEnabled: deps.runtime.writesEnabled,
        m2Adapter: deps.runtime.m2Adapter ?? null,
        m2WriteEnabled: deps.runtime.m2WritesEnabled === true,
        canStart: false,
      },
    });
  }

  const columns = 'id,organization_id,created_by_profile_id,sales_owner_profile_id,project_owner_profile_id,manufacturing_project_id,manufacturing_variant_id,manufacturing_spec_revision_id,order_number,customer_name_snapshot,project_name_snapshot,product_name,product_material,material_notes,film_spec_notes,fixture_notes,requested_quantity,incoming_material_quantity,incoming_material_arrival_date,incoming_material_arrival_status,film_quantity,film_quantity_unit,film_arrival_date,film_arrival_status,fixture_arrival_status,fixture_expected_date,roller_required,roller_arrival_status,roller_expected_date,current_batch_quantity,planned_ship_date,split_delivery,priority,is_urgent,surface_treatment,pattern_scope,seam_tolerance,position_reference,customer_acceptance_standard,packaging_method,carton_quantity,label_marking_rule,version,version_label,workflow_status,created_at,submitted_at,updated_at';
  const exactLookup = Boolean(query.orderId || query.orderNumber);
  let orderQuery = auth.client.from('wos_production_orders')
    .select(columns)
    .eq('organization_id', auth.actor.organizationId);
  if (!exactLookup) {
    orderQuery = orderQuery.in('workflow_status', orderScope(query));
  }
  if (auth.actor.role === 'sales' && query.view !== 'detail') {
    orderQuery = orderQuery.or(
      'created_by_profile_id.eq.' + auth.actor.profileId
      + ',sales_owner_profile_id.eq.' + auth.actor.profileId,
    );
  }
  if (query.orderId) orderQuery = orderQuery.eq('id', query.orderId);
  if (query.orderNumber) orderQuery = orderQuery.eq('order_number', query.orderNumber);
  if (exactLookup) {
    orderQuery = orderQuery.limit(2);
  } else {
    orderQuery = orderQuery
      .order('updated_at', { ascending: false })
      .order('id', { ascending: false });
    const cursor = query.cursor ? parseWosV1Cursor(query.cursor) : null;
    if (query.cursor && !cursor) return json(400, 'INVALID_READ_QUERY');
    if (cursor) {
      orderQuery = orderQuery.or(
        'updated_at.lt.' + cursor.updatedAt
        + ',and(updated_at.eq.' + cursor.updatedAt + ',id.lt.' + cursor.id + ')',
      );
    }
    orderQuery = orderQuery.range(0, LIST_PAGE_SIZE);
  }
  const result = await orderQuery;
  if (result.error || !Array.isArray(result.data)
    || result.data.length > (exactLookup ? 1 : LIST_PAGE_SIZE + 1)) {
    return json(503, 'WOS_V1_ORDER_READ_UNAVAILABLE');
  }
  const hasMore = !exactLookup && result.data.length > LIST_PAGE_SIZE;
  const rows = result.data.slice(0, LIST_PAGE_SIZE).map(orderRow);
  if (rows.some(row => !row)) return json(409, 'WOS_V1_ORDER_ROW_INVALID');
  const scopedOrders: OrderRow[] = [];
  for (const row of rows as OrderRow[]) {
    if (row.organization_id !== auth.actor.organizationId) continue;
    if (auth.actor.role !== 'sales' || salesOwnsOrder(auth.actor, row)) {
      scopedOrders.push(row);
      continue;
    }
    if (query.view !== 'detail') continue;
    const sharedRead = await verifySharedSalesOrderRead(auth.client, row);
    if (sharedRead === 'DENIED') return json(403, 'FORBIDDEN');
    if (sharedRead === 'UNAVAILABLE') {
      return json(503, 'WOS_V1_DETAIL_READ_UNAVAILABLE');
    }
    scopedOrders.push(row);
  }
  const orders = await enrichOrderRows(auth.client, auth.actor, scopedOrders);
  if (!orders) return json(503, 'WOS_V1_ORDER_READ_UNAVAILABLE');
  if (query.orderId || query.view === 'detail') {
    if (orders.length !== 1) return json(403, 'FORBIDDEN');
    return readOrderDetail(auth.client, auth.actor, orders[0], deps.runtime);
  }
  return json(200, 'OK', {
    mode: 'WOS_V1_PRODUCTION_LIST',
    source: 'SUPABASE_RLS',
    view: query.view,
    items: orders,
    count: orders.length,
    nextCursor: hasMore && orders.length > 0
      ? encodeWosV1Cursor({
          updatedAt: orders[orders.length - 1].updated_at,
          id: orders[orders.length - 1].id,
        })
      : null,
    capabilities: {
      writeEnabled: deps.runtime.writesEnabled,
      m2Adapter: deps.runtime.m2Adapter ?? null,
      m2WriteEnabled: deps.runtime.m2WritesEnabled === true,
      canStart: false,
    },
  });
}

function rpcErrorResponse(error: unknown): Response {
  const value = object(error);
  const code = typeof value?.code === 'string' ? value.code : '';
  const message = typeof value?.message === 'string' ? value.message : '';
  if (code === '42501' && [
    'CPC_LINK_REQUIRED',
    'CUSTOMER_ORGANIZATION_MISMATCH',
    'PROJECT_CUSTOMER_MISMATCH',
    'INVALID_PROJECT_OWNER',
    'PRODUCTION_PROJECT_LINK_REQUIRED',
    'MANUFACTURING_PROJECT_LINK_DENIED',
    'MANUFACTURING_VARIANT_LINK_DENIED',
    'MANUFACTURING_SPEC_LINK_DENIED',
  ].includes(message)) {
    return json(403, 'PRODUCTION_PROJECT_LINK_DENIED');
  }
  if (code === '42501') return json(403, 'FORBIDDEN');
  if (code === 'PT409' || code === '23505') {
    if (message === 'SOURCE_RECEIPT_MISMATCH') {
      return json(409, 'SOURCE_RECEIPT_MISMATCH');
    }
    if (message === 'INVALID_TRANSITION') {
      return json(409, 'INVALID_TRANSITION');
    }
    if (message === 'DOCUMENT_BLOCKER_OPEN') {
      return json(409, 'DOCUMENT_BLOCKER_OPEN');
    }
    if (message === 'CURRENT_VERSION_IMAGE_SET_MISMATCH') {
      return json(409, 'CURRENT_VERSION_IMAGE_SET_MISMATCH');
    }
    if (message === 'CURRENT_VERSION_BASELINE_REQUIRED') {
      return json(409, 'CURRENT_VERSION_BASELINE_REQUIRED');
    }
    if (message === 'RESUBMISSION_NOT_VERIFIED') {
      return json(409, 'RESUBMISSION_NOT_VERIFIED');
    }
    if (message === 'ORIGINAL_RECEIPT_MISSING') {
      return json(409, 'ORIGINAL_RECEIPT_MISSING');
    }
    if (message === 'DOCUMENT_BLOCKER_NOT_FOUND') {
      return json(409, 'DOCUMENT_BLOCKER_NOT_FOUND');
    }
    return json(409, 'VERSION_OR_IDEMPOTENCY_CONFLICT');
  }
  if (code === '22023') return json(400, 'INVALID_INPUT');
  if (code === 'PGRST202' || code === '42883') {
    return json(503, 'WOS_V1_RPC_NOT_INSTALLED');
  }
  return json(503, 'WOS_V1_TRANSACTION_UNAVAILABLE');
}

async function handlePost(
  request: Request,
  deps: WosV1HandlerDependencies,
): Promise<Response> {
  if (!deps.runtime.writesEnabled) {
    return json(503, 'WOS_V1_WRITES_DISABLED');
  }
  if (!isSameOriginWosMutation(
    request.url,
    request.headers.get('origin'),
    request.headers.get('referer'),
    request.headers.get('host'),
    request.headers.get('x-forwarded-proto'),
  ) || request.headers.get('x-wos-v1-action') !== '1'
    || !request.headers.get('content-type')?.startsWith('application/json')) {
    return json(403, 'ORIGIN_OR_HEADER_DENIED');
  }
  const declared = Number(request.headers.get('content-length') ?? '0');
  if (!Number.isFinite(declared) || declared < 0 || declared > MAX_POST_BYTES) {
    return json(400, 'INVALID_INPUT');
  }
  let body: unknown;
  try {
    const text = await readBoundedRequestBody(request, MAX_POST_BYTES);
    if (text === null) return json(400, 'INVALID_INPUT');
    body = JSON.parse(text);
  } catch {
    return json(400, 'INVALID_INPUT');
  }
  const parsed = parseWosV1AppRequest(body);
  if (!parsed) return json(400, 'INVALID_INPUT');

  const auth = await authenticatedActor(deps);
  if (!auth.ok) return auth.response;
  if (!wosV1OperationRoleAllowed(parsed, auth.actor.role)) {
    return json(403, 'FORBIDDEN');
  }
  const invocation = wosV1RpcInvocation(parsed);
  if (parsed.operation === 'CREATE_ORDER') {
    invocation.args.p_payload = {
      ...parsed.payload,
      salesOwnerProfileId: auth.actor.profileId,
      projectOwnerProfileId: auth.actor.profileId,
    };
  }
  const result = await auth.client.rpc(invocation.rpc, invocation.args);
  if (result.error) return rpcErrorResponse(result.error);
  if (!isWosV1RpcResult(parsed, result.data)) {
    return json(503, 'WOS_V1_UNVERIFIED_TRANSACTION_RESULT');
  }
  return json(200, parsed.operation + '_VERIFIED', {
    operation: parsed.operation,
    result: result.data,
    canStart: false,
  });
}

export async function handleWosV1Request(
  request: Request,
  deps: WosV1HandlerDependencies,
): Promise<Response> {
  if (request.method === 'GET') return handleGet(request, deps);
  if (request.method === 'POST') return handlePost(request, deps);
  return json(405, 'METHOD_NOT_ALLOWED');
}
