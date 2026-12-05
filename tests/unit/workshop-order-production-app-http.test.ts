import assert from 'node:assert/strict';
import { createServer, type IncomingMessage } from 'node:http';
import type { AddressInfo } from 'node:net';
import {
  handleWosV1Request,
  type WosV1DataClient,
  type WosV1HandlerDependencies,
} from '../../src/lib/workshop-orders/production-app-handler';
import { canonicalWosV1ImagePath }
  from '../../src/lib/workshop-orders/production-app-contract';
import {
  deriveWosProductionStage,
  emptyWosProductionStageCounts,
  type WosProductionStageCounts,
} from '../../src/lib/workshop-orders/production-stage-presentation';

type Row = Record<string, unknown>;
interface RpcResult { data: unknown; error: unknown }

const organizationId = '11111111-1111-4111-8111-111111111111';
const foreignOrganizationId = '22222222-2222-4222-8222-222222222222';
const officeUserId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const operatorUserId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const viewerUserId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const officeProfileId = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const operatorProfileId = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
const viewerProfileId = 'ffffffff-ffff-4fff-8fff-ffffffffffff';
const projectOwnerUserId = 'abababab-abab-4bab-8bab-abababababab';
const projectOwnerProfileId = 'bcbcbcbc-bcbc-4cbc-8cbc-bcbcbcbcbcbc';
const sharedSalesUserId = 'cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd';
const sharedSalesProfileId = 'dededede-dede-4ede-8ede-dededededede';
const orderId = '12345678-1234-4234-8234-123456789012';
const receiptId = '22345678-1234-4234-8234-123456789012';
const inboxId = '32345678-1234-4234-8234-123456789012';
const blockerId = '42345678-1234-4234-8234-123456789012';
const cpcCustomerId = '81000000-0000-4000-8000-000000000001';
const cpcProjectId = '82000000-0000-4000-8000-000000000001';
const manufacturingProjectId = '83000000-0000-4000-8000-000000000001';

class QueryBuilder {
  private readonly filters: Array<(row: Row) => boolean> = [];
  private readonly orderBy: Array<{ column: string; ascending: boolean }> = [];
  private max = 1000;
  private offset = 0;
  constructor(
    private readonly rows: () => readonly Row[],
  ) {}
  select(): this { return this; }
  eq(column: string, value: unknown): this {
    this.filters.push(row => row[column] === value);
    return this;
  }
  in(column: string, values: readonly unknown[]): this {
    this.filters.push(row => values.includes(row[column]));
    return this;
  }
  or(expression: string): this {
    const match = expression.match(
      /^updated_at\.lt\.([^,]+),and\(updated_at\.eq\.([^,]+),id\.lt\.([^)]+)\)$/,
    );
    if (!match) {
      const ownership = expression.match(
        /^created_by_profile_id\.eq\.([^,]+),sales_owner_profile_id\.eq\.([^,]+)$/,
      );
      if (!ownership) throw new Error('FAKE_QUERY_OR_NOT_SUPPORTED');
      this.filters.push(row =>
        row.created_by_profile_id === ownership[1]
        || row.sales_owner_profile_id === ownership[2]);
      return this;
    }
    this.filters.push(row => {
      const rowTime = Date.parse(String(row.updated_at));
      const older = Date.parse(match[1]);
      const equal = Date.parse(match[2]);
      return rowTime < older
        || (rowTime === equal && String(row.id) < match[3]);
    });
    return this;
  }
  order(column: string, options?: { ascending?: boolean }): this {
    this.orderBy.push({ column, ascending: options?.ascending !== false });
    return this;
  }
  limit(value: number): this {
    this.max = value;
    return this;
  }
  range(from: number, to: number): this {
    this.offset = from;
    this.max = to - from + 1;
    return this;
  }
  async maybeSingle(): Promise<RpcResult> {
    const rows = this.filtered();
    return { data: rows[0] ?? null, error: null };
  }
  then<TResult1 = RpcResult, TResult2 = never>(
    onfulfilled?: ((value: RpcResult) => TResult1 | PromiseLike<TResult1>) | null,
    onrejected?: ((reason: unknown) => TResult2 | PromiseLike<TResult2>) | null,
  ): PromiseLike<TResult1 | TResult2> {
    return Promise.resolve({
      data: this.filtered().slice(this.offset, this.offset + this.max),
      error: null,
    })
      .then(onfulfilled, onrejected);
  }
  private filtered(): Row[] {
    const rows = this.rows().filter(row => this.filters.every(filter => filter(row)));
    if (this.orderBy.length > 0) {
      rows.sort((left, right) => {
        for (const { column, ascending } of this.orderBy) {
        const a = String(left[column] ?? '');
        const b = String(right[column] ?? '');
          const compared = ascending ? a.localeCompare(b) : b.localeCompare(a);
          if (compared !== 0) return compared;
        }
        return 0;
      });
    }
    return rows;
  }
}

class FakeClient implements WosV1DataClient {
  identityUserId: string | null = officeUserId;
  loseSubmitResponse = false;
  loseOperatorResponse = false;
  operatorError: { code: string; message?: string } | null = null;
  readonly operatorActionArgs: Row[] = [];
  readonly reviewCorrectionArgs: Row[] = [];
  readonly originLookupArgs: Row[] = [];
  readonly profiles: Row[] = [
    {
      id: officeProfileId,
      user_id: officeUserId,
      org_id: organizationId,
      role: 'sales',
      is_active: true,
    },
    {
      id: operatorProfileId,
      user_id: operatorUserId,
      org_id: organizationId,
      role: 'operator',
      is_active: true,
    },
    {
      id: viewerProfileId,
      user_id: viewerUserId,
      org_id: organizationId,
      role: 'viewer',
      is_active: true,
    },
    {
      id: projectOwnerProfileId,
      user_id: projectOwnerUserId,
      org_id: organizationId,
      role: 'admin',
      is_active: true,
    },
    {
      id: sharedSalesProfileId,
      user_id: sharedSalesUserId,
      org_id: organizationId,
      role: 'sales',
      is_active: true,
    },
  ];
  readonly orders: Row[] = [{
    id: orderId,
    organization_id: foreignOrganizationId,
    created_by_profile_id: officeProfileId,
    sales_owner_profile_id: officeProfileId,
    project_owner_profile_id: officeProfileId,
    order_number: 'FOREIGN-ORDER',
    customer_name_snapshot: 'Foreign',
    project_name_snapshot: null,
    product_name: 'Foreign product',
    product_material: 'PP',
    requested_quantity: 10,
    current_batch_quantity: 10,
    priority: 'MEDIUM',
    is_urgent: false,
    version: 2,
    version_label: 'V1',
    workflow_status: 'SUBMITTED',
    submitted_at: '2026-11-23T00:00:00.000Z',
    updated_at: '2026-11-23T00:00:00.000Z',
  }];
  readonly blockers: Row[] = [];
  readonly images: Row[] = [];
  readonly resources: Row[] = [];
  readonly baselines: Row[] = [];
  readonly history: Row[] = [];
  readonly confirmations: Row[] = [];
  readonly productionBatches: Row[] = [];
  readonly cpcCustomers: Row[] = [{
    id: cpcCustomerId,
    org_id: organizationId,
    display_name_snapshot: 'Synthetic CPC Customer',
    status: 'pending_review',
  }];
  readonly cpcProjects: Row[] = [{
    id: cpcProjectId,
    org_id: organizationId,
    customer_reference_id: cpcCustomerId,
    title: 'Synthetic CPC Project',
    owner_profile_id: projectOwnerProfileId,
    status: 'active',
    archived_at: null,
  }];
  readonly proofs = new Set<string>();
  private readonly creates = new Map<string, Row>();
  private readonly actions = new Map<string, Row>();
  readonly submissions = new Map<string, Row>();
  readonly revisions = new Map<string, Row>();
  readonly reviews = new Map<string, Row>();
  private currentOrderId = orderId;

  from(table: string): QueryBuilder {
    const rows = () => {
      if (table === 'profiles') return this.profiles;
      if (table === 'wos_production_orders') return this.orders;
      if (table === 'wos_blockers') return this.blockers;
      if (table === 'wos_reference_images') return this.images;
      if (table === 'wos_resource_readiness') return this.resources;
      if (table === 'wos_visual_baselines') return this.baselines;
      if (table === 'wos_status_history') return this.history;
      if (table === 'wos_confirmations') return this.confirmations;
      if (table === 'wos_production_order_batches') return this.productionBatches;
      if (table === 'cpc_customer_references') return this.cpcCustomers;
      if (table === 'cpc_projects') return this.cpcProjects;
      return [];
    };
    return new QueryBuilder(rows);
  }

  async rpc(name: string, args: Record<string, unknown> = {}): Promise<RpcResult> {
    if (name === 'wos_create_production_order') {
      const requestId = String(args.p_request_id);
      const prior = this.creates.get(requestId);
      if (prior) return { data: { ...prior, status: 'REPLAYED' }, error: null };
      const payload = args.p_payload as Row;
      assert(!('organizationId' in payload) && !('role' in payload));
      if (payload.customerId !== cpcCustomerId
        || payload.projectId !== cpcProjectId) {
        return {
          data: null,
          error: { code: '42501', message: 'PROJECT_CUSTOMER_MISMATCH' },
        };
      }
      assert.equal(payload.customerId, cpcCustomerId);
      assert.equal(payload.customerNameSnapshot, 'Synthetic Customer');
      assert.equal(payload.projectId, cpcProjectId);
      assert.equal(payload.projectNameSnapshot, 'Synthetic Project');
      assert.equal(payload.projectOwnerProfileId, officeProfileId);
      this.currentOrderId = '92345678-1234-4234-8234-123456789012';
      const generatedOrderNumber = 'WOS-20261129-ABCDEF123456';
      const order: Row = {
        id: this.currentOrderId,
        organization_id: organizationId,
        created_by_profile_id: officeProfileId,
        sales_owner_profile_id: officeProfileId,
        project_owner_profile_id: projectOwnerProfileId,
        order_number: generatedOrderNumber,
        customer_name_snapshot: 'Synthetic CPC Customer',
        project_name_snapshot: 'Synthetic CPC Project',
        product_name: payload.productName,
        product_material: payload.productMaterial,
        requested_quantity: payload.requestedQuantity,
        incoming_material_quantity: payload.incomingMaterialQuantity,
        current_batch_quantity: payload.currentBatchQuantity,
        split_delivery: Boolean(payload.splitDelivery),
        priority: payload.priority,
        is_urgent: Boolean(payload.isUrgent),
        version: 1,
        version_label: 'V1',
        workflow_status: 'DRAFT',
        submitted_at: null,
        updated_at: '2026-11-23T00:00:01.000Z',
      };
      this.orders.push(order);
      const result = {
        status: 'CREATED',
        orderId: this.currentOrderId,
        orderNumber: generatedOrderNumber,
        requestId,
        version: 1,
        versionLabel: 'V1',
        workflowStatus: 'DRAFT',
      };
      this.creates.set(requestId, result);
      return { data: result, error: null };
    }
    if (name === 'wos_v1_manufacturing_order_list') {
      const limit = Number(args.p_limit);
      if (!Number.isInteger(limit) || limit < 1 || limit > 50) {
        return { data: null, error: { code: '22023', message: 'INVALID_INPUT' } };
      }
      const offset = Number(args.p_offset ?? 0);
      const query = String(args.p_query ?? '').toLowerCase();
      const rows = this.orders
        .filter(order => typeof order.manufacturing_project_id === 'string')
        .filter(order => !query
          || String(order.order_number).toLowerCase().includes(query))
        .slice(offset, offset + limit)
        .map(order => ({
          id: order.id,
          orderNumber: order.order_number,
          projectId: order.manufacturing_project_id,
          projectName: 'Synthetic WOS Project',
          productName: order.product_name,
        }));
      return {
        data: {
          status: 'OK',
          orders: rows,
          count: rows.length,
          total: rows.length,
          limit,
          offset,
        },
        error: null,
      };
    }
    if (name === 'wos_v1_production_stage_origins') {
      this.originLookupArgs.push(args);
      const ids = Array.isArray(args.p_order_ids)
        ? args.p_order_ids.map(String)
        : [];
      const result: Row = {};
      for (const id of ids) {
        const order = this.orders.find(row => row.id === id);
        if (!order
          || !['NEEDS_INFORMATION', 'BLOCKED'].includes(
            String(order.workflow_status),
          )) continue;
        const latest = [...this.history]
          .filter(event =>
            event.entity_id === id
            && event.next_status === order.workflow_status
            && event.previous_status !== event.next_status)
          .sort((left, right) =>
            Date.parse(String(right.created_at))
              - Date.parse(String(left.created_at)))[0];
        if (typeof latest?.previous_status === 'string') {
          result[id] = latest.previous_status;
        }
      }
      return { data: result, error: null };
    }
    if (name === 'wos_v1_production_order_workspace') {
      const profile = this.profiles.find(row =>
        row.user_id === this.identityUserId && row.is_active === true);
      if (!profile) {
        return {
          data: null,
          error: { code: '42501', message: 'FORBIDDEN' },
        };
      }
      const stage = String(args.p_stage ?? 'ALL');
      if (args.p_owner_query
        && !['admin', 'manager'].includes(String(profile.role))) {
        return {
          data: null,
          error: { code: '42501', message: 'OWNER_FILTER_FORBIDDEN' },
        };
      }
      const query = String(args.p_query ?? '').toLowerCase();
      const dateFrom = typeof args.p_date_from === 'string'
        ? args.p_date_from
        : null;
      const dateTo = typeof args.p_date_to === 'string'
        ? args.p_date_to
        : null;
      const limit = Number(args.p_limit ?? 50);
      const cursorUpdatedAt = typeof args.p_cursor_updated_at === 'string'
        ? args.p_cursor_updated_at
        : null;
      const cursorId = typeof args.p_cursor_id === 'string'
        ? args.p_cursor_id
        : null;
      const classified = this.orders
        .filter(order => order.organization_id === profile.org_id)
        .filter(order => profile.role !== 'sales'
          || order.created_by_profile_id === profile.id
          || order.sales_owner_profile_id === profile.id)
        .filter(order => !query
          || [
            order.order_number,
            order.customer_name_snapshot,
            order.project_name_snapshot,
            order.product_name,
          ].some(value => String(value ?? '').toLowerCase().includes(query)))
        .filter(order => !dateFrom
          || String(order.planned_ship_date ?? '') >= dateFrom)
        .filter(order => !dateTo
          || String(order.planned_ship_date ?? '') <= dateTo)
        .map(order => {
          const latest = [...this.history]
            .filter(event =>
              event.entity_id === order.id
              && event.next_status === order.workflow_status
              && event.previous_status !== event.next_status)
            .sort((left, right) =>
              Date.parse(String(right.created_at))
                - Date.parse(String(left.created_at)))[0];
          const originStatus =
            ['NEEDS_INFORMATION', 'BLOCKED'].includes(
              String(order.workflow_status),
            )
            && typeof latest?.previous_status === 'string'
              ? latest.previous_status
              : null;
          const presentation = deriveWosProductionStage({
            workflowStatus: String(order.workflow_status),
            originStatus,
          });
          return {
            ...order,
            id: String(order.id),
            workflow_status: String(order.workflow_status),
            updated_at: String(order.updated_at),
            origin_status: originStatus,
            stage_key: presentation.stage?.key ?? 'UNKNOWN',
            manufacturing_project_name:
              typeof order.manufacturing_project_id === 'string'
                ? 'Synthetic WOS Project'
                : null,
          };
        });
      const counted = {
        ...emptyWosProductionStageCounts(),
      } as {
        -readonly [Key in keyof WosProductionStageCounts]: number;
      };
      for (const order of classified) {
        const active = !['DRAFT', 'CLOSED', 'CANCELLED'].includes(
          String(order.workflow_status),
        );
        if (active) counted.ALL += 1;
        if (order.workflow_status === 'CLOSED') counted.COMPLETED += 1;
        if (order.workflow_status === 'CANCELLED') counted.CANCELLED += 1;
        if (active && typeof order.stage_key === 'string'
          && order.stage_key in counted) {
          counted[order.stage_key as keyof WosProductionStageCounts] += 1;
        } else if (active) {
          counted.UNKNOWN += 1;
        }
      }
      const eligible = classified.filter(order => {
        const active = !['DRAFT', 'CLOSED', 'CANCELLED'].includes(
          String(order.workflow_status),
        );
        if (stage === 'ALL') return active;
        if (stage === 'COMPLETED') return order.workflow_status === 'CLOSED';
        if (stage === 'CANCELLED') return order.workflow_status === 'CANCELLED';
        return active && order.stage_key === stage;
      }).sort((left, right) =>
        String(right.updated_at).localeCompare(String(left.updated_at))
        || String(right.id).localeCompare(String(left.id)));
      const cursorIndex = cursorUpdatedAt && cursorId
        ? eligible.findIndex(order =>
            order.updated_at === cursorUpdatedAt && order.id === cursorId)
        : -1;
      const afterCursor = cursorIndex >= 0
        ? eligible.slice(cursorIndex + 1)
        : eligible;
      const items = afterCursor.slice(0, limit);
      const hasMore = afterCursor.length > limit;
      const last = items[items.length - 1];
      return {
        data: {
          stage,
          items,
          nextCursor: hasMore && last
            ? String(last.updated_at) + '|' + String(last.id)
            : null,
          total: eligible.length,
          counts: counted,
          unknownStageCount: counted.UNKNOWN,
        },
        error: null,
      };
    }
    if (name === 'wos_v1_manufacturing_order_get') {
      const manufacturingOrder = this.orders.find(row =>
        row.id === args.p_order_id
        && typeof row.manufacturing_project_id === 'string'
        && row.organization_id === organizationId);
      return manufacturingOrder
        ? {
            data: {
              status: 'OK',
              order: {
                id: manufacturingOrder.id,
                orderNumber: manufacturingOrder.order_number,
                projectId: manufacturingOrder.manufacturing_project_id,
                projectName: 'Synthetic WOS Project',
                productName: manufacturingOrder.product_name,
              },
            },
            error: null,
          }
        : {
            data: null,
            error: { code: '42501', message: 'ORDER_NOT_FOUND' },
          };
    }
    const order = this.orders.find(row =>
      row.id === (args.p_order_id ?? args.p_orderId));
    if (!order) return { data: null, error: { code: '42501' } };
    if (name === 'wos_register_uploaded_reference_image') {
      const imageId = String(args.p_image_id);
      if (!this.proofs.has(imageId)) {
        return { data: null, error: { code: '42501' } };
      }
      const prior = this.images.find(row => row.id === imageId);
      if (prior) return { data: { status: 'REPLAYED', imageId, bucket: 'wos-private' }, error: null };
      this.images.push({
        id: imageId,
        organization_id: organizationId,
        entity_type: 'PRODUCTION_ORDER',
        entity_id: order.id,
        category: args.p_category,
        file_name: 'source.png',
        mime_type: 'image/png',
        version_label: order.version_label,
        image_status: 'READY',
        superseded_at: null,
        uploaded_at: '2026-11-23T00:00:02.000Z',
      });
      return { data: { status: 'CREATED', imageId, bucket: 'wos-private' }, error: null };
    }
    if (name === 'wos_confirm_office_completeness') {
      if (this.images.length < 4 || order.version !== args.p_expected_revision) {
        return { data: null, error: { code: 'PT409' } };
      }
      const readinessId = '82345678-1234-4234-8234-123456789012';
      return { data: readinessId, error: null };
    }
    if (name === 'wos_submit_production_order') {
      const key = String(args.p_idempotency_key);
      const prior = this.submissions.get(key);
      if (prior) return { data: { ...prior, status: 'REPLAYED' }, error: null };
      if (order.version !== args.p_expected_revision
        || order.workflow_status !== 'DRAFT' || this.images.length !== 4) {
        return { data: null, error: { code: 'PT409' } };
      }
      order.version = 2;
      order.workflow_status = 'SUBMITTED';
      order.submitted_at = '2026-11-23T00:00:03.000Z';
      const result = {
        status: 'CREATED',
        orderId: order.id,
        receiptId,
        inboxTaskId: inboxId,
        sourceRevision: 1,
        canStart: false,
      };
      this.submissions.set(key, result);
      if (this.loseSubmitResponse) {
        this.loseSubmitResponse = false;
        return { data: null, error: { code: 'XX000' } };
      }
      return { data: result, error: null };
    }
    if (name === 'wos_operator_order_action') {
      this.operatorActionArgs.push({ ...args });
      const key = String(args.p_request_id);
      const prior = this.actions.get(key);
      if (prior) return { data: { ...prior, status: 'REPLAYED' }, error: null };
      if (this.operatorError) {
        return { data: null, error: this.operatorError };
      }
      if (order.version !== args.p_expected_version) {
        return { data: null, error: { code: 'PT409' } };
      }
      const previousStatus = String(order.workflow_status);
      const action = String(args.p_action);
      if (action === 'ACCEPT' && order.workflow_status === 'SUBMITTED') {
        order.version = Number(order.version) + 1;
        order.workflow_status = 'WORKSHOP_REVIEW';
      } else if (action === 'REVIEW_DOCUMENTS'
        && order.workflow_status === 'WORKSHOP_REVIEW') {
        if (this.images.length !== 4
          || this.blockers.some(row =>
            row.entity_id === order.id
            && row.blocker_code === 'P2_DOCUMENTS_INCOMPLETE'
            && row.status === 'OPEN')) {
          return { data: null, error: { code: 'PT409' } };
        }
        order.version = Number(order.version) + 1;
        order.workflow_status = 'WAITING_MATERIAL';
      } else if (action === 'RETURN_FOR_INFORMATION'
        && order.workflow_status === 'WORKSHOP_REVIEW') {
        order.version = Number(order.version) + 1;
        order.workflow_status = 'NEEDS_INFORMATION';
        this.blockers.push({
          id: blockerId,
          organization_id: organizationId,
          entity_type: 'PRODUCTION_ORDER',
          entity_id: order.id,
          blocker_code: 'P2_DOCUMENTS_INCOMPLETE',
          blocker_category: 'DOCUMENT',
          description: args.p_reason,
          status: 'OPEN',
          opened_at: '2026-11-23T00:00:04.000Z',
          resolved_at: null,
          resolution_note: null,
        });
      } else {
        return { data: null, error: { code: 'PT409' } };
      }
      this.history.push({
        organization_id: organizationId,
        entity_type: 'PRODUCTION_ORDER',
        entity_id: order.id,
        previous_status: previousStatus,
        next_status: order.workflow_status,
        reason_code: action,
        created_at: '2026-11-23T00:00:04.000Z',
      });
      const result = {
        status: 'APPLIED',
        orderId: order.id,
        requestId: key,
        expectedVersion: args.p_expected_version,
        version: order.version,
        versionLabel: order.version_label,
        workflowStatus: order.workflow_status,
        canStart: false,
      };
      this.actions.set(key, result);
      if (this.loseOperatorResponse) {
        this.loseOperatorResponse = false;
        return { data: null, error: { code: 'XX000' } };
      }
      return { data: result, error: null };
    }
    if (name === 'wos_office_save_correction') {
      const key = String(args.p_request_id);
      const prior = this.revisions.get(key);
      if (prior) return { data: { ...prior, status: 'REPLAYED' }, error: null };
      if (order.version !== args.p_expected_version
        || order.workflow_status !== 'NEEDS_INFORMATION') {
        return { data: null, error: { code: 'PT409' } };
      }
      const patch = args.p_patch as Row;
      if (typeof patch.productName === 'string') order.product_name = patch.productName;
      order.version = Number(order.version) + 1;
      order.version_label = 'V2';
      this.history.push({
        organization_id: organizationId,
        entity_type: 'PRODUCTION_ORDER',
        entity_id: order.id,
        previous_status: 'NEEDS_INFORMATION',
        next_status: 'NEEDS_INFORMATION',
        reason_code: 'P2_OFFICE_SAVE_CORRECTION',
        created_at: '2026-11-23T00:00:05.000Z',
      });
      const result = {
        status: 'SAVED',
        orderId: order.id,
        requestId: key,
        version: order.version,
        versionLabel: order.version_label,
        workflowStatus: 'NEEDS_INFORMATION',
        canStart: false,
      };
      this.revisions.set(key, result);
      return { data: result, error: null };
    }
    if (name === 'wos_office_resubmit_order') {
      const key = String(args.p_request_id);
      const prior = this.revisions.get(key);
      if (prior) return { data: { ...prior, status: 'REPLAYED' }, error: null };
      if (order.version !== args.p_expected_version
        || order.workflow_status !== 'NEEDS_INFORMATION') {
        return { data: null, error: { code: 'PT409' } };
      }
      order.version = Number(order.version) + 1;
      order.version_label = 'V2';
      order.workflow_status = 'WORKSHOP_REVIEW';
      const result = {
        status: 'RESUBMITTED',
        orderId: order.id,
        requestId: key,
        version: order.version,
        versionLabel: order.version_label,
        workflowStatus: 'WORKSHOP_REVIEW',
        canStart: false,
      };
      this.revisions.set(key, result);
      this.history.push({
        organization_id: organizationId,
        entity_type: 'PRODUCTION_ORDER',
        entity_id: order.id,
        previous_status: 'NEEDS_INFORMATION',
        next_status: 'WORKSHOP_REVIEW',
        reason_code: 'P2_OFFICE_RESUBMIT_CORRECTION',
        created_at: '2026-11-23T00:00:06.000Z',
        metadata: {
          newVersion: order.version,
          newVersionLabel: order.version_label,
        },
      });
      return { data: result, error: null };
    }
    if (name === 'wos_operator_review_correction') {
      this.reviewCorrectionArgs.push({ ...args });
      const key = String(args.p_request_id);
      const prior = this.reviews.get(key);
      if (prior) return { data: { ...prior, status: 'REPLAYED' }, error: null };
      if (order.version !== args.p_expected_version
        || order.workflow_status !== 'WORKSHOP_REVIEW') {
        return { data: null, error: { code: 'PT409' } };
      }
      this.blockers.forEach(row => {
        if (row.status === 'OPEN') row.status = 'RESOLVED';
      });
      order.version = Number(order.version) + 1;
      order.workflow_status = 'WAITING_MATERIAL';
      const result = {
        status: 'REVIEWED',
        orderId: order.id,
        requestId: key,
        expectedVersion: args.p_expected_version,
        version: order.version,
        versionLabel: order.version_label,
        workflowStatus: 'WAITING_MATERIAL',
        resolvedBlockers: 1,
        canStart: false,
      };
      this.reviews.set(key, result);
      return { data: result, error: null };
    }
    return { data: null, error: { code: '42883' } };
  }
}

async function readRequest(request: IncomingMessage): Promise<Buffer> {
  const chunks: Buffer[] = [];
  for await (const chunk of request) chunks.push(Buffer.from(chunk));
  return Buffer.concat(chunks);
}

const fake = new FakeClient();
const deps: WosV1HandlerDependencies = {
  runtime: {
    project: 'production',
    readsEnabled: true,
    writesEnabled: true,
  },
  client: fake,
  resolveIdentity: async () => fake.identityUserId
    ? { id: fake.identityUserId }
    : null,
};

const server = createServer(async (incoming, outgoing) => {
  const body = await readRequest(incoming);
  const request = new Request(
    `http://${incoming.headers.host}${incoming.url ?? '/'}`,
    {
      method: incoming.method,
      headers: incoming.headers as HeadersInit,
      body: incoming.method === 'GET' ? undefined : new Uint8Array(body),
    },
  );
  const response = await handleWosV1Request(request, deps);
  outgoing.statusCode = response.status;
  response.headers.forEach((value, key) => outgoing.setHeader(key, value));
  outgoing.end(Buffer.from(await response.arrayBuffer()));
});
await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
const port = (server.address() as AddressInfo).port;
const origin = `http://127.0.0.1:${port}`;

async function call(input: {
  readonly userId: string | null;
  readonly path: string;
  readonly method?: 'GET' | 'POST';
  readonly body?: unknown;
}): Promise<{ status: number; json: Record<string, unknown> }> {
  fake.identityUserId = input.userId;
  const response = await fetch(origin + input.path, {
    method: input.method ?? 'GET',
    headers: input.method === 'POST'
      ? {
          Origin: origin,
          'Content-Type': 'application/json',
          'x-wos-v1-action': '1',
        }
      : { Accept: 'application/json' },
    body: input.body === undefined ? undefined : JSON.stringify(input.body),
  });
  return {
    status: response.status,
    json: await response.json() as Record<string, unknown>,
  };
}

try {
  const disabledRead = await handleWosV1Request(
    new Request(origin + '/api/workshop-orders/v1?view=inbox'),
    {
      ...deps,
      runtime: { ...deps.runtime, readsEnabled: false, writesEnabled: false },
    },
  );
  assert.equal(disabledRead.status, 503);
  assert.equal((await disabledRead.json() as Row).code, 'WOS_V1_APP_DISABLED');

  const disabledWrite = await handleWosV1Request(
    new Request(origin + '/api/workshop-orders/v1', {
      method: 'POST',
      headers: {
        Origin: origin,
        'Content-Type': 'application/json',
        'x-wos-v1-action': '1',
      },
      body: JSON.stringify({
        operation: 'OPERATOR_ACTION',
        orderId,
        expectedVersion: 2,
        requestId: 'f2345678-1234-4234-8234-123456789012',
        action: 'ACCEPT',
        reason: 'Synthetic write must fail while server Gate is disabled.',
      }),
    }),
    {
      ...deps,
      runtime: { ...deps.runtime, writesEnabled: false },
    },
  );
  assert.equal(disabledWrite.status, 503);
  assert.equal((await disabledWrite.json() as Row).code, 'WOS_V1_WRITES_DISABLED');

  const oversized = await handleWosV1Request(
    new Request(origin + '/api/workshop-orders/v1', {
      method: 'POST',
      headers: {
        Origin: origin,
        'Content-Type': 'application/json',
        'x-wos-v1-action': '1',
      },
      body: new ReadableStream<Uint8Array>({
        start(controller) {
          controller.enqueue(new TextEncoder().encode('x'.repeat(20000)));
          controller.close();
        },
      }),
      duplex: 'half',
    } as RequestInit & { duplex: 'half' }),
    deps,
  );
  assert.equal(oversized.status, 400);

  const anonymous = await call({
    userId: null,
    path: '/api/workshop-orders/v1?view=inbox',
  });
  assert.equal(anonymous.status, 401);

  const viewer = await call({
    userId: viewerUserId,
    path: '/api/workshop-orders/v1?view=inbox',
  });
  assert.equal(viewer.status, 403);

  const foreign = await call({
    userId: officeUserId,
    path: `/api/workshop-orders/v1?view=office&orderId=${orderId}`,
  });
  assert.equal(foreign.status, 403);

  const cpcDenied = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'CREATE_ORDER',
      requestId: '51345678-1234-4234-8234-123456789012',
      payload: {
        orderNumber: 'WOS-E2E-CPC-DENIED',
        customerId: cpcCustomerId,
        customerNameSnapshot: 'Synthetic Customer',
        projectId: '83000000-0000-4000-8000-000000000001',
        projectNameSnapshot: 'Synthetic Project',
        productName: 'Synthetic Cup',
        priority: 'MEDIUM',
        requestedQuantity: 100,
        incomingMaterialQuantity: 102,
        incomingMaterialArrivalDate: '2026-12-01',
        incomingMaterialArrivalStatus: 'EXPECTED',
        filmQuantity: 3.5,
        filmQuantityUnit: 'METER',
        filmArrivalDate: '2026-12-02',
        filmArrivalStatus: 'EXPECTED',
        fixtureArrivalStatus: 'ARRIVED',
        rollerRequired: false,
        currentBatchQuantity: 100,
        plannedShipDate: '2026-12-06',
        splitDelivery: false,
        productMaterial: 'PP',
      },
    },
  });
  assert.equal(cpcDenied.status, 403);
  assert.equal(cpcDenied.json.code, 'PRODUCTION_PROJECT_LINK_DENIED');

  const createRequestId = '52345678-1234-4234-8234-123456789012';
  const create = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'CREATE_ORDER',
      requestId: createRequestId,
      payload: {
        orderNumber: 'WOS-E2E-001',
        customerId: cpcCustomerId,
        customerNameSnapshot: 'Synthetic Customer',
        projectId: cpcProjectId,
        projectNameSnapshot: 'Synthetic Project',
        productName: 'Synthetic Cup',
        priority: 'MEDIUM',
        requestedQuantity: 100,
        incomingMaterialQuantity: 102,
        incomingMaterialArrivalDate: '2026-12-01',
        incomingMaterialArrivalStatus: 'EXPECTED',
        filmQuantity: 3.5,
        filmQuantityUnit: 'METER',
        filmArrivalDate: '2026-12-02',
        filmArrivalStatus: 'EXPECTED',
        fixtureArrivalStatus: 'ARRIVED',
        rollerRequired: false,
        currentBatchQuantity: 100,
        plannedShipDate: '2026-12-06',
        splitDelivery: false,
        productMaterial: 'PP',
      },
    },
  });
  assert.equal(create.status, 200);
  assert.equal(create.json.code, 'CREATE_ORDER_VERIFIED');
  const created = ((create.json.data as Row).result as Row);
  const createdOrderId = String(created.orderId);

  const createReplay = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'CREATE_ORDER',
      requestId: createRequestId,
      payload: {
        orderNumber: 'WOS-E2E-001',
        customerId: cpcCustomerId,
        customerNameSnapshot: 'Synthetic Customer',
        projectId: cpcProjectId,
        projectNameSnapshot: 'Synthetic Project',
        productName: 'Synthetic Cup',
        priority: 'MEDIUM',
        requestedQuantity: 100,
        incomingMaterialQuantity: 102,
        incomingMaterialArrivalDate: '2026-12-01',
        incomingMaterialArrivalStatus: 'EXPECTED',
        filmQuantity: 3.5,
        filmQuantityUnit: 'METER',
        filmArrivalDate: '2026-12-02',
        filmArrivalStatus: 'EXPECTED',
        fixtureArrivalStatus: 'ARRIVED',
        rollerRequired: false,
        currentBatchQuantity: 100,
        plannedShipDate: '2026-12-06',
        splitDelivery: false,
        productMaterial: 'PP',
      },
    },
  });
  assert.equal(createReplay.status, 200);

  const officeDraftList = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1?view=office',
  });
  assert.equal(officeDraftList.status, 200);
  const officeItems = ((officeDraftList.json.data as Row).items as Row[]);
  assert(officeItems.some(row =>
    row.id === createdOrderId
    && row.workflow_status === 'DRAFT'
    && row.version === 1));
  const exactDraft = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1?view=office&orderNumber=WOS-20261129-ABCDEF123456',
  });
  assert.equal(exactDraft.status, 200);
  assert.equal(((exactDraft.json.data as Row).items as Row[]).length, 1);

  const categories = [
    'PRODUCT',
    'FILM_PATTERN',
    'CUSTOMER_APPROVED_SAMPLE',
    'SIGNED_SAMPLE',
  ] as const;
  for (const [index, category] of categories.entries()) {
    const imageId = `7${index + 1}345678-1234-4234-8234-123456789012`;
    const storagePath = canonicalWosV1ImagePath({
      organizationId,
      orderId: createdOrderId,
      versionLabel: 'V1',
      imageId,
      category,
      fileName: 'source.png',
    });
    const blocked = await call({
      userId: officeUserId,
      path: '/api/workshop-orders/v1',
      method: 'POST',
      body: {
        operation: 'REGISTER_IMAGE',
        orderId: createdOrderId,
        imageId,
        category,
        storagePath,
      },
    });
    assert.equal(blocked.status, 403, 'direct registration must require trusted Proof');
    fake.proofs.add(imageId);
    const registered = await call({
      userId: officeUserId,
      path: '/api/workshop-orders/v1',
      method: 'POST',
      body: {
        operation: 'REGISTER_IMAGE',
        orderId: createdOrderId,
        imageId,
        category,
        storagePath,
      },
    });
    assert.equal(registered.status, 200);
  }

  const confirm = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'CONFIRM_OFFICE',
      orderId: createdOrderId,
      expectedVersion: 1,
      expectedLabel: 'V1',
      note: 'Synthetic office confirms four current production images.',
    },
  });
  assert.equal(confirm.status, 200);

  fake.loseSubmitResponse = true;
  const submitRequestId = '82345678-1234-4234-8234-123456789012';
  const lost = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'SUBMIT_ORDER',
      orderId: createdOrderId,
      expectedVersion: 1,
      expectedLabel: 'V1',
      requestId: submitRequestId,
    },
  });
  assert.equal(lost.status, 503, 'lost response must not be reported as HTTP success');
  const submitReplay = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'SUBMIT_ORDER',
      orderId: createdOrderId,
      expectedVersion: 1,
      expectedLabel: 'V1',
      requestId: submitRequestId,
    },
  });
  assert.equal(submitReplay.status, 200);
  assert.equal(submitReplay.json.code, 'SUBMIT_ORDER_VERIFIED');

  const adminAcceptOrderId = '72345678-1234-4234-8234-123456789012';
  fake.orders.push({
    ...fake.orders.find(row => row.id === createdOrderId)!,
    id: adminAcceptOrderId,
    order_number: 'WOS-SYNTHETIC-ADMIN-ACCEPT',
    workflow_status: 'SUBMITTED',
    version: 2,
  });
  const adminAccept = await call({
    userId: projectOwnerUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'OPERATOR_ACTION',
      orderId: adminAcceptOrderId,
      expectedVersion: 2,
      requestId: '71345678-1234-4234-8234-123456789012',
      action: 'ACCEPT',
      reason: 'Synthetic administrator accepts the current submitted order.',
    },
  });
  assert.equal(adminAccept.status, 200);
  assert.equal(
    ((adminAccept.json.data as Row).result as Row).workflowStatus,
    'WORKSHOP_REVIEW',
  );

  fake.operatorError = {
    code: 'PT409',
    message: 'SOURCE_RECEIPT_MISMATCH',
  };
  const receiptMismatch = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'OPERATOR_ACTION',
      orderId: createdOrderId,
      expectedVersion: 2,
      requestId: '82345678-1234-4234-8234-123456789099',
      action: 'ACCEPT',
      reason: 'Synthetic source receipt mismatch must be reported precisely.',
    },
  });
  assert.equal(receiptMismatch.status, 409);
  assert.equal(receiptMismatch.json.code, 'SOURCE_RECEIPT_MISMATCH');
  fake.operatorError = {
    code: 'PT409',
    message: 'CURRENT_VERSION_BASELINE_REQUIRED',
  };
  const baselineRequired = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'OPERATOR_ACTION',
      orderId: createdOrderId,
      expectedVersion: 2,
      requestId: '82345678-1234-4234-8234-123456789098',
      action: 'ACCEPT',
      reason: 'Synthetic current-version Baseline requirement must be precise.',
    },
  });
  assert.equal(baselineRequired.status, 409);
  assert.equal(baselineRequired.json.code, 'CURRENT_VERSION_BASELINE_REQUIRED');
  fake.operatorError = null;

  const acceptRequestId = '92345678-1234-4234-8234-123456789012';
  fake.loseOperatorResponse = true;
  const lostAccept = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'OPERATOR_ACTION',
      orderId: createdOrderId,
      expectedVersion: 2,
      requestId: acceptRequestId,
      action: 'ACCEPT',
    },
  });
  assert.equal(lostAccept.status, 503);
  const acceptedReplay = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'OPERATOR_ACTION',
      orderId: createdOrderId,
      expectedVersion: 2,
      requestId: acceptRequestId,
      action: 'ACCEPT',
    },
  });
  assert.equal(acceptedReplay.status, 200);
  assert.equal(acceptedReplay.json.code, 'OPERATOR_ACTION_VERIFIED');
  assert.equal(
    ((acceptedReplay.json.data as Row).result as Row).status,
    'REPLAYED',
  );
  assert(
    fake.operatorActionArgs.some(args =>
      args.p_request_id === acceptRequestId
      && args.p_action === 'ACCEPT'
      && args.p_reason === null),
    'optional ACCEPT note must reach the RPC as null',
  );
  const staleAccept = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'OPERATOR_ACTION',
      orderId: createdOrderId,
      expectedVersion: 2,
      requestId: 'a2345678-1234-4234-8234-123456789012',
      action: 'ACCEPT',
      reason: 'Synthetic stale concurrent operator request must fail.',
    },
  });
  assert.equal(staleAccept.status, 409);

  const reviewedDocuments = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'OPERATOR_ACTION',
      orderId: createdOrderId,
      expectedVersion: 3,
      requestId: 'b2345678-1234-4234-8234-123456789012',
      action: 'REVIEW_DOCUMENTS',
    },
  });
  assert.equal(reviewedDocuments.status, 200);
  assert.equal(
    ((reviewedDocuments.json.data as Row).result as Row).workflowStatus,
    'WAITING_MATERIAL',
  );
  const reviewedDocumentsReplay = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'OPERATOR_ACTION',
      orderId: createdOrderId,
      expectedVersion: 3,
      requestId: 'b2345678-1234-4234-8234-123456789012',
      action: 'REVIEW_DOCUMENTS',
    },
  });
  assert.equal(reviewedDocumentsReplay.status, 200);
  assert.equal(
    (reviewedDocumentsReplay.json.data as Row).result &&
      ((reviewedDocumentsReplay.json.data as Row).result as Row).status,
    'REPLAYED',
  );
  assert(
    fake.operatorActionArgs.some(args =>
      args.p_request_id === 'b2345678-1234-4234-8234-123456789012'
      && args.p_action === 'REVIEW_DOCUMENTS'
      && args.p_reason === null),
    'optional REVIEW_DOCUMENTS note must reach the RPC as null',
  );
  assert.equal(
    fake.orders.find(row => row.id === createdOrderId)?.workflow_status,
    'WAITING_MATERIAL',
  );

  const revisionOrderId = 'd2345678-1234-4234-8234-123456789012';
  fake.orders.push({
    ...fake.orders.find(row => row.id === createdOrderId)!,
    id: revisionOrderId,
    order_number: 'WOS-SYNTHETIC-RETURN-REVISION',
    workflow_status: 'WORKSHOP_REVIEW',
    version: 3,
  });

  for (const [suffix, reason] of [
    ['0', ''],
    ['1', '       '],
    ['2', '资料不足'],
    ['3', '😀'.repeat(501)],
  ] as const) {
    const invalidReturn = await call({
      userId: operatorUserId,
      path: '/api/workshop-orders/v1',
      method: 'POST',
      body: {
        operation: 'OPERATOR_ACTION',
        orderId: revisionOrderId,
        expectedVersion: 3,
        requestId: `c2345678-1234-4234-8234-12345678901${suffix}`,
        action: 'RETURN_FOR_INFORMATION',
        reason,
      },
    });
    assert.equal(invalidReturn.status, 400);
    assert.equal(invalidReturn.json.code, 'INVALID_INPUT');
  }

  const returned = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'OPERATOR_ACTION',
      orderId: revisionOrderId,
      expectedVersion: 3,
      requestId: 'c2345678-1234-4234-8234-123456789012',
      action: 'RETURN_FOR_INFORMATION',
      reason: 'Synthetic acceptance standard and print position are incomplete.',
    },
  });
  assert.equal(returned.status, 200);

  const saved = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'SAVE_CORRECTION',
      orderId: revisionOrderId,
      expectedVersion: 4,
      requestId: 'd2345678-1234-4234-8234-123456789012',
      reason: 'Synthetic office corrects product name and acceptance details.',
      patch: { productName: 'Corrected Synthetic Cup' },
    },
  });
  assert.equal(saved.status, 200);

  const savedWithoutResubmit = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1?view=inbox&stage=DOCUMENT_REVIEW'
      + '&query=WOS-SYNTHETIC-RETURN-REVISION',
  });
  assert.equal(savedWithoutResubmit.status, 200);
  const savedStageData = savedWithoutResubmit.json.data as Row;
  assert.equal(savedStageData.total, 1);
  const savedStageItem = (savedStageData.items as Row[])[0];
  assert.equal(savedStageItem.workflow_status, 'NEEDS_INFORMATION');
  assert.equal(savedStageItem.status_origin, 'WORKSHOP_REVIEW');
  assert.equal(savedStageItem.stage_key, 'DOCUMENT_REVIEW');

  const resubmitted = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'RESUBMIT_ORDER',
      orderId: revisionOrderId,
      expectedVersion: 5,
      requestId: 'e2345678-1234-4234-8234-123456789012',
      reason: 'Synthetic office resubmits the saved current revision.',
    },
  });
  assert.equal(resubmitted.status, 200);

  const reviewed = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1',
    method: 'POST',
    body: {
      operation: 'REVIEW_CORRECTION',
      orderId: revisionOrderId,
      expectedVersion: 6,
      requestId: 'f2345678-1234-4234-8234-123456789012',
    },
  });
  assert.equal(reviewed.status, 200);
  assert.equal(
    ((reviewed.json.data as Row).result as Row).workflowStatus,
    'WAITING_MATERIAL',
  );
  assert(
    fake.reviewCorrectionArgs.some(args =>
      args.p_request_id === 'f2345678-1234-4234-8234-123456789012'
      && args.p_note === null),
    'optional REVIEW_CORRECTION note must reach the RPC as null',
  );

  const finalOrder = fake.orders.find(row => row.id === revisionOrderId);
  assert.equal(finalOrder?.version, 7);
  assert.equal(finalOrder?.workflow_status, 'WAITING_MATERIAL');
  assert.equal(fake.submissions.size, 1);
  assert.equal(fake.revisions.size, 2);
  assert.equal(fake.reviews.size, 1);

  const completedOrderId = 'c3456789-1234-4234-8234-123456789012';
  fake.orders.push({
    ...finalOrder!,
    id: completedOrderId,
    order_number: 'WOS-COMPLETED-HISTORY',
    manufacturing_project_id: manufacturingProjectId,
    workflow_status: 'PRODUCTION_COMPLETED',
    version: 8,
  });
  fake.productionBatches.push({
    id: 'd3456789-1234-4234-8234-123456789012',
    organization_id: organizationId,
    order_id: completedOrderId,
    version_label: finalOrder!.version_label,
    batch_number: 1,
    batch_quantity: 100,
    planned_ship_date: '2026-12-06',
    created_at: '2026-11-23T00:00:06.000Z',
  });
  const historicalDetail = await call({
    userId: officeUserId,
    path: `/api/workshop-orders/v1?view=detail&orderId=${completedOrderId}`,
  });
  assert.equal(
    historicalDetail.status,
    200,
    'Sales must be able to open an exact historical order detail',
  );
  assert.equal(
    ((((historicalDetail.json.data as Row).detail as Row)
      .deliveryBatches as Row[]).length),
    1,
    'Structured delivery batches must retain their order_id scope contract: '
      + JSON.stringify(historicalDetail.json),
  );
  assert.equal(
    (((historicalDetail.json.data as Row).detail as Row).order as Row)
      .manufacturing_project_name,
    'Synthetic WOS Project',
    'Inbox project names must be resolved through the bounded manufacturing RPC',
  );

  const operatorProjectDetail = await call({
    userId: operatorUserId,
    path: `/api/workshop-orders/v1?view=detail&orderId=${completedOrderId}`,
  });
  assert.equal(
    operatorProjectDetail.status,
    200,
    'Operator must be able to open a project-library detail without an inbox source flag',
  );

  const sharedSalesDetail = await call({
    userId: sharedSalesUserId,
    path: `/api/workshop-orders/v1?view=detail&orderId=${completedOrderId}`,
  });
  assert.equal(
    sharedSalesDetail.status,
    200,
    'Authorized Sales must be able to read a manufacturing order shared by CPC access',
  );
  assert.equal(
    (((sharedSalesDetail.json.data as Row).detail as Row).viewerCanReadAssignment),
    false,
    'Shared Sales detail must not pretend the owner-only assignment RPC is readable',
  );

  const detailWithoutId = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1?view=detail',
  });
  assert.equal(detailWithoutId.status, 400);

  const foreignDetail = await call({
    userId: officeUserId,
    path: `/api/workshop-orders/v1?view=detail&orderId=${orderId}`,
  });
  assert.equal(foreignDetail.status, 403);

  const viewerDetail = await call({
    userId: viewerUserId,
    path: `/api/workshop-orders/v1?view=detail&orderId=${completedOrderId}`,
  });
  assert.equal(viewerDetail.status, 403);

  for (let index = 0; index < 55; index++) {
    fake.orders.push({
      ...finalOrder!,
      id: `a${String(index).padStart(7, '0')}-1234-4234-8234-123456789012`,
      order_number: `WOS-PAGE-${index}`,
      workflow_status: 'DRAFT',
      version: 1,
      version_label: 'V1',
      updated_at: `2026-11-23T01:${String(index).padStart(2, '0')}:00.000Z`,
    });
  }
  const firstPage = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1?view=office',
  });
  assert.equal(firstPage.status, 200);
  assert.equal(((firstPage.json.data as Row).items as Row[]).length, 50);
  assert.equal(typeof (firstPage.json.data as Row).nextCursor, 'string');
  const secondPage = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1?view=office&cursor='
      + encodeURIComponent(String((firstPage.json.data as Row).nextCursor)),
  });
  assert.equal(secondPage.status, 200);
  assert(((secondPage.json.data as Row).items as Row[]).length > 0);
  assert.equal((secondPage.json.data as Row).nextCursor, null);

  fake.orders.splice(0, fake.orders.length);
  for (let index = 0; index < 55; index++) {
    fake.orders.push({
      ...finalOrder!,
      id: `b${String(index).padStart(7, '0')}-1234-4234-8234-123456789012`,
      order_number: `WOS-SALES-OTHER-${index}`,
      created_by_profile_id: '99999999-9999-4999-8999-999999999999',
      sales_owner_profile_id: '99999999-9999-4999-8999-999999999999',
      workflow_status: 'DRAFT',
      updated_at: `2026-11-23T02:${String(index).padStart(2, '0')}:00.000Z`,
    });
  }
  fake.orders.push({
    ...finalOrder!,
    id: 'c0000000-1234-4234-8234-123456789012',
    order_number: 'WOS-SALES-OWNED',
    created_by_profile_id: officeProfileId,
    sales_owner_profile_id: officeProfileId,
    workflow_status: 'DRAFT',
    updated_at: '2026-11-23T01:00:00.000Z',
  });
  const salesList = await call({
    userId: officeUserId,
    path: '/api/workshop-orders/v1?view=office',
  });
  assert.equal(salesList.status, 200);
  const salesItems = (salesList.json.data as Row).items as Row[];
  assert.equal(salesItems.length, 1);
  assert.equal(salesItems[0].order_number, 'WOS-SALES-OWNED');
  assert.equal((salesList.json.data as Row).nextCursor, null);

  fake.orders.splice(0, fake.orders.length);
  fake.history.splice(0, fake.history.length);
  const activeStatuses = [
    'SUBMITTED',
    'WORKSHOP_REVIEW',
    'WAITING_MATERIAL',
    'READINESS_CHECK',
    'READY_TO_SCHEDULE',
    'SCHEDULED',
    'READY_TO_START',
    'IN_PRODUCTION',
    'PAUSED',
    'PRODUCTION_COMPLETED',
    'READY_FOR_SHIPMENT',
    'NEEDS_INFORMATION',
    'BLOCKED',
  ] as const;
  for (let index = 0; index < 70; index++) {
    const workflowStatus = activeStatuses[index % activeStatuses.length];
    const id = `d${String(index).padStart(7, '0')}-1234-4234-8234-123456789012`;
    fake.orders.push({
      ...finalOrder!,
      id,
      order_number: `WOS-STAGE-${String(index).padStart(3, '0')}`,
      workflow_status: workflowStatus,
      version: 10 + index,
      updated_at: `2026-12-01T00:${String(index % 60).padStart(2, '0')}:00.000Z`,
      created_by_profile_id: officeProfileId,
      sales_owner_profile_id: officeProfileId,
    });
    if (workflowStatus === 'NEEDS_INFORMATION') {
      fake.history.push({
        organization_id: organizationId,
        entity_type: 'PRODUCTION_ORDER',
        entity_id: id,
        previous_status: 'WORKSHOP_REVIEW',
        next_status: 'NEEDS_INFORMATION',
        reason_code: 'DOCUMENTS_INCOMPLETE',
        created_at: '2026-12-01T01:00:00.000Z',
      });
    }
    if (workflowStatus === 'BLOCKED') {
      fake.history.push({
        organization_id: organizationId,
        entity_type: 'PRODUCTION_ORDER',
        entity_id: id,
        previous_status: 'WAITING_MATERIAL',
        next_status: 'BLOCKED',
        reason_code: 'MATERIAL_BLOCKED',
        created_at: '2026-12-01T01:00:00.000Z',
      });
    }
  }
  fake.orders.push({
    ...finalOrder!,
    id: 'e0000000-1234-4234-8234-123456789012',
    order_number: 'WOS-STAGE-CLOSED',
    workflow_status: 'CLOSED',
  });
  fake.orders.push({
    ...finalOrder!,
    id: 'f0000000-1234-4234-8234-123456789012',
    order_number: 'WOS-STAGE-CANCELLED',
    workflow_status: 'CANCELLED',
  });

  const originLookupsBeforeWorkspace = fake.originLookupArgs.length;
  const allStagesFirst = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1?view=inbox&stage=ALL',
  });
  assert.equal(allStagesFirst.status, 200);
  const allData = allStagesFirst.json.data as Row;
  const allCounts = allData.counts as Row;
  assert.equal(allData.total, 70);
  assert.equal(allCounts.ALL, 70);
  assert.equal(allCounts.COMPLETED, 1);
  assert.equal(allCounts.CANCELLED, 1);
  assert.equal((allData.items as Row[]).length, 50);
  assert.equal(typeof allData.nextCursor, 'string');

  const allStagesSecond = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1?view=inbox&stage=ALL&cursor='
      + encodeURIComponent(String(allData.nextCursor)),
  });
  assert.equal(allStagesSecond.status, 200);
  const secondItems = (allStagesSecond.json.data as Row).items as Row[];
  assert.equal(secondItems.length, 20);
  const firstIds = new Set((allData.items as Row[]).map(row => row.id));
  assert(secondItems.every(row => !firstIds.has(row.id)));
  assert.equal(
    fake.originLookupArgs.length,
    originLookupsBeforeWorkspace,
    'workspace list must reuse origin_status from the count snapshot',
  );

  const materialStage = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1?view=inbox&stage=MATERIAL_PREPARATION',
  });
  assert.equal(materialStage.status, 200);
  assert.equal(
    (materialStage.json.data as Row).total,
    Number(
      ((materialStage.json.data as Row).counts as Row).MATERIAL_PREPARATION,
    ),
  );
  for (const item of (materialStage.json.data as Row).items as Row[]) {
    assert(['WAITING_MATERIAL', 'READINESS_CHECK', 'BLOCKED'].includes(
      String(item.workflow_status),
    ));
    if (item.workflow_status === 'BLOCKED') {
      assert.equal(item.status_origin, 'WAITING_MATERIAL');
    }
  }

  const productionStage = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1?view=inbox&stage=PRODUCTION',
  });
  assert.equal(productionStage.status, 200);
  for (const item of (productionStage.json.data as Row).items as Row[]) {
    assert(['IN_PRODUCTION', 'PAUSED'].includes(String(item.workflow_status)));
  }

  const completedStage = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1?view=inbox&stage=COMPLETED',
  });
  assert.equal(completedStage.status, 200);
  assert.equal((completedStage.json.data as Row).total, 1);
  assert.equal(
    ((completedStage.json.data as Row).items as Row[])[0].workflow_status,
    'CLOSED',
  );

  const searchedStages = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1?view=inbox&stage=ALL&query=WOS-STAGE-004',
  });
  assert.equal(searchedStages.status, 200);
  assert.equal((searchedStages.json.data as Row).total, 1);

  const viewerInbox = await call({
    userId: viewerUserId,
    path: '/api/workshop-orders/v1?view=inbox&stage=ALL',
  });
  assert.equal(viewerInbox.status, 403);

  const operatorOwnerFilter = await call({
    userId: operatorUserId,
    path: '/api/workshop-orders/v1?view=inbox&stage=ALL&ownerQuery=Sales',
  });
  assert.equal(operatorOwnerFilter.status, 403);

  console.log('workshop-order-production-app-http.test.ts: PASS');
  console.log('WOS_V1_HTTP_END_TO_END=PASS');
  console.log('WOS_V1_HTTP_IDEMPOTENCY_AND_LOST_RESPONSE=PASS');
  console.log('WOS_V1_HTTP_VERSION_CAS_AND_ROLE_DENIAL=PASS');
  console.log('WOS_PRODUCTION_STAGE_HTTP_COUNTS_PAGINATION=PASS');
} finally {
  await new Promise<void>((resolve, reject) =>
    server.close(error => error ? reject(error) : resolve()));
}
