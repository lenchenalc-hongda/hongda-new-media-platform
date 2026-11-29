'use client';

import React from 'react';
import { useEffect, useRef, useState, type ChangeEvent } from 'react';
import { createClient } from '@/lib/supabase/client';
import type { NormalizedProductionOrderDraft } from '@/lib/workshop-orders/office-entry';
import {
  WOS_V1_IMAGE_CATEGORIES,
  WOS_V1_IMAGE_CATEGORY_SLUGS,
} from '@/lib/workshop-orders/production-app-contract';
import {
  fetchWosV1,
  isWosV1VerifiedOperation,
  removeWosV1DraftImage,
  uploadAndVerifyWosV1Image,
  uploadWosV1AdditionalImage,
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

interface AdditionalImageDraft {
  readonly localId: string;
  readonly requestId: string;
  readonly file: File | null;
  readonly previewUrl: string | null;
  readonly imageId: string | null;
  readonly storagePath: string | null;
  readonly registered: boolean;
  caption: string;
}

function LocalFilePreview({
  file,
  alt,
}: {
  readonly file: File;
  readonly alt: string;
}) {
  const [url, setUrl] = useState('');

  useEffect(() => {
    const next = URL.createObjectURL(file);
    setUrl(next);
    return () => URL.revokeObjectURL(next);
  }, [file]);

  if (!url) return null;
  return (
    <button
      type="button"
      onClick={() => window.open(url, '_blank', 'noopener,noreferrer')}
      className="shrink-0 overflow-hidden rounded border"
      aria-label={`查看${alt}原图`}
    >
      <img src={url} alt={alt} className="h-16 w-16 object-cover" />
    </button>
  );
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

function deliveryBatchesMatchDraft(
  detail: Record<string, unknown>,
  draft: NormalizedProductionOrderDraft,
): boolean {
  if (!Array.isArray(detail.deliveryBatches)) return false;
  const persisted = detail.deliveryBatches
    .map(value => value && typeof value === 'object'
      ? value as Record<string, unknown>
      : null)
    .filter((value): value is Record<string, unknown> => value !== null)
    .sort((left, right) =>
      Number(left.batchNumber ?? left.batch_number)
      - Number(right.batchNumber ?? right.batch_number));
  if (persisted.length !== draft.deliveryBatches.length) return false;
  return persisted.every((batch, index) => {
    const expected = draft.deliveryBatches[index];
    return Number(batch.batchNumber ?? batch.batch_number)
        === expected?.batchNumber
      && Number(batch.quantity ?? batch.batch_quantity)
        === expected.quantity
      && (batch.plannedShipDate ?? batch.planned_ship_date)
        === expected.plannedShipDate;
  });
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
    && nullable(row.incoming_material_arrival_date)
      === nullable(draft.incomingMaterialArrivalDate)
    && nullable(row.incoming_material_arrival_status)
      === nullable(draft.incomingMaterialArrivalStatus)
    && nullable(row.film_quantity) === nullable(draft.filmQuantity)
    && nullable(row.film_quantity_unit) === nullable(draft.filmQuantityUnit)
    && nullable(row.film_arrival_date) === nullable(draft.filmArrivalDate)
    && nullable(row.film_arrival_status) === nullable(draft.filmArrivalStatus)
    && nullable(row.fixture_arrival_status)
      === nullable(draft.fixtureArrivalStatus)
    && nullable(row.fixture_expected_date)
      === nullable(draft.fixtureExpectedDate)
    && row.roller_required === draft.rollerRequired
    && nullable(row.roller_arrival_status)
      === nullable(draft.rollerArrivalStatus)
    && nullable(row.roller_expected_date)
      === nullable(draft.rollerExpectedDate)
    && row.current_batch_quantity === draft.currentBatchQuantity
    && nullable(row.planned_ship_date) === nullable(draft.plannedShipDate)
    && row.split_delivery === draft.splitDelivery
    && row.product_material === draft.productMaterial
    && nullable(row.surface_treatment) === nullable(draft.surfaceTreatment)
    && nullable(row.pattern_scope) === nullable(draft.patternScope)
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
  const [fileResetKeys, setFileResetKeys] = useState<Record<string, number>>({});
  const [recoveredImages, setRecoveredImages] = useState<
    Partial<Record<WosV1ImageCategory, string>>
  >({});
  const [recoveredPreviewUrls, setRecoveredPreviewUrls] = useState<
    Partial<Record<WosV1ImageCategory, string>>
  >({});
  const [additionalImages, setAdditionalImages] = useState<
    readonly AdditionalImageDraft[]
  >([]);
  const [submitted, setSubmitted] = useState(false);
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

  function clearSelectedFile(category: WosV1ImageCategory): void {
    setFiles(current => ({ ...current, [category]: undefined }));
    setFileResetKeys(current => ({
      ...current,
      [category]: (current[category] ?? 0) + 1,
    }));
    setMessage('');
  }

  async function recoverImagesFromDetail(
    detail: Record<string, unknown>,
  ): Promise<void> {
    if (!Array.isArray(detail.images)) {
      throw new Error('DRAFT_IMAGE_RECOVERY_UNAVAILABLE');
    }
    const client = createClient();
    if (!client) throw new Error('DRAFT_IMAGE_RECOVERY_UNAVAILABLE');
    const nextImageIds: Partial<Record<WosV1ImageCategory, string>> = {};
    const nextPreviewUrls: Partial<Record<WosV1ImageCategory, string>> = {};
    const recoveredAdditional: AdditionalImageDraft[] = [];
    const seenCategories = new Set<string>();

    for (const value of detail.images) {
      const image = value && typeof value === 'object'
        ? value as Record<string, unknown>
        : null;
      const category = image?.category;
      const id = image?.id;
      const storagePath = image?.storage_path;
      if (typeof category !== 'string' || typeof id !== 'string') {
        throw new Error('DRAFT_IMAGE_SET_CONFLICT');
      }
      if (image?.image_status !== 'READY'
        || image?.version_label !== 'V1'
        || (image?.superseded_at !== null
          && image?.superseded_at !== undefined)) {
        continue;
      }
      if (typeof storagePath !== 'string') {
        throw new Error('DRAFT_IMAGE_SET_CONFLICT');
      }
      if (category === 'OTHER') {
        if (recoveredAdditional.length >= 12
          || seenCategories.has('OTHER:' + id)) {
          throw new Error('DRAFT_ADDITIONAL_IMAGE_SET_CONFLICT');
        }
        seenCategories.add('OTHER:' + id);
        const signed = await client.storage.from('wos-private')
          .createSignedUrl(storagePath, 10 * 60);
        recoveredAdditional.push({
          localId: crypto.randomUUID(),
          requestId: crypto.randomUUID(),
          file: null,
          previewUrl: signed.data?.signedUrl ?? null,
          imageId: id,
          storagePath,
          registered: true,
          caption: typeof image.caption === 'string' ? image.caption : '',
        });
        continue;
      }
      if (!(WOS_V1_IMAGE_CATEGORIES as readonly string[]).includes(category)
        || seenCategories.has(category)) {
        throw new Error('DRAFT_IMAGE_SET_CONFLICT');
      }
      seenCategories.add(category);
      nextImageIds[category as WosV1ImageCategory] = id;
      const signed = await client.storage.from('wos-private')
        .createSignedUrl(storagePath, 10 * 60);
      if (signed.data?.signedUrl) {
        nextPreviewUrls[category as WosV1ImageCategory] =
          signed.data.signedUrl;
      }
    }

    existingImageIdsRef.current = nextImageIds;
    requestRef.current.imageIds = nextImageIds;
    setRecoveredImages(nextImageIds);
    setRecoveredPreviewUrls(nextPreviewUrls);
    setAdditionalImages(recoveredAdditional);
    persistRequestSession();
  }

  async function fetchOrderDetail(
    orderId: string,
  ): Promise<Record<string, unknown>> {
    const result = await fetchWosV1({
      method: 'GET',
      query: '?view=office&orderId=' + encodeURIComponent(orderId),
    });
    const data = result.data && typeof result.data === 'object'
      ? result.data as Record<string, unknown>
      : null;
    const detail = data?.detail && typeof data.detail === 'object'
      ? data.detail as Record<string, unknown>
      : null;
    if (!result.ok || result.code !== 'OK' || !detail) {
      throw new Error('DRAFT_IMAGE_RECOVERY_UNAVAILABLE');
    }
    return detail;
  }

  useEffect(() => {
    const orderId = initialSession?.orderId;
    if (!orderId) return;
    let active = true;
    void fetchWosV1({
      method: 'GET',
      query: '?view=office&orderId=' + encodeURIComponent(orderId),
    }).then(async result => {
      const data = result.data && typeof result.data === 'object'
        ? result.data as Record<string, unknown>
        : null;
      const detail = data?.detail && typeof data.detail === 'object'
        ? data.detail as Record<string, unknown>
        : null;
      if (!active) return;
      if (!result.ok || result.code !== 'OK' || !detail) {
        setMessage('已保留的草稿图片暂时无法恢复，请重新登录后再试。');
        return;
      }
      await recoverImagesFromDetail(detail);
    }).catch(() => {
      if (active) {
        setMessage('已保留的草稿图片恢复失败，请重新登录后再试。');
      }
    });
    return () => {
      active = false;
    };
  }, [initialSession?.orderId]);

  function resetWorkflowForNewBinding(): void {
    for (const image of additionalImages) {
      if (image.previewUrl?.startsWith('blob:')) {
        URL.revokeObjectURL(image.previewUrl);
      }
    }
    requestRef.current = {
      createRequestId: crypto.randomUUID(),
      submitRequestId: crypto.randomUUID(),
      orderId: '',
      imageIds: {},
      manufacturingProjectId: manufacturingSelection?.projectId,
      manufacturingVariantId: manufacturingSelection?.variantId,
    };
    existingImageIdsRef.current = {};
    setFiles({});
    setRecoveredImages({});
    setRecoveredPreviewUrls({});
    setAdditionalImages([]);
    setCreatedOrderId('');
    setCreatedOrderNumber('');
    setSubmitted(false);
    clearProductionOrderWorkflowSession();
  }

  async function deleteRecoveredImage(category: WosV1ImageCategory): Promise<void> {
    const imageId = recoveredImages[category];
    const orderId = requestRef.current.orderId || createdOrderId;
    if (!imageId || !orderId || !writeEnabled || busy || submitted) return;
    const client = createClient();
    if (!client) {
      setMessage('数据库连接不可用，未执行图片删除。');
      return;
    }
    setBusy(true);
    try {
      const removed = await removeWosV1DraftImage({
        client,
        orderId,
        imageId,
        requestId: crypto.randomUUID(),
      });
      if (!removed.ok) {
        setMessage('图片删除未确认：' + removed.code);
        return;
      }
      delete existingImageIdsRef.current[category];
      delete requestRef.current.imageIds[category];
      setRecoveredImages(current => {
        const next = { ...current };
        delete next[category];
        return next;
      });
      setRecoveredPreviewUrls(current => {
        const next = { ...current };
        delete next[category];
        return next;
      });
      persistRequestSession();
      setMessage(
        removed.storageRemoved
          ? '当前修订图片已删除，请重新选择上传。'
          : '数据库已停止引用该图片，但私有对象清理失败；不会作为当前图片继续使用。',
      );
    } catch {
      setMessage('图片删除请求结果未知，未修改页面状态；请刷新只读核对后再操作。');
    } finally {
      setBusy(false);
    }
  }

  function addAdditionalFiles(event: ChangeEvent<HTMLInputElement>): void {
    const selected = Array.from(event.target.files ?? []);
    if (selected.length === 0) return;
    const next = selected.slice(0, Math.max(0, 12 - additionalImages.length))
      .filter(file => ['image/png', 'image/jpeg', 'image/webp'].includes(file.type)
        && file.size > 0 && file.size <= 10 * 1024 * 1024)
      .map(file => ({
        localId: crypto.randomUUID(),
        requestId: crypto.randomUUID(),
        file,
        previewUrl: URL.createObjectURL(file),
        imageId: null,
        storagePath: null,
        registered: false,
        caption: '',
      }));
    if (next.length !== selected.length) {
      setMessage('说明图片仅支持 PNG、JPG、WEBP，单张不超过 10MB，最多 12 张。');
    }
    setAdditionalImages(current => [...current, ...next]);
    event.target.value = '';
  }

  async function deleteAdditionalImage(localId: string): Promise<void> {
    const image = additionalImages.find(row => row.localId === localId);
    if (!image || busy || submitted) return;
    if (!image.imageId || !image.storagePath) {
      if (image.previewUrl) URL.revokeObjectURL(image.previewUrl);
      setAdditionalImages(current => current.filter(row => row.localId !== localId));
      return;
    }
    const orderId = requestRef.current.orderId || createdOrderId;
    const client = createClient();
    if (!orderId || !client) {
      setMessage('数据库连接不可用，未执行说明图片删除。');
      return;
    }
    setBusy(true);
    try {
      const removed = await removeWosV1DraftImage({
        client,
        orderId,
        imageId: image.imageId,
        requestId: crypto.randomUUID(),
      });
      if (!removed.ok) {
        setMessage('说明图片删除未确认：' + removed.code);
        return;
      }
      if (image.previewUrl) URL.revokeObjectURL(image.previewUrl);
      setAdditionalImages(current => current.filter(row => row.localId !== localId));
      setMessage(
        removed.storageRemoved
          ? '说明图片已删除。'
          : '数据库已停止引用说明图片，但私有对象清理失败；不会作为当前说明图片继续使用。',
      );
    } catch {
      setMessage('说明图片删除请求结果未知，未修改页面状态；请刷新只读核对后再操作。');
    } finally {
      setBusy(false);
    }
  }

  async function submit(): Promise<void> {
    if (busy) return;
    setMessage('');
    const priority = draft.priority;
    const requestedQuantity = draft.requestedQuantity;
    const incomingMaterialQuantity = draft.incomingMaterialQuantity;
    const currentBatchQuantity = draft.currentBatchQuantity;
    const incomingMaterialArrivalDate = draft.incomingMaterialArrivalDate;
    const incomingMaterialArrivalStatus = draft.incomingMaterialArrivalStatus;
    const filmQuantity = draft.filmQuantity;
    const filmQuantityUnit = draft.filmQuantityUnit;
    const filmArrivalDate = draft.filmArrivalDate;
    const filmArrivalStatus = draft.filmArrivalStatus;
    const fixtureArrivalStatus = draft.fixtureArrivalStatus;
    if (!valid || !priority || !requestedQuantity
      || incomingMaterialQuantity === null || !currentBatchQuantity
      || !incomingMaterialArrivalDate || !incomingMaterialArrivalStatus
      || filmQuantity === null || !filmQuantityUnit || !filmArrivalDate
      || !filmArrivalStatus || !fixtureArrivalStatus || !draft.plannedShipDate) {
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
    if (requestRef.current.orderId
      && (requestRef.current.manufacturingProjectId
        !== manufacturingSelection.projectId
        || requestRef.current.manufacturingVariantId
          !== manufacturingSelection.variantId)) {
      resetWorkflowForNewBinding();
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
        const exactMatches: Record<string, unknown>[] = [];
        for (const candidate of payloadMatches) {
          if (typeof candidate.id !== 'string') continue;
          const candidateDetail = await fetchOrderDetail(candidate.id);
          if (deliveryBatchesMatchDraft(candidateDetail, draft)) {
            exactMatches.push(candidate);
          }
        }
        if (exactMatches.length > 1) {
          throw new Error('DRAFT_PAYLOAD_AMBIGUOUS');
        }
        const persisted = exactMatches[0];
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
        const matching = exactMatches.filter(row =>
          row.workflow_status === 'DRAFT'
          && row.version === 1
          && row.version_label === 'V1');
        if (exactMatches.length === 1
          && exactMatches[0].workflow_status === 'DRAFT'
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
          const detail = await fetchOrderDetail(orderId);
          await recoverImagesFromDetail(detail);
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
              incomingMaterialArrivalDate,
              incomingMaterialArrivalStatus,
              filmQuantity,
              filmQuantityUnit,
              filmArrivalDate,
              filmArrivalStatus,
              fixtureArrivalStatus,
              fixtureExpectedDate: draft.fixtureExpectedDate ?? undefined,
              rollerRequired: draft.rollerRequired,
              rollerArrivalStatus: draft.rollerArrivalStatus ?? undefined,
              rollerExpectedDate: draft.rollerExpectedDate ?? undefined,
              currentBatchQuantity,
              plannedShipDate: draft.plannedShipDate,
              splitDelivery: draft.splitDelivery,
              followUpBatches: draft.followUpBatches,
              productMaterial: draft.productMaterial,
              surfaceTreatment: draft.surfaceTreatment ?? undefined,
              patternScope: draft.patternScope ?? undefined,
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

      const currentDetail = await fetchOrderDetail(orderId);
      const persistedOrder = currentDetail.order
        && typeof currentDetail.order === 'object'
        ? currentDetail.order as Record<string, unknown>
        : null;
      if (!persistedOrder
        || !draftMatchesOrder(persistedOrder, draft, manufacturingSelection)
        || !deliveryBatchesMatchDraft(currentDetail, draft)) {
        throw new Error('DRAFT_PAYLOAD_CHANGED_REFETCH_REQUIRED');
      }
      if (persistedOrder.workflow_status !== 'DRAFT') {
        if (['SUBMITTED', 'WORKSHOP_REVIEW', 'NEEDS_INFORMATION', 'WAITING_MATERIAL']
          .includes(String(persistedOrder.workflow_status))) {
          setSubmitted(true);
          clearProductionOrderWorkflowSession();
          setMessage(
            '数据库已存在与当前资料一致且已提交的订单，状态为 '
            + String(persistedOrder.workflow_status)
            + '；本次不会重复提交。',
          );
          return;
        }
        throw new Error('DRAFT_NO_LONGER_EDITABLE');
      }
      if (persistedOrder.version !== 1
        || persistedOrder.version_label !== 'V1') {
        throw new Error('DRAFT_VERSION_MISMATCH');
      }

      const missingFiles = WOS_V1_IMAGE_CATEGORIES.filter(category => {
        const file = files[category];
        return (!existingImageIdsRef.current[category] && !file)
          || (file !== undefined && file.type !== 'image/png');
      });
      if (missingFiles.length > 0) {
        throw new Error('FOUR_CURRENT_IMAGES_REQUIRED');
      }

      if (additionalImages.some(extra => !extra.registered)) {
        setMessage('正在上传并登记其他说明图片。');
      }
      for (const extra of additionalImages) {
        if (extra.registered && extra.imageId && extra.storagePath) continue;
        if (!extra.file) throw new Error('ADDITIONAL_IMAGE_FILE_MISSING');
        const imageId = extra.imageId ?? crypto.randomUUID();
        setAdditionalImages(current => current.map(row =>
          row.localId === extra.localId ? { ...row, imageId } : row));
        const uploaded = await uploadWosV1AdditionalImage({
          client: supabase,
          organizationId: profile.data.org_id,
          orderId,
          versionLabel: 'V1',
          imageId,
          requestId: extra.requestId,
          file: extra.file,
          caption: extra.caption,
        });
        if (!uploaded.ok) {
          setAdditionalImages(current => current.map(row =>
            row.localId === extra.localId
              ? {
                  ...row,
                  imageId: uploaded.imageId ?? imageId,
                  storagePath: uploaded.storagePath ?? row.storagePath,
                  registered: false,
                }
              : row));
          throw new Error(uploaded.code);
        }
        setAdditionalImages(current => current.map(row =>
          row.localId === extra.localId
            ? {
                ...row,
                imageId: uploaded.imageId,
                storagePath: uploaded.storagePath,
                registered: true,
              }
            : row));
      }

      for (const category of WOS_V1_IMAGE_CATEGORIES) {
        const recoveredImageId = existingImageIdsRef.current[category];
        const replacementFile = files[category];
        let file = replacementFile;
        let imageId = recoveredImageId
          ?? requestRef.current.imageIds[category]
          ?? crypto.randomUUID();
        if (recoveredImageId && !replacementFile) {
          const currentImage = Array.isArray(currentDetail.images)
            ? currentDetail.images
              .map(value => value && typeof value === 'object'
                ? value as Record<string, unknown>
                : null)
              .find(image =>
                image?.id === recoveredImageId
                && image.category === category
                && image.version_label === 'V1'
                && image.image_status === 'READY'
                && (image.superseded_at === null
                  || image.superseded_at === undefined))
            : null;
          if (!currentImage || typeof currentImage.storage_path !== 'string') {
            throw new Error('CURRENT_IMAGE_RECOVERY_METADATA_MISSING');
          }
          const downloaded = await supabase.storage.from('wos-private')
            .download(currentImage.storage_path);
          if (downloaded.error || !downloaded.data) {
            throw new Error('CURRENT_IMAGE_RECOVERY_DOWNLOAD_FAILED');
          }
          file = new File([downloaded.data], 'source.png', {
            type: 'image/png',
          });
        }
        if (recoveredImageId && replacementFile) {
          const removed = await removeWosV1DraftImage({
            client: supabase,
            orderId,
            imageId: recoveredImageId,
            requestId: crypto.randomUUID(),
          });
          if (!removed.ok) {
            throw new Error('RECOVERED_IMAGE_REPLACEMENT_REMOVE_FAILED');
          }
          delete existingImageIdsRef.current[category];
          delete requestRef.current.imageIds[category];
          setRecoveredImages(current => {
            const next = { ...current };
            delete next[category];
            return next;
          });
          setRecoveredPreviewUrls(current => {
            const next = { ...current };
            delete next[category];
            return next;
          });
          imageId = crypto.randomUUID();
        }
        if (!file) throw new Error('FOUR_CURRENT_IMAGES_REQUIRED');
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
        existingImageIdsRef.current[category] = imageId;
        setRecoveredImages(current => ({ ...current, [category]: imageId }));
        if (replacementFile) clearSelectedFile(category);
        persistRequestSession();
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
      setSubmitted(true);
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
        <h2 className="text-sm font-semibold text-emerald-950">07 正式订单图片与原子提交</h2>
        <p className="mt-1 text-xs leading-5 text-emerald-900">
          图片由独立 Edge 服务验证真实 PNG 字节、SHA-256 和 Storage 对象版本；
          只有数据库 Proof 成功后才能登记当前版本图片。
        </p>
      </div>
      <div className="grid gap-3 sm:grid-cols-2">
        {WOS_V1_IMAGE_CATEGORIES.map(category => (
          <div key={category} className="rounded-md border border-emerald-200 bg-white p-3 text-xs font-medium text-gray-800">
            <label htmlFor={`required-image-${category}`}>
              {categoryLabels[category]}
              <span className="ml-1 text-gray-500">
                ({WOS_V1_IMAGE_CATEGORY_SLUGS[category]})
              </span>
            </label>
            <input
              key={`${category}-${fileResetKeys[category] ?? 0}`}
              id={`required-image-${category}`}
              type="file"
              accept="image/png"
              disabled={busy || !writeEnabled || submitted}
              onChange={event => selectFile(category, event)}
              className="mt-2 block w-full text-xs"
            />
            {files[category] && (
              <div className="mt-2 flex items-center justify-between gap-2 rounded bg-slate-50 p-2">
                <div className="flex min-w-0 items-center gap-2">
                  <LocalFilePreview
                    file={files[category]!}
                    alt={categoryLabels[category]}
                  />
                  <span className="min-w-0 break-all">
                    {files[category]?.name}
                  </span>
                </div>
                <button type="button" disabled={busy || submitted}
                  onClick={() => clearSelectedFile(category)}
                  className="min-h-9 rounded border border-red-200 px-2 font-medium text-red-700 disabled:opacity-40">
                  删除
                </button>
              </div>
            )}
            {recoveredImages[category] && !files[category] && (
              <div className="mt-2 flex items-center justify-between gap-2 rounded bg-blue-50 p-2 text-blue-950">
                <div className="flex items-center gap-2">
                  {recoveredPreviewUrls[category] ? (
                    <button
                      type="button"
                      onClick={() => window.open(
                        recoveredPreviewUrls[category],
                        '_blank',
                        'noopener,noreferrer',
                      )}
                      className="overflow-hidden rounded border"
                      aria-label={`查看${categoryLabels[category]}原图`}
                    >
                      <img
                        src={recoveredPreviewUrls[category]}
                        alt={`${categoryLabels[category]}预览`}
                        className="h-16 w-16 object-cover"
                      />
                    </button>
                  ) : null}
                  <span>已上传，待提交</span>
                </div>
                <button type="button" disabled={busy || !writeEnabled || submitted}
                  onClick={() => { void deleteRecoveredImage(category); }}
                  className="min-h-9 rounded border border-red-200 px-2 font-medium text-red-700 disabled:opacity-40">
                  删除/替换
                </button>
              </div>
            )}
          </div>
        ))}
      </div>
      <div className="rounded-md border border-slate-200 bg-slate-50 p-3">
        <div className="flex flex-wrap items-start justify-between gap-2">
          <div>
            <p className="text-xs font-semibold text-slate-950">
              其他说明图片（选填）
            </p>
            <p className="mt-1 text-xs text-gray-600">
              支持 PNG、JPG、WEBP，最多 12 张；不参与 M2 四图强制集合。
            </p>
          </div>
          <label className="min-h-10 cursor-pointer rounded-md border border-slate-300 bg-white px-3 py-2 text-xs font-medium text-slate-800">
            添加说明图片
            <input
              type="file"
              multiple
              accept="image/png,image/jpeg,image/webp"
              disabled={busy || !writeEnabled || submitted
                || additionalImages.length >= 12}
              onChange={addAdditionalFiles}
              className="sr-only"
            />
          </label>
        </div>
        {additionalImages.length > 0 && (
          <div className="mt-3 grid gap-2 sm:grid-cols-2">
            {additionalImages.map(image => (
              <div key={image.localId} className="rounded-md border border-slate-200 bg-white p-2">
                <div className="flex items-start gap-2">
                  {image.previewUrl ? (
                    image.file ? (
                      <LocalFilePreview file={image.file} alt="其他说明图片" />
                    ) : (
                      <button
                        type="button"
                        onClick={() => window.open(
                          image.previewUrl!,
                          '_blank',
                          'noopener,noreferrer',
                        )}
                        className="shrink-0 overflow-hidden rounded border"
                        aria-label="查看其他说明图片原图"
                      >
                        <img
                          src={image.previewUrl}
                          alt="其他说明图片预览"
                          className="h-16 w-16 object-cover"
                        />
                      </button>
                    )
                  ) : (
                    <div className="flex h-16 w-16 items-center justify-center rounded border bg-slate-100 text-[10px] text-gray-500">
                      已上传
                    </div>
                  )}
                  <div className="min-w-0 flex-1">
                    <p className="break-all text-xs font-medium text-gray-800">
                      {image.file?.name ?? image.storagePath?.split('/').pop() ?? '说明图片'}
                    </p>
                    <input
                      value={image.caption}
                      maxLength={500}
                      disabled={busy || !writeEnabled || submitted
                        || image.registered}
                      placeholder="可选说明"
                      onChange={event => {
                        const caption = event.target.value;
                        setAdditionalImages(current => current.map(row =>
                          row.localId === image.localId ? { ...row, caption } : row));
                      }}
                      className="mt-1 min-h-9 w-full rounded border border-gray-300 px-2 text-xs"
                    />
                  </div>
                </div>
                <button type="button" disabled={busy || submitted}
                  onClick={() => { void deleteAdditionalImage(image.localId); }}
                  className="mt-2 min-h-9 rounded border border-red-200 px-2 text-xs font-medium text-red-700 disabled:opacity-40">
                  删除
                </button>
              </div>
            ))}
          </div>
        )}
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
        disabled={busy || !writeEnabled || submitted}
        className="min-h-11 rounded-md bg-emerald-900 px-4 py-2 text-sm font-semibold text-white disabled:opacity-50"
      >
        {submitted
          ? '当前订单已提交'
          : busy ? '验证并提交数据库中...' : '创建、验证四图并正式提交'}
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
