export interface WosInboxDeliveryBatch {
  readonly id: string;
  readonly batch_number: number;
  readonly batch_quantity: number;
  readonly planned_ship_date: string;
  readonly version_label: string;
}

export interface WosInboxResourceSummary {
  readonly resource_type: string;
  readonly status: string;
  readonly version_label: string | null;
  readonly quantity_expected: number | null;
  readonly quantity_arrived: number | null;
  readonly expected_at: string | null;
  readonly arrived_at: string | null;
  readonly confirmed_at: string | null;
}

export interface WosInboxOrder {
  readonly id: string;
  readonly organization_id: string;
  readonly order_number: string;
  readonly customer_name_snapshot: string;
  readonly project_name_snapshot: string | null;
  readonly manufacturing_project_id?: string | null;
  readonly manufacturing_project_name?: string | null;
  readonly product_name: string;
  readonly product_material: string;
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
  readonly surface_treatment: string | null;
  readonly pattern_scope: string | null;
  readonly seam_tolerance: string | null;
  readonly position_reference: string | null;
  readonly customer_acceptance_standard: string | null;
  readonly packaging_method: string | null;
  readonly carton_quantity: number | null;
  readonly label_marking_rule: string | null;
  readonly material_notes: string | null;
  readonly film_spec_notes: string | null;
  readonly fixture_notes: string | null;
  readonly manufacturing_spec_revision_id: string | null;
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
  readonly delivery_batches?: readonly WosInboxDeliveryBatch[];
  readonly resource_summary?: readonly WosInboxResourceSummary[];
}

export interface WosInboxImage {
  readonly id: string;
  readonly category: string;
  readonly file_name: string;
  readonly mime_type: string;
  readonly file_size: number;
  readonly storage_bucket: string;
  readonly storage_path: string;
  readonly caption: string | null;
  readonly image_status: string;
  readonly version_label: string;
  readonly superseded_at: string | null;
  readonly uploaded_at: string;
}

export interface WosInboxBaseline {
  readonly id: string;
  readonly version_label: string;
  readonly status: string;
  readonly confirmed_by_office_profile_id?: string | null;
  readonly confirmed_by_workshop_profile_id?: string | null;
  readonly office_confirmed_at?: string | null;
  readonly workshop_confirmed_at?: string | null;
}

export interface WosInboxConfirmation {
  readonly confirmation_type: string;
  readonly decision: string;
  readonly role_snapshot: string;
  readonly note: string | null;
  readonly confirmed_at: string;
}

export interface WosInboxHistory {
  readonly previous_status: string | null;
  readonly next_status: string;
  readonly actor_profile_id: string | null;
  readonly actor_role: string | null;
  readonly reason_code: string;
  readonly note: string | null;
  readonly created_at: string;
  readonly metadata: Record<string, unknown>;
}

export interface WosInboxDetail {
  readonly order: WosInboxOrder;
  readonly blockers: readonly {
    readonly blocker_code: string;
    readonly blocker_category: string;
    readonly description: string;
    readonly status: string;
    readonly opened_at: string;
  }[];
  readonly returnReasons: readonly {
    readonly reason: string;
    readonly code: string;
    readonly openedAt: string;
  }[];
  readonly images: readonly WosInboxImage[];
  readonly deliveryBatches: readonly {
    readonly batch_number: number;
    readonly batch_quantity: number;
    readonly planned_ship_date: string;
    readonly version_label: string;
  }[];
  readonly resources: readonly {
    readonly resource_type: string;
    readonly status: string;
    readonly version_label: string | null;
    readonly quantity_expected: number | null;
    readonly quantity_arrived: number | null;
    readonly expected_at: string | null;
    readonly arrived_at: string | null;
    readonly confirmed_at: string | null;
    readonly note: string | null;
  }[];
  readonly baselines: readonly WosInboxBaseline[];
  readonly history: readonly WosInboxHistory[];
  readonly confirmations?: readonly WosInboxConfirmation[];
  readonly currentPrivateProofState: 'UNVERIFIED';
  readonly reviewReady: false;
  readonly canStart: false;
  readonly viewerCanReadAssignment?: boolean;
}

export function workflowStatusLabel(status: string): string {
  if (status === 'DRAFT') return '草稿';
  if (status === 'SUBMITTED') return '待车间接单';
  if (status === 'WORKSHOP_REVIEW') return '车间复核';
  if (status === 'NEEDS_INFORMATION') return '待办公室补资料';
  if (status === 'WAITING_MATERIAL') return '待物料齐套';
  if (status === 'READINESS_CHECK') return '物料齐套检查';
  if (status === 'READY_TO_SCHEDULE') return '待排产';
  if (status === 'SCHEDULED') return '已排产，等待开工放行';
  if (status === 'READY_TO_START') return '历史已放行未关联排程';
  if (status === 'IN_PRODUCTION') return '生产中';
  if (status === 'PAUSED') return '生产中暂停';
  if (status === 'BLOCKED') return '已阻断';
  if (status === 'PRODUCTION_COMPLETED') return '生产已完成';
  if (status === 'READY_FOR_SHIPMENT') return '待出货';
  if (status === 'CLOSED') return '已关闭';
  if (status === 'CANCELLED') return '已取消';
  return status;
}

export function workflowStatusTone(status: string): string {
  if (status === 'SUBMITTED' || status === 'WORKSHOP_REVIEW') {
    return 'border-blue-200 bg-blue-50 text-blue-900';
  }
  if (status === 'NEEDS_INFORMATION') {
    return 'border-red-200 bg-red-50 text-red-900';
  }
  if (status === 'WAITING_MATERIAL' || status === 'READINESS_CHECK'
    || status === 'PAUSED') {
    return 'border-amber-200 bg-amber-50 text-amber-950';
  }
  if (status === 'READY_TO_START' || status === 'PRODUCTION_COMPLETED'
    || status === 'READY_FOR_SHIPMENT' || status === 'CLOSED') {
    return 'border-emerald-200 bg-emerald-50 text-emerald-900';
  }
  if (status === 'BLOCKED') {
    return 'border-red-200 bg-red-50 text-red-900';
  }
  return 'border-slate-200 bg-slate-50 text-slate-800';
}

export function currentStartRelease(
  detail: Pick<WosInboxDetail, 'order' | 'history'>,
): WosInboxHistory | null {
  return [...detail.history]
    .filter(event =>
      event.reason_code === 'WOS_V1_START_RELEASE'
      && event.next_status === 'READY_TO_START'
      && event.metadata?.newVersion === detail.order.version)
    .sort((left, right) =>
      Date.parse(right.created_at) - Date.parse(left.created_at))[0]
    ?? null;
}

export function productionOrderTitle(
  order: Pick<
    WosInboxOrder,
    'manufacturing_project_name' | 'product_name'
  >,
): string {
  const project = order.manufacturing_project_name?.trim()
    || '未关联加工项目';
  const product = order.product_name?.trim() || '未填写产品名称';
  return `${project} · ${product}`;
}

export function formatDateOnly(value: string | null | undefined): string {
  if (!value) return '未记录';
  return /^\d{4}-\d{2}-\d{2}$/.test(value) ? value : value.slice(0, 10);
}

export function formatDateTime(value: string | null | undefined): string {
  if (!value) return '未填写';
  const date = new Date(value);
  return Number.isFinite(date.getTime())
    ? date.toLocaleString('zh-CN')
    : value;
}

export function filmUnitLabel(unit: string | null): string {
  if (unit === 'METER') return '米';
  if (unit === 'SQUARE_METER') return '平方米';
  if (unit === 'SHEET') return '张';
  if (unit === 'ROLL') return '卷';
  return unit || '';
}

function sortedCurrentBatches(
  order: WosInboxOrder,
): readonly WosInboxDeliveryBatch[] {
  return [...(order.delivery_batches ?? [])]
    .filter(batch => batch.version_label === order.version_label)
    .sort((a, b) => a.batch_number - b.batch_number);
}

export function productionQuantitySummary(order: WosInboxOrder): {
  readonly headline: string;
  readonly supporting: string;
} {
  if (!order.split_delivery) {
    return {
      headline: `${order.requested_quantity} 件`,
      supporting: '整单交付',
    };
  }
  const batches = sortedCurrentBatches(order);
  if (batches.length === 0) {
    return {
      headline: `总数量 ${order.requested_quantity} 件 · 分批交付`,
      supporting: `首批 ${order.current_batch_quantity} 件 · 批次待记录`,
    };
  }
  return {
    headline: `总数量 ${order.requested_quantity} 件 · 共 ${batches.length} 批`,
    supporting: `首批 ${batches[0].batch_quantity} 件`,
  };
}

export function deliveryDateSummary(order: WosInboxOrder): {
  readonly headline: string;
  readonly supporting: string;
} {
  const batches = sortedCurrentBatches(order);
  if (order.split_delivery && batches.length > 0) {
    return {
      headline: formatDateOnly(batches[0].planned_ship_date),
      supporting: `最近批次交期 · 共 ${batches.length} 批`,
    };
  }
  return {
    headline: formatDateOnly(order.planned_ship_date),
    supporting: order.split_delivery ? '分批计划待记录' : '整单计划出货',
  };
}

export function officeArrivalStatusLabel(
  status: string | null,
  date?: string | null,
): string {
  if (status === 'ARRIVED') return '办公室报告已到位';
  if (status === 'EXPECTED') {
    return date ? `预计 ${formatDateOnly(date)}` : '预计到位，日期未记录';
  }
  return '办公室未登记';
}

export function incomingMaterialLabel(order: WosInboxOrder): string {
  const quantity = order.incoming_material_quantity === null
    ? '数量未记录'
    : `${order.incoming_material_quantity} 件`;
  return `${quantity} · ${officeArrivalStatusLabel(
    order.incoming_material_arrival_status,
    order.incoming_material_arrival_date,
  )}`;
}

export function filmMaterialLabel(order: WosInboxOrder): string {
  const quantity = order.film_quantity === null
    ? '数量未记录'
    : `${order.film_quantity} ${filmUnitLabel(order.film_quantity_unit)}`.trim();
  return `${quantity} · ${officeArrivalStatusLabel(
    order.film_arrival_status,
    order.film_arrival_date,
  )}`;
}

export function fixtureMaterialLabel(order: WosInboxOrder): string {
  if (!order.fixture_arrival_status) return '未登记';
  if (order.fixture_arrival_status === 'ARRIVED') {
    return '办公室报告已到位';
  }
  return order.fixture_expected_date
    ? `预计 ${formatDateOnly(order.fixture_expected_date)}`
    : '预计到位，日期未记录';
}

export function rollerMaterialLabel(order: WosInboxOrder): string {
  if (!order.roller_required) return '不需要';
  if (!order.roller_arrival_status) return '需要 · 未登记';
  if (order.roller_arrival_status === 'ARRIVED') {
    return '需要 · 办公室报告已到位';
  }
  return order.roller_expected_date
    ? `需要 · 预计 ${formatDateOnly(order.roller_expected_date)}`
    : '需要 · 预计到位，日期未记录';
}

const VERIFIED_RESOURCE_STATUS: Record<string, string> = {
  INCOMING_MATERIAL: 'QUANTITY_VERIFIED',
  FILM: 'VERSION_VERIFIED',
  FIXTURE: 'FIT_VERIFIED',
  SIGNED_SAMPLE: 'VERIFIED',
};

export function workshopVerifiedResourceTypes(
  resources: readonly WosInboxResourceSummary[],
  versionLabel: string,
): ReadonlySet<string> {
  return new Set(resources
    .filter(resource =>
      resource.version_label === versionLabel
      && resource.confirmed_at !== null
      && VERIFIED_RESOURCE_STATUS[resource.resource_type]
        === resource.status)
    .map(resource => resource.resource_type));
}

export function workshopMaterialSettled(
  detail: Pick<WosInboxDetail, 'order' | 'resources' | 'baselines'>,
): boolean {
  const verified = workshopVerifiedResourceTypes(detail.resources, detail.order.version_label);
  const allResources = Object.keys(VERIFIED_RESOURCE_STATUS)
    .every(type => verified.has(type));
  const signedBaseline = detail.baselines.some(baseline =>
    baseline.version_label === detail.order.version_label
    && baseline.status === 'CURRENT'
    && Boolean(baseline.confirmed_by_office_profile_id)
    && Boolean(baseline.office_confirmed_at)
    && Boolean(baseline.confirmed_by_workshop_profile_id)
    && Boolean(baseline.workshop_confirmed_at));
  return allResources && signedBaseline;
}

export function materialOverallStatus(
  order: WosInboxOrder,
  resources: readonly WosInboxResourceSummary[] = [],
  settled = false,
): {
  readonly label: string;
  readonly tone: 'neutral' | 'warning' | 'danger' | 'success';
} {
  if (settled) {
    return { label: '车间已验收齐套', tone: 'success' };
  }
  const officeMissing = order.incoming_material_quantity === null
    && !order.incoming_material_arrival_status
    && order.film_quantity === null
    && !order.film_arrival_status
    && !order.fixture_arrival_status
    && !order.roller_required;
  if (officeMissing) {
    return { label: '物料计划待完善', tone: 'warning' };
  }
  const verified = workshopVerifiedResourceTypes(resources, order.version_label);
  if (verified.size > 0) {
    return { label: '物料待车间确认', tone: 'warning' };
  }
  if (order.incoming_material_arrival_status !== 'ARRIVED'
    || (order.incoming_material_quantity ?? 0) < order.requested_quantity) {
    return { label: '客户来料待到位', tone: 'danger' };
  }
  if (order.film_arrival_status !== 'ARRIVED') {
    return { label: '花膜待到位', tone: 'warning' };
  }
  if (order.fixture_arrival_status !== 'ARRIVED') {
    return { label: '夹具待到位', tone: 'warning' };
  }
  if (order.roller_required && order.roller_arrival_status !== 'ARRIVED') {
    return { label: '胶轮待到位', tone: 'warning' };
  }
  return { label: '物料待车间确认', tone: 'warning' };
}

export function materialOverallToneClass(
  tone: ReturnType<typeof materialOverallStatus>['tone'],
): string {
  if (tone === 'danger') return 'border-red-200 bg-red-50 text-red-900';
  if (tone === 'warning') return 'border-amber-200 bg-amber-50 text-amber-950';
  if (tone === 'success') {
    return 'border-emerald-200 bg-emerald-50 text-emerald-900';
  }
  return 'border-slate-200 bg-slate-50 text-slate-800';
}

export function materialGapLabels(
  order: WosInboxOrder,
  resources: readonly WosInboxResourceSummary[],
): readonly string[] {
  const gaps: string[] = [];
  if (order.incoming_material_quantity === null) {
    gaps.push('客户来料数量未记录');
  } else if (order.incoming_material_quantity < order.requested_quantity) {
    gaps.push(
      `客户来料少 ${order.requested_quantity - order.incoming_material_quantity} 件`,
    );
  }
  if (!order.film_quantity) gaps.push('花膜数量未记录');
  if (!order.fixture_arrival_status) gaps.push('夹具状态未登记');
  if (order.roller_required && !order.roller_arrival_status) {
    gaps.push('胶轮状态未登记');
  }
  const verified = workshopVerifiedResourceTypes(resources, order.version_label);
  for (const [type, label] of [
    ['INCOMING_MATERIAL', '客户来料'],
    ['FILM', '花膜'],
    ['FIXTURE', '夹具'],
    ['SIGNED_SAMPLE', '签样'],
  ] as const) {
    if (!verified.has(type)) gaps.push(`${label}待车间验收`);
  }
  return gaps;
}

export function imageCategoryLabel(category: string): string {
  if (category === 'PRODUCT') return '产品图片';
  if (category === 'FILM_PATTERN') return '花膜图案';
  if (category === 'CUSTOMER_APPROVED_SAMPLE') return '客户确认样';
  if (category === 'SIGNED_SAMPLE') return '大货签样';
  if (category === 'OTHER') return '其他说明图片';
  return category;
}

export function isAllowedWosPrivateImagePath(
  order: Pick<WosInboxOrder, 'id' | 'organization_id'>,
  image: Pick<
    WosInboxImage,
    'id' | 'category' | 'version_label' | 'storage_bucket' | 'storage_path'
  >,
): boolean {
  const categorySlug: Readonly<Record<string, string>> = {
    PRODUCT: 'product',
    FILM_PATTERN: 'film-pattern',
    CUSTOMER_APPROVED_SAMPLE: 'customer-approved-sample',
    SIGNED_SAMPLE: 'signed-sample',
    OTHER: 'other',
  };
  const slug = categorySlug[image.category];
  if (!slug
    || !/^V[1-9][0-9]{0,20}$/.test(image.version_label)
    || !/^[0-9a-f-]{36}$/i.test(image.id)) return false;
  const prefix = `organizations/${order.organization_id}/wos/production-order/`
    + `${order.id}/images/${slug}/versions/${image.version_label}/${image.id}/`;
  return image.storage_bucket === 'wos-private'
    && image.storage_path.startsWith(prefix)
    && !image.storage_path.includes('..');
}
