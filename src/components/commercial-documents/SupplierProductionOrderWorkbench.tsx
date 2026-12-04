'use client';

import { useEffect, useMemo, useRef, useState } from 'react';
import Link from 'next/link';
import { createClient } from '@/lib/supabase/client';
import {
  buildSupplierOrderPrintableSnapshot,
  formatSupplierMoney,
  supplierOrderFilePath,
  toThousandths,
  validateSupplierOrder,
  type SupplierOrderAttachment,
  type SupplierOrderLine,
  type SupplierOrderPayload,
} from '@/lib/commercial-supplier-orders/validation';
import { SUPPLIER_FILE_BUCKET } from '@/lib/commercial-supplier-orders/server';
import {
  MAX_SUPPLIER_SYSTEM_LOCKS,
  isoToShanghaiDateTimeInput,
  shanghaiDateTimeInputToIso,
  supplierOrderHasSystemLockData,
  supplierOrderSystemLocks,
  type SupplierSystemLock,
} from '@/lib/commercial-supplier-orders/system-lock';
import SupplierOrderPreview from '@/components/commercial-documents/SupplierOrderPreview';

type Supplier = {
  id: string;
  supplier_no: string;
  company_name: string;
  category: string;
  contact_name: string;
  phone: string;
  address: string;
  default_payment_terms: string;
  default_delivery_terms: string;
  status: 'active' | 'inactive';
  version: number;
};

type Product = {
  id: string;
  supplier_id: string;
  product_no: string;
  name: string;
  category: string;
  spec_model: string;
  material_process: string;
  unit: string;
  image_path: string | null;
  price_type: 'FIXED' | 'NEGOTIATED';
  base_price_thousandths: number | null;
  last_purchase_price_thousandths: number | null;
  notes: string;
  status: 'active' | 'inactive';
  version: number;
};

type DraftSummary = {
  id: string;
  supplier_name: string;
  revision: number;
  updated_at: string;
};

type ConfirmedSummary = {
  id: string;
  order_no: string;
  latest_version: number;
  supplier_id: string | null;
  supplier_mode: string;
};

type VersionRow = {
  version: number;
  snapshot: SupplierOrderPayload;
  saved_at: string;
};

type OrderFields = Record<string, string> & {
  supplierId: string;
  supplierMode: 'REGISTERED' | 'TEMPORARY';
  supplier: string;
  supplierNo: string;
  supplierCategory: string;
  contact: string;
  phone: string;
  address: string;
  orderDate: string;
  deliveryDate: string;
  buyerName: string;
  // Compatibility-only legacy keys: hidden in the UI, preserved for historical snapshots.
  customerReferenceId: string;
  customerName: string;
  cpcProjectId: string;
  project: string;
  material: string;
  dimensionsColors: string;
  printingProcess: string;
  sampleRequirement: string;
  qualityStandard: string;
  packagingRequirement: string;
  inspectionRequirement: string;
  specialRequirements: string;
  receiver: string;
  receiverPhone: string;
  deliveryAddress: string;
  shipping: string;
  freightPayer: string;
  tax: string;
  payment: string;
  remarks: string;
  systemLockEnabled: string;
  systemLockTime: string;
  systemLockPassword: string;
};

const CATEGORIES = [
  '机器设备','夹具与配件','热转印花膜','数码花膜','版费 / 制版','加工费用','其他费用',
];
const today = () => new Date().toLocaleDateString('en-CA');

function emptyOrder(userName: string): OrderFields {
  return {
    supplierId: '',
    supplierMode: 'TEMPORARY',
    supplier: '',
    supplierNo: '',
    supplierCategory: '',
    contact: '',
    phone: '',
    address: '',
    orderDate: today(),
    deliveryDate: '',
    buyerName: userName,
    customerReferenceId: '',
    customerName: '',
    cpcProjectId: '',
    project: '',
    material: '',
    dimensionsColors: '',
    printingProcess: '',
    sampleRequirement: '',
    qualityStandard: '',
    packagingRequirement: '',
    inspectionRequirement: '',
    specialRequirements: '',
    receiver: '',
    receiverPhone: '',
    deliveryAddress: '',
    shipping: '',
    freightPayer: '供方承担',
    tax: '未约定',
    payment: '',
    remarks: '',
    systemLockEnabled: 'false',
    systemLockTime: '',
    systemLockPassword: '',
  };
}

function emptySnapshot(userName: string): SupplierOrderPayload {
  return {
    order: emptyOrder(userName),
    systemLocks: [],
    lines: [],
    attachments: [],
  };
}

function newLine(id: number, category: string, product?: Product): SupplierOrderLine {
  if (!product) {
    return {
      id,
      category,
      name: '',
      spec: '',
      material: '',
      unit: '项',
      quantity: '1',
      price: '',
      note: '',
      priceType: 'TEMPORARY',
      priceSource: 'MANUAL_TEMPORARY',
    };
  }
  const fixed = product.price_type === 'FIXED';
  return {
    id,
    category: product.category,
    supplierProductId: product.id,
    productNo: product.product_no,
    name: product.name,
    spec: product.spec_model,
    material: product.material_process,
    unit: product.unit,
    quantity: '1',
    price: fixed && product.base_price_thousandths !== null
      ? (product.base_price_thousandths / 1000).toFixed(3).replace(/0+$/, '').replace(/\.$/, '')
      : '',
    note: fixed
      ? product.notes
      : [
        product.notes,
        product.last_purchase_price_thousandths === null
          ? ''
          : '最近采购参考价：¥' + formatSupplierMoney(product.last_purchase_price_thousandths),
      ].filter(Boolean).join('\n'),
    priceType: fixed ? 'FIXED' : 'NEGOTIATED',
    priceSource: fixed ? 'SUPPLIER_FIXED' : 'SUPPLIER_NEGOTIATED',
    photoPath: product.image_path || undefined,
  };
}

function Field({
  label,
  value,
  onChange,
  type = 'text',
  multiline = false,
  required = false,
  disabled = false,
  placeholder,
  maxLength = 500,
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  type?: string;
  multiline?: boolean;
  required?: boolean;
  disabled?: boolean;
  placeholder?: string;
  maxLength?: number;
}) {
  return (
    <label className="block min-w-0">
      <span className="mb-1 block text-xs font-medium text-slate-600">
        {label}{required && <span className="ml-1 text-red-600">*</span>}
      </span>
      {multiline ? (
        <textarea rows={3} value={value} disabled={disabled} maxLength={maxLength}
          placeholder={placeholder}
          onChange={event => onChange(event.target.value)}
          className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm disabled:bg-slate-100" />
      ) : (
        <input type={type} value={value} disabled={disabled} maxLength={maxLength}
          placeholder={placeholder}
          onChange={event => onChange(event.target.value)}
          className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm disabled:bg-slate-100" />
      )}
    </label>
  );
}

function Card({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <section className="space-y-3 rounded-lg border border-slate-200 bg-white p-4">
      <h2 className="text-sm font-semibold text-slate-900">{title}</h2>
      {children}
    </section>
  );
}

async function waitForSupplierPrintReady() {
  if (document.fonts?.ready) await document.fonts.ready;
  const images = Array.from(
    document.querySelectorAll<HTMLImageElement>('#supplier-print img'),
  );
  await Promise.race([
    Promise.all(images.map(image => image.decode().catch(() => undefined))),
    new Promise(resolve => window.setTimeout(resolve, 3000)),
  ]);
  await new Promise<void>(resolve =>
    window.requestAnimationFrame(() =>
      window.requestAnimationFrame(() => resolve())));
}

function attachSupplierPrintDocument(): () => void {
  const printRoot = document.getElementById('supplier-print');
  if (!printRoot?.parentNode) {
    throw new Error('supplier print root is unavailable');
  }
  const placeholder = document.createComment('supplier-print-placeholder');
  printRoot.parentNode.replaceChild(placeholder, printRoot);
  document.body.appendChild(printRoot);
  let restored = false;
  return () => {
    if (restored) return;
    restored = true;
    placeholder.parentNode?.replaceChild(printRoot, placeholder);
  };
}

export default function SupplierProductionOrderWorkbench({
  userName,
  userRole,
  profileId,
  orgId,
}: {
  userName: string;
  userRole: string;
  profileId: string;
  orgId: string;
}) {
  const [snapshot, setSnapshot] = useState<SupplierOrderPayload>(
    () => emptySnapshot(userName),
  );
  const [nextId, setNextId] = useState(1);
  const [draftId, setDraftId] = useState('');
  const [draftRevision, setDraftRevision] = useState(0);
  const [lastSavedSnapshot, setLastSavedSnapshot] = useState('');
  const [confirmedId, setConfirmedId] = useState('');
  const [confirmedVersion, setConfirmedVersion] = useState(0);
  const [confirmedNo, setConfirmedNo] = useState('');
  const [displayedVersion, setDisplayedVersion] = useState(0);
  const [versionHistory, setVersionHistory] = useState<VersionRow[]>([]);
  const [revising, setRevising] = useState(false);
  const [readOnly, setReadOnly] = useState(false);
  const [ownerReadOnly, setOwnerReadOnly] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const [errors, setErrors] = useState<string[]>([]);
  const [activePane, setActivePane] = useState<'edit' | 'preview'>('edit');
  const [libraryOpen, setLibraryOpen] = useState(false);
  const [libraryTab, setLibraryTab] = useState<'drafts' | 'confirmed'>('drafts');
  const [libraryQuery, setLibraryQuery] = useState('');
  const [drafts, setDrafts] = useState<DraftSummary[]>([]);
  const [confirmedOrders, setConfirmedOrders] = useState<ConfirmedSummary[]>([]);
  const [supplierOpen, setSupplierOpen] = useState(false);
  const [supplierSearch, setSupplierSearch] = useState('');
  const [supplierOptions, setSupplierOptions] = useState<Supplier[]>([]);
  const [suppliersLoading, setSuppliersLoading] = useState(false);
  const [selectedSupplier, setSelectedSupplier] = useState<Supplier | null>(null);
  const [supplierProducts, setSupplierProducts] = useState<Product[]>([]);
  const [productSearch, setProductSearch] = useState('');
  const [photoUrls, setPhotoUrls] = useState<Record<string, string>>({});
  const [attachmentBusy, setAttachmentBusy] = useState('');
  const [linePhotoItemId, setLinePhotoItemId] = useState<number | null>(null);
  const linePhotoInput = useRef<HTMLInputElement | null>(null);
  const attachmentInput = useRef<HTMLInputElement | null>(null);
  const saveRequest = useRef<{ fingerprint: string; requestId: string } | null>(null);
  const issueRequest = useRef<{ fingerprint: string; requestId: string } | null>(null);
  const issueInFlight = useRef(false);
  const printInFlight = useRef(false);

  const order = snapshot.order as OrderFields;
  const lines = snapshot.lines;
  const attachments = snapshot.attachments ?? [];
  const printable = useMemo(
    () => buildSupplierOrderPrintableSnapshot(snapshot),
    [snapshot],
  );
  const unsaved = Boolean(
    lastSavedSnapshot
    && JSON.stringify(snapshot) !== lastSavedSnapshot,
  );
  const canManageProducts = ['admin', 'manager'].includes(userRole);
  const equipmentSupplier = selectedSupplier?.category === '设备供应商'
    || order.supplierCategory === '设备供应商';
  const systemLocks = useMemo(
    () => supplierOrderSystemLocks(order, snapshot.systemLocks),
    [order, snapshot.systemLocks],
  );
  const systemLockEnabled = systemLocks.length > 0;

  const patchOrder = (key: keyof OrderFields, value: string) => {
    setSnapshot(previous => ({
      ...previous,
      order: { ...previous.order, [key]: value },
    }));
    setErrors([]);
    setMessage('');
    issueRequest.current = null;
  };

  function replaceSystemLocks(locks: SupplierSystemLock[]) {
    const first = locks[0];
    setSnapshot(previous => ({
      ...previous,
      systemLocks: locks,
      order: {
        ...previous.order,
        systemLockEnabled: locks.length > 0 ? 'true' : 'false',
        systemLockTime: first?.lockTime ?? '',
        systemLockPassword: first?.password ?? '',
      },
    }));
    setErrors([]);
    setMessage('');
    issueRequest.current = null;
  }

  function setSystemLockEnabled(enabled: boolean) {
    if (!enabled) {
      replaceSystemLocks([]);
      return;
    }
    replaceSystemLocks(
      systemLocks.length > 0
        ? systemLocks
        : [{ lockTime: '', password: '' }],
    );
  }

  function patchSystemLock(index: number, patch: Partial<SupplierSystemLock>) {
    replaceSystemLocks(
      systemLocks.map((lock, lockIndex) =>
        lockIndex === index ? { ...lock, ...patch } : lock),
    );
  }

  function addSystemLock() {
    if (systemLocks.length >= MAX_SUPPLIER_SYSTEM_LOCKS) return;
    replaceSystemLocks([...systemLocks, { lockTime: '', password: '' }]);
    setMessage(
      systemLocks.length === 1
        ? '已增加第二道系统锁'
        : '已增加第三道系统锁',
    );
  }

  function removeSystemLock(index: number) {
    if (index === 0 || systemLocks.length <= 1) return;
    const lock = systemLocks[index];
    if (lock && (lock.lockTime || lock.password)
      && !window.confirm('确定删除这道系统锁吗？保存后将以新版本生效。')) return;
    replaceSystemLocks(systemLocks.filter((_, lockIndex) => lockIndex !== index));
  }

  async function generateSystemLockPassword(index: number) {
    if (!selectedSupplier
      || selectedSupplier.category !== '设备供应商'
      || selectedSupplier.status !== 'active') {
      setErrors(['请选择已建档且启用的设备供应商']);
      return;
    }
    const current = systemLocks[index];
    if (current?.password && !window.confirm(
      `确定重新生成第 ${index + 1} 道系统锁密码吗？正式单据需创建新版本后才会替换旧密码。`,
    )) return;
    setBusy(true);
    setErrors([]);
    setMessage('正在生成安全随机密码…');
    try {
      const response = await fetch(
        '/api/commercial-documents/production-orders/system-lock-password',
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ supplierId: selectedSupplier.id }),
        },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok || !/^\d{8}$/.test(String(json?.password ?? ''))) {
        throw new Error(json?.message || '系统锁密码生成失败');
      }
      patchSystemLock(index, { password: String(json.password) });
      setMessage(
        `第 ${index + 1} 道 8 位系统锁密码已生成；保存草稿或正式开具后随单据版本归档`,
      );
    } catch (error) {
      setErrors([error instanceof Error ? error.message : '系统锁密码生成失败']);
      setMessage('');
    } finally {
      setBusy(false);
    }
  }

  async function copySystemLockPassword(index: number) {
    const password = systemLocks[index]?.password;
    if (!password) return;
    try {
      await navigator.clipboard.writeText(password);
      setMessage(`第 ${index + 1} 道系统锁密码已复制到剪贴板`);
    } catch {
      setMessage('系统锁密码复制失败，请直接选中密码手动复制');
    }
  }

  const patchAttachment = (next: SupplierOrderAttachment[]) => {
    setSnapshot(previous => ({ ...previous, attachments: next }));
    issueRequest.current = null;
  };

  function newOrder() {
    if (unsaved && !window.confirm('当前内容尚未保存，确定新建布产单吗？')) return;
    setSnapshot(emptySnapshot(userName));
    setNextId(1);
    setDraftId('');
    setDraftRevision(0);
    setLastSavedSnapshot('');
    setConfirmedId('');
    setConfirmedVersion(0);
    setConfirmedNo('');
    setDisplayedVersion(0);
    setVersionHistory([]);
    setSelectedSupplier(null);
    setSupplierProducts([]);
    setReadOnly(false);
    setOwnerReadOnly(false);
    setRevising(false);
    setErrors([]);
    setMessage('');
  }

  useEffect(() => {
    if (!supplierOpen) return;
    const controller = new AbortController();
    const timer = window.setTimeout(async () => {
      setSuppliersLoading(true);
      try {
        const params = new URLSearchParams({ status: 'active' });
        if (supplierSearch.trim()) params.set('search', supplierSearch.trim());
        const response = await fetch(
          '/api/commercial-documents/suppliers?' + params.toString(),
          { cache: 'no-store', signal: controller.signal },
        );
        const json = await response.json().catch(() => null);
        if (!controller.signal.aborted) {
          setSupplierOptions(response.ok && json?.ok ? json.suppliers ?? [] : []);
        }
      } finally {
        if (!controller.signal.aborted) setSuppliersLoading(false);
      }
    }, 220);
    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [supplierOpen, supplierSearch]);

  useEffect(() => {
    const paths = Array.from(new Set([
      ...lines.map(line => line.photoPath || ''),
      ...attachments.map(row => row.path),
    ].filter(Boolean)));
    if (paths.length === 0) {
      setPhotoUrls({});
      return;
    }
    const client = createClient();
    if (!client) return;
    let cancelled = false;
    void Promise.all(paths.map(async path => {
      const signed = await client.storage.from(SUPPLIER_FILE_BUCKET)
        .createSignedUrl(path, 3600);
      return signed.data?.signedUrl ? [path, signed.data.signedUrl] as const : null;
    })).then(rows => {
      if (!cancelled) {
        setPhotoUrls(Object.fromEntries(rows.filter(
          (row): row is readonly [string, string] => row !== null,
        )));
      }
    });
    return () => { cancelled = true; };
  }, [lines, attachments]);

  useEffect(() => {
    const params = new URLSearchParams(window.location.search);
    const draftIdParam = params.get('draftId') || '';
    const confirmedIdParam = params.get('confirmedId') || '';
    if (draftIdParam) void openDraft(draftIdParam, params.get('readonly') === '1');
    else if (confirmedIdParam) void openConfirmed(confirmedIdParam);
    // Deep links are resolved once for this mounted workbench.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  async function loadLibrary() {
    const [draftResponse, confirmedResponse] = await Promise.all([
      fetch('/api/commercial-documents/production-orders/drafts', { cache: 'no-store' }),
      fetch('/api/commercial-documents/production-orders/confirmed', { cache: 'no-store' }),
    ]);
    const [draftJson, confirmedJson] = await Promise.all([
      draftResponse.json().catch(() => null),
      confirmedResponse.json().catch(() => null),
    ]);
    if (draftResponse.ok && draftJson?.ok) setDrafts(draftJson.drafts ?? []);
    if (confirmedResponse.ok && confirmedJson?.ok) setConfirmedOrders(confirmedJson.orders ?? []);
  }

  async function openLibrary() {
    await loadLibrary();
    setLibraryOpen(true);
  }

  async function selectSupplier(supplier: Supplier) {
    if (lines.length > 0
      && order.supplierId !== supplier.id
      && !window.confirm('切换供应商会清空当前产品明细，确定继续吗？')) return;
    setSelectedSupplier(supplier);
    setSupplierProducts([]);
    setSnapshot(previous => ({
      ...previous,
      order: {
        ...previous.order,
        supplierId: supplier.id,
        supplierMode: 'REGISTERED',
        supplier: supplier.company_name,
        supplierNo: supplier.supplier_no,
        supplierCategory: supplier.category,
        contact: supplier.contact_name,
        phone: supplier.phone,
        address: supplier.address,
        payment: supplier.default_payment_terms,
        shipping: supplier.default_delivery_terms,
        systemLockEnabled: 'false',
        systemLockTime: '',
        systemLockPassword: '',
      },
      systemLocks: [],
      lines: [],
    }));
    setNextId(1);
    setSupplierOpen(false);
    await openSupplierProducts(supplier.id);
  }

  function useTemporarySupplier() {
    if (lines.length > 0
      && !window.confirm('切换为临时供应商会清空当前产品明细，确定继续吗？')) return;
    setSelectedSupplier(null);
    setSupplierProducts([]);
    setSnapshot(previous => ({
      ...previous,
      order: {
        ...previous.order,
        supplierId: '',
        supplierMode: 'TEMPORARY',
        supplierNo: '',
        supplierCategory: '',
        systemLockEnabled: 'false',
        systemLockTime: '',
        systemLockPassword: '',
      },
      systemLocks: [],
      lines: [],
    }));
    setNextId(1);
    setSupplierOpen(false);
  }

  function addProduct(product: Product) {
    if (order.supplierId !== product.supplier_id) {
      setMessage('该产品不属于当前供应商');
      return;
    }
    setSnapshot(previous => ({
      ...previous,
      lines: [...previous.lines, newLine(nextId, product.category, product)],
    }));
    setNextId(value => value + 1);
    issueRequest.current = null;
  }

  function addTemporaryLine(category = CATEGORIES[0]) {
    setSnapshot(previous => ({
      ...previous,
      lines: [...previous.lines, newLine(nextId, category)],
    }));
    setNextId(value => value + 1);
    issueRequest.current = null;
  }

  function updateLine(id: number, patch: Partial<SupplierOrderLine>) {
    setSnapshot(previous => ({
      ...previous,
      lines: previous.lines.map(line => line.id === id ? { ...line, ...patch } : line),
    }));
    issueRequest.current = null;
  }

  function removeLine(id: number) {
    setSnapshot(previous => ({
      ...previous,
      lines: previous.lines.filter(line => line.id !== id),
    }));
    issueRequest.current = null;
  }

  function moveLine(id: number, direction: -1 | 1) {
    setSnapshot(previous => {
      const index = previous.lines.findIndex(line => line.id === id);
      const target = index + direction;
      if (index < 0 || target < 0 || target >= previous.lines.length) return previous;
      const next = [...previous.lines];
      [next[index], next[target]] = [next[target], next[index]];
      return { ...previous, lines: next };
    });
    issueRequest.current = null;
  }

  async function saveDraft(): Promise<{ id: string; revision: number } | null> {
    if (busy || readOnly) return null;
    const fingerprint = JSON.stringify({ draftId, draftRevision, snapshot });
    const requestId = saveRequest.current?.fingerprint === fingerprint
      ? saveRequest.current.requestId
      : crypto.randomUUID();
    saveRequest.current = { fingerprint, requestId };
    setBusy(true);
    setMessage('正在保存外协布产单草稿…');
    try {
      const response = await fetch(
        '/api/commercial-documents/production-orders/drafts'
        + (draftId ? '/' + encodeURIComponent(draftId) : ''),
        {
          method: draftId ? 'PATCH' : 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            requestId,
            expectedRevision: draftRevision,
            draft: snapshot,
          }),
        },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) throw new Error(json?.message || '草稿保存失败');
      const id = String(json.id ?? json.result?.id ?? '');
      const revision = Number(json.revision ?? json.result?.revision ?? 0);
      if (!id || revision < 1) throw new Error('草稿回执不完整');
      setDraftId(id);
      setDraftRevision(revision);
      setLastSavedSnapshot(JSON.stringify(snapshot));
      saveRequest.current = null;
      await loadLibrary();
      setMessage('云端草稿已保存');
      return { id, revision };
    } catch (error) {
      setMessage(error instanceof Error ? error.message : '草稿保存失败');
      return null;
    } finally {
      setBusy(false);
    }
  }

  useEffect(() => {
    const meaningful = Boolean(
      order.supplier.trim()
      || lines.some(line => line.name.trim() || line.price.trim()),
    );
    if (readOnly || !meaningful || busy
      || JSON.stringify(snapshot) === lastSavedSnapshot) return;
    const timer = window.setTimeout(() => {
      void saveDraft();
    }, 1200);
    return () => window.clearTimeout(timer);
    // saveDraft follows the current immutable supplier-order snapshot.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [snapshot, readOnly, lastSavedSnapshot, busy]);

  async function issueDocument({
    openLibraryAfter = false,
  }: { openLibraryAfter?: boolean } = {}): Promise<SupplierOrderPayload | null> {
    if (issueInFlight.current || (readOnly && !revising)) return null;
    const checked = validateSupplierOrder(snapshot);
    if (!checked.ok) {
      setErrors([checked.message]);
      setMessage('正式开具前请修正布产单');
      return null;
    }
    issueInFlight.current = true;
    setBusy(true);
    try {
      let targetDraftId = draftId;
      const expectedVersion = confirmedId ? confirmedVersion : 0;
      const draftIsCurrent = Boolean(
        draftId && draftRevision > 0 && lastSavedSnapshot === JSON.stringify(snapshot),
      );
      if (!confirmedId && !draftIsCurrent) {
        const saved = await saveDraft();
        if (!saved) return null;
        targetDraftId = saved.id;
      }
      const fingerprint = JSON.stringify({
        confirmedId: confirmedId || null,
        expectedVersion,
        draftId: targetDraftId || null,
        snapshot,
      });
      const requestId = issueRequest.current?.fingerprint === fingerprint
        ? issueRequest.current.requestId
        : crypto.randomUUID();
      issueRequest.current = { fingerprint, requestId };
      const response = await fetch(
        '/api/commercial-documents/production-orders/confirmed',
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            requestId,
            orderId: confirmedId || null,
            draftId: targetDraftId || null,
            expectedVersion,
            snapshot,
          }),
        },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) throw new Error(json?.message || '正式开具失败');
      const confirmedSnapshot = json.snapshot as SupplierOrderPayload;
      const version = Number(json.version ?? 1);
      setSnapshot(confirmedSnapshot);
      setConfirmedId(String(json.orderId ?? ''));
      setConfirmedVersion(version);
      setConfirmedNo(String(json.orderNo ?? ''));
      setDisplayedVersion(version);
      setLastSavedSnapshot(JSON.stringify(confirmedSnapshot));
      setDraftId('');
      setDraftRevision(0);
      setRevising(false);
      setReadOnly(true);
      setVersionHistory(previous => [
        {
          version,
          snapshot: confirmedSnapshot,
          saved_at: String(json.savedAt ?? new Date().toISOString()),
        },
        ...previous.filter(row => row.version !== version),
      ].sort((a, b) => b.version - a.version));
      issueRequest.current = null;
      await loadLibrary();
      setMessage('已正式开具 ' + json.orderNo + ' · V' + version);
      if (openLibraryAfter) {
        setLibraryOpen(true);
        setLibraryTab('confirmed');
      }
      return confirmedSnapshot;
    } catch (error) {
      setMessage(error instanceof Error ? error.message : '正式开具失败');
      return null;
    } finally {
      issueInFlight.current = false;
      setBusy(false);
    }
  }

  async function printDocument() {
    if (printInFlight.current || issueInFlight.current) return;
    printInFlight.current = true;
    setActivePane('preview');
    try {
      const alreadyIssued = Boolean(
        confirmedId && confirmedVersion > 0 && !draftId && !revising && !unsaved,
      );
      if (!alreadyIssued) {
        const confirmed = await issueDocument();
        if (!confirmed) return;
      }
      setMessage('正在准备打印最新正式布产单…');
      await waitForSupplierPrintReady();
      const restorePrintDocument = attachSupplierPrintDocument();
      try {
        window.print();
      } finally {
        restorePrintDocument();
      }
      setMessage('打印窗口已打开；如未显示可再次点击，不会重复开具');
    } catch {
      setMessage('单据已保存，但打印窗口操作失败；可再次点击打印');
    } finally {
      printInFlight.current = false;
    }
  }

  async function openDraft(id: string, detailOnly = false) {
    setBusy(true);
    try {
      const response = await fetch(
        '/api/commercial-documents/production-orders/drafts/' + encodeURIComponent(id),
        { cache: 'no-store' },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok || !json.draft?.order || !Array.isArray(json.draft.lines)) {
        throw new Error(json?.message || '草稿读取失败');
      }
      const draft = json.draft as SupplierOrderPayload;
      setSnapshot(draft);
      setNextId(Math.max(0, ...draft.lines.map(line => line.id)) + 1);
      setDraftId(json.id);
      setDraftRevision(json.revision);
      setLastSavedSnapshot(JSON.stringify(draft));
      const sourcedOrderId = typeof draft.sourceOrderId === 'string'
        && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(draft.sourceOrderId)
        ? draft.sourceOrderId : '';
      setConfirmedId(sourcedOrderId);
      setConfirmedVersion(sourcedOrderId ? Number(draft.sourceOrderVersion ?? 0) : 0);
      setConfirmedNo(sourcedOrderId ? String(draft.sourceOrderNo ?? '') : '');
      setDisplayedVersion(0);
      setVersionHistory([]);
      setReadOnly(Boolean(json.readOnly)
        || detailOnly
        || userRole === 'operator'
          && supplierOrderHasSystemLockData(draft.order, draft.systemLocks));
      setOwnerReadOnly(Boolean(json.readOnly));
      setRevising(false);
      setSelectedSupplier(null);
      setSupplierProducts([]);
      if (draft.order.supplierId) {
        const supplierResponse = await fetch(
          '/api/commercial-documents/suppliers/' + encodeURIComponent(draft.order.supplierId),
          { cache: 'no-store' },
        );
        const supplierJson = await supplierResponse.json().catch(() => null);
        if (supplierResponse.ok && supplierJson?.ok) {
          setSelectedSupplier(supplierJson.supplier);
          setSupplierProducts(supplierJson.products ?? []);
        }
      }
      setLibraryOpen(false);
      setMessage(detailOnly ? '草稿详情已打开 · 只读查看，不会自动保存' : '草稿已打开');
    } catch (error) {
      setMessage(error instanceof Error ? error.message : '草稿读取失败');
    } finally {
      setBusy(false);
    }
  }

  async function openConfirmed(id: string) {
    setBusy(true);
    try {
      const response = await fetch(
        '/api/commercial-documents/production-orders/confirmed/' + encodeURIComponent(id),
        { cache: 'no-store' },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok || !Array.isArray(json.versions) || json.versions.length < 1) {
        throw new Error(json?.message || '正式布产单读取失败');
      }
      const versions = json.versions as VersionRow[];
      const latest = versions[0];
      setSnapshot(latest.snapshot);
      setNextId(Math.max(0, ...latest.snapshot.lines.map(line => line.id)) + 1);
      setConfirmedId(json.order.id);
      setConfirmedVersion(json.order.latest_version);
      setConfirmedNo(json.order.order_no);
      setDisplayedVersion(latest.version);
      setVersionHistory(versions);
      setLastSavedSnapshot(JSON.stringify(latest.snapshot));
      setDraftId('');
      setDraftRevision(0);
      setReadOnly(Boolean(json.readOnly)
        || userRole === 'operator'
          && supplierOrderHasSystemLockData(
            latest.snapshot.order,
            latest.snapshot.systemLocks,
          ));
      setOwnerReadOnly(Boolean(json.readOnly));
      setRevising(false);
      setSelectedSupplier(null);
      setSupplierProducts([]);
      if (latest.snapshot.order.supplierId) {
        const supplierResponse = await fetch(
          '/api/commercial-documents/suppliers/' + encodeURIComponent(latest.snapshot.order.supplierId),
          { cache: 'no-store' },
        );
        const supplierJson = await supplierResponse.json().catch(() => null);
        if (supplierResponse.ok && supplierJson?.ok) {
          setSelectedSupplier(supplierJson.supplier);
          setSupplierProducts(supplierJson.products ?? []);
        }
      }
      setLibraryOpen(false);
      setMessage('已载入 ' + json.order.order_no + ' · V' + latest.version);
    } catch (error) {
      setMessage(error instanceof Error ? error.message : '正式布产单读取失败');
    } finally {
      setBusy(false);
    }
  }

  function viewVersion(version: number) {
    const selected = versionHistory.find(row => row.version === version);
    if (!selected) return;
    setSnapshot(selected.snapshot);
    setDisplayedVersion(version);
    setReadOnly(ownerReadOnly
      || version !== confirmedVersion
      || userRole === 'operator'
        && supplierOrderHasSystemLockData(
          selected.snapshot.order,
          selected.snapshot.systemLocks,
        ));
    setRevising(false);
    setMessage(version === confirmedVersion ? '正在查看最新正式版本' : '正在查看历史 V' + version);
  }

  async function uploadFile(file: File, kind: 'line' | 'attachment') {
    if (!file) return;
    const allowed = ['image/jpeg','image/png','image/webp','application/pdf'].includes(file.type);
    if (!allowed) {
      setMessage('仅支持 JPG、PNG、WebP 或 PDF 文件');
      return;
    }
    if (file.size > 5 * 1024 * 1024) {
      setMessage('附件不能超过 5MB');
      return;
    }
    const itemId = linePhotoItemId;
    setAttachmentBusy(kind === 'line' ? String(itemId ?? '') : 'order');
    try {
      const client = createClient();
      if (!client) throw new Error('Storage 暂不可用');
      const path = supplierOrderFilePath(orgId, 'orders', profileId, file.name);
      const upload = await client.storage.from(SUPPLIER_FILE_BUCKET).upload(path, file, {
        contentType: file.type,
        upsert: false,
      });
      if (upload.error) throw new Error(upload.error.message);
      if (kind === 'line' && itemId !== null) {
        updateLine(itemId, { photoPath: path });
      } else {
        patchAttachment([...attachments, {
          path,
          name: file.name,
          mimeType: file.type,
        }]);
      }
      setMessage('附件已上传');
    } catch (error) {
      setMessage(error instanceof Error ? error.message : '附件上传失败');
    } finally {
      setAttachmentBusy('');
      setLinePhotoItemId(null);
      if (linePhotoInput.current) linePhotoInput.current.value = '';
      if (attachmentInput.current) attachmentInput.current.value = '';
    }
  }

  async function saveTemporaryLineAsProduct(line: SupplierOrderLine) {
    if (!canManageProducts || !selectedSupplier) {
      setMessage('只有 Admin / Manager 可维护供应商常用产品');
      return;
    }
    if (!line.name.trim() || toThousandths(line.price) === null) {
      setMessage('请先填写产品名称和有效价格');
      return;
    }
    const fixed = window.confirm('保存为固定价格产品？取消则保存为每次议价产品。');
    const response = await fetch(
      '/api/commercial-documents/suppliers/' + encodeURIComponent(selectedSupplier.id)
      + '/products',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          requestId: crypto.randomUUID(),
          expectedVersion: 0,
          product: {
            name: line.name,
            category: line.category,
            specModel: line.spec,
            materialProcess: line.material || '',
            unit: line.unit,
            imagePath: line.photoPath || '',
            priceType: fixed ? 'FIXED' : 'NEGOTIATED',
            basePriceThousandths: fixed ? Number(toThousandths(line.price)) : null,
            notes: line.note || '',
            status: 'active',
          },
          changeNote: fixed ? '由外协布产单临时产品保存' : '',
        }),
      },
    );
    const json = await response.json().catch(() => null);
    if (!response.ok || !json?.ok) {
      setMessage(json?.message || '保存为常用产品失败');
      return;
    }
    await openSupplierProducts(selectedSupplier.id);
    setMessage('已保存为供应商常用产品');
  }

  async function openSupplierProducts(supplierId: string) {
    const response = await fetch(
      '/api/commercial-documents/suppliers/' + encodeURIComponent(supplierId)
      + '/products?status=active',
      { cache: 'no-store' },
    );
    const json = await response.json().catch(() => null);
    if (response.ok && json?.ok) setSupplierProducts(json.products ?? []);
  }

  const visibleProducts = supplierProducts.filter(product =>
    !productSearch.trim()
    || [product.product_no, product.name, product.spec_model, product.category]
      .some(value => value.toLocaleLowerCase('zh-CN').includes(
        productSearch.trim().toLocaleLowerCase('zh-CN'),
      )));
  const filteredDrafts = drafts.filter(row =>
    !libraryQuery.trim()
    || [row.supplier_name, String(row.revision)]
      .some(value => value.toLocaleLowerCase('zh-CN')
        .includes(libraryQuery.trim().toLocaleLowerCase('zh-CN'))));
  const filteredConfirmed = confirmedOrders.filter(row =>
    !libraryQuery.trim()
    || [row.order_no, row.supplier_mode]
      .some(value => value.toLocaleLowerCase('zh-CN')
        .includes(libraryQuery.trim().toLocaleLowerCase('zh-CN'))));

  const documentNo = confirmedNo || '（正式开具后生成）';

  return (
    <section className="commercial-root mx-auto max-w-[1700px] space-y-4 px-4 py-6">
      <input ref={linePhotoInput} type="file"
        accept="image/jpeg,image/png,image/webp,application/pdf" className="hidden"
        onChange={event => {
          const file = event.target.files?.[0];
          if (file) void uploadFile(file, 'line');
        }} />
      <input ref={attachmentInput} type="file"
        accept="image/jpeg,image/png,image/webp,application/pdf" className="hidden"
        onChange={event => {
          const file = event.target.files?.[0];
          if (file) void uploadFile(file, 'attachment');
        }} />

      <header className="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-slate-200 bg-white p-4">
        <div>
          <p className="text-xs text-slate-500">HongdaOS / 商务单据</p>
          <h1 className="text-xl font-semibold text-slate-950">外协布产单</h1>
          <p className="mt-1 text-xs text-slate-600">
            {confirmedId ? confirmedNo + ' · V' + displayedVersion
              : draftId ? '云端草稿 · 修订 V' + draftRevision : '未正式开具'}
            {unsaved ? ' · 有未保存修改' : ''}
          </p>
        </div>
        <div className="flex flex-wrap gap-2">
          <Link className="btn-secondary btn-sm"
            href="/commercial-documents/library?type=supplier">
            草稿箱 / 已开具
          </Link>
          <button type="button" className="btn-primary btn-sm" disabled={busy}
            onClick={() => { void printDocument(); }}>
            {busy ? '归档中…' : '打印 / 保存为 PDF'}
          </button>
          <details className="relative">
            <summary className="btn-secondary btn-sm cursor-pointer">更多</summary>
            <div className="absolute right-0 z-30 mt-1 flex min-w-44 flex-col gap-1 rounded border bg-white p-2 shadow">
              <button type="button" className="btn-secondary btn-sm" onClick={newOrder}>新建</button>
              <button type="button" className="btn-secondary btn-sm"
                disabled={readOnly || busy}
                onClick={() => { void saveDraft(); }}>
                立即保存草稿
              </button>
              {canManageProducts && (
                <a className="btn-secondary btn-sm" href="/commercial-documents/suppliers">供应商管理</a>
              )}
            </div>
          </details>
        </div>
      </header>

      <div className="flex gap-2 rounded-lg border border-slate-200 bg-white p-2 lg:hidden">
        {(['edit','preview'] as const).map(pane => (
          <button key={pane} type="button"
            className={'flex-1 rounded-md px-3 py-2 text-xs font-semibold '
              + (activePane === pane ? 'bg-slate-900 text-white' : 'text-slate-700')}
            onClick={() => setActivePane(pane)}>
            {pane === 'edit' ? '填写布产单' : 'A4 预览'}
          </button>
        ))}
      </div>

      {message && <p role="status" className="rounded-md border border-blue-200 bg-blue-50 p-3 text-xs text-blue-900">{message}</p>}
      {errors.length > 0 && (
        <div role="alert" className="rounded-md border border-red-200 bg-red-50 p-3 text-xs text-red-900">
          <ul className="list-disc pl-4">{errors.map(error => <li key={error}>{error}</li>)}</ul>
        </div>
      )}

      <div className="grid items-start gap-4 xl:grid-cols-[minmax(0,0.95fr)_minmax(520px,1.05fr)]">
        <fieldset disabled={busy || readOnly}
          className={'min-w-0 space-y-4 ' + (activePane === 'edit' ? '' : 'hidden lg:block')}>
          <Card title="01 基本信息">
            <div className="grid gap-3 sm:grid-cols-2">
              <Field label="布产单编号" value={documentNo} disabled onChange={() => {}} />
              <Field label="下单日期" type="date" value={order.orderDate}
                onChange={value => patchOrder('orderDate', value)} />
              <Field label="采购 / 业务负责人" value={order.buyerName}
                onChange={value => patchOrder('buyerName', value)} />
              <Field label="要求交货日期" type="date" required value={order.deliveryDate}
                onChange={value => patchOrder('deliveryDate', value)} />
            </div>
          </Card>

          <Card title="02 供应商信息">
            <div className="flex flex-wrap items-center gap-2">
              <button type="button" className="btn-secondary btn-sm" onClick={() => setSupplierOpen(true)}>
                {order.supplier ? '更换供应商' : '搜索选择供应商'}
              </button>
              <button type="button" className="btn-secondary btn-sm" onClick={useTemporarySupplier}>
                使用临时供应商
              </button>
              <span className="text-xs text-slate-500">
                {order.supplierMode === 'REGISTERED' ? order.supplierNo : '未建档临时供应商'}
              </span>
            </div>
            <div className="grid gap-3 sm:grid-cols-2">
              <Field label="供应商完整名称" required value={order.supplier}
                onChange={value => patchOrder('supplier', value)} />
              <Field label="联系人" value={order.contact} onChange={value => patchOrder('contact', value)} />
              <Field label="电话" value={order.phone} onChange={value => patchOrder('phone', value)} />
              <Field label="地址" value={order.address} onChange={value => patchOrder('address', value)} />
              <Field label="本单付款方式" value={order.payment} onChange={value => patchOrder('payment', value)} />
              <Field label="本单交货条款" value={order.shipping} onChange={value => patchOrder('shipping', value)} />
            </div>
            <p className="text-[11px] text-slate-500">修改本单联系人和交货安排不会覆盖供应商档案默认值。</p>
          </Card>

          <Card title="03 产品及生产内容">
            {selectedSupplier && (
              <div className="rounded-md border border-slate-200 bg-slate-50 p-3">
                <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
                  <strong className="text-xs text-slate-800">供应商常用产品</strong>
                  <input value={productSearch} onChange={event => setProductSearch(event.target.value)}
                    placeholder="搜索产品"
                    className="rounded-md border border-slate-300 bg-white px-2 py-1 text-xs" />
                </div>
                <div className="grid max-h-56 gap-2 overflow-auto sm:grid-cols-2">
                  {visibleProducts.map(product => (
                    <button key={product.id} type="button" onClick={() => addProduct(product)}
                      className="rounded-md border border-slate-200 bg-white p-2 text-left hover:border-blue-400">
                      <p className="text-sm font-semibold text-slate-900">{product.name}</p>
                      <p className="mt-1 text-[11px] text-slate-500">{product.product_no} · {product.spec_model || '无规格'}</p>
                      <p className="mt-1 text-xs text-slate-700">
                        {product.price_type === 'FIXED'
                          ? '固定价 ¥' + formatSupplierMoney(product.base_price_thousandths ?? 0)
                          : product.last_purchase_price_thousandths === null
                            ? '议价产品'
                            : '议价 · 最近 ¥' + formatSupplierMoney(product.last_purchase_price_thousandths)}
                      </p>
                    </button>
                  ))}
                  {visibleProducts.length === 0 && <p className="p-3 text-xs text-slate-500">该供应商暂无常用产品</p>}
                </div>
              </div>
            )}
            <div className="space-y-3">
              {lines.map((line, index) => (
                <div key={line.id} className="rounded-md border border-slate-200 p-3">
                  <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
                    <div>
                      <strong className="text-xs text-slate-800">明细 {index + 1}</strong>
                      <span className="ml-2 text-[11px] text-slate-500">
                        {line.priceType === 'FIXED' ? '固定产品价'
                          : line.priceType === 'NEGOTIATED' ? '本次议价' : '临时产品'}
                      </span>
                    </div>
                    <div className="flex gap-1">
                      <button type="button" className="btn-secondary btn-sm" disabled={index === 0}
                        onClick={() => moveLine(line.id, -1)}>↑</button>
                      <button type="button" className="btn-secondary btn-sm" disabled={index === lines.length - 1}
                        onClick={() => moveLine(line.id, 1)}>↓</button>
                      <button type="button" className="btn-secondary btn-sm" onClick={() => removeLine(line.id)}>删除</button>
                    </div>
                  </div>
                  <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
                    <Field label="产品 / 工序名称" required value={line.name}
                      onChange={value => updateLine(line.id, { name: value })} />
                    <Field label="规格 / 型号" value={line.spec}
                      onChange={value => updateLine(line.id, { spec: value })} />
                    <Field label="材质 / 工艺" value={line.material || ''}
                      onChange={value => updateLine(line.id, { material: value })} />
                    <Field label="数量" required type="number" value={line.quantity}
                      onChange={value => updateLine(line.id, { quantity: value })} />
                    <Field label="单位" required value={line.unit}
                      onChange={value => updateLine(line.id, { unit: value })} />
                    <Field label="本次成交单价（元）" required type="number" value={line.price}
                      disabled={line.priceType === 'FIXED'}
                      onChange={value => updateLine(line.id, {
                        price: value,
                        priceSource: line.supplierProductId
                          ? line.priceType === 'FIXED' ? 'SUPPLIER_FIXED_OVERRIDE' : 'SUPPLIER_NEGOTIATED'
                          : 'MANUAL_TEMPORARY',
                      })} />
                    <div className="sm:col-span-2 lg:col-span-3">
                      <Field label="备注" value={line.note} multiline
                        onChange={value => updateLine(line.id, { note: value })} />
                    </div>
                  </div>
                  <div className="mt-2 flex flex-wrap items-center gap-2 text-xs">
                    <button type="button" className="btn-secondary btn-sm"
                      disabled={attachmentBusy === String(line.id)}
                      onClick={() => {
                        setLinePhotoItemId(line.id);
                        linePhotoInput.current?.click();
                      }}>
                      {line.photoPath ? '更换图片 / 图纸' : '上传图片 / 图纸'}
                    </button>
                    {line.photoPath && !readOnly && (
                      <button type="button" className="btn-secondary btn-sm"
                        onClick={() => updateLine(line.id, { photoPath: undefined })}>移除附件</button>
                    )}
                    {line.photoPath && photoUrls[line.photoPath] && (
                      <a href={photoUrls[line.photoPath]} target="_blank" rel="noreferrer"
                        className="text-blue-700 underline">查看附件</a>
                    )}
                    {!line.supplierProductId && canManageProducts && selectedSupplier && (
                      <button type="button" className="btn-secondary btn-sm"
                        onClick={() => { void saveTemporaryLineAsProduct(line); }}>保存为供应商常用产品</button>
                    )}
                    <span className="ml-auto font-semibold text-slate-800">
                      小计：¥ {formatSupplierMoney(printable.lines[index]?.amountThousandths ?? BigInt(0))}
                    </span>
                  </div>
                </div>
              ))}
            </div>
            <div className="flex flex-wrap gap-2">
              <button type="button" className="btn-secondary btn-sm" onClick={() => addTemporaryLine()}>添加临时产品</button>
              {CATEGORIES.map(category => (
                <button key={category} type="button" className="btn-secondary btn-sm"
                  onClick={() => addTemporaryLine(category)}>+ {category}</button>
              ))}
            </div>
            <div className="flex justify-between rounded-md border border-red-200 bg-red-50 px-4 py-3 text-sm font-bold text-red-800">
              <span>整张布产单总金额</span>
              <span>¥ {formatSupplierMoney(printable.totalThousandths)}</span>
            </div>
          </Card>

          <Card title="04 技术与品质要求">
            <div className="grid gap-3 sm:grid-cols-2">
              <Field label="材质" value={order.material} onChange={value => patchOrder('material', value)} />
              <Field label="尺寸、颜色、印刷工艺" value={order.dimensionsColors}
                onChange={value => patchOrder('dimensionsColors', value)} />
              <Field label="图纸 / 样品要求" value={order.sampleRequirement}
                onChange={value => patchOrder('sampleRequirement', value)} />
              <Field label="产品质量标准" value={order.qualityStandard}
                onChange={value => patchOrder('qualityStandard', value)} />
              <Field label="包装要求" value={order.packagingRequirement}
                onChange={value => patchOrder('packagingRequirement', value)} />
              <Field label="验收要求" value={order.inspectionRequirement}
                onChange={value => patchOrder('inspectionRequirement', value)} />
              <div className="sm:col-span-2">
                <Field label="特殊生产要求" value={order.specialRequirements} multiline
                  onChange={value => patchOrder('specialRequirements', value)} />
              </div>
            </div>
            <div className="rounded-md border border-slate-200 bg-slate-50 p-3">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <strong className="text-xs text-slate-800">技术附件（最多10个）</strong>
                <button type="button" className="btn-secondary btn-sm"
                  disabled={attachments.length >= 10 || attachmentBusy === 'order'}
                  onClick={() => attachmentInput.current?.click()}>上传图纸 / PDF</button>
              </div>
              <div className="mt-2 space-y-1">
                {attachments.map((attachment, index) => (
                  <div key={attachment.path}
                    className="flex items-center justify-between gap-2 text-xs text-slate-600">
                    <a href={photoUrls[attachment.path]} target="_blank" rel="noreferrer"
                      className="min-w-0 truncate text-blue-700 underline">{attachment.name}</a>
                    {!readOnly && (
                      <button type="button" className="text-red-600"
                        onClick={() => patchAttachment(attachments.filter((_, rowIndex) => rowIndex !== index))}>
                        删除
                      </button>
                    )}
                  </div>
                ))}
                {attachments.length === 0 && <p className="text-xs text-slate-500">暂无技术附件</p>}
              </div>
            </div>
          </Card>

          <Card title="05 交货及付款">
            <div className="grid gap-3 sm:grid-cols-2">
              <Field label="交货日期" type="date" value={order.deliveryDate}
                onChange={value => patchOrder('deliveryDate', value)} />
              <Field label="收货公司 / 联系人" value={order.receiver}
                onChange={value => patchOrder('receiver', value)} />
              <Field label="收货电话" value={order.receiverPhone} onChange={value => patchOrder('receiverPhone', value)} />
              <Field label="运输方式" value={order.shipping} onChange={value => patchOrder('shipping', value)} />
              <Field label="运费承担方" value={order.freightPayer}
                onChange={value => patchOrder('freightPayer', value)} />
              <label className="block">
                <span className="mb-1 block text-xs font-medium text-slate-600">税费约定</span>
                <select value={order.tax} onChange={event => patchOrder('tax', event.target.value)}
                  className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm">
                  <option>未约定</option><option>含税</option><option>不含税</option>
                </select>
              </label>
              <Field label="付款方式" value={order.payment} onChange={value => patchOrder('payment', value)} />
              <Field label="补充约定" value={order.remarks} onChange={value => patchOrder('remarks', value)} />
              <div className="sm:col-span-2">
                <Field label="收货地址" value={order.deliveryAddress} multiline
                  onChange={value => patchOrder('deliveryAddress', value)} />
              </div>
            </div>
          </Card>

          {equipmentSupplier && userRole !== 'operator' && (
            <Card title="06 机器系统锁">
              <div className="flex flex-wrap items-center justify-between gap-3 rounded-md border border-slate-200 bg-slate-50 px-3 py-2">
                <div>
                  <p className="text-xs font-semibold text-slate-800">是否需要系统锁？</p>
                  <p className="text-[11px] text-slate-500">
                    仅设备供应商可设置；一张布产单最多保存三道锁定时间和密码。
                  </p>
                </div>
                <div className="flex rounded-md border border-slate-300 bg-white p-0.5"
                  role="group" aria-label="系统锁开关">
                  <button type="button"
                    className={'rounded px-3 py-1.5 text-xs font-medium ' + (
                      !systemLockEnabled ? 'bg-slate-800 text-white' : 'text-slate-600'
                    )}
                    onClick={() => setSystemLockEnabled(false)}>
                    不需要
                  </button>
                  <button type="button"
                    className={'rounded px-3 py-1.5 text-xs font-medium ' + (
                      systemLockEnabled ? 'bg-blue-700 text-white' : 'text-slate-600'
                    )}
                    onClick={() => setSystemLockEnabled(true)}>
                    需要
                  </button>
                </div>
              </div>
              {systemLockEnabled && (
                <div className="space-y-3">
                  {systemLocks.map((lock, index) => (
                    <div key={index} className="rounded-md border border-slate-200 bg-white p-3">
                      <div className="mb-2 flex items-center justify-between gap-3">
                        <p className="text-xs font-semibold text-slate-800">
                          第 {index + 1} 道系统锁
                        </p>
                        {index > 0 && (
                          <button type="button" className="text-xs text-red-700 hover:underline"
                            disabled={busy}
                            onClick={() => removeSystemLock(index)}>
                            删除此锁
                          </button>
                        )}
                      </div>
                      <div className="grid gap-3 sm:grid-cols-2">
                        <label className="block min-w-0">
                          <span className="mb-1 block text-xs font-medium text-slate-600">
                            系统锁定时间（中国时间）<span className="ml-1 text-red-600">*</span>
                          </span>
                          <input
                            type="datetime-local"
                            value={isoToShanghaiDateTimeInput(lock.lockTime)}
                            onChange={event => patchSystemLock(index, {
                              lockTime: shanghaiDateTimeInputToIso(event.target.value) ?? '',
                            })}
                            className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm"
                          />
                        </label>
                        <div className="min-w-0">
                          <span className="mb-1 block text-xs font-medium text-slate-600">
                            8 位数字密码<span className="ml-1 text-red-600">*</span>
                          </span>
                          <div className="flex gap-2">
                            <input
                              type="text"
                              inputMode="numeric"
                              value={lock.password}
                              readOnly
                              placeholder="点击下方按钮生成"
                              aria-label={`第 ${index + 1} 道系统锁密码`}
                              className="min-w-0 flex-1 rounded-md border border-slate-300 bg-white p-2 font-mono text-base tracking-[0.18em]"
                            />
                            <button type="button" className="btn-secondary btn-sm"
                              disabled={!lock.password}
                              onClick={() => { void copySystemLockPassword(index); }}>
                              复制
                            </button>
                          </div>
                        </div>
                      </div>
                      <button type="button" className="btn-secondary btn-sm mt-2"
                        disabled={busy}
                        onClick={() => { void generateSystemLockPassword(index); }}>
                        {lock.password ? '重新生成此锁密码' : '随机生成此锁密码'}
                      </button>
                    </div>
                  ))}
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    {systemLocks.length < MAX_SUPPLIER_SYSTEM_LOCKS ? (
                      <button type="button" className="btn-secondary btn-sm"
                        disabled={busy}
                        onClick={addSystemLock}>
                        {systemLocks.length === 1 ? '添加第二道锁' : '添加第三道锁'}
                      </button>
                    ) : (
                      <span className="text-xs text-slate-500">已达到三道锁上限</span>
                    )}
                    <span className="text-xs text-slate-500">
                      {systemLocks.length} / {MAX_SUPPLIER_SYSTEM_LOCKS} 道
                    </span>
                  </div>
                  <p className="text-[11px] text-slate-500">
                    密码直接显示并随草稿和正式版本归档。普通修改不会改变密码；重新生成并开具后才会产生新版本。
                  </p>
                </div>
              )}
            </Card>
          )}

        </fieldset>

        <aside className={'min-w-0 ' + (activePane === 'preview' ? '' : 'hidden lg:block')}>
          <div className="sticky top-3 rounded-lg border border-slate-200 bg-slate-100 p-3">
            <div className="mb-2 flex items-center justify-between gap-2 text-xs text-slate-600">
              <span>A4 实时预览</span>
              {versionHistory.length > 0 && (
                <select value={displayedVersion} onChange={event => viewVersion(Number(event.target.value))}
                  className="rounded border bg-white px-2 py-1">
                  {versionHistory.map(row => (
                    <option key={row.version} value={row.version}>
                      V{row.version}{row.version === confirmedVersion ? '（最新）' : ''}
                    </option>
                  ))}
                </select>
              )}
            </div>
            <div className="max-h-[calc(100vh-6rem)] overflow-auto">
              <SupplierOrderPreview
                snapshot={snapshot}
                confirmedNo={confirmedNo}
                version={confirmedVersion ? displayedVersion : 0}
                userName={userName}
                photoUrls={photoUrls}
                canViewSystemLockPassword={userRole !== 'operator'}
              />
            </div>
          </div>
        </aside>
      </div>

      {supplierOpen && (
        <div className="fixed inset-0 z-50 flex items-center justify-center bg-slate-950/40 p-3">
          <section className="max-h-[85vh] w-full max-w-xl overflow-auto rounded-lg bg-white shadow-xl">
            <header className="sticky top-0 flex items-center justify-between gap-3 border-b bg-white p-4">
              <strong>选择供应商</strong>
              <button type="button" className="btn-secondary btn-sm" onClick={() => setSupplierOpen(false)}>关闭</button>
            </header>
            <div className="space-y-3 p-4">
              <input value={supplierSearch} onChange={event => setSupplierSearch(event.target.value)}
                placeholder="按供应商名称搜索"
                className="w-full rounded-md border border-slate-300 p-2 text-sm" />
              {suppliersLoading && <p className="text-xs text-slate-500">搜索中…</p>}
              {supplierOptions.map(supplier => (
                <button key={supplier.id} type="button" onClick={() => { void selectSupplier(supplier); }}
                  className="block w-full rounded-md border border-slate-200 p-3 text-left hover:bg-slate-50">
                  <strong className="text-sm">{supplier.company_name}</strong>
                  <p className="mt-1 text-xs text-slate-500">{supplier.supplier_no} · {supplier.category} · {supplier.contact_name || '无联系人'}</p>
                </button>
              ))}
              {!suppliersLoading && supplierOptions.length === 0 && (
                <p className="p-6 text-center text-sm text-slate-500">没有匹配供应商</p>
              )}
            </div>
          </section>
        </div>
      )}

      {libraryOpen && (
        <div className="fixed inset-0 z-50 flex items-center justify-center bg-slate-950/40 p-3">
          <section className="max-h-[90vh] w-full max-w-4xl overflow-auto rounded-lg bg-white shadow-xl">
            <header className="sticky top-0 z-10 flex flex-wrap items-center justify-between gap-3 border-b bg-white p-4">
              <div className="flex gap-2">
                <button type="button" className={libraryTab === 'drafts' ? 'btn-primary btn-sm' : 'btn-secondary btn-sm'}
                  onClick={() => setLibraryTab('drafts')}>草稿箱</button>
                <button type="button" className={libraryTab === 'confirmed' ? 'btn-primary btn-sm' : 'btn-secondary btn-sm'}
                  onClick={() => setLibraryTab('confirmed')}>已开具布产单</button>
              </div>
              <div className="flex flex-1 justify-end gap-2">
                <input value={libraryQuery} onChange={event => setLibraryQuery(event.target.value)}
                  placeholder="搜索供应商或单号"
                  className="min-w-0 flex-1 rounded-md border border-slate-300 px-3 py-2 text-sm sm:max-w-xs" />
                <button type="button" className="btn-secondary btn-sm" onClick={() => setLibraryOpen(false)}>关闭</button>
              </div>
            </header>
            <div className="space-y-2 p-4">
              {libraryTab === 'drafts' && filteredDrafts.map(row => (
                <div key={row.id} className="flex items-center justify-between gap-3 rounded-md border p-3">
                  <div>
                    <strong className="text-sm">{row.supplier_name || '未填写供应商'}</strong>
                    <p className="text-xs text-slate-500">修订 V{row.revision} · {new Date(row.updated_at).toLocaleString('zh-CN')}</p>
                  </div>
                  <button type="button" className="btn-secondary btn-sm" onClick={() => { void openDraft(row.id); }}>打开</button>
                </div>
              ))}
              {libraryTab === 'drafts' && filteredDrafts.length === 0 && <p className="p-6 text-center text-sm text-slate-500">暂无匹配草稿</p>}
              {libraryTab === 'confirmed' && filteredConfirmed.map(row => (
                <div key={row.id} className="flex items-center justify-between gap-3 rounded-md border p-3">
                  <div>
                    <strong className="text-sm">{row.order_no}</strong>
                    <p className="text-xs text-slate-500">V{row.latest_version} · {row.supplier_mode === 'REGISTERED' ? '已建档供应商' : '临时供应商'}</p>
                  </div>
                  <button type="button" className="btn-secondary btn-sm" onClick={() => { void openConfirmed(row.id); }}>查看 / 打印</button>
                </div>
              ))}
              {libraryTab === 'confirmed' && filteredConfirmed.length === 0 && <p className="p-6 text-center text-sm text-slate-500">暂无匹配正式布产单</p>}
            </div>
          </section>
        </div>
      )}

      <style dangerouslySetInnerHTML={{ __html: `
        @media screen and (max-width: 639px) {
          #supplier-print .supplier-order-table { min-width: 560px; }
        }
        @media print {
          html, body { margin: 0 !important; padding: 0 !important; background: #fff !important; }
          body > *:not(#supplier-print) { display: none !important; }
          #supplier-print {
            position: static !important;
            display: block !important;
            width: 100% !important;
            max-width: none !important;
            margin: 0 !important;
            padding: 0 !important;
            overflow: visible !important;
            border: 0 !important;
            box-shadow: none !important;
          }
          #supplier-print .supplier-order-table {
            font-size: 9px !important;
            line-height: 1.3 !important;
          }
          #supplier-print .supplier-order-table th,
          #supplier-print .supplier-order-table td {
            padding: 3px 4px !important;
          }
          #supplier-print .supplier-order-table th {
            white-space: nowrap !important;
          }
          #supplier-print thead { display: table-header-group; }
          #supplier-print tr, #supplier-print footer { break-inside: avoid; page-break-inside: avoid; }
          @page { size: A4; margin: 12mm 10mm; }
        }
      ` }} />
    </section>
  );
}
