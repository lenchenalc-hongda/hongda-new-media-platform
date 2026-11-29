'use client';

import Link from 'next/link';
import React from 'react';
import {
  useEffect,
  useId,
  useRef,
  useState,
  type ChangeEvent,
  type KeyboardEvent,
} from 'react';
import {
  loadWosV1CpcProjects,
  sanitizeWosCpcSearchQuery,
  searchWosV1CpcCustomers,
  type WosV1CpcCustomerOption,
  type WosV1CpcProjectOption,
  type WosV1CpcSelection,
} from '@/lib/workshop-orders/production-cpc-options';

function searchErrorMessage(code: string): string {
  if (code === 'UNAUTHENTICATED' || code === 'WOS_CPC_OPTIONS_FORBIDDEN') {
    return '登录已失效或当前账号无客户池读取权限，请重新登录。';
  }
  if (code === 'WOS_CPC_OPTIONS_NETWORK_ERROR') {
    return '客户池网络读取失败，请稍后重试。';
  }
  return '客户池暂不可用，请稍后重试。';
}

function projectErrorMessage(code: string): string {
  if (code === 'WOS_CPC_OPTIONS_FORBIDDEN' || code === 'UNAUTHENTICATED') {
    return '当前账号无权读取该客户的项目。';
  }
  return '项目列表读取失败，请重试或联系管理员。';
}

export default function ProductionCpcSelector({
  disabled,
  selection,
  showErrors,
  onBindingChange,
}: {
  readonly disabled: boolean;
  readonly selection: WosV1CpcSelection | null;
  readonly showErrors: boolean;
  readonly onBindingChange: (
    customer: WosV1CpcCustomerOption | null,
    selection: WosV1CpcSelection | null,
  ) => void;
}) {
  const [customerQuery, setCustomerQuery] = useState('');
  const [customerOptions, setCustomerOptions] = useState<
    readonly WosV1CpcCustomerOption[]
  >([]);
  const [selectedCustomer, setSelectedCustomer] =
    useState<WosV1CpcCustomerOption | null>(null);
  const [projects, setProjects] = useState<readonly WosV1CpcProjectOption[]>([]);
  const [projectId, setProjectId] = useState('');
  const [customerLoading, setCustomerLoading] = useState(false);
  const [projectLoading, setProjectLoading] = useState(false);
  const [customerError, setCustomerError] = useState('');
  const [projectError, setProjectError] = useState('');
  const [open, setOpen] = useState(false);
  const [activeIndex, setActiveIndex] = useState(-1);
  const customerRequestSequence = useRef(0);
  const projectRequestSequence = useRef(0);
  const blurTimer = useRef<number | null>(null);
  const inputRef = useRef<HTMLInputElement | null>(null);
  const listboxId = useId();
  const optionIdPrefix = useId();

  useEffect(() => {
    const sequence = ++customerRequestSequence.current;
    const query = sanitizeWosCpcSearchQuery(customerQuery);
    if (disabled || selectedCustomer || !open || !query) {
      setCustomerOptions([]);
      setCustomerLoading(false);
      setActiveIndex(-1);
      return;
    }
    setCustomerLoading(true);
    setCustomerError('');
    const controller = new AbortController();
    const timer = window.setTimeout(() => {
      void searchWosV1CpcCustomers(query, controller.signal)
        .then(result => {
          if (controller.signal.aborted
            || sequence !== customerRequestSequence.current) return;
          if (!result.ok || !result.data) {
            setCustomerOptions([]);
            setCustomerError(searchErrorMessage(result.code));
            return;
          }
          setCustomerOptions(result.data);
          setActiveIndex(result.data.length > 0 ? 0 : -1);
        })
        .finally(() => {
          if (!controller.signal.aborted
            && sequence === customerRequestSequence.current) {
            setCustomerLoading(false);
          }
        });
    }, 280);
    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [customerQuery, disabled, open, selectedCustomer]);

  useEffect(() => {
    const sequence = ++projectRequestSequence.current;
    if (!selectedCustomer || disabled) {
      setProjects([]);
      setProjectLoading(false);
      return;
    }
    const controller = new AbortController();
    setProjects([]);
    setProjectId('');
    setProjectLoading(true);
    setProjectError('');
    void loadWosV1CpcProjects(selectedCustomer.id, controller.signal)
      .then(result => {
        if (controller.signal.aborted
          || sequence !== projectRequestSequence.current) return;
        if (!result.ok || !result.data) {
          setProjectError(projectErrorMessage(result.code));
          return;
        }
        setProjects(result.data);
      })
      .finally(() => {
        if (!controller.signal.aborted
          && sequence === projectRequestSequence.current) {
          setProjectLoading(false);
        }
      });
    return () => controller.abort();
  }, [disabled, selectedCustomer]);

  useEffect(() => {
    return () => {
      if (blurTimer.current !== null) {
        window.clearTimeout(blurTimer.current);
      }
    };
  }, []);

  useEffect(() => {
    if (!open || activeIndex < 0) return;
    document.getElementById(`${optionIdPrefix}-${activeIndex}`)
      ?.scrollIntoView({ block: 'nearest' });
  }, [activeIndex, open, optionIdPrefix]);

  function changeCustomer(event: ChangeEvent<HTMLInputElement>): void {
    customerRequestSequence.current += 1;
    projectRequestSequence.current += 1;
    setCustomerQuery(event.target.value);
    setSelectedCustomer(null);
    setProjects([]);
    setProjectId('');
    setProjectError('');
    setCustomerError('');
    setOpen(true);
    onBindingChange(null, null);
  }

  function selectCustomer(customer: WosV1CpcCustomerOption): void {
    projectRequestSequence.current += 1;
    setSelectedCustomer(customer);
    setCustomerQuery(customer.name);
    setCustomerOptions([]);
    setCustomerError('');
    setProjects([]);
    setProjectId('');
    setProjectLoading(true);
    setProjectError('');
    setOpen(false);
    setActiveIndex(-1);
    onBindingChange(customer, null);
  }

  function clearCustomer(): void {
    customerRequestSequence.current += 1;
    projectRequestSequence.current += 1;
    setCustomerQuery('');
    setSelectedCustomer(null);
    setCustomerOptions([]);
    setProjects([]);
    setProjectId('');
    setCustomerError('');
    setProjectError('');
    setOpen(true);
    onBindingChange(null, null);
    window.setTimeout(() => inputRef.current?.focus(), 0);
  }

  function selectProject(nextProjectId: string): void {
    setProjectId(nextProjectId);
    const project = projects.find(row => row.id === nextProjectId);
    if (!selectedCustomer || !project
      || project.customerId !== selectedCustomer.id) {
      setProjectError('客户与项目关联无效。');
      onBindingChange(selectedCustomer, null);
      return;
    }
    setProjectError('');
    onBindingChange(selectedCustomer, {
      customerId: selectedCustomer.id,
      customerName: selectedCustomer.name,
      projectId: project.id,
      projectName: project.name,
      projectOwnerProfileId: project.ownerProfileId,
    });
  }

  function handleCustomerKeyDown(event: KeyboardEvent<HTMLInputElement>): void {
    if (event.key === 'Escape') {
      setOpen(false);
      setActiveIndex(-1);
      return;
    }
    if (event.key === 'ArrowDown') {
      event.preventDefault();
      setOpen(true);
      setActiveIndex(current =>
        customerOptions.length === 0
          ? -1
          : Math.min(current + 1, customerOptions.length - 1));
      return;
    }
    if (event.key === 'ArrowUp') {
      event.preventDefault();
      setOpen(true);
      setActiveIndex(current =>
        customerOptions.length === 0
          ? -1
          : Math.max(current - 1, 0));
      return;
    }
    if (event.key === 'Enter' && open && activeIndex >= 0) {
      const customer = customerOptions[activeIndex];
      if (customer) {
        event.preventDefault();
        selectCustomer(customer);
      }
    }
  }

  const noCustomerQuery = !sanitizeWosCpcSearchQuery(customerQuery);
  const noSearchResults = open
    && !customerLoading
    && !customerError
    && !noCustomerQuery
    && customerOptions.length === 0;

  return (
    <>
      <div className="relative min-w-0 sm:col-span-2 xl:col-span-2">
        <div className="grid gap-4 sm:grid-cols-2">
          <div className="relative min-w-0">
            <label
              htmlFor="customerName"
              className="text-xs font-medium text-gray-700"
            >
              客户名称<span className="ml-1 text-red-600">*</span>
            </label>
            <div className="relative mt-1">
              <input
                ref={inputRef}
                id="customerName"
                name="customerName"
                type="text"
                autoComplete="off"
                role="combobox"
                aria-autocomplete="list"
                aria-expanded={open}
                aria-controls={listboxId}
                aria-activedescendant={open && activeIndex >= 0
                  ? `${optionIdPrefix}-${activeIndex}`
                  : undefined}
                value={customerQuery}
                disabled={disabled}
                placeholder="输入客户名称搜索现有客户池"
                className="min-h-11 w-full rounded-lg border border-gray-300 bg-white px-3 py-2 pr-9 text-sm text-gray-900 outline-none focus:border-blue-500 focus:ring-1 focus:ring-blue-500 disabled:bg-gray-100"
                onChange={changeCustomer}
                onFocus={() => {
                  if (blurTimer.current !== null) {
                    window.clearTimeout(blurTimer.current);
                  }
                  setOpen(true);
                }}
                onBlur={() => {
                  blurTimer.current = window.setTimeout(() => setOpen(false), 120);
                }}
                onKeyDown={handleCustomerKeyDown}
              />
              {(customerQuery || selectedCustomer) && !disabled && (
                <button
                  type="button"
                  aria-label="清除客户选择"
                  onClick={clearCustomer}
                  className="absolute right-1 top-1 flex h-9 w-9 items-center justify-center rounded-md text-lg text-gray-500 hover:bg-gray-100 hover:text-gray-900"
                >
                  ×
                </button>
              )}
            </div>

            {selectedCustomer && (
              <p className="mt-1 text-xs font-medium text-emerald-700">
                已关联客户池
                {selectedCustomer.status === 'pending_review' && ' · 待复核'}
              </p>
            )}
            {showErrors && !selectedCustomer && (
              <p className="mt-1 text-xs text-red-600">
                请从客户池搜索并选择客户。
              </p>
            )}
            {!selectedCustomer && noCustomerQuery && (
              <p className="mt-1 text-xs text-gray-500">
                纯手工输入不会创建正式订单；必须先选择客户池记录。
              </p>
            )}

            {open && !selectedCustomer && !noCustomerQuery && (
              <div
                id={listboxId}
                role="listbox"
                aria-label="CPC 客户搜索结果"
                className="absolute left-0 right-0 top-full z-40 mt-1 max-h-64 overflow-y-auto rounded-lg border border-gray-200 bg-white shadow-xl"
              >
                {customerLoading && (
                  <p className="px-3 py-3 text-xs text-gray-600">
                    正在搜索客户池…
                  </p>
                )}
                {!customerLoading && customerError && (
                  <p className="px-3 py-3 text-xs text-red-700">{customerError}</p>
                )}
                {!customerLoading && !customerError
                  && customerOptions.map((customer, index) => (
                    <button
                      key={customer.id}
                      id={`${optionIdPrefix}-${index}`}
                      type="button"
                      role="option"
                      aria-selected={activeIndex === index}
                      onPointerDown={event => event.preventDefault()}
                      onMouseEnter={() => setActiveIndex(index)}
                      onClick={() => selectCustomer(customer)}
                      className={
                        'block min-h-11 w-full border-b border-gray-100 px-3 py-2 text-left text-sm text-gray-900 last:border-0 '
                        + (activeIndex === index ? 'bg-blue-50' : 'bg-white hover:bg-blue-50')
                      }
                    >
                      <span className="font-medium">{customer.name}</span>
                      {customer.status === 'pending_review' && (
                        <span className="ml-2 text-xs text-amber-700">待复核</span>
                      )}
                    </button>
                  ))}
                {noSearchResults && (
                  <div className="px-3 py-3 text-xs text-gray-700">
                    <p>没有匹配客户。请先到 CPC 客户池建立客户。</p>
                    <Link
                      href="/customer-projects/customers"
                      className="mt-1 inline-block text-blue-700 hover:underline"
                    >
                      前往 CPC 客户管理
                    </Link>
                  </div>
                )}
              </div>
            )}
          </div>

          <div className="min-w-0">
            <label
              htmlFor="projectName"
              className="text-xs font-medium text-gray-700"
            >
              项目名称<span className="ml-1 text-red-600">*</span>
            </label>
            <select
              id="projectName"
              name="projectName"
              value={projectId || selection?.projectId || ''}
              disabled={disabled || !selectedCustomer || projectLoading}
              onChange={event => selectProject(event.target.value)}
              className="mt-1 min-h-11 w-full rounded-lg border border-gray-300 bg-white px-3 py-2 text-sm text-gray-900 outline-none focus:border-blue-500 focus:ring-1 focus:ring-blue-500 disabled:bg-gray-100"
            >
              <option value="">
                {!selectedCustomer
                  ? '请先选择客户'
                  : projectLoading
                    ? '正在读取该客户的项目…'
                    : projects.length === 0
                      ? '该客户没有有效项目'
                      : '请选择该客户的有效项目'}
              </option>
              {projects.map(project => (
                <option key={project.id} value={project.id}>
                  {project.name}
                </option>
              ))}
            </select>
            {selectedCustomer && !projectLoading && projects.length === 0
              && !projectError && (
                <p className="mt-1 text-xs text-amber-800">
                  该客户没有有效项目。请先到 CPC 建立项目。
                  <Link
                    href="/customer-projects/projects/new"
                    className="ml-1 text-blue-700 hover:underline"
                  >
                    前往新建项目
                  </Link>
                </p>
              )}
            {projectError && (
              <p className="mt-1 text-xs text-red-600">{projectError}</p>
            )}
            {showErrors && selectedCustomer && !selection && !projectError && (
              <p className="mt-1 text-xs text-red-600">
                请选择该客户的有效 CPC 项目。
              </p>
            )}
            {selection && (
              <p className="mt-1 text-xs font-medium text-emerald-700">
                项目与负责人已关联
              </p>
            )}
          </div>
        </div>
      </div>
    </>
  );
}
