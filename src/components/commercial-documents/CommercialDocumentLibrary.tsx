'use client';

import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';

type LibraryType = 'quotation' | 'delivery' | 'supplier' | 'statement';
type LibraryTab = 'drafts' | 'issued';

type LibraryRow = {
  type: LibraryType;
  kind: string;
  recordId: string;
  documentNo: string;
  title: string;
  subtitle: string;
  ownerProfileId: string;
  version: number;
  updatedAt: string;
  status: string;
  amountThousandths?: number;
  currency?: string;
};

const TYPE_LABELS: Record<LibraryType, string> = {
  quotation: '报价 / 合同',
  delivery: '送货单',
  supplier: '外协布产单',
  statement: '月度对账单',
};

const SUBTYPES = [
  { value: '', label: '全部' },
  { value: 'quotation', label: '中文 / 英文报价' },
  { value: 'machine_contract', label: '机器销售合同' },
];

function formatAmount(row: LibraryRow) {
  if (row.amountThousandths === undefined) return '';
  return new Intl.NumberFormat('zh-CN', {
    style: 'currency',
    currency: row.currency || 'CNY',
  }).format(row.amountThousandths / 1000);
}

function editHref(row: LibraryRow) {
  if (row.type === 'quotation') {
    return row.status === 'DRAFT'
      ? '/commercial-documents?draftId=' + encodeURIComponent(row.recordId)
      : '/commercial-documents?confirmedId=' + encodeURIComponent(row.recordId) + '&readonly=1';
  }
  if (row.type === 'delivery') {
    return otherHref(row, '/commercial-documents/delivery-notes');
  }
  if (row.type === 'supplier') {
    return otherHref(row, '/commercial-documents/production-orders');
  }
  return otherHref(row, '/commercial-documents/statement');
}

function draftDetailHref(row: LibraryRow) {
  const base = row.type === 'quotation'
    ? '/commercial-documents'
    : row.type === 'delivery'
      ? '/commercial-documents/delivery-notes'
      : row.type === 'supplier'
        ? '/commercial-documents/production-orders'
        : '/commercial-documents/statement';
  return base + '?draftId=' + encodeURIComponent(row.recordId) + '&readonly=1';
}

function otherHref(row: LibraryRow, base: string) {
  return row.status === 'DRAFT'
    ? base + '?draftId=' + encodeURIComponent(row.recordId)
    : base
      + (row.type === 'delivery'
        ? '?noteId='
        : row.type === 'supplier'
          ? '?confirmedId='
          : '?statementId=')
      + encodeURIComponent(row.recordId)
      + '&readonly=1';
}

function draftDeleteUrl(row: LibraryRow) {
  if (row.type === 'quotation') {
    return '/api/commercial-documents/drafts/' + encodeURIComponent(row.recordId);
  }
  if (row.type === 'delivery') {
    return '/api/commercial-documents/delivery-notes/drafts/' + encodeURIComponent(row.recordId);
  }
  if (row.type === 'supplier') {
    return '/api/commercial-documents/production-orders/drafts/' + encodeURIComponent(row.recordId);
  }
  return '/api/commercial-documents/statements/drafts/' + encodeURIComponent(row.recordId);
}

function issuedUrl(row: LibraryRow) {
  const base = row.type === 'quotation'
    ? '/api/commercial-documents/confirmed/'
    : row.type === 'delivery'
      ? '/api/commercial-documents/delivery-notes/'
      : row.type === 'supplier'
        ? '/api/commercial-documents/production-orders/confirmed/'
        : '/api/commercial-documents/statements/';
  return base + encodeURIComponent(row.recordId);
}

export default function CommercialDocumentLibrary({
  initialType,
}: {
  initialType: LibraryType;
}) {
  const [type, setType] = useState<LibraryType>(initialType);
  const [tab, setTab] = useState<LibraryTab>('drafts');
  const [subtype, setSubtype] = useState('');
  const [term, setTerm] = useState('');
  const [query, setQuery] = useState('');
  const [rows, setRows] = useState<LibraryRow[]>([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');

  const load = useCallback(async () => {
    setBusy(true);
    setError('');
    try {
      const params = new URLSearchParams({ type, tab, q: query });
      if (type === 'quotation' && subtype) params.set('subtype', subtype);
      const response = await fetch(
        '/api/commercial-documents/library?' + params.toString(),
        { cache: 'no-store' },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok || !Array.isArray(json.rows)) {
        throw new Error(json?.message || '单据列表读取失败');
      }
      setRows(json.rows);
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : '单据列表读取失败');
    } finally {
      setBusy(false);
    }
  }, [type, tab, subtype, query]);

  useEffect(() => {
    void load();
  }, [load]);

  const title = useMemo(
    () => TYPE_LABELS[type] + (tab === 'drafts' ? ' · 草稿箱' : ' · 已开具'),
    [type, tab],
  );

  async function removeDraft(row: LibraryRow) {
    if (!window.confirm('将这份草稿移入回收状态？历史修订和审计记录会保留。')) return;
    setBusy(true);
    try {
      const response = await fetch(draftDeleteUrl(row), {
        method: 'DELETE',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ revision: row.version }),
      });
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) throw new Error(json?.message || '删除失败');
      setMessage('草稿已移入回收状态');
      await load();
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : '删除失败');
    } finally {
      setBusy(false);
    }
  }

  async function returnIssued(row: LibraryRow) {
    if (!window.confirm('将这张已开具单据退回草稿箱？原版本不会被覆盖。')) return;
    setBusy(true);
    try {
      const response = await fetch(issuedUrl(row), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          action: 'RETURN_TO_DRAFT',
          expectedVersion: row.version,
          requestId: crypto.randomUUID(),
        }),
      });
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) throw new Error(json?.message || '退回失败');
      setMessage('已退回草稿箱；重新打印会生成下一正式版本');
      await load();
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : '退回失败');
    } finally {
      setBusy(false);
    }
  }

  async function deleteIssued(row: LibraryRow) {
    if (!window.confirm('删除这张已开具单据？只做逻辑删除，历史版本和审计记录保留。')) return;
    setBusy(true);
    try {
      const response = await fetch(issuedUrl(row), {
        method: 'DELETE',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          expectedVersion: row.version,
          requestId: crypto.randomUUID(),
        }),
      });
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) throw new Error(json?.message || '删除失败');
      setMessage('单据已逻辑删除，历史数据仍保留');
      await load();
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : '删除失败');
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="space-y-4">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <p className="text-xs text-gray-500">HongdaOS / 商务单据</p>
          <h1 className="text-2xl font-bold">{title}</h1>
          <p className="mt-1 text-sm text-gray-500">
            草稿与正式版本分开管理；正式单据只能只读查看，修改前必须退回草稿箱。
          </p>
        </div>
        <Link className="btn-secondary btn-sm" href="/workspace-home">返回首页</Link>
      </div>

      <div className="rounded-lg border bg-white p-4">
        <div className="flex flex-wrap items-center gap-2 border-b pb-3">
          <select value={type} onChange={event => setType(event.target.value as LibraryType)}>
            {Object.entries(TYPE_LABELS).map(([value, label]) => (
              <option key={value} value={value}>{label}</option>
            ))}
          </select>
          <div className="inline-flex rounded border bg-slate-100 p-0.5">
            <button type="button"
              className={'rounded px-3 py-1 text-xs ' + (tab === 'drafts' ? 'bg-white shadow' : '')}
              onClick={() => setTab('drafts')}>
              草稿箱
            </button>
            <button type="button"
              className={'rounded px-3 py-1 text-xs ' + (tab === 'issued' ? 'bg-white shadow' : '')}
              onClick={() => setTab('issued')}>
              已开具
            </button>
          </div>
          {type === 'quotation' && (
            <select value={subtype} onChange={event => setSubtype(event.target.value)}>
              {SUBTYPES.map(option => (
                <option key={option.value} value={option.value}>{option.label}</option>
              ))}
            </select>
          )}
          <input className="min-w-56 flex-1" value={term}
            onChange={event => setTerm(event.target.value)}
            onKeyDown={event => {
              if (event.key === 'Enter') setQuery(term.trim());
            }}
            placeholder="搜索编号、客户、项目或状态" />
          <button type="button" className="btn-secondary btn-sm"
            onClick={() => setQuery(term.trim())}>
            搜索
          </button>
          <button type="button" className="btn-secondary btn-sm" onClick={() => void load()}>
            刷新
          </button>
        </div>

        {busy && <p className="mt-3 text-xs text-gray-500" role="status">正在更新列表…</p>}
        {message && <p className="mt-3 rounded bg-green-50 p-2 text-xs text-green-800" role="status">{message}</p>}
        {error && <p className="mt-3 rounded bg-red-50 p-2 text-xs text-red-800" role="alert">{error}</p>}

        <div className="mt-3 overflow-x-auto">
          <table className="min-w-full text-sm">
            <thead>
              <tr className="border-b bg-slate-50 text-left text-xs text-slate-600">
                <th className="p-3">单据</th>
                <th className="p-3">客户 / 供应商</th>
                <th className="p-3">金额</th>
                <th className="p-3">版本 / 时间</th>
                <th className="p-3">状态</th>
                <th className="p-3">操作</th>
              </tr>
            </thead>
            <tbody>
              {rows.map(row => (
                <tr key={row.type + ':' + row.recordId} className="border-b align-top">
                  <td className="p-3">
                    <strong>{row.documentNo || '尚未编号'}</strong>
                    <div className="text-xs text-gray-500">
                      {TYPE_LABELS[row.type]}
                      {row.kind === 'machine_contract' ? ' · 机器合同' : ''}
                    </div>
                  </td>
                  <td className="p-3">
                    {row.title || '—'}
                    {row.subtitle && <div className="text-xs text-gray-500">{row.subtitle}</div>}
                  </td>
                  <td className="p-3 tabular-nums">{formatAmount(row) || '—'}</td>
                  <td className="p-3">
                    V{row.version}
                    <div className="text-xs text-gray-500">
                      {new Date(row.updatedAt).toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })}
                    </div>
                  </td>
                  <td className="p-3">
                    {row.status === 'DRAFT' ? '草稿' : row.status === 'ISSUED' ? '已开具' : row.status}
                  </td>
                  <td className="p-3">
                    <div className="flex flex-wrap gap-2">
                      <Link className="btn-secondary btn-sm" href={editHref(row)}>
                        {row.status === 'DRAFT' ? '修改' : '查看详情'}
                      </Link>
                      {row.status === 'DRAFT' && (
                        <Link className="btn-secondary btn-sm" href={draftDetailHref(row)}>
                          查看详情
                        </Link>
                      )}
                      {row.status === 'DRAFT' && row.type !== 'delivery' && (
                        <button type="button" className="btn-secondary btn-sm"
                          disabled={busy}
                          onClick={() => void removeDraft(row)}>
                          删除
                        </button>
                      )}
                      {row.status === 'DRAFT' && row.type === 'delivery' && (
                        <button type="button" className="btn-secondary btn-sm"
                          disabled={busy}
                          onClick={() => void removeDraft(row)}>
                          删除
                        </button>
                      )}
                      {row.status === 'ISSUED' && (
                        <>
                          <button type="button" className="btn-secondary btn-sm"
                            disabled={busy}
                            onClick={() => void returnIssued(row)}>
                            退回草稿箱
                          </button>
                          <button type="button" className="btn-secondary btn-sm"
                            disabled={busy}
                            onClick={() => void deleteIssued(row)}>
                            删除
                          </button>
                        </>
                      )}
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          {!busy && rows.length === 0 && (
            <p className="p-10 text-center text-sm text-gray-500">暂无匹配记录</p>
          )}
        </div>
      </div>
    </section>
  );
}
