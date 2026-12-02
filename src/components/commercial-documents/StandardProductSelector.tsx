'use client';

import { useEffect, useMemo, useState } from 'react';

export type StandardCatalogAddon = {
  productId: string;
  productNo: string;
  name: string;
  specModel: string;
  materialProcess: string;
  unit: string;
  notes: string;
  quantityMode: 'LINKED' | 'INDEPENDENT';
  salesPriceEnabled: boolean;
  salesPriceTenThousandths: number | null;
  salesPriceVersion: number;
};

export type StandardCatalogProduct = {
  id: string;
  supplierId: string;
  supplierName: string;
  productNo: string;
  name: string;
  category: string;
  specModel: string;
  materialProcess: string;
  unit: string;
  notes: string;
  salesPriceEnabled: boolean;
  salesPriceTenThousandths: number | null;
  salesPriceVersion: number;
  hasImage: boolean;
  addons: StandardCatalogAddon[];
  currency: 'CNY' | 'USD' | 'EUR';
};

export type StandardProductSelection = {
  product: StandardCatalogProduct;
  quantity: string;
  addons: Array<StandardCatalogAddon & { quantity: string }>;
};

type ProductPick = {
  quantity: string;
  addonQuantities: Record<string, string>;
  selectedAddonIds: string[];
};

function priceText(value: number | null) {
  if (value === null) return '未设置销售价';
  return (value / 10000).toFixed(4).replace(/0+$/, '').replace(/\.$/, '');
}

export default function StandardProductSelector({
  open,
  currency,
  language,
  onClose,
  onAdd,
}: {
  open: boolean;
  currency: 'CNY' | 'USD' | 'EUR';
  language: 'zh' | 'en';
  onClose: () => void;
  onAdd: (selections: StandardProductSelection[]) => Promise<void>;
}) {
  const [query, setQuery] = useState('');
  const [products, setProducts] = useState<StandardCatalogProduct[]>([]);
  const [picks, setPicks] = useState<Record<string, ProductPick>>({});
  const [loading, setLoading] = useState(false);
  const [adding, setAdding] = useState(false);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!open) return;
    const controller = new AbortController();
    const timer = window.setTimeout(async () => {
      setLoading(true);
      setError('');
      try {
        const response = await fetch(
          '/api/commercial-documents/standard-products?q='
          + encodeURIComponent(query.trim())
          + '&currency=' + encodeURIComponent(currency),
          { cache: 'no-store', signal: controller.signal },
        );
        const json = await response.json().catch(() => null);
        if (!response.ok || !json?.ok) {
          throw new Error(json?.message || '标准产品库读取失败');
        }
        if (!controller.signal.aborted) {
          setProducts(Array.isArray(json.products) ? json.products : []);
        }
      } catch (caught) {
        if (!controller.signal.aborted) {
          setError(caught instanceof Error ? caught.message : '标准产品库读取失败');
          setProducts([]);
        }
      } finally {
        if (!controller.signal.aborted) setLoading(false);
      }
    }, 220);
    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [open, query, currency]);

  useEffect(() => {
    if (!open) {
      setQuery('');
      setProducts([]);
      setPicks({});
      setError('');
    }
  }, [open]);

  useEffect(() => {
    setPicks({});
  }, [query, currency]);

  const selectedCount = useMemo(() => Object.keys(picks).length, [picks]);

  function toggleProduct(product: StandardCatalogProduct, checked: boolean) {
    setPicks(previous => {
      const next = { ...previous };
      if (!checked) {
        delete next[product.id];
        return next;
      }
      next[product.id] = {
        quantity: '1',
        addonQuantities: Object.fromEntries(
          product.addons.map(addon => [addon.productId, '1']),
        ),
        selectedAddonIds: [],
      };
      return next;
    });
  }

  async function addSelected() {
    if (selectedCount === 0 || adding) return;
    setAdding(true);
    setError('');
    try {
      const selections: StandardProductSelection[] = [];
      for (const product of products) {
        const pick = picks[product.id];
        if (!pick) continue;
        selections.push({
          product,
          quantity: pick.quantity,
          addons: product.addons
            .filter(addon => pick.selectedAddonIds.includes(addon.productId))
            .map(addon => ({
              ...addon,
              quantity: addon.quantityMode === 'LINKED'
                ? pick.quantity
                : pick.addonQuantities[addon.productId] || '1',
            })),
        });
      }
      await onAdd(selections);
      onClose();
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : '加入报价失败');
    } finally {
      setAdding(false);
    }
  }

  if (!open) return null;

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-slate-950/45 p-3">
      <section className="flex max-h-[92vh] w-full max-w-6xl flex-col overflow-hidden rounded-lg bg-white shadow-2xl">
        <header className="flex flex-wrap items-center justify-between gap-3 border-b border-slate-200 p-4">
          <div>
            <h2 className="text-base font-bold text-slate-950">
              {language === 'en' ? 'Select Standard Products' : '从标准产品库选择'}
            </h2>
            <p className="mt-1 text-xs text-slate-500">
              {language === 'en'
                ? 'Search across all suppliers. Prices use the quotation currency without conversion.'
                : '可跨供应商搜索；价格按本次报价币种读取，不做汇率换算。'}
            </p>
          </div>
          <button type="button" className="btn-secondary btn-sm" onClick={onClose}>
            {language === 'en' ? 'Close' : '关闭'}
          </button>
        </header>

        <div className="border-b border-slate-200 p-3">
          <input value={query} onChange={event => setQuery(event.target.value)}
            placeholder={language === 'en'
              ? 'Search product number, name, category, specification or supplier'
              : '搜索产品编号、名称、类别、规格或供应商'}
            className="w-full rounded-md border border-slate-300 p-2 text-sm" />
        </div>

        {error && <p role="alert" className="m-3 rounded border border-red-200 bg-red-50 p-3 text-xs text-red-800">{error}</p>}

        <div className="min-h-0 flex-1 overflow-auto p-3">
          {loading && <p className="p-6 text-center text-sm text-slate-500">正在读取标准产品库…</p>}
          {!loading && products.length === 0 && (
            <p className="p-6 text-center text-sm text-slate-500">没有匹配的启用产品。</p>
          )}
          <div className="grid gap-2">
            {products.map(product => {
              const picked = picks[product.id];
              return (
                <article key={product.id}
                  className={'rounded-lg border p-3 ' + (picked ? 'border-blue-400 bg-blue-50' : 'border-slate-200')}>
                  <div className="flex items-start gap-3">
                    <input type="checkbox" className="mt-1" checked={!!picked}
                      onChange={event => toggleProduct(product, event.target.checked)} />
                    <div className="min-w-0 flex-1">
                      <div className="flex flex-wrap items-center gap-2">
                        <strong className="text-sm text-slate-950">{product.name}</strong>
                        <span className="rounded bg-slate-100 px-2 py-0.5 text-[11px] text-slate-600">
                          {product.category || '未分类'}
                        </span>
                        <span className="text-[11px] text-slate-500">
                          {product.supplierName} · {product.productNo}
                        </span>
                      </div>
                      <p className="mt-1 text-xs text-slate-600">
                        {[product.specModel, product.materialProcess].filter(Boolean).join(' · ') || '无规格说明'}
                      </p>
                      <p className="mt-1 text-sm font-semibold text-emerald-800">
                        {product.currency} {priceText(product.salesPriceTenThousandths)}
                        {product.unit ? ' / ' + product.unit : ''}
                      </p>
                    </div>
                  </div>

                  {picked && (
                    <div className="mt-3 space-y-3 border-t border-blue-100 pt-3">
                      <label className="flex items-center gap-2 text-xs font-medium text-slate-700">
                        数量
                        <input type="number" min="0.001" step="0.001"
                          value={picked.quantity}
                          onChange={event => setPicks(previous => ({
                            ...previous,
                            [product.id]: { ...picked, quantity: event.target.value },
                          }))}
                          className="w-32 rounded border border-slate-300 px-2 py-1" />
                      </label>
                      {product.addons.length > 0 && (
                        <div className="space-y-2">
                          <p className="text-xs font-semibold text-slate-700">可选附加项目</p>
                          {product.addons.map(addon => {
                            const checked = picked.selectedAddonIds.includes(addon.productId);
                            return (
                              <div key={addon.productId}
                                className="flex flex-wrap items-center gap-2 rounded border border-slate-200 bg-white px-2 py-1.5 text-xs">
                                <label className="flex min-w-0 items-center gap-2">
                                  <input type="checkbox" checked={checked}
                                    onChange={event => setPicks(previous => ({
                                      ...previous,
                                      [product.id]: {
                                        ...picked,
                                        selectedAddonIds: event.target.checked
                                          ? [...picked.selectedAddonIds, addon.productId]
                                          : picked.selectedAddonIds.filter(id => id !== addon.productId),
                                      },
                                    }))} />
                                  <span className="truncate">
                                    {addon.name} ·
                                    {product.currency} {priceText(addon.salesPriceTenThousandths)}
                                    {addon.unit ? ' / ' + addon.unit : ''}
                                  </span>
                                </label>
                                {checked && addon.quantityMode === 'INDEPENDENT' && (
                                  <input type="number" min="0.001" step="0.001"
                                    aria-label={addon.name + '数量'}
                                    value={picked.addonQuantities[addon.productId] || '1'}
                                    onChange={event => setPicks(previous => ({
                                      ...previous,
                                      [product.id]: {
                                        ...picked,
                                        addonQuantities: {
                                          ...picked.addonQuantities,
                                          [addon.productId]: event.target.value,
                                        },
                                      },
                                    }))}
                                    className="w-24 rounded border border-slate-300 px-2 py-1" />
                                )}
                                {checked && addon.quantityMode === 'LINKED' && (
                                  <span className="text-slate-500">数量随主产品</span>
                                )}
                              </div>
                            );
                          })}
                        </div>
                      )}
                    </div>
                  )}
                </article>
              );
            })}
          </div>
        </div>

        <footer className="flex items-center justify-between gap-3 border-t border-slate-200 p-4">
          <span className="text-xs text-slate-600">已选择 {selectedCount} 个产品</span>
          <button type="button" className="btn-primary" disabled={selectedCount === 0 || adding}
            onClick={() => { void addSelected(); }}>
            {adding ? '正在加入…' : '加入报价'}
          </button>
        </footer>
      </section>
    </div>
  );
}
