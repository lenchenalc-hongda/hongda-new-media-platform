'use client';

import { useEffect, useMemo, useRef, useState } from 'react';
import { createClient } from '@/lib/supabase/client';
import { unitPriceToTenThousandths } from '@/lib/commercial-documents/template';
import {
  formatSupplierMoney,
  INITIAL_SUPPLIER_PRODUCT_CHANGE_NOTE,
  toThousandths,
  supplierOrderFilePath,
} from '@/lib/commercial-supplier-orders/validation';
import { SUPPLIER_FILE_BUCKET } from '@/lib/commercial-supplier-orders/server';
import MachineLockManagement from '@/components/commercial-documents/MachineLockManagement';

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
  notes: string;
  status: 'active' | 'inactive';
  version: number;
  updated_at: string;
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
  notes: string;
  status: 'active' | 'inactive';
  version: number;
  last_purchase_price_thousandths?: number | null;
  sales_price_enabled?: boolean;
  standard_sales_price_cny_ten_thousandths?: number | null;
  standard_sales_price_usd_ten_thousandths?: number | null;
  standard_sales_price_eur_ten_thousandths?: number | null;
  sales_price_version?: number;
  salesPrices?: Record<'CNY' | 'USD' | 'EUR', number | null>;
  addons?: Array<{
    addon_product_id: string;
    quantity_mode: 'LINKED' | 'INDEPENDENT';
    sort_order: number;
  }>;
};

type PriceHistory = {
  id: string;
  product_id: string;
  old_price_thousandths: number | null;
  new_price_thousandths: number;
  effective_at: string;
  changed_by_profile_id: string;
  change_note: string;
  created_at: string;
};

type SalesPriceHistory = {
  id: string;
  product_id: string;
  currency: 'CNY' | 'USD' | 'EUR';
  old_price_ten_thousandths: number | null;
  new_price_ten_thousandths: number | null;
  old_sales_price_enabled: boolean;
  new_sales_price_enabled: boolean;
  sales_price_version: number;
  effective_at: string;
  change_note: string;
};

type OrderSummary = {
  id: string;
  order_no: string;
  latest_version: number;
  supplier_mode: string;
  created_at: string;
};

type Currency = 'CNY' | 'USD' | 'EUR';

const SUPPLIER_CATEGORIES = [
  '花膜供应商','设备供应商','夹具供应商','制版供应商','加工供应商','材料供应商','其他',
];
const PRODUCT_CATEGORIES = [
  '机器设备','夹具与配件','热转印花膜','数码花膜','版费 / 制版','加工费用','其他费用',
];

const emptySupplier = {
  companyName: '',
  category: '花膜供应商',
  contactName: '',
  phone: '',
  address: '',
  defaultPaymentTerms: '',
  defaultDeliveryTerms: '',
  notes: '',
  status: 'active',
};

const emptyProduct = {
  name: '',
  category: '',
  specModel: '',
  materialProcess: '',
  unit: '',
  imagePath: '',
  priceType: 'NEGOTIATED',
  basePrice: '',
  salesPriceEnabled: false,
  salesPrices: {
    CNY: '',
    USD: '',
    EUR: '',
  } as Record<'CNY' | 'USD' | 'EUR', string>,
  addons: [] as Array<{
    productId: string;
    quantityMode: 'LINKED' | 'INDEPENDENT';
  }>,
  notes: '',
  status: 'active',
};

function priceTenThousandthsToInput(value: number | null | undefined) {
  if (value === null || value === undefined) return '';
  return (value / 10000).toFixed(4).replace(/0+$/, '').replace(/\.$/, '');
}

function salesPriceSummaries(product: Product) {
  const prices = product.salesPrices ?? {
    CNY: product.standard_sales_price_cny_ten_thousandths ?? null,
    USD: product.standard_sales_price_usd_ten_thousandths ?? null,
    EUR: product.standard_sales_price_eur_ten_thousandths ?? null,
  };
  return (['CNY','USD','EUR'] as const)
    .filter(currency => prices[currency] !== null && prices[currency] !== undefined)
    .map(currency => currency + ' ' + priceTenThousandthsToInput(prices[currency]));
}

function Field({
  label,
  value,
  onChange,
  type = 'text',
  multiline = false,
  required = false,
  disabled = false,
  maxLength = 300,
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  type?: string;
  multiline?: boolean;
  required?: boolean;
  disabled?: boolean;
  maxLength?: number;
}) {
  return (
    <label className="block min-w-0">
      <span className="mb-1 block text-xs font-medium text-slate-600">
        {label}{required && <span className="ml-1 text-red-600">*</span>}
      </span>
      {multiline ? (
        <textarea rows={3} value={value} maxLength={maxLength}
          disabled={disabled}
          onChange={event => onChange(event.target.value)}
          className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm disabled:bg-slate-100 disabled:text-slate-500" />
      ) : (
        <input type={type} value={value} maxLength={maxLength}
          disabled={disabled}
          onChange={event => onChange(event.target.value)}
          className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm disabled:bg-slate-100 disabled:text-slate-500" />
      )}
    </label>
  );
}

function dateTime(value: string) {
  return new Date(value).toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' });
}

export default function SupplierManagementWorkbench({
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
  const [suppliers, setSuppliers] = useState<Supplier[]>([]);
  const [selectedId, setSelectedId] = useState('');
  const [selected, setSelected] = useState<Supplier | null>(null);
  const [products, setProducts] = useState<Product[]>([]);
  const [orders, setOrders] = useState<OrderSummary[]>([]);
  const [priceHistory, setPriceHistory] = useState<PriceHistory[]>([]);
  const [salesPriceHistory, setSalesPriceHistory] = useState<SalesPriceHistory[]>([]);
  const [supplierForm, setSupplierForm] = useState({ ...emptySupplier });
  const [productForm, setProductForm] = useState({ ...emptyProduct });
  const [editingProductId, setEditingProductId] = useState('');
  const [search, setSearch] = useState('');
  const [category, setCategory] = useState('');
  const [status, setStatus] = useState('');
  const [productSearch, setProductSearch] = useState('');
  const [productMessage, setProductMessage] = useState('');
  const [productErrors, setProductErrors] = useState<string[]>([]);
  const [savedProductId, setSavedProductId] = useState('');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const [errors, setErrors] = useState<string[]>([]);
  const [imageUrls, setImageUrls] = useState<Record<string, string>>({});
  const imageInput = useRef<HTMLInputElement | null>(null);

  const canManage = ['admin', 'manager'].includes(userRole);

  async function loadSuppliers() {
    const params = new URLSearchParams();
    if (search.trim()) params.set('search', search.trim());
    if (category) params.set('category', category);
    if (status) params.set('status', status);
    const response = await fetch('/api/commercial-documents/suppliers?' + params.toString(), {
      cache: 'no-store',
    });
    const json = await response.json().catch(() => null);
    if (!response.ok || !json?.ok) {
      setMessage(json?.message || '供应商列表读取失败');
      return;
    }
    setSuppliers(json.suppliers ?? []);
  }

  useEffect(() => {
    void loadSuppliers();
  }, []);

  useEffect(() => {
    const timer = window.setTimeout(() => { void loadSuppliers(); }, 250);
    return () => window.clearTimeout(timer);
  }, [search, category, status]);

  useEffect(() => {
    const paths = products.map(product => product.image_path).filter(
      (value): value is string => Boolean(value),
    );
    if (paths.length === 0) {
      setImageUrls({});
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
        setImageUrls(Object.fromEntries(rows.filter(
          (row): row is readonly [string, string] => row !== null,
        )));
      }
    });
    return () => { cancelled = true; };
  }, [products]);

  function supplierPayload() {
    return {
      companyName: supplierForm.companyName.trim(),
      category: supplierForm.category.trim(),
      contactName: supplierForm.contactName.trim(),
      phone: supplierForm.phone.trim(),
      address: supplierForm.address.trim(),
      defaultPaymentTerms: supplierForm.defaultPaymentTerms.trim(),
      defaultDeliveryTerms: supplierForm.defaultDeliveryTerms.trim(),
      notes: supplierForm.notes.trim(),
      status: supplierForm.status,
    };
  }

  function productPayload() {
    const basePrice = productForm.priceType === 'FIXED'
      ? toThousandths(productForm.basePrice)
      : null;
    return {
      name: productForm.name.trim(),
      category: productForm.category.trim(),
      specModel: productForm.specModel.trim(),
      materialProcess: productForm.materialProcess.trim(),
      unit: productForm.unit.trim(),
      imagePath: productForm.imagePath.trim(),
      priceType: productForm.priceType,
      basePriceThousandths: basePrice === null ? null : Number(basePrice),
      salesPriceEnabled: productForm.salesPriceEnabled,
      salesPrices: Object.fromEntries(
        (['CNY','USD','EUR'] as const).map(currency => {
          const raw = productForm.salesPrices[currency].trim();
          return [
            currency,
            productForm.salesPriceEnabled && raw
              ? unitPriceToTenThousandths(raw)
              : null,
          ];
        }),
      ) as Record<Currency, number | null>,
      addons: productForm.addons,
      notes: productForm.notes.trim(),
      status: productForm.status,
    };
  }

  async function openSupplier(id: string) {
    setBusy(true);
    setMessage('正在读取供应商档案…');
    try {
      const response = await fetch(
        '/api/commercial-documents/suppliers/' + encodeURIComponent(id),
        { cache: 'no-store' },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) throw new Error(json?.message || '供应商读取失败');
      const supplier = json.supplier as Supplier;
      setSelectedId(supplier.id);
      setSelected(supplier);
      setProducts(json.products ?? []);
      setOrders(json.orders ?? []);
      setPriceHistory(json.priceHistory ?? []);
      setSalesPriceHistory(json.salesPriceHistory ?? []);
      setSupplierForm({
        companyName: supplier.company_name,
        category: supplier.category,
        contactName: supplier.contact_name,
        phone: supplier.phone,
        address: supplier.address,
        defaultPaymentTerms: supplier.default_payment_terms,
        defaultDeliveryTerms: supplier.default_delivery_terms,
        notes: supplier.notes,
        status: supplier.status,
      });
      setEditingProductId('');
      setProductForm({ ...emptyProduct });
      setProductMessage('');
      setProductErrors([]);
      setSavedProductId('');
      setMessage('已载入供应商档案');
    } catch (error) {
      setMessage(error instanceof Error ? error.message : '供应商读取失败');
    } finally {
      setBusy(false);
    }
  }

  function createSupplier() {
    setSelectedId('');
    setSelected(null);
    setProducts([]);
    setOrders([]);
    setPriceHistory([]);
    setSalesPriceHistory([]);
    setSupplierForm({ ...emptySupplier });
    setEditingProductId('');
    setProductForm({ ...emptyProduct });
    setProductMessage('');
    setProductErrors([]);
    setSavedProductId('');
    setErrors([]);
    setMessage('正在新建供应商档案');
  }

  async function saveSupplier() {
    if (!canManage || busy) return;
    const validation: string[] = [];
    if (!supplierForm.companyName.trim()) validation.push('请填写供应商公司名称');
    if (validation.length > 0) {
      setErrors(validation);
      return;
    }
    setBusy(true);
    setErrors([]);
    setMessage('正在保存供应商档案…');
    try {
      const response = await fetch(
        selected
          ? '/api/commercial-documents/suppliers/' + encodeURIComponent(selected.id)
          : '/api/commercial-documents/suppliers',
        {
          method: selected ? 'PATCH' : 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            requestId: crypto.randomUUID(),
            expectedVersion: selected?.version ?? 0,
            supplier: supplierPayload(),
          }),
        },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) throw new Error(json?.message || '供应商保存失败');
      const id = String(json.result?.id ?? selected?.id ?? '');
      await loadSuppliers();
      if (id) await openSupplier(id);
      setMessage('供应商档案已保存');
    } catch (error) {
      setMessage(error instanceof Error ? error.message : '供应商保存失败');
    } finally {
      setBusy(false);
    }
  }

  function startNewProduct() {
    if (!selected) {
      setMessage('请先保存并选择供应商');
      return;
    }
    setEditingProductId('');
    setProductForm({ ...emptyProduct });
    setProductMessage('');
    setProductErrors([]);
    setSavedProductId('');
    setErrors([]);
    setMessage('正在新建供应商常用产品');
  }

  function editProduct(product: Product) {
    setEditingProductId(product.id);
    setProductForm({
      name: product.name,
      category: product.category,
      specModel: product.spec_model,
      materialProcess: product.material_process,
      unit: product.unit,
      imagePath: product.image_path || '',
      priceType: product.price_type,
      basePrice: product.base_price_thousandths === null
        ? ''
        : (product.base_price_thousandths / 1000).toFixed(3).replace(/0+$/, '').replace(/\.$/, ''),
      salesPriceEnabled: product.sales_price_enabled === true,
      salesPrices: {
        CNY: priceTenThousandthsToInput(
          product.salesPrices?.CNY ?? product.standard_sales_price_cny_ten_thousandths,
        ),
        USD: priceTenThousandthsToInput(
          product.salesPrices?.USD ?? product.standard_sales_price_usd_ten_thousandths,
        ),
        EUR: priceTenThousandthsToInput(
          product.salesPrices?.EUR ?? product.standard_sales_price_eur_ten_thousandths,
        ),
      },
      addons: (product.addons ?? []).map(addon => ({
        productId: addon.addon_product_id,
        quantityMode: addon.quantity_mode,
      })),
      notes: product.notes,
      status: product.status,
    });
    setErrors([]);
    setProductErrors([]);
    setSavedProductId('');
    setMessage('正在编辑供应商产品');
  }

  async function saveProduct() {
    if (!selected || !canManage || busy) return;
    const validation: string[] = [];
    setProductErrors([]);
    setProductMessage('');
    if (!productForm.name.trim()) validation.push('请填写产品名称');
    if (productForm.priceType === 'FIXED' && toThousandths(productForm.basePrice) === null) {
      validation.push('固定价格产品必须填写有效基准价');
    }
    for (const currency of ['CNY','USD','EUR'] as const) {
      const raw = productForm.salesPrices[currency].trim();
      if (raw && unitPriceToTenThousandths(raw) === null) {
        validation.push(currency + ' 标准销售价格式无效（最多4位小数）');
      }
    }
    if (validation.length > 0) {
      setProductErrors(validation);
      return;
    }
    const current = products.find(row => row.id === editingProductId);
    const nextProduct = productPayload();
    let changeNote = current ? '' : INITIAL_SUPPLIER_PRODUCT_CHANGE_NOTE;
    const currentSalesPrices = current?.salesPrices ?? {
      CNY: current?.standard_sales_price_cny_ten_thousandths ?? null,
      USD: current?.standard_sales_price_usd_ten_thousandths ?? null,
      EUR: current?.standard_sales_price_eur_ten_thousandths ?? null,
    };
    const salesPricesChanged = !!current && (
      current.sales_price_enabled !== nextProduct.salesPriceEnabled
      || (['CNY','USD','EUR'] as const).some(currency =>
        (currentSalesPrices[currency] ?? null)
          !== nextProduct.salesPrices[currency])
    );
    if (current && (
      (current.price_type === 'FIXED'
        && current.base_price_thousandths !== nextProduct.basePriceThousandths)
      || salesPricesChanged
    )) {
      const entered = window.prompt('采购基准价或标准销售价发生变化，请填写价格变更说明');
      if (!entered || entered.trim().length < 2) {
        setMessage('修改采购基准价或标准销售价必须填写价格变更说明');
        return;
      }
      changeNote = entered.trim();
    }
    setBusy(true);
    setErrors([]);
    try {
      const response = await fetch(
        '/api/commercial-documents/suppliers/' + encodeURIComponent(selected.id)
        + '/products' + (editingProductId ? '/' + encodeURIComponent(editingProductId) : ''),
        {
          method: editingProductId ? 'PATCH' : 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            requestId: crypto.randomUUID(),
            expectedVersion: current?.version ?? 0,
            product: nextProduct,
            changeNote,
          }),
        },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) throw new Error(json?.message || '产品保存失败');
      const result = (json.result ?? {}) as {
        id?: string;
        productNo?: string;
        version?: number;
        status?: Product['status'];
        priceType?: Product['price_type'];
        basePriceThousandths?: number | null;
        salesPriceEnabled?: boolean;
        salesPriceVersion?: number;
      };
      const savedId = String(result.id ?? editingProductId);
      if (!savedId) throw new Error('产品已保存，但数据库未返回产品编号');
      const savedProduct: Product = {
        id: savedId,
        supplier_id: selected.id,
        product_no: result.productNo ?? current?.product_no ?? '',
        name: nextProduct.name,
        category: nextProduct.category || '其他',
        spec_model: nextProduct.specModel,
        material_process: nextProduct.materialProcess,
        unit: nextProduct.unit,
        image_path: nextProduct.imagePath || null,
        price_type: (result.priceType ?? nextProduct.priceType) as Product['price_type'],
        base_price_thousandths: result.basePriceThousandths ?? nextProduct.basePriceThousandths,
        notes: nextProduct.notes,
        status: (result.status ?? nextProduct.status) as Product['status'],
        version: Number(result.version ?? (current?.version ?? 0) + 1),
        last_purchase_price_thousandths: current?.last_purchase_price_thousandths ?? null,
        sales_price_enabled: result.salesPriceEnabled ?? nextProduct.salesPriceEnabled,
        standard_sales_price_cny_ten_thousandths: nextProduct.salesPrices.CNY,
        standard_sales_price_usd_ten_thousandths: nextProduct.salesPrices.USD,
        standard_sales_price_eur_ten_thousandths: nextProduct.salesPrices.EUR,
        sales_price_version: Number(result.salesPriceVersion ?? current?.sales_price_version ?? 0),
        salesPrices: nextProduct.salesPrices,
        addons: nextProduct.addons.map((addon, index) => ({
          addon_product_id: addon.productId,
          quantity_mode: addon.quantityMode,
          sort_order: index,
        })),
      };
      setProducts(previous => editingProductId
        ? previous.map(product => product.id === savedId ? savedProduct : product)
        : [savedProduct, ...previous.filter(product => product.id !== savedId)]);
      setProductForm({ ...emptyProduct });
      setEditingProductId('');
      setSavedProductId(savedId);
      setProductMessage('供应商产品及价格已保存');
    } catch (error) {
      const detail = error instanceof Error ? error.message : '产品保存失败';
      setProductErrors([detail]);
    } finally {
      setBusy(false);
    }
  }

  async function uploadProductImage(file: File) {
    if (!selected || !canManage) return;
    if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.type)) {
      setMessage('产品图片仅支持 JPG、PNG 或 WebP');
      return;
    }
    if (file.size > 5 * 1024 * 1024) {
      setMessage('产品图片不能超过 5MB');
      return;
    }
    setBusy(true);
    try {
      const client = createClient();
      if (!client) throw new Error('Storage 暂不可用');
      const path = supplierOrderFilePath(
        orgId, 'suppliers', selected.id, file.name,
      );
      const upload = await client.storage.from(SUPPLIER_FILE_BUCKET)
        .upload(path, file, { contentType: file.type, upsert: false });
      if (upload.error) throw new Error(upload.error.message);
      setProductForm(previous => ({ ...previous, imagePath: path }));
      setMessage('产品图片已上传');
    } catch (error) {
      setMessage(error instanceof Error ? error.message : '产品图片上传失败');
    } finally {
      setBusy(false);
      if (imageInput.current) imageInput.current.value = '';
    }
  }

  useEffect(() => {
    if (!savedProductId) return;
    const timer = window.setTimeout(() => {
      document.getElementById('supplier-product-' + savedProductId)
        ?.scrollIntoView({ behavior: 'smooth', block: 'center' });
      setSavedProductId('');
    }, 50);
    return () => window.clearTimeout(timer);
  }, [products, savedProductId]);

  const visibleProducts = useMemo(() => {
    const term = productSearch.trim().toLocaleLowerCase('zh-CN');
    return term
      ? products.filter(product =>
        [product.product_no, product.name, product.spec_model, product.category]
          .some(value => value.toLocaleLowerCase('zh-CN').includes(term)))
      : products;
  }, [products, productSearch]);

  return (
    <section className="mx-auto max-w-[1700px] space-y-4 px-4 py-6">
      <input
        ref={imageInput}
        type="file"
        accept="image/png,image/jpeg,image/webp"
        className="hidden"
        onChange={event => {
          const file = event.target.files?.[0];
          if (file) void uploadProductImage(file);
        }}
      />
      <header className="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-slate-200 bg-white p-4">
        <div>
          <p className="text-xs text-slate-500">HongdaOS / 商务单据</p>
          <h1 className="text-xl font-semibold text-slate-950">供应商管理</h1>
          <p className="mt-1 text-xs text-slate-600">
            当前操作人：{userName} · {userRole}
          </p>
        </div>
        <div className="flex flex-wrap gap-2">
          <a className="btn-secondary btn-sm" href="/commercial-documents/production-orders">外协布产单</a>
          <button type="button" className="btn-primary btn-sm" onClick={createSupplier}>新增供应商</button>
        </div>
      </header>

      {message && <p role="status" className="rounded-md border border-blue-200 bg-blue-50 p-3 text-xs text-blue-900">{message}</p>}
      {errors.length > 0 && (
        <div role="alert" className="rounded-md border border-red-200 bg-red-50 p-3 text-xs text-red-900">
          <ul className="list-disc pl-4">{errors.map(error => <li key={error}>{error}</li>)}</ul>
        </div>
      )}

      <div className="grid gap-4 xl:grid-cols-[360px_minmax(0,1fr)]">
        <aside className="rounded-lg border border-slate-200 bg-white p-3">
          <div className="space-y-2">
            <input value={search} onChange={event => setSearch(event.target.value)}
              placeholder="搜索供应商名称"
              className="w-full rounded-md border border-slate-300 p-2 text-sm" />
            <div className="grid grid-cols-2 gap-2">
              <select value={category} onChange={event => setCategory(event.target.value)}
                className="rounded-md border border-slate-300 bg-white p-2 text-xs">
                <option value="">全部类别</option>
                {SUPPLIER_CATEGORIES.map(value => <option key={value}>{value}</option>)}
              </select>
              <select value={status} onChange={event => setStatus(event.target.value)}
                className="rounded-md border border-slate-300 bg-white p-2 text-xs">
                <option value="">全部状态</option>
                <option value="active">启用</option>
                <option value="inactive">停用</option>
              </select>
            </div>
          </div>
          <div className="mt-3 max-h-[70vh] space-y-2 overflow-auto">
            {suppliers.map(supplier => (
              <button key={supplier.id} type="button"
                onClick={() => { void openSupplier(supplier.id); }}
                className={'w-full rounded-md border p-3 text-left ' + (
                  selectedId === supplier.id
                    ? 'border-blue-400 bg-blue-50'
                    : 'border-slate-200 hover:bg-slate-50'
                )}>
                <div className="flex items-center justify-between gap-2">
                  <strong className="text-sm text-slate-900">{supplier.company_name}</strong>
                  <span className={'badge ' + (supplier.status === 'active' ? 'badge-green' : 'badge-gray')}>
                    {supplier.status === 'active' ? '启用' : '停用'}
                  </span>
                </div>
                <p className="mt-1 text-xs text-slate-500">{supplier.supplier_no} · {supplier.category}</p>
                <p className="mt-1 text-xs text-slate-500">{supplier.contact_name || '未填写联系人'} · {supplier.phone || '未填写电话'}</p>
              </button>
            ))}
            {suppliers.length === 0 && (
              <p className="p-6 text-center text-sm text-slate-500">暂无匹配供应商</p>
            )}
          </div>
        </aside>

        <div className="space-y-4">
          <section className="rounded-lg border border-slate-200 bg-white p-4">
            <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
              <h2 className="text-sm font-semibold text-slate-900">
                {selected ? '供应商档案' : '新建供应商'}
              </h2>
              {selected && <span className="text-xs text-slate-500">{selected.supplier_no}</span>}
            </div>
            <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
              <Field label="公司名称" required value={supplierForm.companyName}
                onChange={value => setSupplierForm(prev => ({ ...prev, companyName: value }))} />
              <label className="block">
                <span className="mb-1 block text-xs font-medium text-slate-600">供应商类别</span>
                <select value={supplierForm.category}
                  onChange={event => setSupplierForm(prev => ({ ...prev, category: event.target.value }))}
                  className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm">
                  {SUPPLIER_CATEGORIES.map(value => <option key={value}>{value}</option>)}
                </select>
              </label>
              <label className="block">
                <span className="mb-1 block text-xs font-medium text-slate-600">状态</span>
                <select value={supplierForm.status}
                  onChange={event => setSupplierForm(prev => ({ ...prev, status: event.target.value }))}
                  className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm">
                  <option value="active">启用</option>
                  <option value="inactive">停用</option>
                </select>
              </label>
              <Field label="联系人" value={supplierForm.contactName}
                onChange={value => setSupplierForm(prev => ({ ...prev, contactName: value }))} />
              <Field label="电话" value={supplierForm.phone}
                onChange={value => setSupplierForm(prev => ({ ...prev, phone: value }))} />
              <Field label="默认付款方式" value={supplierForm.defaultPaymentTerms}
                onChange={value => setSupplierForm(prev => ({ ...prev, defaultPaymentTerms: value }))} />
              <Field label="默认交货条款" value={supplierForm.defaultDeliveryTerms}
                onChange={value => setSupplierForm(prev => ({ ...prev, defaultDeliveryTerms: value }))} />
              <div className="sm:col-span-2">
                <Field label="地址" value={supplierForm.address}
                  onChange={value => setSupplierForm(prev => ({ ...prev, address: value }))} />
              </div>
              <div className="sm:col-span-2 lg:col-span-3">
                <Field label="备注" value={supplierForm.notes} multiline maxLength={3000}
                  onChange={value => setSupplierForm(prev => ({ ...prev, notes: value }))} />
              </div>
            </div>
            <div className="mt-3 flex justify-end">
              <button type="button" className="btn-primary" disabled={busy || !canManage}
                onClick={() => { void saveSupplier(); }}>
                {busy ? '保存中…' : '保存供应商档案'}
              </button>
            </div>
          </section>

          {selected && (
            <section className="rounded-lg border border-slate-200 bg-white p-4">
              <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
                <div>
                  <h2 className="text-sm font-semibold text-slate-900">供应商常用产品与价格库</h2>
                  <p className="mt-1 text-xs text-slate-500">固定价自动带入布产单；议价产品的成交价只写入该张订单。</p>
                </div>
                <button type="button" className="btn-secondary btn-sm" onClick={startNewProduct}>新增常用产品</button>
              </div>
              <input value={productSearch} onChange={event => setProductSearch(event.target.value)}
                placeholder="搜索产品编号、名称或规格"
                className="mb-3 w-full rounded-md border border-slate-300 p-2 text-sm" />
              <div className="grid gap-3 lg:grid-cols-[minmax(0,1fr)_380px]">
                <div id="supplier-product-list" className="max-h-[560px] space-y-2 overflow-auto">
                  {visibleProducts.map(product => (
                    <div key={product.id} id={'supplier-product-' + product.id}
                      className="rounded-md border border-slate-200 p-3">
                      <div className="flex items-start justify-between gap-3">
                        <div className="min-w-0">
                          <div className="flex flex-wrap items-center gap-2">
                            <strong className="text-sm text-slate-900">{product.name}</strong>
                            <span className={'badge ' + (product.price_type === 'FIXED' ? 'badge-blue' : 'badge-yellow')}>
                              {product.price_type === 'FIXED' ? '固定价' : '每次议价'}
                            </span>
                            <span className={'badge ' + (product.status === 'active' ? 'badge-green' : 'badge-gray')}>
                              {product.status === 'active' ? '启用' : '停用'}
                            </span>
                          </div>
                          <p className="mt-1 text-xs text-slate-500">
                            {product.product_no} · {product.category} · {product.spec_model || '无规格'}
                          </p>
                          <p className="mt-1 text-xs text-slate-700">
                            基准价：{product.base_price_thousandths === null
                              ? '议价'
                              : '¥ ' + formatSupplierMoney(product.base_price_thousandths)}
                            {' · '}最近采购：
                            {product.last_purchase_price_thousandths == null
                              ? '暂无'
                              : '¥ ' + formatSupplierMoney(product.last_purchase_price_thousandths)}
                          </p>
                          <p className="mt-1 text-xs text-emerald-800">
                            标准销售价：{salesPriceSummaries(product).join(' · ') || '未设置'}
                          </p>
                          <p className="mt-1 text-xs text-slate-500">
                            可选附加项：{product.addons?.length
                              ? product.addons.map(addon =>
                                products.find(row => row.id === addon.addon_product_id)?.name
                                  ?? '未知产品').join('、')
                              : '无'}
                          </p>
                        </div>
                        <div className="flex flex-col items-end gap-2">
                          {product.image_path && imageUrls[product.image_path] && (
                            <img src={imageUrls[product.image_path]} alt={product.name}
                              className="h-16 w-16 rounded border object-cover" />
                          )}
                          <button type="button" className="btn-secondary btn-sm"
                            onClick={() => editProduct(product)}>编辑</button>
                        </div>
                      </div>
                      <div className="mt-2 border-t border-slate-100 pt-2 text-xs text-slate-500">
                        {priceHistory.filter(row => row.product_id === product.id).slice(0, 2).map(row => (
                          <p key={row.id}>
                            调价：{row.old_price_thousandths === null ? '初始' : '¥' + formatSupplierMoney(row.old_price_thousandths)}
                            {' → '}¥{formatSupplierMoney(row.new_price_thousandths)}
                            {' · '}{dateTime(row.effective_at)} · {row.change_note}
                          </p>
                        ))}
                        {salesPriceHistory.filter(row => row.product_id === product.id).slice(0, 2).map(row => (
                          <p key={row.id}>
                            销售价 {row.currency}：
                            {row.old_price_ten_thousandths === null
                              ? '未设置'
                              : priceTenThousandthsToInput(row.old_price_ten_thousandths)}
                            {' → '}
                            {row.new_price_ten_thousandths === null
                              ? '未设置'
                              : priceTenThousandthsToInput(row.new_price_ten_thousandths)}
                            {' · '}{dateTime(row.effective_at)} · {row.change_note}
                          </p>
                        ))}
                      </div>
                    </div>
                  ))}
                  {visibleProducts.length === 0 && (
                    <p className="p-6 text-center text-sm text-slate-500">暂无供应商产品</p>
                  )}
                </div>

                <div className="rounded-md border border-slate-200 bg-slate-50 p-3">
                  <h3 className="text-sm font-semibold text-slate-900">
                    {editingProductId ? '编辑常用产品' : '新增常用产品'}
                  </h3>
                  <div className="mt-3 space-y-3">
                    <Field label="产品名称" required value={productForm.name}
                      onChange={value => setProductForm(prev => ({ ...prev, name: value }))} />
                    <label className="block">
                      <span className="mb-1 block text-xs font-medium text-slate-600">产品分类（可自由填写）</span>
                      <input list="supplier-product-categories" value={productForm.category}
                        onChange={event => setProductForm(prev => ({ ...prev, category: event.target.value }))}
                        placeholder="如：机器设备、版费、特殊工艺"
                        className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm" />
                      <datalist id="supplier-product-categories">
                        {PRODUCT_CATEGORIES.map(value => <option key={value} value={value} />)}
                      </datalist>
                    </label>
                    <Field label="规格 / 型号" value={productForm.specModel}
                      onChange={value => setProductForm(prev => ({ ...prev, specModel: value }))} />
                    <Field label="材质 / 工艺" value={productForm.materialProcess}
                      onChange={value => setProductForm(prev => ({ ...prev, materialProcess: value }))} />
                    <div className="grid grid-cols-2 gap-2">
                      <Field label="单位（可留空，可自由填写）" value={productForm.unit}
                        onChange={value => setProductForm(prev => ({ ...prev, unit: value }))} />
                      <label className="block">
                        <span className="mb-1 block text-xs font-medium text-slate-600">状态</span>
                        <select value={productForm.status}
                          onChange={event => setProductForm(prev => ({ ...prev, status: event.target.value }))}
                          className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm">
                          <option value="active">启用</option>
                          <option value="inactive">停用</option>
                        </select>
                      </label>
                    </div>
                    <label className="block">
                      <span className="mb-1 block text-xs font-medium text-slate-600">价格类型</span>
                      <select value={productForm.priceType}
                        onChange={event => setProductForm(prev => ({
                          ...prev,
                          priceType: event.target.value,
                          basePrice: event.target.value === 'FIXED' ? prev.basePrice : '',
                        }))}
                        className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm">
                        <option value="FIXED">固定价格</option>
                        <option value="NEGOTIATED">每次询价 / 议价</option>
                      </select>
                    </label>
                    {productForm.priceType === 'FIXED' && (
                      <Field label="基准价格（元）" required type="number" value={productForm.basePrice}
                        onChange={value => setProductForm(prev => ({ ...prev, basePrice: value }))} />
                    )}
                    <div className="rounded-md border border-emerald-200 bg-emerald-50 p-3 space-y-2">
                      <label className="flex items-center gap-2 text-xs font-semibold text-emerald-950">
                        <input type="checkbox" checked={productForm.salesPriceEnabled}
                          onChange={event => setProductForm(prev => ({
                            ...prev,
                            salesPriceEnabled: event.target.checked,
                            salesPrices: event.target.checked
                              ? prev.salesPrices
                              : { CNY: '', USD: '', EUR: '' },
                          }))} />
                        启用对外标准销售报价
                      </label>
                      <p className="text-[11px] text-emerald-900">
                        采购价不会自动带入客户报价。三种币种独立维护，不做汇率换算。
                      </p>
                      {(['CNY','USD','EUR'] as const).map(currency => (
                        <Field key={currency} label={currency + ' 标准销售单价（最多4位小数）'}
                          value={productForm.salesPrices[currency]}
                          disabled={!productForm.salesPriceEnabled}
                          onChange={value => setProductForm(prev => ({
                            ...prev,
                            salesPrices: { ...prev.salesPrices, [currency]: value },
                          }))} />
                      ))}
                    </div>
                    <div className="rounded-md border border-slate-200 bg-white p-3 space-y-2">
                      <p className="text-xs font-semibold text-slate-800">可选附加产品 / 收费项目</p>
                      <p className="text-[11px] text-slate-500">
                        仅建立单层关系；附加项价格独立。勾选后可设置随主产品数量联动或独立数量。
                      </p>
                      <div className="max-h-52 space-y-1 overflow-auto">
                        {products
                          .filter(product =>
                            product.id !== editingProductId && product.status === 'active')
                          .map(addon => {
                            const selectedAddon = productForm.addons.find(
                              row => row.productId === addon.id,
                            );
                            return (
                              <div key={addon.id}
                                className="flex flex-wrap items-center justify-between gap-2 rounded border border-slate-100 px-2 py-1.5">
                                <label className="flex min-w-0 items-center gap-2 text-xs text-slate-700">
                                  <input type="checkbox" checked={!!selectedAddon}
                                    onChange={event => setProductForm(prev => ({
                                      ...prev,
                                      addons: event.target.checked
                                        ? [...prev.addons, {
                                          productId: addon.id,
                                          quantityMode: 'LINKED' as const,
                                        }]
                                        : prev.addons.filter(row => row.productId !== addon.id),
                                    }))} />
                                  <span className="truncate">{addon.name} · {addon.product_no}</span>
                                </label>
                                {selectedAddon && (
                                  <select value={selectedAddon.quantityMode}
                                    onChange={event => setProductForm(prev => ({
                                      ...prev,
                                      addons: prev.addons.map(row => row.productId === addon.id
                                        ? {
                                          ...row,
                                          quantityMode: event.target.value as
                                            'LINKED' | 'INDEPENDENT',
                                        }
                                        : row),
                                    }))}
                                    className="rounded border border-slate-300 bg-white px-2 py-1 text-[11px]">
                                    <option value="LINKED">随主产品数量</option>
                                    <option value="INDEPENDENT">独立数量</option>
                                  </select>
                                )}
                              </div>
                            );
                          })}
                        {products.every(product => product.id === editingProductId) && (
                          <p className="text-xs text-slate-500">请先新增其他产品，再配置附加项。</p>
                        )}
                      </div>
                    </div>
                    <Field label="备注" value={productForm.notes} multiline maxLength={3000}
                      onChange={value => setProductForm(prev => ({ ...prev, notes: value }))} />
                    <div className="flex flex-wrap items-center gap-2">
                      <button type="button" className="btn-secondary btn-sm"
                        onClick={() => imageInput.current?.click()}>
                        {productForm.imagePath ? '更换产品图片' : '上传产品图片'}
                      </button>
                      {productForm.imagePath && (
                        <span className="max-w-full truncate text-[11px] text-slate-500">{productForm.imagePath}</span>
                      )}
                    </div>
                    {productErrors.length > 0 && (
                      <div role="alert" className="rounded-md border border-red-200 bg-red-50 p-3 text-xs text-red-900">
                        <ul className="list-disc pl-4">
                          {productErrors.map(error => <li key={error}>{error}</li>)}
                        </ul>
                      </div>
                    )}
                    {productErrors.length === 0 && productMessage && (
                      <p role="status" className="rounded-md border border-emerald-200 bg-emerald-50 p-3 text-xs text-emerald-900">
                        {productMessage}
                      </p>
                    )}
                    <button type="button" className="btn-primary w-full"
                      disabled={busy || !canManage}
                      onClick={() => { void saveProduct(); }}>
                      {busy ? '保存中…' : editingProductId ? '保存产品修改' : '保存为常用产品'}
                    </button>
                  </div>
                </div>
              </div>
            </section>
          )}

          {selected && selected.category === '设备供应商' && (
            <MachineLockManagement
              supplierId={selected.id}
              supplierCategory={selected.category}
              products={products}
              canManage={canManage}
            />
          )}

          {selected && (
            <section className="rounded-lg border border-slate-200 bg-white p-4">
              <h2 className="text-sm font-semibold text-slate-900">该供应商历史外协布产单</h2>
              <div className="mt-3 space-y-2">
                {orders.map(order => (
                  <a key={order.id}
                    href={'/commercial-documents/production-orders?order=' + order.id}
                    className="flex items-center justify-between gap-3 rounded-md border border-slate-200 px-3 py-2 text-sm hover:bg-slate-50">
                    <span>{order.order_no}</span>
                    <span className="text-xs text-slate-500">V{order.latest_version} · {dateTime(order.created_at)}</span>
                  </a>
                ))}
                {orders.length === 0 && <p className="text-sm text-slate-500">暂无历史布产单</p>}
              </div>
            </section>
          )}
        </div>
      </div>
    </section>
  );
}
