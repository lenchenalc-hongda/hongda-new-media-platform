'use client';

import Link from 'next/link';
import React, {
  useEffect,
  useId,
  useRef,
  useState,
  type ChangeEvent,
  type KeyboardEvent,
} from 'react';
import {
  fetchManufacturingProject,
  fetchManufacturingProjects,
  manufacturingSpecFormValues,
  sanitizeManufacturingSearchQuery,
  submitManufacturingOperation,
  wosManufacturingStatusLabel,
  wosVariantSpecRevision,
  type WosManufacturingProject,
  type WosManufacturingProjectDetail,
  type WosManufacturingProjectSelection,
  type WosManufacturingSpec,
  type WosManufacturingVariant,
} from '@/lib/workshop-orders/manufacturing-projects';
import {
  searchWosV1CpcCustomers,
  type WosV1CpcCustomerOption,
} from '@/lib/workshop-orders/production-cpc-options';

type TemplateValues = ReturnType<typeof manufacturingSpecFormValues>;

const templateFieldLabels: Record<keyof TemplateValues, string> = {
  productMaterial: '产品材质',
  surfaceTreatment: '表面处理',
  patternScope: '图案范围',
  seamTolerance: '接缝限距',
  positionReference: '印刷位置',
  customerAcceptanceStandard: '验收标准',
  packagingMethod: '包装方式',
  cartonQuantity: '装箱量',
  labelMarkingRule: '唛头标签',
  materialNotes: '材料说明',
  filmSpecNotes: '花膜说明',
  fixtureNotes: '夹具要求',
};

function templateDifferences(
  current: TemplateValues,
  template: TemplateValues,
): readonly (keyof TemplateValues)[] {
  return (Object.keys(templateFieldLabels) as (keyof TemplateValues)[])
    .filter(key => current[key].trim() !== template[key].trim());
}

export interface ManufacturingBindingChange {
  readonly customer: WosV1CpcCustomerOption | null;
  readonly project: WosManufacturingProject | null;
  readonly variant: WosManufacturingVariant | null;
  readonly selection: WosManufacturingProjectSelection | null;
  readonly applyTemplate?: WosManufacturingSpec;
}

function requestId(): string {
  return crypto.randomUUID();
}

function selectionForVariant(
  project: WosManufacturingProject,
  variant: WosManufacturingVariant,
): WosManufacturingProjectSelection | null {
  const spec = variant.currentSpec;
  if (project.status !== 'CONFIRMED'
    || variant.status !== 'CONFIRMED'
    || !spec
    || spec.status !== 'CONFIRMED') {
    return null;
  }
  return {
    customerId: project.customerId,
    customerName: project.customerName,
    projectId: project.id,
    projectName: project.projectName,
    projectOwnerProfileId: project.ownerProfileId,
    variantId: variant.id,
    variantName: variant.productName,
    specRevisionId: spec.id,
    specRevisionNumber: spec.revisionNumber,
    template: spec,
  };
}

function errorMessage(code: string): string {
  if (code === 'UNAUTHENTICATED' || code === 'FORBIDDEN') {
    return '登录已失效或当前账号无权维护生产加工项目。';
  }
  if (code === 'MANUFACTURING_PROJECT_DUPLICATE') {
    return '同一客户下已存在同名项目或相同项目编号。';
  }
  if (code === 'MANUFACTURING_VARIANT_DUPLICATE') {
    return '该项目下已存在同名款式或相同 SKU。';
  }
  if (code === 'VERSION_OR_IDEMPOTENCY_CONFLICT'
    || code === 'MANUFACTURING_SPEC_REVISION_CONFLICT') {
    return '档案已被其他人更新，请刷新后再保存。';
  }
  if (code === 'MANUFACTURING_NETWORK_ERROR') {
    return '网络读取失败，请稍后重试。';
  }
  return '生产加工档案操作未完成：' + code;
}

export default function ProductionManufacturingSelector({
  disabled,
  selection,
  showErrors,
  currentSpecValues,
  initialProjectId,
  initialVariantId,
  showSpecWorkflow = true,
  onBindingChange,
}: {
  readonly disabled: boolean;
  readonly selection: WosManufacturingProjectSelection | null;
  readonly showErrors: boolean;
  readonly currentSpecValues: TemplateValues;
  readonly initialProjectId?: string;
  readonly initialVariantId?: string;
  readonly showSpecWorkflow?: boolean;
  readonly onBindingChange: (change: ManufacturingBindingChange) => void;
}) {
  const [customerQuery, setCustomerQuery] = useState('');
  const [customerOptions, setCustomerOptions] = useState<
    readonly WosV1CpcCustomerOption[]
  >([]);
  const [selectedCustomer, setSelectedCustomer] =
    useState<WosV1CpcCustomerOption | null>(null);
  const [customerOpen, setCustomerOpen] = useState(false);
  const [customerLoading, setCustomerLoading] = useState(false);
  const [customerError, setCustomerError] = useState('');
  const [activeCustomerIndex, setActiveCustomerIndex] = useState(-1);

  const [projectQuery, setProjectQuery] = useState('');
  const [projects, setProjects] = useState<
    readonly WosManufacturingProject[]
  >([]);
  const [projectLoading, setProjectLoading] = useState(false);
  const [projectError, setProjectError] = useState('');
  const [selectedProject, setSelectedProject] =
    useState<WosManufacturingProject | null>(null);
  const [projectOpen, setProjectOpen] = useState(false);

  const [detail, setDetail] = useState<WosManufacturingProjectDetail | null>(
    null,
  );
  const [selectedVariant, setSelectedVariant] =
    useState<WosManufacturingVariant | null>(null);
  const [detailLoading, setDetailLoading] = useState(false);
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);

  const [newProjectOpen, setNewProjectOpen] = useState(false);
  const [newProjectName, setNewProjectName] = useState('');
  const [newProjectCode, setNewProjectCode] = useState('');
  const [newProjectType, setNewProjectType] = useState('');
  const [newProjectDescription, setNewProjectDescription] = useState('');
  const [newProjectConfirm, setNewProjectConfirm] = useState(true);

  const [newVariantOpen, setNewVariantOpen] = useState(false);
  const [newVariantName, setNewVariantName] = useState('');
  const [newVariantSku, setNewVariantSku] = useState('');
  const [newVariantConfirm, setNewVariantConfirm] = useState(true);

  const [specReason, setSpecReason] = useState('确认投料与包装生产规格');
  const [selectedHistorySpecId, setSelectedHistorySpecId] = useState('');
  const [historyOpen, setHistoryOpen] = useState(false);
  const [reloadConfirmOpen, setReloadConfirmOpen] = useState(false);
  const [longTermEditorOpen, setLongTermEditorOpen] = useState(false);

  const customerSequence = useRef(0);
  const projectSequence = useRef(0);
  const customerInputRef = useRef<HTMLInputElement | null>(null);
  const customerBlurTimer = useRef<number | null>(null);
  const projectBlurTimer = useRef<number | null>(null);
  const initializedFromHistory = useRef(false);
  const customerListboxId = useId();
  const customerOptionPrefix = useId();

  async function loadDetail(
    projectId: string,
    preferredVariantId?: string,
    applyTemplate = false,
    updateBinding = true,
  ): Promise<WosManufacturingProjectDetail | null> {
    setDetailLoading(true);
    setDetail(null);
    setSelectedVariant(null);
    setHistoryOpen(false);
    setReloadConfirmOpen(false);
    setLongTermEditorOpen(false);
    const result = await fetchManufacturingProject(projectId);
    setDetailLoading(false);
    if (!result.ok) {
      setMessage(errorMessage(result.code));
      return null;
    }
    setDetail(result.data);
    setSelectedProject(result.data.project);
    setCustomerQuery(result.data.project.customerName);
    setSelectedCustomer({
      id: result.data.project.customerId,
      name: result.data.project.customerName,
      status: 'active',
    });
    const variant = result.data.variants.find(row =>
      row.id === preferredVariantId)
      ?? result.data.variants.find(row =>
        row.status === 'CONFIRMED' && row.currentSpec?.status === 'CONFIRMED')
      ?? null;
    setSelectedVariant(variant);
    if (variant && updateBinding) {
      const nextSelection = selectionForVariant(result.data.project, variant);
      onBindingChange({
        customer: {
          id: result.data.project.customerId,
          name: result.data.project.customerName,
          status: 'active',
        },
        project: result.data.project,
        variant,
        selection: nextSelection,
        ...(applyTemplate && variant.currentSpec
          ? { applyTemplate: variant.currentSpec }
          : {}),
      });
    }
    return result.data;
  }

  useEffect(() => {
    if (!initialProjectId || initializedFromHistory.current || disabled) return;
    initializedFromHistory.current = true;
    void loadDetail(initialProjectId, initialVariantId, true);
  }, [disabled, initialProjectId, initialVariantId]);

  useEffect(() => {
    const sequence = ++customerSequence.current;
    const query = sanitizeManufacturingSearchQuery(customerQuery);
    if (disabled || selectedCustomer || !customerOpen || !query) {
      setCustomerOptions([]);
      setCustomerLoading(false);
      setActiveCustomerIndex(-1);
      return;
    }
    const controller = new AbortController();
    setCustomerLoading(true);
    setCustomerError('');
    const timer = window.setTimeout(() => {
      void searchWosV1CpcCustomers(query, controller.signal)
        .then(result => {
          if (controller.signal.aborted
            || sequence !== customerSequence.current) return;
          if (!result.ok || !result.data) {
            setCustomerOptions([]);
            setCustomerError(errorMessage(result.code));
            return;
          }
          setCustomerOptions(result.data);
          setActiveCustomerIndex(result.data.length > 0 ? 0 : -1);
        })
        .finally(() => {
          if (!controller.signal.aborted
            && sequence === customerSequence.current) {
            setCustomerLoading(false);
          }
        });
    }, 280);
    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [customerOpen, customerQuery, disabled, selectedCustomer]);

  useEffect(() => {
    const sequence = ++projectSequence.current;
    if (!selectedCustomer || disabled) {
      setProjects([]);
      setProjectLoading(false);
      return;
    }
    const controller = new AbortController();
    setProjectLoading(true);
    setProjectError('');
    const timer = window.setTimeout(() => {
      void fetchManufacturingProjects({
        customerId: selectedCustomer.id,
        query: sanitizeManufacturingSearchQuery(projectQuery),
        status: 'CONFIRMED',
        limit: 20,
        signal: controller.signal,
      }).then(result => {
        if (controller.signal.aborted
          || sequence !== projectSequence.current) return;
        if (!result.ok) {
          setProjects([]);
          setProjectError(errorMessage(result.code));
          return;
        }
        setProjects(result.data.projects);
      }).finally(() => {
        if (!controller.signal.aborted
          && sequence === projectSequence.current) {
          setProjectLoading(false);
        }
      });
    }, projectQuery ? 220 : 0);
    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [disabled, projectQuery, selectedCustomer]);

  useEffect(() => () => {
    if (customerBlurTimer.current !== null) {
      window.clearTimeout(customerBlurTimer.current);
    }
    if (projectBlurTimer.current !== null) {
      window.clearTimeout(projectBlurTimer.current);
    }
  }, []);

  function clearProject(): void {
    setSelectedProject(null);
    setDetail(null);
    setSelectedVariant(null);
    setProjectQuery('');
    setProjectOpen(false);
    onBindingChange({
      customer: selectedCustomer,
      project: null,
      variant: null,
      selection: null,
    });
  }

  function changeCustomer(event: ChangeEvent<HTMLInputElement>): void {
    customerSequence.current += 1;
    setCustomerQuery(event.target.value);
    setSelectedCustomer(null);
    setCustomerOptions([]);
    setCustomerError('');
    setCustomerOpen(true);
    clearProject();
  }

  function selectCustomer(customer: WosV1CpcCustomerOption): void {
    setSelectedCustomer(customer);
    setCustomerQuery(customer.name);
    setCustomerOptions([]);
    setCustomerOpen(false);
    setCustomerError('');
    setProjectQuery('');
    setProjects([]);
    setProjectOpen(true);
    clearProject();
    onBindingChange({
      customer,
      project: null,
      variant: null,
      selection: null,
    });
  }

  function clearCustomer(): void {
    customerSequence.current += 1;
    setCustomerQuery('');
    setCustomerOptions([]);
    setSelectedCustomer(null);
    setCustomerError('');
    setCustomerOpen(true);
    clearProject();
    onBindingChange({
      customer: null,
      project: null,
      variant: null,
      selection: null,
    });
    window.setTimeout(() => customerInputRef.current?.focus(), 0);
  }

  function handleCustomerKeyDown(
    event: KeyboardEvent<HTMLInputElement>,
  ): void {
    if (event.key === 'Escape') {
      setCustomerOpen(false);
      setActiveCustomerIndex(-1);
      return;
    }
    if (event.key === 'ArrowDown') {
      event.preventDefault();
      setCustomerOpen(true);
      setActiveCustomerIndex(current =>
        customerOptions.length === 0
          ? -1
          : Math.min(current + 1, customerOptions.length - 1));
      return;
    }
    if (event.key === 'ArrowUp') {
      event.preventDefault();
      setCustomerOpen(true);
      setActiveCustomerIndex(current => Math.max(current - 1, 0));
      return;
    }
    if (event.key === 'Enter' && customerOpen && activeCustomerIndex >= 0) {
      const customer = customerOptions[activeCustomerIndex];
      if (customer) {
        event.preventDefault();
        selectCustomer(customer);
      }
    }
  }

  async function chooseProject(project: WosManufacturingProject): Promise<void> {
    setSelectedProject(project);
    setProjectQuery(project.projectName);
    setProjectOpen(false);
    setMessage('');
    await loadDetail(project.id, undefined, true);
  }

  function chooseVariant(variant: WosManufacturingVariant): void {
    if (!selectedProject) return;
    setSelectedVariant(variant);
    setSelectedHistorySpecId(variant.currentSpec?.id ?? '');
    setHistoryOpen(false);
    setReloadConfirmOpen(false);
    setLongTermEditorOpen(false);
    const nextSelection = selectionForVariant(selectedProject, variant);
    onBindingChange({
      customer: selectedCustomer,
      project: selectedProject,
      variant,
      selection: nextSelection,
      ...(variant.currentSpec ? { applyTemplate: variant.currentSpec } : {}),
    });
  }

  async function saveProject(confirm: boolean): Promise<void> {
    if (!selectedCustomer || busy) return;
    setBusy(true);
    setMessage('');
    try {
      const result = await submitManufacturingOperation<{
        status: 'SAVED' | 'REPLAYED';
        project: WosManufacturingProject;
      }>({
        action: 'SAVE_PROJECT',
        requestId: requestId(),
        projectId: null,
        customerId: selectedCustomer.id,
        projectName: newProjectName,
        projectCode: newProjectCode.trim() || null,
        processingType: newProjectType.trim() || null,
        ownerProfileId: null,
        status: confirm ? 'CONFIRMED' : 'DRAFT',
        description: newProjectDescription.trim() || null,
        sourceKind: 'MANUAL',
        sourceReference: null,
        verificationStatus: 'VERIFIED',
        expectedRevision: 0,
        changeReason: confirm ? '新建并确认生产加工项目' : '新建生产加工项目草稿',
      });
      if (!result.ok) {
        setMessage(errorMessage(result.code));
        return;
      }
      setNewProjectOpen(false);
      setNewProjectName('');
      setNewProjectCode('');
      setNewProjectType('');
      setNewProjectDescription('');
      await loadDetail(result.data.project.id);
      setMessage(confirm
        ? '生产加工项目已确认并选中。下一步建立或选择产品款式。'
        : '生产加工项目草稿已保存；确认后才会出现在正式下单搜索中。');
    } finally {
      setBusy(false);
    }
  }

  async function saveVariant(confirm: boolean): Promise<void> {
    if (!selectedProject || busy) return;
    setBusy(true);
    setMessage('');
    try {
      const result = await submitManufacturingOperation<{
        status: 'SAVED' | 'REPLAYED';
        variant: WosManufacturingVariant;
      }>({
        action: 'SAVE_VARIANT',
        requestId: requestId(),
        variantId: null,
        projectId: selectedProject.id,
        productName: newVariantName,
        skuCode: newVariantSku.trim() || null,
        status: confirm ? 'CONFIRMED' : 'DRAFT',
        expectedRevision: 0,
        changeReason: confirm ? '新建并确认产品款式' : '新建产品款式草稿',
      });
      if (!result.ok) {
        setMessage(errorMessage(result.code));
        return;
      }
      setNewVariantOpen(false);
      setNewVariantName('');
      setNewVariantSku('');
      await loadDetail(selectedProject.id, result.data.variant.id);
      setMessage(confirm
        ? '产品款式已确认。请确认生产资料规格后创建生产订单。'
        : '产品款式草稿已保存；确认并建立已确认规格后才能下单。');
    } finally {
      setBusy(false);
    }
  }

  async function saveCurrentSpec(confirm: boolean): Promise<void> {
    if (!selectedVariant || busy) return;
    if (specReason.trim().length < 5) {
      setMessage('请填写至少 5 个字的规格确认或变更原因。');
      return;
    }
    if (!currentSpecValues.productMaterial.trim()) {
      setMessage('产品材质不能为空。');
      return;
    }
    const updateBindingAfterSave = !selectedVariant.currentSpec;
    setBusy(true);
    setMessage('');
    try {
      const result = await submitManufacturingOperation<{
        status: 'SAVED' | 'REPLAYED' | 'NO_CHANGE';
        spec: WosManufacturingSpec;
        variant: WosManufacturingVariant;
      }>({
        action: 'SAVE_SPEC',
        requestId: requestId(),
        variantId: selectedVariant.id,
        expectedRevision: detail
          ? wosVariantSpecRevision(detail.specRevisions, selectedVariant.id)
          : 0,
        confirm,
        productMaterial: currentSpecValues.productMaterial,
        surfaceTreatment: currentSpecValues.surfaceTreatment || null,
        patternScope: currentSpecValues.patternScope || null,
        seamTolerance: currentSpecValues.seamTolerance || null,
        positionReference: currentSpecValues.positionReference || null,
        customerAcceptanceStandard:
          currentSpecValues.customerAcceptanceStandard || null,
        packagingMethod: currentSpecValues.packagingMethod || null,
        cartonQuantity: currentSpecValues.cartonQuantity
          ? Number(currentSpecValues.cartonQuantity)
          : null,
        labelMarkingRule: currentSpecValues.labelMarkingRule || null,
        materialNotes: currentSpecValues.materialNotes || null,
        filmSpecNotes: currentSpecValues.filmSpecNotes || null,
        fixtureNotes: currentSpecValues.fixtureNotes || null,
        changeReason: specReason,
      });
      if (!result.ok) {
        setMessage(errorMessage(result.code));
        return;
      }
      if (result.data.status === 'NO_CHANGE') {
        setLongTermEditorOpen(false);
        setMessage('本次资料与当前长期规格完全一致，未生成新的模板版本。');
        return;
      }
      const refreshed = await loadDetail(
        selectedProject?.id ?? '',
        selectedVariant.id,
        false,
        updateBindingAfterSave,
      );
      const savedVariant = refreshed?.variants.find(row =>
        row.id === selectedVariant.id) ?? null;
      if (confirm && refreshed && savedVariant && updateBindingAfterSave) {
        setSelectedHistorySpecId(savedVariant.currentSpec?.id ?? '');
        const nextSelection = selectionForVariant(
          refreshed.project,
          savedVariant,
        );
        onBindingChange({
          customer: selectedCustomer,
          project: refreshed.project,
          variant: savedVariant,
          selection: nextSelection,
          ...(savedVariant.currentSpec
            ? { applyTemplate: savedVariant.currentSpec }
            : {}),
        });
      }
      setLongTermEditorOpen(false);
      setMessage(confirm
        ? updateBindingAfterSave
          ? '首版已确认产品规格已保存，并已绑定本次订单。'
          : `长期模板已更新为 V${savedVariant?.currentSpec?.revisionNumber ?? ''}；`
            + `本次订单继续引用 V${selectedVariant.currentSpec?.revisionNumber ?? ''}。`
            + '如需改用新模板，请明确点击“重新载入标准规格”。'
        : '当前生产资料已保存为草稿版本；尚不能用于正式下单。');
    } finally {
      setBusy(false);
    }
  }

  function applyHistorySpec(spec: WosManufacturingSpec): void {
    if (!selectedProject || !selectedVariant || spec.status !== 'CONFIRMED') {
      return;
    }
    setSelectedHistorySpecId(spec.id);
    onBindingChange({
      customer: selectedCustomer,
      project: selectedProject,
      variant: selectedVariant,
      selection: {
        customerId: selectedProject.customerId,
        customerName: selectedProject.customerName,
        projectId: selectedProject.id,
        projectName: selectedProject.projectName,
        projectOwnerProfileId: selectedProject.ownerProfileId,
        variantId: selectedVariant.id,
        variantName: selectedVariant.productName,
        specRevisionId: spec.id,
        specRevisionNumber: spec.revisionNumber,
        template: spec,
      },
      applyTemplate: spec,
    });
    setMessage(`已引用历史生产资料：版本 V${spec.revisionNumber}`);
  }

  const noCustomerQuery = !sanitizeManufacturingSearchQuery(customerQuery);
  const noCustomerResults = customerOpen
    && !customerLoading
    && !customerError
    && !noCustomerQuery
    && customerOptions.length === 0;
  const specsForVariant = detail?.specRevisions.filter(spec =>
    spec.variantId === selectedVariant?.id) ?? [];
  const referencedTemplate = selectedVariant
    ? specsForVariant.find(spec => spec.id === selection?.specRevisionId)
      ?? selectedVariant.currentSpec
    : null;
  const effectiveTemplateValues = manufacturingSpecFormValues(
    referencedTemplate,
  );
  const changedTemplateFields = referencedTemplate
    ? templateDifferences(currentSpecValues, effectiveTemplateValues)
    : [];
  const hasTemplateChanges = changedTemplateFields.length > 0;
  const currentTemplateLabel = selection
    ? `长期规格模板 V${selection.specRevisionNumber}`
    : selectedVariant?.currentSpec
      ? `长期规格模板 V${selectedVariant.currentSpec.revisionNumber}`
      : '尚无长期规格模板';

  return (
    <div className="relative min-w-0 sm:col-span-2 xl:col-span-3">
      <div className="grid gap-4 xl:grid-cols-3">
        <div className="relative min-w-0">
          <label htmlFor="customerName" className="text-xs font-medium text-gray-700">
            客户名称<span className="ml-1 text-red-600">*</span>
          </label>
          <div className="relative mt-1">
            <input
              ref={customerInputRef}
              id="customerName"
              name="customerName"
              type="text"
              autoComplete="off"
              role="combobox"
              aria-autocomplete="list"
              aria-expanded={customerOpen}
              aria-controls={customerListboxId}
              aria-activedescendant={customerOpen && activeCustomerIndex >= 0
                ? `${customerOptionPrefix}-${activeCustomerIndex}`
                : undefined}
              value={customerQuery}
              disabled={disabled}
              placeholder="输入客户名称搜索现有 CPC 客户"
              className="min-h-11 w-full rounded-lg border border-gray-300 bg-white px-3 py-2 pr-10 text-sm text-gray-900 outline-none focus:border-blue-500 focus:ring-1 focus:ring-blue-500 disabled:bg-gray-100"
              onChange={changeCustomer}
              onFocus={() => setCustomerOpen(true)}
              onBlur={() => {
                customerBlurTimer.current = window.setTimeout(
                  () => setCustomerOpen(false),
                  140,
                );
              }}
              onKeyDown={handleCustomerKeyDown}
            />
            {(customerQuery || selectedCustomer) && !disabled && (
              <button
                type="button"
                aria-label="清除客户选择"
                onClick={clearCustomer}
                className="absolute right-1 top-1 min-h-9 min-w-9 rounded-md text-lg text-gray-500 hover:bg-gray-100 hover:text-gray-900"
              >
                ×
              </button>
            )}
          </div>
          {selectedCustomer && (
            <p className="mt-1 text-xs font-medium text-emerald-700">
              已关联 CPC 客户池
            </p>
          )}
          {showErrors && !selectedCustomer && (
            <p className="mt-1 text-xs text-red-600">
              请从客户池搜索并选择客户。
            </p>
          )}
          {customerOpen && !selectedCustomer && !noCustomerQuery && (
            <div
              id={customerListboxId}
              role="listbox"
              aria-label="CPC 客户搜索结果"
              className="absolute left-0 right-0 top-full z-50 mt-1 max-h-64 overflow-y-auto rounded-lg border border-gray-200 bg-white shadow-xl"
            >
              {customerLoading && (
                <p className="px-3 py-3 text-xs text-gray-600">正在搜索客户池…</p>
              )}
              {!customerLoading && customerError && (
                <p className="px-3 py-3 text-xs text-red-700">{customerError}</p>
              )}
              {!customerLoading && !customerError && customerOptions.map(
                (customer, index) => (
                  <button
                    key={customer.id}
                    id={`${customerOptionPrefix}-${index}`}
                    type="button"
                    role="option"
                    aria-selected={activeCustomerIndex === index}
                    onPointerDown={event => event.preventDefault()}
                    onMouseEnter={() => setActiveCustomerIndex(index)}
                    onClick={() => selectCustomer(customer)}
                    className={
                      'block min-h-11 w-full border-b border-gray-100 px-3 py-2 text-left text-sm last:border-0 '
                      + (activeCustomerIndex === index
                        ? 'bg-blue-50'
                        : 'bg-white hover:bg-blue-50')
                    }
                  >
                    <span className="font-medium">{customer.name}</span>
                    {customer.status === 'pending_review' && (
                      <span className="ml-2 text-xs text-amber-700">待复核</span>
                    )}
                  </button>
                ),
              )}
              {noCustomerResults && (
                <div className="px-3 py-3 text-xs text-gray-700">
                  <p>没有匹配客户，请先到 CPC 客户池建立客户。</p>
                  <Link href="/customer-projects/customers" className="text-blue-700 hover:underline">
                    前往 CPC 客户管理
                  </Link>
                </div>
              )}
            </div>
          )}
        </div>

        <div className="relative min-w-0">
          <label htmlFor="manufacturingProject" className="text-xs font-medium text-gray-700">
            加工项目<span className="ml-1 text-red-600">*</span>
          </label>
          <div className="mt-1 flex gap-2">
            <input
              id="manufacturingProject"
              name="manufacturingProject"
              type="search"
              value={projectQuery}
              disabled={disabled || !selectedCustomer}
              placeholder={selectedCustomer ? '搜索项目名称、编码或款式' : '请先选择客户'}
              className="min-h-11 min-w-0 flex-1 rounded-lg border border-gray-300 bg-white px-3 py-2 text-sm text-gray-900 outline-none focus:border-blue-500 focus:ring-1 focus:ring-blue-500 disabled:bg-gray-100"
              onFocus={() => setProjectOpen(true)}
              onBlur={() => {
                projectBlurTimer.current = window.setTimeout(
                  () => setProjectOpen(false),
                  140,
                );
              }}
              onChange={(event) => {
                setProjectQuery(event.target.value);
                setSelectedProject(null);
                setDetail(null);
                setSelectedVariant(null);
                setProjectOpen(true);
                onBindingChange({
                  customer: selectedCustomer,
                  project: null,
                  variant: null,
                  selection: null,
                });
              }}
            />
            <button
              type="button"
              disabled={disabled || !selectedCustomer}
              onClick={() => setNewProjectOpen(value => !value)}
              className="min-h-11 shrink-0 rounded-lg border border-blue-300 bg-white px-3 text-xs font-medium text-blue-800 hover:bg-blue-50 disabled:opacity-40"
            >
              + 新建项目
            </button>
          </div>
          {projectOpen && selectedCustomer && !selectedProject && (
            <div className="absolute left-0 right-0 top-full z-40 mt-1 max-h-64 overflow-y-auto rounded-lg border border-gray-200 bg-white shadow-xl">
              {projectLoading && (
                <p className="px-3 py-3 text-xs text-gray-600">正在搜索加工项目…</p>
              )}
              {!projectLoading && projectError && (
                <p className="px-3 py-3 text-xs text-red-700">{projectError}</p>
              )}
              {!projectLoading && !projectError && projects.map(project => (
                <button
                  key={project.id}
                  type="button"
                  onPointerDown={event => event.preventDefault()}
                  onClick={() => void chooseProject(project)}
                  className="block min-h-12 w-full border-b border-gray-100 px-3 py-2 text-left text-sm last:border-0 hover:bg-blue-50"
                >
                  <span className="font-medium text-gray-900">{project.projectName}</span>
                  <span className="ml-2 text-xs text-gray-500">
                    {project.projectCode ?? '无项目编码'} · {project.variantCount} 个款式
                  </span>
                  <span className="mt-0.5 block text-xs text-gray-500">
                    历史订单 {project.orderCount} 张
                    {project.lastOrderAt
                      ? ' · 最近 ' + new Date(project.lastOrderAt).toLocaleDateString('zh-CN')
                      : ''}
                  </span>
                </button>
              ))}
              {!projectLoading && !projectError && projects.length === 0 && (
                <div className="px-3 py-3 text-xs text-gray-700">
                  该客户还没有已确认加工项目。请点击“+ 新建项目”，无需先建立 CPC 销售项目。
                </div>
              )}
            </div>
          )}
          {selectedProject && (
            <p className="mt-1 text-xs font-medium text-emerald-700">
              已选择项目 {selectedProject.projectCode
                ? `(${selectedProject.projectCode})`
                : ''}
            </p>
          )}
          {showErrors && selectedCustomer && !selectedProject && (
            <p className="mt-1 text-xs text-red-600">请选择或新建已确认加工项目。</p>
          )}
        </div>

        <div className="min-w-0">
          <label htmlFor="manufacturingVariant" className="text-xs font-medium text-gray-700">
            产品名称／款式<span className="ml-1 text-red-600">*</span>
          </label>
          <div className="mt-1 flex gap-2">
            <select
              id="manufacturingVariant"
              name="manufacturingVariant"
              value={selectedVariant?.id ?? ''}
              disabled={disabled || !detail || detailLoading}
              onChange={(event) => {
                const variant = detail?.variants.find(row =>
                  row.id === event.target.value);
                if (variant) chooseVariant(variant);
              }}
              className="min-h-11 min-w-0 flex-1 rounded-lg border border-gray-300 bg-white px-3 py-2 text-sm text-gray-900 outline-none focus:border-blue-500 focus:ring-1 focus:ring-blue-500 disabled:bg-gray-100"
            >
              <option value="">
                {!selectedProject
                  ? '请先选择加工项目'
                  : detailLoading
                    ? '正在读取款式…'
                    : detail?.variants.length
                      ? '请选择产品款式'
                      : '该项目还没有产品款式'}
              </option>
              {detail?.variants.map(variant => (
                <option key={variant.id} value={variant.id}>
                  {variant.productName} · {wosManufacturingStatusLabel(variant.status)}
                  {variant.currentSpec
                    ? ` · 规格 V${variant.currentSpec.revisionNumber}`
                    : ' · 无确认规格'}
                </option>
              ))}
            </select>
            <button
              type="button"
              disabled={disabled || !selectedProject}
              onClick={() => setNewVariantOpen(value => !value)}
              className="min-h-11 shrink-0 rounded-lg border border-blue-300 bg-white px-3 text-xs font-medium text-blue-800 hover:bg-blue-50 disabled:opacity-40"
            >
              + 新建款式
            </button>
          </div>
          {showErrors && selectedProject && !selectedVariant && (
            <p className="mt-1 text-xs text-red-600">请选择或新建产品款式。</p>
          )}
        </div>
      </div>

      {newProjectOpen && (
        <section className="mt-3 rounded-lg border border-blue-200 bg-blue-50 p-3">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <h3 className="text-sm font-semibold text-blue-950">新建生产加工项目</h3>
            <p className="text-xs text-blue-800">项目独立于 CPC 销售项目，客户仍来自 CPC 客户池。</p>
          </div>
          <div className="mt-3 grid gap-3 md:grid-cols-3">
            <label className="text-xs font-medium text-gray-700">
              项目名称
              <input value={newProjectName} onChange={event => setNewProjectName(event.target.value)}
                placeholder="例如：牙刷 TB315"
                className="mt-1 min-h-11 w-full rounded-md border border-gray-300 px-3 text-sm" />
            </label>
            <label className="text-xs font-medium text-gray-700">
              项目编码（可选）
              <input value={newProjectCode} onChange={event => setNewProjectCode(event.target.value)}
                placeholder="例如：TB315"
                className="mt-1 min-h-11 w-full rounded-md border border-gray-300 px-3 text-sm" />
            </label>
            <label className="text-xs font-medium text-gray-700">
              加工类型（可选）
              <input value={newProjectType} onChange={event => setNewProjectType(event.target.value)}
                placeholder="例如：热转印"
                className="mt-1 min-h-11 w-full rounded-md border border-gray-300 px-3 text-sm" />
            </label>
            <label className="text-xs font-medium text-gray-700 md:col-span-3">
              项目说明
              <textarea rows={2} value={newProjectDescription}
                onChange={event => setNewProjectDescription(event.target.value)}
                className="mt-1 w-full rounded-md border border-gray-300 p-2 text-sm" />
            </label>
          </div>
          <label className="mt-3 flex items-center gap-2 text-xs text-gray-800">
            <input type="checkbox" checked={newProjectConfirm}
              onChange={event => setNewProjectConfirm(event.target.checked)} />
            项目资料已核实，可直接用于生产下单
          </label>
          <div className="mt-3 flex flex-wrap gap-2">
            <button type="button" disabled={
              busy
              || !newProjectName.trim()
            }
              onClick={() => void saveProject(newProjectConfirm)}
              className="min-h-11 rounded-md bg-blue-800 px-4 text-xs font-semibold text-white disabled:opacity-40">
              {newProjectConfirm ? '保存并确认项目' : '保存项目草稿'}
            </button>
            <button type="button" disabled={busy} onClick={() => setNewProjectOpen(false)}
              className="min-h-11 rounded-md border border-gray-300 bg-white px-4 text-xs text-gray-700">
              取消
            </button>
          </div>
        </section>
      )}

      {newVariantOpen && selectedProject && (
        <section className="mt-3 rounded-lg border border-blue-200 bg-blue-50 p-3">
          <h3 className="text-sm font-semibold text-blue-950">新建产品款式</h3>
          <div className="mt-3 grid gap-3 md:grid-cols-2">
            <label className="text-xs font-medium text-gray-700">
              款式名称
              <input value={newVariantName} onChange={event => setNewVariantName(event.target.value)}
                placeholder="例如：海绵宝宝"
                className="mt-1 min-h-11 w-full rounded-md border border-gray-300 px-3 text-sm" />
            </label>
            <label className="text-xs font-medium text-gray-700">
              SKU／款号（可选）
              <input value={newVariantSku} onChange={event => setNewVariantSku(event.target.value)}
                className="mt-1 min-h-11 w-full rounded-md border border-gray-300 px-3 text-sm" />
            </label>
          </div>
          <label className="mt-3 flex items-center gap-2 text-xs text-gray-800">
            <input type="checkbox" checked={newVariantConfirm}
              onChange={event => setNewVariantConfirm(event.target.checked)} />
            款式档案已核实
          </label>
          <div className="mt-3 flex flex-wrap gap-2">
            <button type="button" disabled={busy || !newVariantName.trim()}
              onClick={() => void saveVariant(newVariantConfirm)}
              className="min-h-11 rounded-md bg-blue-800 px-4 text-xs font-semibold text-white disabled:opacity-40">
              {newVariantConfirm ? '保存并确认款式' : '保存款式草稿'}
            </button>
            <button type="button" disabled={busy} onClick={() => setNewVariantOpen(false)}
              className="min-h-11 rounded-md border border-gray-300 bg-white px-4 text-xs text-gray-700">
              取消
            </button>
          </div>
        </section>
      )}

      {showSpecWorkflow && selectedProject && detail && (
        <section className="mt-3 rounded-lg border border-slate-200 bg-slate-50 p-3">
          <div className="flex flex-wrap items-start justify-between gap-3">
            <div>
              <h3 className="text-sm font-semibold text-slate-950">
                该产品的历史生产规格
              </h3>
              <p className="mt-1 text-xs font-medium text-slate-800">
                当前引用：{currentTemplateLabel}
              </p>
              <p className="mt-1 text-xs text-slate-600">
                已带入产品材质、工艺和包装等资料；本次订单数量、来料数量及交期需要单独填写。
              </p>
            </div>
            <Link
              href={`/workshop-orders/production/projects/${selectedProject.id}`}
              className="inline-flex min-h-10 items-center rounded-md border border-slate-300 bg-white px-3 text-xs font-medium text-slate-800 hover:bg-slate-100"
            >
              查看项目档案、历史订单和变更记录
            </Link>
          </div>

          {selectedVariant && (
            <>
              <div className="mt-3 grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
                <div className="rounded-md border border-slate-200 bg-white p-2">
                  <p className="text-[11px] text-gray-500">当前款式</p>
                  <p className="mt-1 text-sm font-semibold">{selectedVariant.productName}</p>
                </div>
                <div className="rounded-md border border-slate-200 bg-white p-2">
                  <p className="text-[11px] text-gray-500">档案状态</p>
                  <p className="mt-1 text-sm font-semibold">
                    {wosManufacturingStatusLabel(selectedVariant.status)}
                  </p>
                </div>
                <div className="rounded-md border border-slate-200 bg-white p-2">
                  <p className="text-[11px] text-gray-500">已关联历史订单</p>
                  <p className="mt-1 text-sm font-semibold">
                    {selectedVariant.orderCount > 0
                      ? `${selectedVariant.orderCount} 张`
                      : '暂无关联生产订单'}
                  </p>
                </div>
                <div className="rounded-md border border-slate-200 bg-white p-2">
                  <p className="text-[11px] text-gray-500">最近下单日期</p>
                  <p className="mt-1 text-sm font-semibold">
                    {selectedVariant.lastOrderAt
                      ? new Date(selectedVariant.lastOrderAt).toLocaleDateString('zh-CN')
                      : '暂无关联生产订单'}
                  </p>
                </div>
              </div>

              {referencedTemplate && hasTemplateChanges && (
                <div className="mt-3 rounded-md border border-amber-300 bg-amber-50 p-3 text-xs text-amber-950">
                  <p className="font-semibold">
                    本次订单资料已调整，长期模板保持 V{referencedTemplate.revisionNumber} 不变。
                  </p>
                  <p className="mt-1">
                    已调整字段：{changedTemplateFields
                      .map(key => templateFieldLabels[key])
                      .join('、')}
                  </p>
                  <p className="mt-1">正常提交后会保存为本张订单的实际生产资料。</p>
                </div>
              )}

              <div className="mt-3 flex flex-wrap gap-2">
                {specsForVariant.length > 0 && (
                  <button
                    type="button"
                    onClick={() => setHistoryOpen(value => !value)}
                    className="min-h-10 rounded-md border border-slate-300 bg-white px-3 text-xs font-medium text-slate-800 hover:bg-slate-100"
                  >
                    {historyOpen ? '收起历史规格' : '查看历史规格'}
                  </button>
                )}
                {selectedVariant.currentSpec && (
                  <>
                    <button
                      type="button"
                      onClick={() => {
                        if (!hasTemplateChanges) {
                          setMessage('当前资料已与标准模板一致。');
                          return;
                        }
                        setReloadConfirmOpen(true);
                      }}
                      className="min-h-10 rounded-md border border-slate-300 bg-white px-3 text-xs font-medium text-slate-800 hover:bg-slate-100"
                    >
                      重新载入标准规格
                    </button>
                    <button
                      type="button"
                      onClick={() => {
                        setLongTermEditorOpen(true);
                        setMessage('');
                      }}
                      className="min-h-10 rounded-md bg-slate-900 px-3 text-xs font-semibold text-white"
                    >
                      更新产品标准规格
                    </button>
                  </>
                )}
              </div>

              {historyOpen && specsForVariant.length > 0 && (
                <div className="mt-3 rounded-md border border-slate-200 bg-white p-3">
                  <label className="text-xs font-medium text-gray-700">
                    历史规格版本
                    <select
                      value={selectedHistorySpecId}
                      onChange={event => {
                        const spec = specsForVariant.find(row =>
                          row.id === event.target.value);
                        if (spec?.status === 'CONFIRMED') applyHistorySpec(spec);
                      }}
                      className="mt-1 min-h-11 w-full rounded-md border border-gray-300 bg-white px-3 text-sm"
                    >
                      <option value="">选择已确认版本引用</option>
                      {specsForVariant.map(spec => (
                        <option key={spec.id} value={spec.id}
                          disabled={spec.status !== 'CONFIRMED'}>
                          V{spec.revisionNumber} · {wosManufacturingStatusLabel(spec.status)}
                          {' '}· {spec.changeReason}
                        </option>
                      ))}
                    </select>
                  </label>
                </div>
              )}

              {reloadConfirmOpen && selectedVariant.currentSpec && (
                <div className="mt-3 rounded-md border border-amber-300 bg-white p-3 text-xs text-amber-950">
                  <p className="font-semibold">
                    重新载入将覆盖本次表单中已经修改的材质、工艺及包装资料。
                  </p>
                  <p className="mt-1">
                    将被覆盖：{changedTemplateFields
                      .map(key => templateFieldLabels[key])
                      .join('、')}
                  </p>
                  <p className="mt-1">
                    订单数量、来料数量、交期和已选择图片不会被清除。
                  </p>
                  <div className="mt-3 flex flex-wrap gap-2">
                    <button type="button" onClick={() => setReloadConfirmOpen(false)}
                      className="min-h-10 rounded-md border border-slate-300 px-3 font-medium text-slate-800">
                      取消，保留本次修改
                    </button>
                    <button type="button"
                      onClick={() => {
                        applyHistorySpec(selectedVariant.currentSpec as WosManufacturingSpec);
                        setReloadConfirmOpen(false);
                      }}
                      className="min-h-10 rounded-md bg-amber-800 px-3 font-semibold text-white">
                      确认重新载入
                    </button>
                  </div>
                </div>
              )}

              {!selectedVariant.currentSpec && (
                <div className="mt-3 rounded-md border border-blue-200 bg-blue-50 p-3 text-xs text-blue-950">
                  <p className="font-semibold">当前款式尚无已确认长期规格。</p>
                  <p className="mt-1">
                    请确认本页已填写的材质、工艺、包装和验收资料，保存后会成为该款式首版长期标准。
                  </p>
                  <label className="mt-3 block font-medium">
                    首版规格确认原因
                    <input value={specReason}
                      onChange={event => setSpecReason(event.target.value)}
                      className="mt-1 min-h-11 w-full rounded-md border border-blue-200 bg-white px-3 text-sm" />
                  </label>
                  <button type="button"
                    disabled={busy || !currentSpecValues.productMaterial.trim()
                      || specReason.trim().length < 5}
                    onClick={() => void saveCurrentSpec(true)}
                    className="mt-3 min-h-11 rounded-md bg-blue-900 px-4 font-semibold text-white disabled:opacity-40">
                    确认并保存首版产品规格
                  </button>
                </div>
              )}

              {selectedVariant.currentSpec && longTermEditorOpen && (
                <div className="mt-3 rounded-md border border-red-200 bg-white p-3 text-xs text-red-950">
                  <p className="font-semibold">
                    此操作会更新该产品款式未来下单默认使用的长期规格。
                  </p>
                  <p className="mt-1">
                    当前模板 V{selectedVariant.currentSpec.revisionNumber}
                    {' '}历史记录会保留；本次订单版本不会因此自动改变。
                  </p>
                  {hasTemplateChanges ? (
                    <p className="mt-2 rounded bg-amber-50 p-2 text-amber-950">
                      差异字段：{changedTemplateFields
                        .map(key => templateFieldLabels[key])
                        .join('、')}
                    </p>
                  ) : (
                    <p className="mt-2 rounded bg-slate-100 p-2 text-slate-800">
                      当前资料与长期模板一致；提交不会生成新版本。
                    </p>
                  )}
                  <label className="mt-3 block font-medium">
                    长期规格变更原因
                    <textarea rows={2} value={specReason}
                      onChange={event => setSpecReason(event.target.value)}
                      className="mt-1 w-full rounded-md border border-red-200 p-2 text-sm" />
                  </label>
                  <div className="mt-3 flex flex-wrap gap-2">
                    <button type="button" onClick={() => setLongTermEditorOpen(false)}
                      className="min-h-10 rounded-md border border-slate-300 px-3 font-medium text-slate-800">
                      取消
                    </button>
                    <button type="button"
                      disabled={busy || !currentSpecValues.productMaterial.trim()
                        || specReason.trim().length < 5}
                      onClick={() => void saveCurrentSpec(true)}
                      className="min-h-10 rounded-md bg-red-800 px-3 font-semibold text-white disabled:opacity-40">
                      确认更新长期标准
                    </button>
                  </div>
                  <details className="mt-3 rounded border border-slate-200 p-2 text-slate-700">
                    <summary className="cursor-pointer font-medium">
                      高级：保存待确认草稿
                    </summary>
                    <p className="mt-1">
                      草稿只代表尚未确认的长期产品标准，不能用于正式下单。
                    </p>
                    <button type="button"
                      disabled={busy || !currentSpecValues.productMaterial.trim()
                        || specReason.trim().length < 5}
                      onClick={() => void saveCurrentSpec(false)}
                      className="mt-2 min-h-10 rounded-md border border-slate-300 bg-white px-3 font-medium text-slate-800 disabled:opacity-40">
                      保存规格草稿
                    </button>
                  </details>
                </div>
              )}
            </>
          )}
        </section>
      )}

      {message && (
        <p role="status" className="mt-2 break-words rounded-md border border-blue-200 bg-white px-3 py-2 text-xs text-blue-950">
          {message}
        </p>
      )}
    </div>
  );
}
