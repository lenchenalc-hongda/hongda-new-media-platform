'use client';

import { useCallback, useEffect, useRef, useState } from 'react';
import {
  fetchWosV1,
  isWosV1VerifiedOperation,
  sha256File,
  uploadAndVerifyWosV1Image,
} from '@/lib/workshop-orders/production-app-client';
import {
  WOS_V1_IMAGE_CATEGORIES,
} from '@/lib/workshop-orders/production-app-contract';
import {
  parseWosV1M2Capability,
  type WosV1M2Capability,
} from '@/lib/workshop-orders/production-m2-client';
import {
  inspectWosOfficeCorrectionImages,
} from '@/lib/workshop-orders/production-office-correction';
import {
  didWosVerifiedImageHashesChange,
} from '@/lib/workshop-orders/office-business-version';
import { createClient } from '@/lib/supabase/client';
import { calculateProductionSpareRate } from '@/lib/workshop-orders/production-quantity';
import {
  buildProductionDeliveryPlan,
  createEmptyProductionOrderDraft,
  PRODUCTION_ARRIVAL_STATUS_OPTIONS,
  PRODUCTION_FILM_UNIT_OPTIONS,
  type DeliveryFollowUpBatchDraft,
} from '@/lib/workshop-orders/office-entry';
import ProductionAssignmentPanel from './ProductionAssignmentPanel';
import ProductionM2Workbench from './ProductionM2Workbench';
import ProductionSpareRateNotice from './ProductionSpareRateNotice';
import ProductionDeliveryPlanEditor from './ProductionDeliveryPlanEditor';
import ProductionMaterialRequirements from './ProductionMaterialRequirements';
import ProductionStageProgress from './ProductionStageProgress';
import {
  formatDateTime,
  workflowStatusLabel,
  workflowStatusTone,
} from '@/lib/workshop-orders/production-order-presentation';

type WosV1ImageCategory = (typeof WOS_V1_IMAGE_CATEGORIES)[number];

interface OfficeOrder {
  readonly id: string;
  readonly order_number: string;
  readonly customer_name_snapshot: string;
  readonly project_name_snapshot: string | null;
  readonly product_name: string;
  readonly product_material: string;
  readonly planned_ship_date: string | null;
  readonly priority: string;
  readonly is_urgent: boolean;
  readonly surface_treatment: string | null;
  readonly pattern_scope: string | null;
  readonly seam_tolerance: string | null;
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
  readonly customer_acceptance_standard: string | null;
  readonly position_reference: string | null;
  readonly material_notes: string | null;
  readonly film_spec_notes: string | null;
  readonly fixture_notes: string | null;
  readonly packaging_method: string | null;
  readonly carton_quantity: number | null;
  readonly label_marking_rule: string | null;
  readonly version: number;
  readonly version_label: string;
  readonly workflow_status: string;
  readonly status_origin?: string | null;
  readonly primary_worker_name?: string | null;
  readonly primary_worker_role?: string | null;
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
  readonly updated_at: string;
}

interface OfficeImage {
  readonly id: string;
  readonly category: string;
  readonly image_status: string;
  readonly version_label: string;
  readonly storage_path?: string;
  readonly caption?: string | null;
}

interface OfficeDetail {
  readonly order: OfficeOrder;
  readonly returnReasons: readonly {
    readonly reason: string;
    readonly openedAt: string;
  }[];
  readonly images: readonly OfficeImage[];
  readonly deliveryBatches: readonly {
    readonly id: string;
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
    readonly arrived_at: string | null;
    readonly confirmed_at: string | null;
  }[];
  readonly baselines: readonly {
    readonly id: string;
    readonly version_label: string;
    readonly status: string;
    readonly confirmed_by_office_profile_id?: string | null;
    readonly confirmed_by_workshop_profile_id?: string | null;
    readonly office_confirmed_at?: string | null;
    readonly workshop_confirmed_at?: string | null;
  }[];
  readonly history: readonly {
    readonly previous_status: string | null;
    readonly next_status: string;
    readonly reason_code: string;
    readonly created_at: string;
    readonly metadata: Record<string, unknown>;
  }[];
  readonly currentPrivateProofState: 'UNVERIFIED';
  readonly canStart: false;
}

type PatchField =
  | 'productName'
  | 'productMaterial'
  | 'requestedQuantity'
  | 'incomingMaterialQuantity'
  | 'incomingMaterialArrivalDate'
  | 'incomingMaterialArrivalStatus'
  | 'filmQuantity'
  | 'filmQuantityUnit'
  | 'filmArrivalDate'
  | 'filmArrivalStatus'
  | 'fixtureArrivalStatus'
  | 'fixtureExpectedDate'
  | 'rollerRequired'
  | 'rollerArrivalStatus'
  | 'rollerExpectedDate'
  | 'currentBatchQuantity'
  | 'priority'
  | 'isUrgent'
  | 'plannedShipDate'
  | 'splitDelivery'
  | 'surfaceTreatment'
  | 'patternScope'
  | 'positionReference'
  | 'customerAcceptanceStandard'
  | 'materialNotes'
  | 'filmSpecNotes'
  | 'fixtureNotes'
  | 'packagingMethod'
  | 'cartonQuantity'
  | 'labelMarkingRule';

const baseCorrectionFields: readonly {
  readonly key: PatchField;
  readonly label: string;
  readonly kind?: 'text' | 'number' | 'date' | 'select' | 'checkbox';
  readonly options?: readonly { readonly value: string; readonly label: string }[];
}[] = [
  { key: 'productName', label: '产品名称' },
  { key: 'productMaterial', label: '产品材质' },
  {
    key: 'priority',
    label: '优先级',
    kind: 'select',
    options: [
      { value: 'LOW', label: '低' },
      { value: 'MEDIUM', label: '普通' },
      { value: 'HIGH', label: '高' },
      { value: 'CRITICAL', label: '特急' },
    ],
  },
  { key: 'isUrgent', label: '加急订单', kind: 'checkbox' },
  { key: 'surfaceTreatment', label: '表面处理' },
  {
    key: 'patternScope',
    label: '图案范围',
    kind: 'select',
    options: [
      { value: 'FULL', label: '满版' },
      { value: 'PARTIAL', label: '局部图案' },
      { value: 'MIXED', label: '满版 + 局部' },
    ],
  },
  { key: 'customerAcceptanceStandard', label: '客户验收标准' },
  { key: 'positionReference', label: '印刷定位 / 位置说明' },
  { key: 'materialNotes', label: '材料补充说明' },
  { key: 'filmSpecNotes', label: '花膜规格说明' },
  { key: 'fixtureNotes', label: '夹具要求' },
  { key: 'packagingMethod', label: '包装方式' },
  { key: 'cartonQuantity', label: '装箱量', kind: 'number' },
  { key: 'labelMarkingRule', label: '唛头 / 标签规则' },
];

const materialCorrectionFields: typeof baseCorrectionFields = [
  { key: 'incomingMaterialQuantity', label: '客户来料数量', kind: 'number' },
  { key: 'incomingMaterialArrivalDate', label: '客户来料到位日期', kind: 'date' },
  {
    key: 'incomingMaterialArrivalStatus',
    label: '客户来料到位状态',
    kind: 'select',
    options: PRODUCTION_ARRIVAL_STATUS_OPTIONS,
  },
  { key: 'filmQuantity', label: '花膜数量', kind: 'number' },
  {
    key: 'filmQuantityUnit',
    label: '花膜数量单位',
    kind: 'select',
    options: PRODUCTION_FILM_UNIT_OPTIONS,
  },
  { key: 'filmArrivalDate', label: '花膜到位日期', kind: 'date' },
  {
    key: 'filmArrivalStatus',
    label: '花膜到位状态',
    kind: 'select',
    options: PRODUCTION_ARRIVAL_STATUS_OPTIONS,
  },
  {
    key: 'fixtureArrivalStatus',
    label: '夹具到位状态',
    kind: 'select',
    options: PRODUCTION_ARRIVAL_STATUS_OPTIONS,
  },
  { key: 'fixtureExpectedDate', label: '夹具预计到位日期', kind: 'date' },
  { key: 'rollerRequired', label: '需要胶轮', kind: 'checkbox' },
  {
    key: 'rollerArrivalStatus',
    label: '胶轮到位状态',
    kind: 'select',
    options: PRODUCTION_ARRIVAL_STATUS_OPTIONS,
  },
  { key: 'rollerExpectedDate', label: '胶轮预计到位日期', kind: 'date' },
];

const correctionFields = [
  ...baseCorrectionFields,
  ...materialCorrectionFields,
] as const;

function valuesFor(order: OfficeOrder): Record<PatchField, string> {
  return {
    productName: order.product_name,
    productMaterial: order.product_material,
    requestedQuantity: String(order.requested_quantity),
    incomingMaterialQuantity: order.incoming_material_quantity === null
      ? ''
      : String(order.incoming_material_quantity),
    incomingMaterialArrivalDate: order.incoming_material_arrival_date ?? '',
    incomingMaterialArrivalStatus: order.incoming_material_arrival_status ?? '',
    filmQuantity: order.film_quantity === null ? '' : String(order.film_quantity),
    filmQuantityUnit: order.film_quantity_unit ?? '',
    filmArrivalDate: order.film_arrival_date ?? '',
    filmArrivalStatus: order.film_arrival_status ?? '',
    fixtureArrivalStatus: order.fixture_arrival_status ?? '',
    fixtureExpectedDate: order.fixture_expected_date ?? '',
    rollerRequired: String(order.roller_required),
    rollerArrivalStatus: order.roller_arrival_status ?? '',
    rollerExpectedDate: order.roller_expected_date ?? '',
    currentBatchQuantity: String(order.current_batch_quantity),
    priority: order.priority,
    isUrgent: String(order.is_urgent),
    plannedShipDate: order.planned_ship_date ?? '',
    splitDelivery: String(false),
    surfaceTreatment: order.surface_treatment ?? '',
    patternScope: order.pattern_scope ?? '',
    customerAcceptanceStandard: order.customer_acceptance_standard ?? '',
    positionReference: order.position_reference ?? '',
    materialNotes: order.material_notes ?? '',
    filmSpecNotes: order.film_spec_notes ?? '',
    fixtureNotes: order.fixture_notes ?? '',
    packagingMethod: order.packaging_method ?? '',
    cartonQuantity: order.carton_quantity === null
      ? ''
      : String(order.carton_quantity),
    labelMarkingRule: order.label_marking_rule ?? '',
  };
}

function CorrectionImageUploader({
  order,
  writeEnabled,
  onUploaded,
}: {
  readonly order: OfficeOrder;
  readonly writeEnabled: boolean;
  readonly onUploaded: () => void;
}) {
  const [files, setFiles] = useState<
    Partial<Record<WosV1ImageCategory, File>>
  >({});
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');

  async function upload(): Promise<void> {
    if (busy || !writeEnabled) return;
    if (WOS_V1_IMAGE_CATEGORIES.some(category =>
      files[category]?.type !== 'image/png')) {
      setMessage('新版图片必须四类 PNG 全部重新选择。');
      return;
    }
    setBusy(true);
    setMessage('正在验证新版四图的私有字节、对象身份和 Proof。');
    try {
      const client = createClient();
      if (!client) throw new Error('DATABASE_UNAVAILABLE');
      const auth = await client.auth.getUser();
      if (auth.error || !auth.data.user?.id) throw new Error('UNAUTHENTICATED');
      const profile = await client.from('profiles')
        .select('id,org_id,role,is_active')
        .eq('user_id', auth.data.user.id)
        .eq('is_active', true)
        .maybeSingle();
      if (profile.error || !profile.data
        || typeof profile.data.org_id !== 'string'
        || !['admin', 'manager', 'sales'].includes(profile.data.role)) {
        throw new Error('FORBIDDEN');
      }
      for (const category of WOS_V1_IMAGE_CATEGORIES) {
        const verified = await uploadAndVerifyWosV1Image({
          client,
          organizationId: profile.data.org_id,
          orderId: order.id,
          versionLabel: order.version_label,
          imageId: crypto.randomUUID(),
          category,
          file: files[category] as File,
        });
        if (!verified.ok) throw new Error(verified.code);
      }
      setFiles({});
      setMessage('新版四图已逐张完成真实字节 Proof 与 Reference Image 登记。');
      onUploaded();
    } catch (caught) {
      setMessage('新版四图未确认：'
        + (caught instanceof Error ? caught.message : 'UNKNOWN'));
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="mt-3 rounded-md border border-blue-200 bg-blue-50 p-3">
      <p className="font-semibold text-blue-950">
        当前修订 {order.version_label} 的新版四图
      </p>
      <p className="mt-1 text-xs text-blue-900">
        旧版图片和旧 Proof 不会进入当前修订。四类 PNG 必须重新验证并登记。
      </p>
      <div className="mt-3 grid gap-2 sm:grid-cols-2">
        {WOS_V1_IMAGE_CATEGORIES.map(category => (
          <label key={category} className="text-xs font-medium text-gray-800">
            {category}
            <input
              type="file"
              accept="image/png"
              disabled={busy || !writeEnabled}
              onChange={event => {
                const file = event.target.files?.[0];
                setFiles(current => ({ ...current, [category]: file }));
                setMessage('');
              }}
              className="mt-1 block w-full"
            />
          </label>
        ))}
      </div>
      <button type="button" disabled={busy || !writeEnabled}
        onClick={() => { void upload(); }}
        className="mt-3 min-h-11 rounded-md bg-blue-900 px-4 py-2 text-xs font-semibold text-white disabled:opacity-40">
        {busy ? '验证新版四图中...' : '验证并登记新版四图'}
      </button>
      {message && <p role="status" className="mt-2 text-xs text-blue-950">{message}</p>}
    </section>
  );
}

function CorrectionEditor({
  order,
  images,
  deliveryBatches,
  writeEnabled,
  onSaved,
}: {
  readonly order: OfficeOrder;
  readonly images: readonly OfficeImage[];
  readonly deliveryBatches: OfficeDetail['deliveryBatches'];
  readonly writeEnabled: boolean;
  readonly onSaved: () => void;
}) {
  const [values, setValues] = useState(() => valuesFor(order));
  const [splitDelivery, setSplitDelivery] = useState(
    deliveryBatches.length > 1,
  );
  const [followUpBatches, setFollowUpBatches] = useState<
    DeliveryFollowUpBatchDraft[]
  >(deliveryBatches
    .filter(batch => batch.batch_number > 1)
    .sort((a, b) => a.batch_number - b.batch_number)
    .map(batch => ({
      quantity: String(batch.batch_quantity),
      plannedShipDate: batch.planned_ship_date,
    })));
  const [replacementFiles, setReplacementFiles] = useState<
    Partial<Record<WosV1ImageCategory, File>>
  >({});
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const requests = useRef(new Map<string, string>());
  const replacementImageIds = useRef<
    Partial<Record<WosV1ImageCategory, string>>
  >({});
  const currentImagesReady = inspectWosOfficeCorrectionImages(
    images,
    order.version_label,
  ).ready;
  const liveOrderQuantity = /^[1-9]\d*$/.test(values.requestedQuantity.trim())
    ? Number(values.requestedQuantity)
    : null;
  const liveIncomingQuantity = /^(0|[1-9]\d*)$/.test(
    values.incomingMaterialQuantity.trim(),
  )
    ? Number(values.incomingMaterialQuantity)
    : null;
  const spareRate = calculateProductionSpareRate(
    liveOrderQuantity,
    liveIncomingQuantity,
  );
  const deliveryPlanDraft = {
    ...createEmptyProductionOrderDraft(),
    requestedQuantity: values.requestedQuantity,
    plannedShipDate: values.plannedShipDate,
    splitDelivery,
    followUpBatches,
  };
  const deliveryPlan = buildProductionDeliveryPlan({
    requestedQuantity: liveOrderQuantity,
    splitDelivery,
    firstBatchDate: values.plannedShipDate,
    followUpBatches,
  });

  async function submit(action: 'SAVE_CORRECTION' | 'RESUBMIT_ORDER'): Promise<void> {
    if (busy || !writeEnabled) return;
    const before = valuesFor(order);
    const patch: Record<
      string,
      string | number | boolean | null | readonly unknown[]
    > = {};
    for (const field of correctionFields) {
      const next = values[field.key].trim();
      if (next !== before[field.key]) {
        if (field.kind === 'number' && next === '') {
          if (field.key === 'cartonQuantity') {
            patch[field.key] = null;
            continue;
          }
          setMessage(`${field.label}不能为空。`);
          return;
        }
        if (field.kind === 'date' && next === ''
          && (field.key === 'fixtureExpectedDate'
            || field.key === 'rollerExpectedDate')) {
          patch[field.key] = null;
          continue;
        }
        if (field.kind === 'date' && next === '') {
          setMessage(`${field.label}不能为空。`);
          return;
        }
        patch[field.key] = field.kind === 'number'
          ? Number(next)
          : field.kind === 'checkbox' ? next === 'true' : next;
      }
    }
    const plan = buildProductionDeliveryPlan({
      requestedQuantity: /^[1-9]\d*$/.test(values.requestedQuantity.trim())
        ? Number(values.requestedQuantity)
        : null,
      splitDelivery,
      firstBatchDate: values.plannedShipDate,
      followUpBatches,
    });
    if (!plan.ok) {
      setMessage('交付计划不完整：' + plan.code);
      return;
    }
    if (Number(values.requestedQuantity) !== order.requested_quantity) {
      patch.requestedQuantity = Number(values.requestedQuantity);
    }
    if (values.plannedShipDate !== (order.planned_ship_date ?? '')) {
      patch.plannedShipDate = values.plannedShipDate;
    }
    if (splitDelivery !== (deliveryBatches.length > 1)) {
      patch.splitDelivery = splitDelivery;
    }
    const originalFollowUps = deliveryBatches
      .filter(batch => batch.batch_number > 1)
      .sort((a, b) => a.batch_number - b.batch_number)
      .map(batch => ({
        quantity: String(batch.batch_quantity),
        plannedShipDate: batch.planned_ship_date,
      }));
    if (JSON.stringify(followUpBatches) !== JSON.stringify(originalFollowUps)) {
      patch.followUpBatches = plan.followUpBatches;
    }
    if (Number(values.currentBatchQuantity) !== plan.firstBatchQuantity) {
      patch.currentBatchQuantity = plan.firstBatchQuantity;
    }
    const selectedFiles = WOS_V1_IMAGE_CATEGORIES
      .map(category => replacementFiles[category])
      .filter((file): file is File => file instanceof File);
    if (selectedFiles.length > 0
      && WOS_V1_IMAGE_CATEGORIES.some(category =>
        replacementFiles[category]?.type !== 'image/png')) {
      setMessage('更换图稿时必须同时选择四类 PNG。');
      return;
    }
    const fingerprint = JSON.stringify({
      action,
      orderId: order.id,
      version: order.version,
      patch,
      reason: reason.trim(),
      replacementNames: WOS_V1_IMAGE_CATEGORIES.map(category =>
        replacementFiles[category]?.name ?? ''),
    });
    const requestId = requests.current.get(fingerprint) ?? crypto.randomUUID();
    requests.current.set(fingerprint, requestId);
    setBusy(true);
    setMessage('等待数据库事务回执。');
    try {
      let imageChanged = false;
      let client = action === 'SAVE_CORRECTION' ? createClient() : null;
      let profileOrgId = '';
      let profileId = '';
      if (action === 'SAVE_CORRECTION' && selectedFiles.length > 0) {
        if (!client) throw new Error('DATABASE_UNAVAILABLE');
        const auth = await client.auth.getUser();
        if (auth.error || !auth.data.user?.id) throw new Error('UNAUTHENTICATED');
        const profile = await client.from('profiles')
          .select('id,org_id,role,is_active')
          .eq('user_id', auth.data.user.id)
          .eq('is_active', true)
          .maybeSingle();
        if (profile.error || !profile.data
          || typeof profile.data.id !== 'string'
          || typeof profile.data.org_id !== 'string'
          || !['admin', 'manager', 'sales'].includes(profile.data.role)) {
          throw new Error('FORBIDDEN');
        }
        profileId = profile.data.id;
        profileOrgId = profile.data.org_id;
        const currentIdentities = await client.rpc(
          'wos_v1_office_current_image_identities',
          { p_order_id: order.id },
        );
        const identityRows = currentIdentities.data
          && typeof currentIdentities.data === 'object'
          && Array.isArray((currentIdentities.data as Record<string, unknown>).images)
          ? (currentIdentities.data as { images: unknown[] }).images
          : null;
        if (currentIdentities.error || !identityRows) {
          throw new Error('CURRENT_IMAGE_IDENTITIES_UNAVAILABLE');
        }
        const currentHashes = new Map<string, string>();
        for (const value of identityRows) {
          if (!value || typeof value !== 'object') continue;
          const row = value as Record<string, unknown>;
          if (typeof row.category === 'string'
            && (typeof row.verifiedSha256 === 'string'
              || typeof row.verified_sha256 === 'string')) {
            currentHashes.set(
              row.category,
              String(row.verifiedSha256 ?? row.verified_sha256),
            );
          }
        }
        if (currentHashes.size !== WOS_V1_IMAGE_CATEGORIES.length) {
          throw new Error('CURRENT_FOUR_IMAGE_IDENTITIES_REQUIRED');
        }
        const replacementHashes = new Map<WosV1ImageCategory, string>();
        for (const category of WOS_V1_IMAGE_CATEGORIES) {
          const hash = await sha256File(replacementFiles[category] as File);
          replacementHashes.set(category, hash);
        }
        imageChanged = didWosVerifiedImageHashesChange({
          currentHashes,
          replacementHashes,
        });
      }
      if (action === 'SAVE_CORRECTION'
        && Object.keys(patch).length === 0
        && !imageChanged) {
        setMessage('资料和图稿均无实质变化，不生成新版本。');
        return;
      }
      const result = await fetchWosV1({
        method: 'POST',
        body: action === 'SAVE_CORRECTION'
          ? {
              operation: 'SAVE_CORRECTION',
              orderId: order.id,
              expectedVersion: order.version,
              requestId,
              reason: reason.trim(),
              patch,
              imageChanged,
            }
          : {
              operation: 'RESUBMIT_ORDER',
              orderId: order.id,
              expectedVersion: order.version,
              requestId,
              reason: reason.trim(),
            },
      });
      if (!isWosV1VerifiedOperation(result, action)) {
        setMessage('事务未确认：' + result.code
          + '。保持内容不变重试会复用请求 ID。');
        return;
      }
      requests.current.delete(fingerprint);
      if (action === 'SAVE_CORRECTION' && imageChanged && client) {
        const saved = result.data && typeof result.data === 'object'
          ? (result.data as { result?: Record<string, unknown> }).result
          : null;
        const savedLabel = typeof saved?.versionLabel === 'string'
          ? saved.versionLabel
          : '';
        if (!savedLabel || !profileOrgId || !profileId) {
          throw new Error('IMAGE_REVISION_RESULT_UNVERIFIED');
        }
        for (const category of WOS_V1_IMAGE_CATEGORIES) {
          const imageId = replacementImageIds.current[category]
            ?? crypto.randomUUID();
          replacementImageIds.current[category] = imageId;
          const verified = await uploadAndVerifyWosV1Image({
            client,
            organizationId: profileOrgId,
            orderId: order.id,
            versionLabel: savedLabel,
            imageId,
            category,
            file: replacementFiles[category] as File,
          });
          if (!verified.ok) throw new Error(verified.code);
        }
        replacementImageIds.current = {};
        setReplacementFiles({});
      }
      const responseResult = result.data && typeof result.data === 'object'
        ? (result.data as { result?: Record<string, unknown> }).result
        : null;
      setMessage(action === 'SAVE_CORRECTION'
        ? (responseResult?.status === 'NO_CHANGE'
            ? '资料和图稿均无实质变化，生产版本保持不变。'
            : imageChanged
              ? '资料或图稿实际变化已生成一个新版本，并完成新版四图验证。'
              : '修订版本已保存；请核对新版本后再重新提交。')
        : '当前修订已重新提交车间复核。');
      onSaved();
    } catch {
      setMessage('网络结果未知。保持内容不变重试会复用请求 ID。');
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="mt-3 space-y-3 border-t border-amber-200 pt-3">
      <div className="rounded-md border border-blue-200 bg-blue-50 p-3">
        <h4 className="mb-3 text-xs font-semibold text-blue-950">数量与交付修订</h4>
        <ProductionDeliveryPlanEditor
          draft={deliveryPlanDraft}
          errors={deliveryPlan.ok ? {} : { deliveryBatches: deliveryPlan.code }}
          disabled={busy || !writeEnabled}
          onChange={(key, value) => {
            if (key === 'splitDelivery') {
              setSplitDelivery(Boolean(value));
              if (!value) setFollowUpBatches([]);
            } else {
              setValues(current => ({ ...current, [key]: String(value) }));
            }
          }}
          onFollowUpBatchesChange={batches => setFollowUpBatches([...batches])}
        />
      </div>
      <div className="grid gap-3 sm:grid-cols-2">
        {baseCorrectionFields.map(field => (
          <label key={field.key} className="text-xs font-medium text-gray-800">
            {field.label}
            {field.kind === 'select' ? (
              <select
                value={values[field.key]}
                disabled={busy || !writeEnabled}
                onChange={event => {
                  setValues(current => ({ ...current, [field.key]: event.target.value }));
                  setMessage('');
                }}
                className="mt-1 w-full rounded-md border border-gray-300 px-2 py-2 text-sm disabled:bg-gray-100"
              >
                <option value="">未填写</option>
                {field.options?.map(option => (
                  <option key={option.value} value={option.value}>{option.label}</option>
                ))}
              </select>
            ) : field.kind === 'checkbox' ? (
              <select
                value={values[field.key]}
                disabled={busy || !writeEnabled}
                onChange={event => {
                  setValues(current => ({ ...current, [field.key]: event.target.value }));
                  setMessage('');
                }}
                className="mt-1 w-full rounded-md border border-gray-300 px-2 py-2 text-sm disabled:bg-gray-100"
              >
                <option value="false">否</option>
                <option value="true">是</option>
              </select>
            ) : (
              <input
                type={field.kind === 'number'
                  ? 'number'
                  : field.kind === 'date' ? 'date' : 'text'}
                min={field.kind === 'number'
                  ? field.key === 'incomingMaterialQuantity' ? 0 : 1
                  : undefined}
                step={field.kind === 'number' ? 1 : undefined}
                value={values[field.key]}
                disabled={busy || !writeEnabled}
                onChange={event => {
                  setValues(current => ({ ...current, [field.key]: event.target.value }));
                  setMessage('');
                }}
                className="mt-1 w-full rounded-md border border-gray-300 px-2 py-2 text-sm disabled:bg-gray-100"
              />
            )}
          </label>
        ))}
      </div>
      <div className="rounded-md border border-slate-200 bg-slate-50 p-3">
        <h4 className="mb-3 text-xs font-semibold text-slate-950">来料情况修订</h4>
        <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
          {materialCorrectionFields.map(field => (
            <label key={field.key} className="text-xs font-medium text-gray-800">
              {field.label}
              {field.kind === 'select' ? (
                <select
                  value={values[field.key]}
                  disabled={busy || !writeEnabled}
                  onChange={event => {
                    if ((field.key === 'fixtureArrivalStatus'
                      || field.key === 'rollerArrivalStatus')
                      && event.target.value === 'ARRIVED') {
                      const dateKey = field.key === 'fixtureArrivalStatus'
                        ? 'fixtureExpectedDate'
                        : 'rollerExpectedDate';
                      setValues(current => ({
                        ...current,
                        [field.key]: event.target.value,
                        [dateKey]: '',
                      }));
                      setMessage('');
                      return;
                    }
                    setValues(current => ({
                      ...current,
                      [field.key]: event.target.value,
                    }));
                    setMessage('');
                  }}
                  className="mt-1 w-full rounded-md border border-gray-300 px-2 py-2 text-sm disabled:bg-gray-100"
                >
                  <option value="">未填写</option>
                  {field.options?.map(option => (
                    <option key={option.value} value={option.value}>{option.label}</option>
                  ))}
                </select>
              ) : field.kind === 'checkbox' ? (
                <select
                  value={values[field.key]}
                  disabled={busy || !writeEnabled}
                  onChange={event => {
                    if (field.key === 'rollerRequired'
                      && event.target.value === 'false') {
                      setValues(current => ({
                        ...current,
                        rollerRequired: 'false',
                        rollerArrivalStatus: '',
                        rollerExpectedDate: '',
                      }));
                      setMessage('');
                      return;
                    }
                    setValues(current => ({
                      ...current,
                      [field.key]: event.target.value,
                    }));
                    setMessage('');
                  }}
                  className="mt-1 w-full rounded-md border border-gray-300 px-2 py-2 text-sm disabled:bg-gray-100"
                >
                  <option value="false">否</option>
                  <option value="true">是</option>
                </select>
              ) : (
                <input
                  type={field.kind === 'number'
                    ? 'number'
                    : field.kind === 'date' ? 'date' : 'text'}
                  min={field.kind === 'number'
                    ? field.key === 'incomingMaterialQuantity'
                      ? 0
                      : field.key === 'filmQuantity' ? '0.001' : 1
                    : undefined}
                  step={field.kind === 'number'
                    ? field.key === 'filmQuantity' ? '0.001' : 1
                    : undefined}
                  value={values[field.key]}
                  disabled={busy || !writeEnabled}
                  onChange={event => {
                    setValues(current => ({
                      ...current,
                      [field.key]: event.target.value,
                    }));
                    setMessage('');
                  }}
                  className="mt-1 w-full rounded-md border border-gray-300 px-2 py-2 text-sm disabled:bg-gray-100"
                />
              )}
            </label>
          ))}
        </div>
      </div>
      <ProductionSpareRateNotice result={spareRate} />
      <div className="rounded-md border border-blue-200 bg-blue-50 p-3">
        <p className="text-xs font-semibold text-blue-950">更换当前图稿（可选）</p>
        <p className="mt-1 text-xs text-blue-900">
          四类 PNG 必须一次全部选择。系统会先比较真实 SHA-256，内容相同不会升级版本。
        </p>
        <div className="mt-2 grid gap-2 sm:grid-cols-2">
          {WOS_V1_IMAGE_CATEGORIES.map(category => (
            <label key={category} className="text-xs font-medium text-gray-800">
              {category}
              <input
                type="file"
                accept="image/png"
                disabled={busy || !writeEnabled}
                onChange={event => {
                  setReplacementFiles(current => ({
                    ...current,
                    [category]: event.target.files?.[0],
                  }));
                  setMessage('');
                }}
                className="mt-1 block w-full"
              />
            </label>
          ))}
        </div>
      </div>
      <label className="block text-xs font-medium text-gray-800">
        修订原因（10 至 500 字）
        <textarea
          rows={3}
          maxLength={500}
          value={reason}
          disabled={busy || !writeEnabled}
          onChange={event => { setReason(event.target.value); setMessage(''); }}
          className="mt-1 w-full rounded-md border border-gray-300 p-2 text-sm disabled:bg-gray-100"
        />
      </label>
      <div className="flex flex-wrap gap-2">
        <button type="button" disabled={busy || !writeEnabled}
          onClick={() => { void submit('SAVE_CORRECTION'); }}
          className="min-h-11 rounded-md bg-blue-900 px-4 py-2 text-xs font-semibold text-white disabled:opacity-40">
          保存实际变更
        </button>
        <button type="button"
          disabled={busy || !writeEnabled || !currentImagesReady}
          onClick={() => { void submit('RESUBMIT_ORDER'); }}
          className="min-h-11 rounded-md bg-emerald-900 px-4 py-2 text-xs font-semibold text-white disabled:opacity-40">
          重新提交车间复核
        </button>
      </div>
      {message && <p role="status" className="text-xs text-amber-950">{message}</p>}
      {!currentImagesReady && (
        <p className="text-xs font-medium text-blue-900">
          当前修订尚未完成四图验证，不能重新提交车间。
        </p>
      )}
      {order.version_label !== 'V1' && order.workflow_status === 'NEEDS_INFORMATION' && (
        <CorrectionImageUploader
          order={order}
          writeEnabled={writeEnabled}
          onUploaded={onSaved}
        />
      )}
      <p className="text-xs text-amber-950">
        原始提交回执不会覆盖；重新提交不代表已解除退回原因，仍由车间核对当前新版本。
      </p>
    </section>
  );
}

export default function ProductionOfficeOrders() {
  const [items, setItems] = useState<readonly OfficeOrder[]>([]);
  const [details, setDetails] = useState<Record<string, OfficeDetail>>({});
  const [writeEnabled, setWriteEnabled] = useState(false);
  const [m2, setM2] = useState<WosV1M2Capability | null>(null);
  const [loading, setLoading] = useState(true);
  const [nextCursor, setNextCursor] = useState<string | null>(null);
  const [message, setMessage] = useState('');
  const generation = useRef(0);
  const abort = useRef<AbortController | null>(null);
  const detailGeneration = useRef(new Map<string, number>());
  const detailAbort = useRef(new Map<string, AbortController>());

  const refresh = useCallback(async () => {
    const nextGeneration = ++generation.current;
    abort.current?.abort();
    for (const controller of detailAbort.current.values()) controller.abort();
    detailAbort.current.clear();
    detailGeneration.current.clear();
    const controller = new AbortController();
    abort.current = controller;
    setLoading(true);
    setNextCursor(null);
    setMessage('');
    setDetails({});
    try {
      const result = await fetchWosV1({
        method: 'GET',
        query: '?view=office',
        signal: controller.signal,
      });
      if (nextGeneration !== generation.current || controller.signal.aborted) return;
      const data = result.data && typeof result.data === 'object'
        ? result.data as Record<string, unknown>
        : null;
      if (!result.ok || result.code !== 'OK'
        || !Array.isArray(data?.items)
        || !Array.isArray(data.items)
        || !data.capabilities
        || typeof (data.capabilities as Record<string, unknown>).writeEnabled !== 'boolean') {
        setItems([]);
        setWriteEnabled(false);
        setM2(null);
        setMessage('正式订单读取失败或无权限，不能显示旧数据。');
        return;
      }
      setItems(data.items as OfficeOrder[]);
      setNextCursor(typeof data.nextCursor === 'string' ? data.nextCursor : null);
      setWriteEnabled(Boolean(
        (data.capabilities as Record<string, unknown>).writeEnabled,
      ));
      setM2(parseWosV1M2Capability(data.capabilities));
    } catch {
      if (!controller.signal.aborted && nextGeneration === generation.current) {
        setItems([]);
        setWriteEnabled(false);
        setM2(null);
        setMessage('正式订单网络读取失败，不能显示缓存。');
      }
    } finally {
      if (nextGeneration === generation.current) setLoading(false);
    }
  }, []);

  async function loadMore(): Promise<void> {
    if (!nextCursor || loading) return;
    const requestGeneration = generation.current;
    setLoading(true);
    try {
      const result = await fetchWosV1({
        method: 'GET',
        query: '?view=office&cursor=' + encodeURIComponent(nextCursor),
      });
      if (requestGeneration !== generation.current) return;
      const data = result.data && typeof result.data === 'object'
        ? result.data as Record<string, unknown>
        : null;
      if (!result.ok || result.code !== 'OK' || !Array.isArray(data?.items)) {
        setMessage('下一页读取失败，未合并未经验证的数据。');
        return;
      }
      setItems(current => [
        ...current,
        ...(data.items as OfficeOrder[]).filter(candidate =>
          !current.some(row => row.id === candidate.id && row.version === candidate.version)),
      ]);
      setNextCursor(typeof data.nextCursor === 'string' ? data.nextCursor : null);
    } catch {
      setMessage('下一页网络读取失败。');
    } finally {
      if (requestGeneration === generation.current) setLoading(false);
    }
  }

  useEffect(() => {
    void refresh();
    return () => {
      abort.current?.abort();
      for (const controller of detailAbort.current.values()) controller.abort();
      detailAbort.current.clear();
    };
  }, [refresh]);

  async function openDetail(order: OfficeOrder): Promise<void> {
    const key = order.id + ':' + order.version;
    const nextGeneration = (detailGeneration.current.get(key) ?? 0) + 1;
    detailGeneration.current.set(key, nextGeneration);
    detailAbort.current.get(key)?.abort();
    const controller = new AbortController();
    detailAbort.current.set(key, controller);
    setMessage('');
    try {
      const result = await fetchWosV1({
        method: 'GET',
        query: '?view=office&orderId=' + encodeURIComponent(order.id),
        signal: controller.signal,
      });
      if (controller.signal.aborted
        || detailGeneration.current.get(key) !== nextGeneration) return;
      const data = result.data && typeof result.data === 'object'
        ? result.data as Record<string, unknown>
        : null;
      const detail = data?.detail && typeof data.detail === 'object'
        ? data.detail as OfficeDetail
        : null;
      if (!result.ok || result.code !== 'OK' || !detail
        || detail.order.version !== order.version
        || detail.order.version_label !== order.version_label) {
        setMessage('详情版本不一致，拒绝显示旧缓存。');
        return;
      }
      setDetails(current => ({ ...current, [key]: detail }));
    } catch {
      if (!controller.signal.aborted
        && detailGeneration.current.get(key) === nextGeneration) {
        setMessage('详情读取失败，未显示缓存。');
      }
    } finally {
      if (detailAbort.current.get(key) === controller) {
        detailAbort.current.delete(key);
      }
    }
  }

  return (
    <section className="mb-6 space-y-4 rounded-lg border border-slate-300 bg-white p-4">
      <header className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 className="text-sm font-semibold text-gray-950">正式订单与退回待办</h2>
          <p className="mt-1 text-xs text-gray-600">
            读取当前组织订单、退回原因和新版本；修订与重新提交均以数据库当前版本为准。
          </p>
        </div>
        <button type="button" onClick={() => { void refresh(); }} disabled={loading}
          className="min-h-11 rounded-md border border-gray-300 px-3 py-2 text-xs font-medium disabled:opacity-50">
          {loading ? '读取中...' : '刷新正式订单'}
        </button>
      </header>
      {!writeEnabled && (
        <p role="status" className="rounded-md border border-amber-200 bg-amber-50 p-3 text-xs text-amber-950">
          正式写入开关关闭。订单和退回原因可读取，修订与重提按钮保持禁用。
        </p>
      )}
      {message && <p role="alert" className="rounded-md bg-red-50 p-3 text-xs text-red-800">{message}</p>}
      {!loading && !message && items.length === 0 && (
        <p className="text-xs text-gray-600">当前组织没有活动正式订单。</p>
      )}
      <div className="space-y-3">
        {items.map(order => {
          const key = order.id + ':' + order.version;
          const detail = details[key];
          const spareRate = calculateProductionSpareRate(
            order.requested_quantity,
            order.incoming_material_quantity,
          );
          return (
            <article key={key} className="rounded-md border border-gray-200 p-3 text-xs">
              <div className="flex flex-wrap items-start justify-between gap-2">
                <div>
                  <p className="font-semibold text-gray-950">
                    {order.order_number} · {order.product_name}
                  </p>
                  <p className="mt-1 text-gray-600">
                    {order.customer_name_snapshot} · {order.version_label} / v{order.version}
                  </p>
                  <p className="mt-1 text-gray-600">
                    订单 {order.requested_quantity} 件 ·
                    {' '}来料 {order.incoming_material_quantity === null
                      ? '历史订单未记录来料数量'
                      : `${order.incoming_material_quantity} 件`}
                  </p>
                  {spareRate && (
                    <p className={`mt-1 font-medium ${
                      spareRate.status === 'NORMAL'
                        ? 'text-emerald-700'
                        : spareRate.status === 'WARNING'
                          ? 'text-yellow-800'
                          : 'text-red-700'
                    }`}>
                      额外备品率 {spareRate.ratePercent}%
                    </p>
                  )}
                  <p className="mt-1 text-gray-600">
                    花膜 {order.film_quantity ?? '未记录'}
                    {' '}{order.film_quantity_unit ?? ''} ·
                    {' '}夹具 {order.fixture_arrival_status === 'ARRIVED'
                      ? '已到位' : order.fixture_arrival_status === 'EXPECTED'
                        ? `预计 ${order.fixture_expected_date ?? '日期未记录'}`
                        : '未记录'} ·
                    {' '}胶轮 {order.roller_required ? '需要' : '不需要'}
                  </p>
                  {order.schedule_summary && (
                    <p className="mt-1 font-medium text-emerald-800">
                      已排产 V{order.schedule_summary.revision} ·
                      {' '}{order.schedule_summary.machineName} ·
                      {' '}{formatDateTime(order.schedule_summary.scheduledStart)}
                      {' '}至 {formatDateTime(order.schedule_summary.scheduledEnd)}
                      {' '}· {order.schedule_summary.workingDayCount} 个工作日
                      {' '}· {order.schedule_summary.estimatedHours} 有效工时
                      {' '}· {order.schedule_summary.segmentCount} 个片段
                      {' '}· 主生产人 {order.schedule_summary.primaryWorkerName}
                    </p>
                  )}
                </div>
                <span className={`rounded-full border px-2 py-1 font-medium ${workflowStatusTone(order.workflow_status)}`}>
                  {workflowStatusLabel(order.workflow_status)}
                </span>
              </div>
              {order.workflow_status !== 'DRAFT' && (
                <ProductionStageProgress
                  workflowStatus={order.workflow_status}
                  originStatus={order.status_origin}
                  compact
                />
              )}
              <button type="button" onClick={() => { void openDetail(order); }}
                className="mt-3 min-h-11 rounded-md border border-gray-300 px-3 py-2 font-medium">
                查看当前版本、退回原因与图片缺口
              </button>
              {detail && (
                <section className="mt-3 space-y-3">
                  {detail.returnReasons.length > 0 && (
                    <ul className="list-disc space-y-1 rounded-md bg-red-50 p-3 pl-6 text-red-900">
                      {detail.returnReasons.map((reason, index) => (
                        <li key={reason.openedAt + ':' + index}>
                          {reason.reason} · {reason.openedAt}
                        </li>
                      ))}
                    </ul>
                  )}
                  <p className="rounded-md bg-slate-50 p-3 text-slate-800">
                    当前私有图片 Proof：{detail.currentPrivateProofState}；
                    当前图片记录 {detail.images.length} 条；canStart=false。
                  </p>
                  <ProductionAssignmentPanel
                    order={order}
                    surface="office"
                    writeEnabled={writeEnabled}
                    onChanged={() => { void refresh(); }}
                  />
                  {m2 && ['WAITING_MATERIAL', 'READINESS_CHECK'].includes(
                    order.workflow_status,
                  ) && (
                    <ProductionM2Workbench
                      surface="office"
                      order={order}
                      detail={detail}
                      writeEnabled={writeEnabled && m2.writesEnabled}
                      adapter={m2.adapter}
                      onSuccess={() => { void refresh(); }}
                    />
                  )}
                  {order.workflow_status === 'NEEDS_INFORMATION' && (
                    <CorrectionEditor
                      order={order}
                      images={detail.images}
                      deliveryBatches={detail.deliveryBatches}
                      writeEnabled={writeEnabled}
                      onSaved={() => { void refresh(); }}
                    />
                  )}
                </section>
              )}
            </article>
          );
        })}
      </div>
      {nextCursor && (
        <button type="button" onClick={() => { void loadMore(); }} disabled={loading}
          className="min-h-11 rounded-md border border-gray-300 px-4 py-2 text-xs font-medium disabled:opacity-50">
          {loading ? '读取中...' : '加载更多正式订单'}
        </button>
      )}
    </section>
  );
}
