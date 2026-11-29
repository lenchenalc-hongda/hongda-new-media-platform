'use client';

import React from 'react';
import { useRef, useState, type ChangeEvent } from 'react';
import { createClient } from '@/lib/supabase/client';
import type { NormalizedProductionOrderDraft } from '@/lib/workshop-orders/office-entry';
import {
  WOS_V1_IMAGE_CATEGORIES,
  WOS_V1_IMAGE_CATEGORY_SLUGS,
} from '@/lib/workshop-orders/production-app-contract';
import {
  fetchWosV1,
  isWosV1VerifiedOperation,
  uploadAndVerifyWosV1Image,
} from '@/lib/workshop-orders/production-app-client';
import {
  isWosManufacturingSelectionConsistent,
  type WosManufacturingProjectSelection,
} from '@/lib/workshop-orders/manufacturing-projects';

type WosV1ImageCategory = (typeof WOS_V1_IMAGE_CATEGORIES)[number];
const productionOrderSessionKey = 'wos-v1-production-order-session-v1';
const productionOrderSessionTtlMs = 24 * 60 * 60 * 1000;
const categoryLabels: Record<WosV1ImageCategory, string> = {
  PRODUCT: '产品图片',
  FILM_PATTERN: '花膜图案',
  CUSTOMER_APPROVED_SAMPLE: '客户确认样',
  SIGNED_SAMPLE: '大货签样',
};

interface ProductionOrderWorkflowSession {
  readonly createRequestId: string;
  readonly submitRequestId: string;
  readonly orderId: string;
  readonly imageIds: Partial<Record<WosV1ImageCategory, string>>;
  readonly manufacturingProjectId?: string;
  readonly manufacturingVariantId?: string;
  readonly savedAt: number;
}

function readProductionOrderWorkflowSession(): ProductionOrderWorkflowSession | null {
  if (typeof window === 'undefined') return null;
  try {
    const value = window.sessionStorage.getItem(productionOrderSessionKey);
    if (!value) return null;
    const parsed = JSON.parse(value) as Partial<ProductionOrderWorkflowSession>;
    if (typeof parsed.createRequestId !== 'string'
      || typeof parsed.submitRequestId !== 'string'
      || typeof parsed.orderId !== 'string'
      || typeof parsed.savedAt !== 'number'
      || Date.now() - parsed.savedAt > productionOrderSessionTtlMs) {
      window.sessionStorage.removeItem(productionOrderSessionKey);
      return null;
    }
    return {
      createRequestId: parsed.createRequestId,
      submitRequestId: parsed.submitRequestId,
      orderId: parsed.orderId,
      imageIds: parsed.imageIds && typeof parsed.imageIds === 'object'
        ? parsed.imageIds
        : {},
      manufacturingProjectId: parsed.manufacturingProjectId,
      manufacturingVariantId: parsed.manufacturingVariantId,
      savedAt: parsed.savedAt,
    };
  } catch {
    window.sessionStorage.removeItem(productionOrderSessionKey);
    return null;
  }
}

function writeProductionOrderWorkflowSession(
  session: Omit<ProductionOrderWorkflowSession, 'savedAt'>,
): void {
  if (typeof window === 'undefined') return;
  window.sessionStorage.setItem(productionOrderSessionKey, JSON.stringify({
    ...session,
    savedAt: Date.now(),
  }));
}

function clearProductionOrderWorkflowSession(): void {
  if (typeof window !== 'undefined') {
    window.sessionStorage.removeItem(productionOrderSessionKey);
  }
}

function draftMatchesOrder(
  row: Record<string, unknown>,
  draft: NormalizedProductionOrderDraft,
  selection: WosManufacturingProjectSelection | null,
): boolean {
  const nullable = (value: unknown) =>
    value === undefined || value === null || value === '' ? null : value;
  return row.customer_name_snapshot === draft.customerName
    && nullable(row.project_name_snapshot) === nullable(draft.projectName)
    && row.product_name === draft.productName
    && nullable(row.manufacturing_project_id)
      === selection?.projectId
    && nullable(row.manufacturing_variant_id)
      === selection?.variantId
    && nullable(row.manufacturing_spec_revision_id)
      === selection?.specRevisionId
    && row.priority === draft.priority
    && row.is_urgent === draft.isUrgent
    && row.requested_quantity === draft.requestedQuantity
    && row.incoming_material_quantity === draft.incomingMaterialQuantity
    && row.current_batch_quantity === draft.currentBatchQuantity
    && nullable(row.planned_ship_date) === nullable(draft.plannedShipDate)
    && row.split_delivery === draft.splitDelivery
    && row.product_material === draft.productMaterial
    && nullable(row.surface_treatment) === nullable(draft.surfaceTreatment)
    && nullable(row.pattern_scope) === nullable(draft.patternScope)
    && nullable(row.seam_tolerance) === nullable(draft.seamTolerance)
    && nullable(row.position_reference) === nullable(draft.positionReference)
    && nullable(row.customer_acceptance_standard)
      === nullable(draft.customerAcceptanceStandard)
    && nullable(row.material_notes) === nullable(draft.materialNotes)
    && nullable(row.film_spec_notes) === nullable(draft.filmSpecNotes)
    && nullable(row.fixture_notes) === nullable(draft.fixtureNotes)
    && nullable(row.packaging_method) === nullable(draft.packagingMethod)
    && nullable(row.carton_quantity) === nullable(draft.cartonQuantity)
    && nullable(row.label_marking_rule) === nullable(draft.labelMarkingRule);
}

export default function ProductionOfficeWorkflow({
  draft,
  valid,
  writeEnabled,
  manufacturingSelection,
  onOrderNumberCreated,
}: {
  readonly draft: NormalizedProductionOrderDraft;
  readonly valid: boolean;
  readonly writeEnabled: boolean;
  readonly manufacturingSelection: WosManufacturingProjectSelection | null;
  readonly onOrderNumberCreated?: (orderNumber: string) => void;
}) {
  const [files, setFiles] = useState<
    Partial<Record<WosV1ImageCategory, File>>
  >({});
  const [note, setNote] = useState(
    'Office confirms the four current production images and the submitted production requirements.',
  );
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const [createdOrderId, setCreatedOrderId] = useState('');
  const [createdOrderNumber, setCreatedOrderNumber] = useState('');
  const [initialSession] = useState(readProductionOrderWorkflowSession);
  const requestRef = useRef<{
    createRequestId: string;
    submitRequestId: string;
    orderId: string;
    imageIds: Partial<Record<WosV1ImageCategory, string>>;
    manufacturingProjectId?: string;
    manufacturingVariantId?: string;
  }>({
    createRequestId: initialSession?.createRequestId ?? crypto.randomUUID(),
    submitRequestId: initialSession?.submitRequestId ?? crypto.randomUUID(),
    orderId: initialSession?.orderId ?? '',
    imageIds: initialSession?.imageIds ?? {},
    manufacturingProjectId: initialSession?.manufacturingProjectId,
    manufacturingVariantId: initialSession?.manufacturingVariantId,
  });
  const existingImageIdsRef = useRef<
    Partial<Record<WosV1ImageCategory, string>>
  >({});

  function persistRequestSession(): void {
    writeProductionOrderWorkflowSession({
      createRequestId: requestRef.current.createRequestId,
      submitRequestId: requestRef.current.submitRequestId,
      orderId: requestRef.current.orderId,
      imageIds: requestRef.current.imageIds,
      manufacturingProjectId: requestRef.current.manufacturingProjectId,
      manufacturingVariantId: requestRef.current.manufacturingVariantId,
    });
  }

  function selectFile(
    category: WosV1ImageCategory,
    event: ChangeEvent<HTMLInputElement>,
  ): void {
    const file = event.target.files?.[0];
    setFiles(current => ({ ...current, [category]: file }));
    setMessage('');
  }

  async function submit(): Promise<void> {
    if (busy) return;
    setMessage('');
    const priority = draft.priority;
    const requestedQuantity = draft.requestedQuantity;
    const incomingMaterialQuantity = draft.incomingMaterialQuantity;
    const currentBatchQuantity = draft.currentBatchQuantity;
    if (!valid || !priority || !requestedQuantity
      || incomingMaterialQuantity === null || !currentBatchQuantity) {
      setMessage('请先完成生产订单必填资料检查。');
      return;
    }
    if (!manufacturingSelection
      || !isWosManufacturingSelectionConsistent(manufacturingSelection)
      || draft.customerName !== manufacturingSelection.customerName
      || draft.projectName !== manufacturingSelection.projectName
      || draft.productName !== manufacturingSelection.variantName) {
      setMessage('请先选择有效的 CPC 客户、独立加工项目、产品款式和已确认规格。');
      return;
    }
    if (draft.versionLabel !== 'V1') {
      setMessage('第一期正式创建固定为 V1；版本号不能在此步骤静默改写。');
      return;
    }
    if (draft.splitDelivery || draft.followUpBatchPlan) {
      setMessage('第一期数据库不支持保存后续批次计划；请关闭分批交付后再提交。');
      return;
    }
    if (requestRef.current.orderId
      && (requestRef.current.manufacturingProjectId
        !== manufacturingSelection.projectId
        || requestRef.current.manufacturingVariantId
          !== manufacturingSelection.variantId)) {
      requestRef.current = {
        createRequestId: crypto.randomUUID(),
        submitRequestId: crypto.randomUUID(),
        orderId: '',
        imageIds: {},
        manufacturingProjectId: manufacturingSelection.projectId,
        manufacturingVariantId: manufacturingSelection.variantId,
      };
      setCreatedOrderId('');
      setCreatedOrderNumber('');
      clearProductionOrderWorkflowSession();
    }
    requestRef.current.manufacturingProjectId = manufacturingSelection.projectId;
    requestRef.current.manufacturingVariantId = manufacturingSelection.variantId;
    persistRequestSession();
    if (note.trim().length < 10 || note.length > 2000) {
      setMessage('办公室齐套确认说明必须为 10 至 2000 字。');
      return;
    }
    setBusy(true);
    try {
      const supabase = createClient();
      if (!supabase) throw new Error('DATABASE_UNAVAILABLE');
      const auth = await supabase.auth.getUser();
      if (auth.error || !auth.data.user?.id) throw new Error('UNAUTHENTICATED');
      const profile = await supabase.from('profiles')
        .select('id,org_id,role,is_active')
        .eq('user_id', auth.data.user.id)
        .eq('is_active', true)
        .maybeSingle();
      if (profile.error || !profile.data
        || !['admin', 'manager', 'sales'].includes(profile.data.role)
        || typeof profile.data.id !== 'string'
        || typeof profile.data.org_id !== 'string') {
        throw new Error('FORBIDDEN');
      }

      let orderId = requestRef.current.orderId || createdOrderId;
      if (!orderId) {
        setMessage('正在核对是否已有相同资料和请求上下文对应的数据库 DRAFT。');
        const existing = await fetchWosV1({
          method: 'GET',
          query: '?view=office',
        });
        if (!existing.ok || existing.code !== 'OK') {
          throw new Error('DRAFT_RECOVERY_UNAVAILABLE');
        }
        const existingData = existing.data
          && typeof existing.data === 'object'
          ? existing.data as Record<string, unknown>
          : null;
        const payloadMatches = Array.isArray(existingData?.items)
          ? existingData.items.filter(value => {
              const row = value && typeof value === 'object'
                ? value as Record<string, unknown>
                : null;
              return row !== null
                && draftMatchesOrder(row, draft, manufacturingSelection);
            }) as Record<string, unknown>[]
          : [];
        if (payloadMatches.length > 1) {
          throw new Error('DRAFT_PAYLOAD_AMBIGUOUS');
        }
        const persisted = payloadMatches[0];
        if (persisted
          && persisted.workflow_status !== 'DRAFT'
          && ['SUBMITTED', 'WORKSHOP_REVIEW', 'NEEDS_INFORMATION', 'WAITING_MATERIAL']
            .includes(String(persisted.workflow_status))) {
          if (typeof persisted.id === 'string') {
            requestRef.current.orderId = persisted.id;
            setCreatedOrderId(persisted.id);
          }
          if (typeof persisted.order_number === 'string') {
            setCreatedOrderNumber(persisted.order_number);
            onOrderNumberCreated?.(persisted.order_number);
          }
          setMessage(
            '数据库已存在与当前资料完全一致且已提交的订单，状态为 '
            + String(persisted.workflow_status)
            + '，正式编号为 ' + String(persisted.order_number ?? '')
            + '。本次不会重复创建或重复上传。',
          );
          return;
        }
        const matching = payloadMatches.filter(row =>
          row.workflow_status === 'DRAFT'
          && row.version === 1
          && row.version_label === 'V1');
        if (payloadMatches.length === 1
          && payloadMatches[0].workflow_status === 'DRAFT'
          && matching.length !== 1) {
          throw new Error('DRAFT_PAYLOAD_MISMATCH');
        }
        const recovered = matching[0];
        if (typeof recovered?.id === 'string') {
          orderId = recovered.id;
          requestRef.current.orderId = orderId;
          requestRef.current.manufacturingProjectId =
            manufacturingSelection.projectId;
          requestRef.current.manufacturingVariantId =
            manufacturingSelection.variantId;
          setCreatedOrderId(orderId);
          if (typeof recovered.order_number === 'string') {
            setCreatedOrderNumber(recovered.order_number);
            onOrderNumberCreated?.(recovered.order_number);
          }
          setMessage(
            '已恢复此前已提交但响应中断的同一张 DRAFT 订单'
            + (typeof recovered.order_number === 'string'
              ? '，正式编号为 ' + recovered.order_number
              : '')
            + '。',
          );
          persistRequestSession();
          const recoveredDetail = await fetchWosV1({
            method: 'GET',
            query: '?view=office&orderId=' + encodeURIComponent(orderId),
          });
          const detailData = recoveredDetail.data
            && typeof recoveredDetail.data === 'object'
            ? recoveredDetail.data as Record<string, unknown>
            : null;
          const detail = detailData?.detail && typeof detailData.detail === 'object'
            ? detailData.detail as Record<string, unknown>
            : null;
          if (!recoveredDetail.ok || recoveredDetail.code !== 'OK'
            || !detail || !Array.isArray(detail.images)) {
            throw new Error('DRAFT_IMAGE_RECOVERY_UNAVAILABLE');
          }
          const seen = new Set<string>();
          for (const value of detail.images) {
            const image = value && typeof value === 'object'
              ? value as Record<string, unknown>
              : null;
            const category = image?.category;
            const id = image?.id;
            if (typeof category !== 'string' || typeof id !== 'string'
              || !(WOS_V1_IMAGE_CATEGORIES as readonly string[]).includes(category)
              || seen.has(category)
              || image?.image_status !== 'READY'
              || image?.version_label !== 'V1') {
              throw new Error('DRAFT_IMAGE_SET_CONFLICT');
            }
            seen.add(category);
            existingImageIdsRef.current[category as WosV1ImageCategory] = id;
            requestRef.current.imageIds[category as WosV1ImageCategory] = id;
          }
          persistRequestSession();
        }
      }
      if (!orderId) {
        setMessage('正在创建数据库 DRAFT 订单。');
        const created = await fetchWosV1({
          method: 'POST',
          body: {
            operation: 'CREATE_ORDER',
            requestId: requestRef.current.createRequestId,
            payload: {
              customerId: manufacturingSelection.customerId,
              customerNameSnapshot: manufacturingSelection.customerName,
              projectNameSnapshot: manufacturingSelection.projectName,
              manufacturingProjectId: manufacturingSelection.projectId,
              manufacturingVariantId: manufacturingSelection.variantId,
              manufacturingSpecRevisionId:
                manufacturingSelection.specRevisionId,
              productName: draft.productName,
              priority,
              isUrgent: draft.isUrgent,
              requestedQuantity,
              incomingMaterialQuantity,
              currentBatchQuantity,
              plannedShipDate: draft.plannedShipDate ?? undefined,
              splitDelivery: draft.splitDelivery,
              productMaterial: draft.productMaterial,
              surfaceTreatment: draft.surfaceTreatment ?? undefined,
              patternScope: draft.patternScope ?? undefined,
              seamTolerance: draft.seamTolerance ?? undefined,
              positionReference: draft.positionReference ?? undefined,
              customerAcceptanceStandard:
                draft.customerAcceptanceStandard ?? undefined,
              materialNotes: draft.materialNotes ?? undefined,
              filmSpecNotes: draft.filmSpecNotes ?? undefined,
              fixtureNotes: draft.fixtureNotes ?? undefined,
              packagingMethod: draft.packagingMethod ?? undefined,
              cartonQuantity: draft.cartonQuantity ?? undefined,
              labelMarkingRule: draft.labelMarkingRule ?? undefined,
            },
          },
        });
        if (!isWosV1VerifiedOperation(created, 'CREATE_ORDER')) {
          throw new Error(created.code);
        }
        const result = created.data as {
          result?: {
            orderId?: string;
            orderNumber?: string;
            versionLabel?: string;
          };
        };
        orderId = result.result?.orderId ?? '';
        const orderNumber = result.result?.orderNumber ?? '';
        if (!orderId
          || !/^WOS-\d{8}-[0-9A-F]{12}$/.test(orderNumber)
          || result.result?.versionLabel !== 'V1') {
          throw new Error('CREATE_RESULT_UNVERIFIED');
        }
        requestRef.current.orderId = orderId;
        requestRef.current.manufacturingProjectId =
          manufacturingSelection.projectId;
        requestRef.current.manufacturingVariantId =
          manufacturingSelection.variantId;
        setCreatedOrderId(orderId);
        setCreatedOrderNumber(orderNumber);
        onOrderNumberCreated?.(orderNumber);
        persistRequestSession();
      }

      const missingFiles = WOS_V1_IMAGE_CATEGORIES.filter(category =>
        !existingImageIdsRef.current[category]
        && files[category]?.type !== 'image/png');
      if (missingFiles.length > 0) {
        throw new Error('FOUR_CURRENT_IMAGES_REQUIRED');
      }

      for (const category of WOS_V1_IMAGE_CATEGORIES) {
        const recoveredImageId = existingImageIdsRef.current[category];
        if (recoveredImageId) {
          requestRef.current.imageIds[category] = recoveredImageId;
          continue;
        }
        const file = files[category];
        if (!file) throw new Error('FOUR_CURRENT_IMAGES_REQUIRED');
        const imageId = existingImageIdsRef.current[category]
          ?? requestRef.current.imageIds[category]
          ?? crypto.randomUUID();
        requestRef.current.imageIds[category] = imageId;
        persistRequestSession();
        setMessage(`正在验证 ${categoryLabels[category]} 的私有原始字节与 SHA-256。`);
        const verified = await uploadAndVerifyWosV1Image({
          client: supabase,
          organizationId: profile.data.org_id,
          orderId,
          versionLabel: 'V1',
          imageId,
          category,
          file,
        });
        if (!verified.ok) throw new Error(verified.code);
      }

      setMessage('正在提交办公室四图齐套确认。');
      const confirmed = await fetchWosV1({
        method: 'POST',
        body: {
          operation: 'CONFIRM_OFFICE',
          orderId,
          expectedVersion: 1,
          expectedLabel: 'V1',
          note,
        },
      });
      if (!isWosV1VerifiedOperation(confirmed, 'CONFIRM_OFFICE')) {
        throw new Error(confirmed.code);
      }

      setMessage('正在执行原子提交并等待持久 Inbox 回执。');
      const submitted = await fetchWosV1({
        method: 'POST',
        body: {
          operation: 'SUBMIT_ORDER',
          orderId,
          expectedVersion: 1,
          expectedLabel: 'V1',
          requestId: requestRef.current.submitRequestId,
        },
      });
      if (!isWosV1VerifiedOperation(submitted, 'SUBMIT_ORDER')) {
        throw new Error(submitted.code);
      }
      clearProductionOrderWorkflowSession();
      setMessage('数据库已确认提交，车间 Inbox 已生成。旧图片或旧版本不会显示为当前有效。');
    } catch (caught) {
      const code = caught instanceof Error ? caught.message : 'UNKNOWN';
      setMessage(
        '事务未确认：' + code
        + '。不要修改本次订单内容；原样重试会复用已保留的请求 ID。',
      );
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="space-y-4 rounded-lg border border-emerald-300 bg-emerald-50 p-4"
      aria-label="正式订单创建、图片验证与提交">
      <div>
        <h2 className="text-sm font-semibold text-emerald-950">正式订单图片与原子提交</h2>
        <p className="mt-1 text-xs leading-5 text-emerald-900">
          图片由独立 Edge 服务验证真实 PNG 字节、SHA-256 和 Storage 对象版本；
          只有数据库 Proof 成功后才能登记当前版本图片。
        </p>
      </div>
      <div className="grid gap-3 sm:grid-cols-2">
        {WOS_V1_IMAGE_CATEGORIES.map(category => (
          <label key={category} className="rounded-md border border-emerald-200 bg-white p-3 text-xs font-medium text-gray-800">
            {categoryLabels[category]}
            <span className="ml-1 text-gray-500">
              ({WOS_V1_IMAGE_CATEGORY_SLUGS[category]})
            </span>
            <input
              type="file"
              accept="image/png"
              disabled={busy || !writeEnabled}
              onChange={event => selectFile(category, event)}
              className="mt-2 block w-full text-xs"
            />
          </label>
        ))}
      </div>
      <label className="block text-xs font-medium text-gray-800">
        办公室齐套确认说明
        <textarea
          rows={3}
          value={note}
          maxLength={2000}
          disabled={busy || !writeEnabled}
          onChange={event => { setNote(event.target.value); setMessage(''); }}
          className="mt-1 w-full rounded-md border border-gray-300 p-2 text-sm disabled:bg-gray-100"
        />
      </label>
      <button
        type="button"
        onClick={() => { void submit(); }}
        disabled={busy || !writeEnabled}
        className="min-h-11 rounded-md bg-emerald-900 px-4 py-2 text-sm font-semibold text-white disabled:opacity-50"
      >
        {busy ? '验证并提交数据库中...' : '创建、验证四图并正式提交'}
      </button>
      {!writeEnabled && (
        <p role="status" className="rounded-md border border-amber-200 bg-amber-50 p-3 text-xs text-amber-950">
          正式写入开关关闭。当前不执行数据库写入或私有图片验证。
        </p>
      )}
      {message && <p role="status" className="break-words text-xs text-emerald-950">{message}</p>}
      {createdOrderId && (
        <p className="break-all text-xs text-emerald-900">订单 ID：{createdOrderId}</p>
      )}
      {createdOrderNumber && (
        <div className="flex flex-wrap items-center gap-2 rounded-md border border-emerald-200 bg-white p-3">
          <span className="break-all text-xs font-semibold text-emerald-950">
            正式订单编号：{createdOrderNumber}
          </span>
          <button
            type="button"
            className="min-h-9 rounded-md border border-emerald-300 px-3 text-xs font-medium text-emerald-900"
            onClick={() => {
              void navigator.clipboard?.writeText(createdOrderNumber);
            }}
          >
            复制编号
          </button>
        </div>
      )}
      <p className="text-xs text-red-800">
        canStart=false。提交后进入车间接单和资料退回流程，不会自动开工。
      </p>
    </section>
  );
}
