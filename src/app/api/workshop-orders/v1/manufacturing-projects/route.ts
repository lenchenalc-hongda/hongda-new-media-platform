import { NextRequest, NextResponse } from 'next/server';
import { resolveVerifiedSupabaseIdentity } from '@/lib/auth/supabase-identity';
import { createClient } from '@/lib/supabase/server';
import { isSameOriginWosMutation } from '@/lib/workshop-orders/api-contract';
import {
  manufacturingProjectOperationSchema,
  type WosManufacturingProjectOperation,
} from '@/lib/workshop-orders/manufacturing-projects';
import {
  resolveWosV1AppRuntime,
  resolveWosV1QaAppRuntime,
} from '@/lib/workshop-orders/production-app-contract';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

const MAX_BODY_BYTES = 32768;
const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function isValidIsoDate(value: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const date = new Date(value + 'T00:00:00.000Z');
  return Number.isFinite(date.getTime())
    && date.toISOString().slice(0, 10) === value;
}

function respond(
  status: number,
  code: string,
  data: unknown = null,
): NextResponse {
  return NextResponse.json(
    { ok: status === 200, code, data },
    {
      status,
      headers: { 'Cache-Control': 'private, no-store, max-age=0' },
    },
  );
}

function resolveRuntime() {
  const production = resolveWosV1AppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    appEnabled: process.env.WOS_V1_APP_ENABLED,
    writesEnabled: process.env.WOS_V1_APP_WRITES_ENABLED,
  });
  const qa = resolveWosV1QaAppRuntime({
    vercelEnv: process.env.VERCEL_ENV,
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    authMode: process.env.AUTH_MODE,
    qaEnabled: process.env.WOS_V1_QA_APP_ENABLED,
    qaWritesEnabled: process.env.WOS_V1_QA_APP_WRITES_ENABLED,
    qaUatM2Enabled: process.env.WOS_V1_QA_UAT_M2_ENABLED,
    qaUatM2WritesEnabled: process.env.WOS_V1_QA_UAT_M2_WRITES_ENABLED,
    qaUatAuthorizationId: process.env.WOS_V1_QA_UAT_AUTHORIZATION_ID,
  });
  return qa.readsEnabled ? qa : production;
}

async function authenticatedClient() {
  const client = await createClient();
  if (!client) return null;
  const identity = await resolveVerifiedSupabaseIdentity(client);
  return identity ? client : null;
}

function operationRpc(operation: WosManufacturingProjectOperation): {
  readonly name: string;
  readonly args: Record<string, unknown>;
} {
  if (operation.action === 'SAVE_PROJECT') {
    return {
      name: 'wos_v1_manufacturing_project_save',
      args: {
        p_project_id: operation.projectId,
        p_customer_id: operation.customerId,
        p_project_name: operation.projectName,
        p_project_code: operation.projectCode,
        p_processing_type: operation.processingType,
        p_owner_profile_id: operation.ownerProfileId,
        p_status: operation.status,
        p_description: operation.description,
        p_source_kind: operation.sourceKind,
        p_source_reference: operation.sourceReference,
        p_verification_status: operation.verificationStatus,
        p_expected_revision: operation.expectedRevision,
        p_change_reason: operation.changeReason,
        p_request_id: operation.requestId,
      },
    };
  }
  if (operation.action === 'SAVE_VARIANT') {
    return {
      name: 'wos_v1_manufacturing_variant_save',
      args: {
        p_variant_id: operation.variantId,
        p_project_id: operation.projectId,
        p_product_name: operation.productName,
        p_sku_code: operation.skuCode,
        p_status: operation.status,
        p_expected_revision: operation.expectedRevision,
        p_change_reason: operation.changeReason,
        p_request_id: operation.requestId,
      },
    };
  }
  return {
    name: 'wos_v1_manufacturing_spec_save',
    args: {
      p_variant_id: operation.variantId,
      p_expected_revision: operation.expectedRevision,
      p_confirm: operation.confirm,
      p_product_material: operation.productMaterial,
      p_surface_treatment: operation.surfaceTreatment,
      p_pattern_scope: operation.patternScope,
      p_seam_tolerance: operation.seamTolerance,
      p_position_reference: operation.positionReference,
      p_customer_acceptance_standard:
        operation.customerAcceptanceStandard,
      p_packaging_method: operation.packagingMethod,
      p_carton_quantity: operation.cartonQuantity,
      p_label_marking_rule: operation.labelMarkingRule,
      p_material_notes: operation.materialNotes,
      p_film_spec_notes: operation.filmSpecNotes,
      p_fixture_notes: operation.fixtureNotes,
      p_change_reason: operation.changeReason,
      p_request_id: operation.requestId,
    },
  };
}

function rpcFailure(error: unknown): NextResponse {
  const row = error && typeof error === 'object'
    ? error as Record<string, unknown>
    : null;
  const code = typeof row?.code === 'string' ? row.code : '';
  const message = typeof row?.message === 'string' ? row.message : '';
  if (code === '42501') return respond(403, message || 'FORBIDDEN');
  if (code === 'PT409' || code === '23505') {
    return respond(409, message || 'MANUFACTURING_CONFLICT');
  }
  if (code === '22023' || code === '23514') {
    return respond(400, message || 'INVALID_INPUT');
  }
  if (code === 'PGRST202' || code === '42883') {
    return respond(503, 'MANUFACTURING_RPC_NOT_INSTALLED');
  }
  return respond(503, 'MANUFACTURING_TRANSACTION_UNAVAILABLE');
}

export async function GET(request: NextRequest): Promise<NextResponse> {
  if (!resolveRuntime().readsEnabled) return respond(503, 'WOS_V1_APP_DISABLED');
  const client = await authenticatedClient();
  if (!client) return respond(401, 'UNAUTHENTICATED');

  const view = request.nextUrl.searchParams.get('view');
  if (view === 'detail') {
    const projectId = request.nextUrl.searchParams.get('projectId');
    if (!projectId || !uuidPattern.test(projectId)) {
      return respond(400, 'INVALID_PROJECT_ID');
    }
    const result = await client.rpc('wos_v1_manufacturing_project_get', {
      p_project_id: projectId,
    });
    if (result.error) return rpcFailure(result.error);
    return respond(200, 'OK', result.data);
  }
  if (view === 'order-detail') {
    const orderId = request.nextUrl.searchParams.get('orderId');
    if (!orderId || !uuidPattern.test(orderId)) {
      return respond(400, 'INVALID_ORDER_ID');
    }
    const result = await client.rpc('wos_v1_manufacturing_order_get', {
      p_order_id: orderId,
    });
    if (result.error) return rpcFailure(result.error);
    const orderData = result.data && typeof result.data === 'object'
      ? result.data as Record<string, unknown>
      : null;
    const orderRow = orderData?.order && typeof orderData.order === 'object'
      ? orderData.order as Record<string, unknown>
      : null;
    const projectId = typeof orderRow?.projectId === 'string'
      ? orderRow.projectId
      : null;
    if (projectId && uuidPattern.test(projectId)) {
      const projectResult = await client.rpc(
        'wos_v1_manufacturing_project_get',
        { p_project_id: projectId },
      );
      const projectData = projectResult.data && typeof projectResult.data === 'object'
        ? projectResult.data as Record<string, unknown>
        : null;
      const recentOrders = Array.isArray(projectData?.recentOrders)
        ? projectData.recentOrders
        : [];
      const specRevisions = Array.isArray(projectData?.specRevisions)
        ? projectData.specRevisions
        : [];
      const orderSummary = recentOrders.find(value => {
        const row = value && typeof value === 'object'
          ? value as Record<string, unknown>
          : null;
        return row?.id === orderId;
      });
      const specRevisionId = orderSummary && typeof orderSummary === 'object'
        ? (orderSummary as Record<string, unknown>).specRevisionId
        : null;
      const specRevision = typeof specRevisionId === 'string'
        ? specRevisions.find(value => {
            const row = value && typeof value === 'object'
              ? value as Record<string, unknown>
              : null;
            return row?.id === specRevisionId;
          })
        : null;
      if (orderRow) {
        orderRow.manufacturingSpecRevisionId =
          typeof specRevisionId === 'string' ? specRevisionId : null;
        if (specRevision && typeof specRevision === 'object') {
          const revision = specRevision as Record<string, unknown>;
          orderRow.manufacturingSpecRevision = {
            revisionNumber: revision.revisionNumber,
            status: revision.status,
            confirmedAt: revision.confirmedAt,
            createdAt: revision.createdAt,
          };
        } else {
          orderRow.manufacturingSpecRevision = null;
        }
      }
    }
    return respond(200, 'OK', result.data);
  }
  if (view === 'orders') {
    const customerId = request.nextUrl.searchParams.get('customerId');
    const projectId = request.nextUrl.searchParams.get('projectId');
    if ((customerId && !uuidPattern.test(customerId))
      || (projectId && !uuidPattern.test(projectId))) {
      return respond(400, 'INVALID_FILTER_ID');
    }
    const dateFrom = request.nextUrl.searchParams.get('dateFrom');
    const dateTo = request.nextUrl.searchParams.get('dateTo');
    if ((dateFrom && !isValidIsoDate(dateFrom))
      || (dateTo && !isValidIsoDate(dateTo))
      || (dateFrom && dateTo && dateFrom > dateTo)) {
      return respond(400, 'INVALID_DATE_RANGE');
    }
    const limitRaw = Number(request.nextUrl.searchParams.get('limit') ?? '30');
    const offsetRaw = Number(request.nextUrl.searchParams.get('offset') ?? '0');
    if (!Number.isInteger(limitRaw) || limitRaw < 1 || limitRaw > 50
      || !Number.isInteger(offsetRaw) || offsetRaw < 0) {
      return respond(400, 'INVALID_PAGINATION');
    }
    const result = await client.rpc('wos_v1_manufacturing_order_list', {
      p_customer_id: customerId || null,
      p_project_id: projectId || null,
      p_query: request.nextUrl.searchParams.get('q')?.trim().slice(0, 80)
        || null,
      p_status: request.nextUrl.searchParams.get('status') || null,
      p_date_from: dateFrom || null,
      p_date_to: dateTo || null,
      p_owner_query: request.nextUrl.searchParams.get('owner')?.trim().slice(0, 80)
        || null,
      p_limit: limitRaw,
      p_offset: offsetRaw,
    });
    if (result.error) return rpcFailure(result.error);
    const orderList = result.data && typeof result.data === 'object'
      ? result.data as Record<string, unknown>
      : null;
    const orderRows = Array.isArray(orderList?.orders)
      ? orderList.orders
      : null;
    if (!orderList || !orderRows) {
      return respond(503, 'MANUFACTURING_RESULT_UNVERIFIED');
    }
    const exceptionOrderIds = orderRows.flatMap(value => {
      const row = value && typeof value === 'object'
        ? value as Record<string, unknown>
        : null;
      return row
        && typeof row.id === 'string'
        && ['NEEDS_INFORMATION', 'BLOCKED'].includes(
          String(row.workflowStatus),
        )
        ? [row.id]
        : [];
    });
    let stageOrigins: Record<string, unknown> = {};
    if (exceptionOrderIds.length > 0) {
      const origins = await client.rpc(
        'wos_v1_production_stage_origins',
        { p_order_ids: exceptionOrderIds },
      );
      if (origins.error) return rpcFailure(origins.error);
      const originData = origins.data && typeof origins.data === 'object'
        ? origins.data as Record<string, unknown>
        : null;
      if (!originData) return respond(503, 'MANUFACTURING_RESULT_UNVERIFIED');
      stageOrigins = originData;
    }
    orderList.orders = orderRows.map(value => {
      const row = value && typeof value === 'object'
        ? value as Record<string, unknown>
        : {};
      return {
        ...row,
        statusOrigin: typeof row.id === 'string'
          && typeof stageOrigins[row.id] === 'string'
          ? stageOrigins[row.id]
          : null,
      };
    });
    return respond(200, 'OK', orderList);
  }
  if (view !== 'list') return respond(400, 'INVALID_VIEW');

  const customerId = request.nextUrl.searchParams.get('customerId');
  if (customerId && !uuidPattern.test(customerId)) {
    return respond(400, 'INVALID_CUSTOMER_ID');
  }
  const q = request.nextUrl.searchParams.get('q');
  const status = request.nextUrl.searchParams.get('status');
  const limitRaw = Number(request.nextUrl.searchParams.get('limit') ?? '50');
  const offsetRaw = Number(request.nextUrl.searchParams.get('offset') ?? '0');
  if (!Number.isInteger(limitRaw) || limitRaw < 1 || limitRaw > 50
    || !Number.isInteger(offsetRaw) || offsetRaw < 0) {
    return respond(400, 'INVALID_PAGINATION');
  }
  const result = await client.rpc('wos_v1_manufacturing_project_list', {
    p_customer_id: customerId || null,
    p_query: q?.trim().slice(0, 80) || null,
    p_status: status || null,
    p_limit: limitRaw,
    p_offset: offsetRaw,
  });
  if (result.error) return rpcFailure(result.error);
  return respond(200, 'OK', result.data);
}

export async function POST(request: NextRequest): Promise<NextResponse> {
  if (!resolveRuntime().writesEnabled) return respond(503, 'WOS_V1_WRITES_DISABLED');
  if (!isSameOriginWosMutation(
    request.url,
    request.headers.get('origin'),
    request.headers.get('referer'),
    request.headers.get('host'),
    request.headers.get('x-forwarded-proto'),
  )
    || request.headers.get('x-wos-v1-manufacturing') !== '1'
    || !request.headers.get('content-type')?.startsWith('application/json')) {
    return respond(403, 'ORIGIN_OR_HEADER_DENIED');
  }
  const declared = Number(request.headers.get('content-length') ?? '0');
  if (!Number.isFinite(declared) || declared < 0 || declared > MAX_BODY_BYTES) {
    return respond(413, 'BODY_TOO_LARGE');
  }
  const text = await request.text();
  if (new TextEncoder().encode(text).byteLength > MAX_BODY_BYTES) {
    return respond(413, 'BODY_TOO_LARGE');
  }
  let value: unknown;
  try {
    value = JSON.parse(text);
  } catch {
    return respond(400, 'INVALID_JSON');
  }
  const parsed = manufacturingProjectOperationSchema.safeParse(value);
  if (!parsed.success) return respond(400, 'INVALID_INPUT');

  const client = await authenticatedClient();
  if (!client) return respond(401, 'UNAUTHENTICATED');
  const invocation = operationRpc(parsed.data);
  const result = await client.rpc(invocation.name, invocation.args);
  if (result.error) return rpcFailure(result.error);
  const data = result.data && typeof result.data === 'object'
    ? result.data as Record<string, unknown>
    : null;
  if (!data || !['SAVED', 'REPLAYED'].includes(String(data.status))) {
    return respond(503, 'MANUFACTURING_RESULT_UNVERIFIED');
  }
  return respond(200, 'MANUFACTURING_SAVED', data);
}
