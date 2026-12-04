'use client';

import Link from 'next/link';
import { useEffect, useRef, useState } from 'react';
import {
  isStatementSnapshot,
  statementClosingCents,
  statementCents,
  statementEntryCents,
  type StatementEntry,
  type StatementSnapshot,
  validateStatementForIssue,
} from '@/lib/commercial-statements/validation';

type Entry = StatementEntry;
type Statement = StatementSnapshot;
type StatementVersion = {
  id: string;
  version: number;
  snapshot: StatementSnapshot;
  issued_at: string;
};
interface CustomerOption { id: string; name: string; }
let entrySequence = 0;
const freshEntry = (): Entry => ({ id: 'line-' + Date.now() + '-' + ++entrySequence, date: '', reference: '', description: '', quantity: '', unit: '件', price: '', receipt: '', remark: '' });
const today = () => {
  const d = new Date();
  return [d.getFullYear(), String(d.getMonth() + 1).padStart(2, '0'), String(d.getDate()).padStart(2, '0')].join('-');
};
const initialStatement = (): Statement => ({
  customer: '', customerReferenceId: '', contact: '', month: today().slice(0, 7), issueDate: today(),
  documentNo: 'DZ-' + today().slice(0, 7).replace('-', '') + '-' + Math.random().toString(36).slice(2, 10).toUpperCase(),
  opening: '0', notes: '', entries: [freshEntry()],
});
const toCents = statementCents;
const itemCents = statementEntryCents;
const money = (cents: number) => (cents / 100).toLocaleString('zh-CN', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const styles = `
@page { size: A4; margin: 12mm 10mm; }
.statement-paper { font-family: Arial, "Microsoft YaHei", "PingFang SC", sans-serif; }
.statement-paper tr { break-inside: avoid; page-break-inside: avoid; }
.statement-paper thead { display: table-header-group; }
@media print {
  html, body { margin: 0 !important; padding: 0 !important; background: white !important; }
  body * { visibility: hidden !important; }
  .statement-paper, .statement-paper * { visibility: visible !important; }
  .statement-paper { position: absolute !important; left: 0; top: 0; width: 100% !important; max-width: none !important; border: 0 !important; padding: 0 !important; box-shadow: none !important; }
  .statement-toolbar, aside, nav { display: none !important; }
}
`;
export default function MonthlyStatementWorkbench({ userName }: { userName: string }) {
  const [draft, setDraft] = useState<Statement>(initialStatement);
  const [error, setError] = useState('');
  const [draftId, setDraftId] = useState('');
  const [draftRevision, setDraftRevision] = useState(0);
  const [lastSavedSnapshot, setLastSavedSnapshot] = useState('');
  const [cloudStatus, setCloudStatus] = useState('');
  const [statementId, setStatementId] = useState('');
  const [statementVersion, setStatementVersion] = useState(0);
  const [statementVersions, setStatementVersions] = useState<StatementVersion[]>([]);
  const [readOnly, setReadOnly] = useState(false);
  const [busy, setBusy] = useState(false);
  const saveRequest = useRef<{ fingerprint: string; requestId: string } | null>(null);
  const issueRequest = useRef<{ fingerprint: string; requestId: string } | null>(null);
  const [customerSearchOpen, setCustomerSearchOpen] = useState(false);
  const [customerOptions, setCustomerOptions] = useState<CustomerOption[]>([]);
  const [customerLoading, setCustomerLoading] = useState(false);
  const [customerError, setCustomerError] = useState('');
  useEffect(() => {
    const query = draft.customer.trim();
    if (!customerSearchOpen || !query || draft.customerReferenceId) {
      setCustomerOptions([]);
      setCustomerLoading(false);
      return;
    }
    const controller = new AbortController();
    const timer = window.setTimeout(async () => {
      setCustomerLoading(true);
      setCustomerError('');
      try {
        const response = await fetch('/api/commercial-documents/customer-options?q=' + encodeURIComponent(query),
          { cache: 'no-store', signal: controller.signal });
        const json: { ok?: boolean; message?: string; customers?: CustomerOption[] } = await response.json();
        if (!response.ok || !json.ok) {
          setCustomerOptions([]);
          setCustomerError(json.message || '客户池暂不可用，可直接输入名称');
        } else {
          setCustomerOptions(Array.isArray(json.customers) ? json.customers : []);
        }
      } catch {
        if (!controller.signal.aborted) {
          setCustomerOptions([]);
          setCustomerError('无法读取客户池，可直接输入名称');
        }
      } finally {
        if (!controller.signal.aborted) setCustomerLoading(false);
      }
    }, 250);
    return () => { window.clearTimeout(timer); controller.abort(); };
  }, [customerSearchOpen, draft.customer, draft.customerReferenceId]);
  const uploadRef = useRef<HTMLInputElement>(null);
  const patch = <K extends keyof Statement,>(key: K, value: Statement[K]) => setDraft(previous => ({ ...previous, [key]: value }));
  const patchEntry = (id: string, key: keyof Entry, value: string) => setDraft(previous => ({
    ...previous, entries: previous.entries.map(row => row.id === id ? { ...row, [key]: value } : row),
  }));
  const opening = toCents(draft.opening);
  const billed = draft.entries.reduce((sum, row) => sum + (itemCents(row) ?? 0), 0);
  const received = draft.entries.reduce((sum, row) => sum + (toCents(row.receipt) ?? 0), 0);
  const closing = (opening ?? 0) + billed - received;
  const input = 'w-full rounded border border-gray-300 px-2 py-2 text-sm bg-white';
  const field = (title: string, key: keyof Omit<Statement, 'entries'>, type = 'text') => (
    <label className="block text-sm text-gray-700">
      <span className="block mb-1">{title}</span>
      <input className={input} type={type} value={draft[key]} onChange={e => patch(key, e.target.value)} />
    </label>
  );
  const validate = () => {
    return validateStatementForIssue(draft)[0] ?? '';
  };

  const meaningfulDraft = () => Boolean(
    draft.customer.trim()
    || draft.contact.trim()
    || draft.entries.some(entry =>
      entry.reference.trim()
      || entry.description.trim()
      || entry.price.trim()
      || entry.receipt.trim()),
  );

  async function saveCloudDraft(): Promise<{ id: string; revision: number } | null> {
    if (readOnly || busy || !meaningfulDraft()) return null;
    const fingerprint = JSON.stringify({ draftId, draftRevision, draft });
    const requestId = saveRequest.current?.fingerprint === fingerprint
      ? saveRequest.current.requestId
      : crypto.randomUUID();
    saveRequest.current = { fingerprint, requestId };
    setBusy(true);
    setCloudStatus('正在保存对账单草稿…');
    try {
      const response = await fetch(
        '/api/commercial-documents/statements/drafts'
        + (draftId ? '/' + encodeURIComponent(draftId) : ''),
        {
          method: draftId ? 'PATCH' : 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            draft,
            requestId,
            expectedRevision: draftRevision,
          }),
        },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) {
        throw new Error(json?.message || '对账单草稿保存失败');
      }
      const id = String(json.id ?? '');
      const revision = Number(json.revision ?? 0);
      if (!id || revision < 1) throw new Error('草稿回执不完整');
      setDraftId(id);
      setDraftRevision(revision);
      setLastSavedSnapshot(JSON.stringify(draft));
      saveRequest.current = null;
      setCloudStatus('草稿已保存 · V' + revision);
      return { id, revision };
    } catch (caught) {
      setCloudStatus(
        '自动保存失败，当前输入已保留：'
        + (caught instanceof Error ? caught.message : '网络异常'),
      );
      return null;
    } finally {
      setBusy(false);
    }
  }

  useEffect(() => {
    if (readOnly || busy || !meaningfulDraft()) return;
    if (lastSavedSnapshot === JSON.stringify(draft)) return;
    const timer = window.setTimeout(() => {
      void saveCloudDraft();
    }, 1200);
    return () => window.clearTimeout(timer);
    // saveCloudDraft intentionally follows the current immutable form snapshot.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [draft, readOnly, busy, lastSavedSnapshot]);

  useEffect(() => {
    const params = new URLSearchParams(window.location.search);
    const loadId = params.get('draftId') || '';
    const confirmedId = params.get('statementId') || '';
    const detailOnly = params.get('readonly') === '1';
    if (loadId) {
      void (async () => {
        setBusy(true);
        try {
          const response = await fetch(
            '/api/commercial-documents/statements/drafts/' + encodeURIComponent(loadId),
            { cache: 'no-store' },
          );
          const json = await response.json().catch(() => null);
          if (!response.ok || !json?.ok || !isStatementSnapshot(json.draft)) {
            throw new Error(json?.message || '对账单草稿读取失败');
          }
          setDraft(json.draft);
          setDraftId(json.id);
          setDraftRevision(Number(json.revision ?? 0));
          setLastSavedSnapshot(JSON.stringify(json.draft));
          const sourceId = typeof json.source_statement_id === 'string'
            && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(json.source_statement_id)
            ? json.source_statement_id
            : '';
          setStatementId(sourceId);
          setStatementVersion(sourceId ? Number(json.source_statement_version ?? 0) : 0);
          setReadOnly(json.canEdit !== true || detailOnly);
          setCloudStatus(
            detailOnly
              ? '只读查看对账单草稿详情 V' + Number(json.revision ?? 0) + ' · 不会自动保存'
              : (sourceId ? '已打开退回草稿 · 原单 V' + Number(json.source_statement_version ?? 0) + ' · 修订 V' : '已打开云端草稿 V')
                + Number(json.revision ?? 0),
          );
        } catch (caught) {
          setError(caught instanceof Error ? caught.message : '对账单草稿读取失败');
        } finally {
          setBusy(false);
        }
      })();
      return;
    }
    if (confirmedId) {
      void (async () => {
        setBusy(true);
        try {
          const version = params.get('version');
          const response = await fetch(
            '/api/commercial-documents/statements/' + encodeURIComponent(confirmedId)
            + (version ? '?version=' + encodeURIComponent(version) : ''),
            { cache: 'no-store' },
          );
          const json = await response.json().catch(() => null);
          if (!response.ok || !json?.ok || !isStatementSnapshot(json.selected?.snapshot)) {
            throw new Error(json?.message || '已开具对账单读取失败');
          }
          setDraft(json.selected.snapshot);
          setStatementId(json.statement.id);
          setStatementVersion(Number(json.selected.version ?? 0));
          setStatementVersions(Array.isArray(json.versions)
            ? json.versions.map((row: StatementVersion) => ({
                id: String(row.id),
                version: Number(row.version),
                snapshot: row.snapshot,
                issued_at: String(row.issued_at ?? ''),
              }))
            : []);
          setDraftId('');
          setDraftRevision(0);
          setLastSavedSnapshot(JSON.stringify(json.selected.snapshot));
          setReadOnly(true);
          setCloudStatus('只读查看已开具对账单 V' + Number(json.selected.version ?? 0));
        } catch (caught) {
          setError(caught instanceof Error ? caught.message : '已开具对账单读取失败');
        } finally {
          setBusy(false);
        }
      })();
    }
  }, []);

  const openStatementVersion = async (version: number) => {
    if (!statementId || !Number.isSafeInteger(version) || version < 1) return;
    setBusy(true);
    try {
      const response = await fetch(
        '/api/commercial-documents/statements/' + encodeURIComponent(statementId)
        + '?version=' + encodeURIComponent(String(version)),
        { cache: 'no-store' },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok || !isStatementSnapshot(json.selected?.snapshot)) {
        throw new Error(json?.message || '历史对账单版本读取失败');
      }
      setDraft(json.selected.snapshot);
      setStatementVersion(Number(json.selected.version));
      setStatementVersions(Array.isArray(json.versions)
        ? json.versions.map((row: StatementVersion) => ({
            id: String(row.id),
            version: Number(row.version),
            snapshot: row.snapshot,
            issued_at: String(row.issued_at ?? ''),
          }))
        : []);
      setDraftId('');
      setDraftRevision(0);
      setLastSavedSnapshot('');
      setReadOnly(true);
      setError('');
      setCloudStatus('只读查看已开具对账单 V' + Number(json.selected.version)
        + ' · 可重新打印，不会生成新版本');
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : '历史对账单版本读取失败');
    } finally {
      setBusy(false);
    }
  };

  const print = async () => {
    const issue = validate();
    if (issue) { setError(issue); return; }
    setError('');
    try {
      if (!readOnly && (draftId || !statementId || lastSavedSnapshot !== JSON.stringify(draft))) {
        const saved = draftId && lastSavedSnapshot === JSON.stringify(draft)
          ? { id: draftId, revision: draftRevision }
          : await saveCloudDraft();
        if (!saved) return;
        const fingerprint = JSON.stringify({
          statementId: statementId || null,
          expectedVersion: statementVersion,
          draftId: saved.id,
          draft,
        });
        const requestId = issueRequest.current?.fingerprint === fingerprint
          ? issueRequest.current.requestId
          : crypto.randomUUID();
        issueRequest.current = { fingerprint, requestId };
        setBusy(true);
        setCloudStatus('正在正式开具并归档对账单…');
        const response = await fetch('/api/commercial-documents/statements', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            requestId,
            statementId: statementId || null,
            expectedVersion: statementVersion,
            draftId: saved.id,
            snapshot: draft,
          }),
        });
        const json = await response.json().catch(() => null);
        if (!response.ok || !json?.ok) {
          throw new Error(json?.message || '正式开具失败');
        }
        const result = json.result as Record<string, unknown>;
        setStatementId(String(result.statementId ?? ''));
        setStatementVersion(Number(result.version ?? 1));
        setStatementVersions(previous => [{
          id: String(result.versionId ?? ''),
          version: Number(result.version ?? 1),
          snapshot: draft,
          issued_at: new Date().toISOString(),
        }, ...previous.filter(row => row.version !== Number(result.version ?? 1))]);
        setDraftId('');
        setDraftRevision(0);
        setLastSavedSnapshot(JSON.stringify(draft));
        setReadOnly(true);
        setCloudStatus('已正式开具 ' + String(result.documentNo ?? draft.documentNo)
          + ' · V' + Number(result.version ?? 1));
        issueRequest.current = null;
        setBusy(false);
      }
      await Promise.all(Array.from(document.querySelectorAll<HTMLImageElement>('.statement-paper img')).map(img => img.decode()));
      window.print();
    } catch (caught) {
      setError(
        caught instanceof Error
          ? caught.message
          : '对账单抬头未加载，请检查网络。',
      );
    } finally {
      setBusy(false);
    }
  };
  const saveJson = () => {
    const blob = new Blob([JSON.stringify({ schema: 'hongda-statement-zh-v1', draft }, null, 2)], { type: 'application/json' });
    const url = URL.createObjectURL(blob);
    const anchor = document.createElement('a');
    anchor.href = url;
    anchor.download = (draft.documentNo.replace(/[^a-zA-Z0-9_-]/g, '_') || 'statement') + '.json';
    anchor.click();
    URL.revokeObjectURL(url);
  };
  const load = async (file?: File) => {
    if (!file) return;
    try {
      const parsed = JSON.parse(await file.text());
      const value = parsed?.draft;
      if (parsed?.schema !== 'hongda-statement-zh-v1' || typeof value?.customer !== 'string' ||
          !Array.isArray(value?.entries) || value.entries.length > 300 ||
          !value.entries.every((entry: unknown) => !!entry && typeof entry === 'object' &&
             ['id','date','reference','description','quantity','unit','price','receipt','remark'].every(k => typeof (entry as Record<string, unknown>)[k] === 'string'))) throw new Error('invalid');
      setDraft(value);
      setDraftId('');
      setDraftRevision(0);
      setStatementId('');
      setStatementVersion(0);
      setLastSavedSnapshot('');
      setReadOnly(false);
      setCloudStatus('JSON 已导入；有效内容将自动保存为云端草稿');
      setCustomerSearchOpen(false);
      setCustomerOptions([]);
      setCustomerError('');
      setError('');
    } catch { setError('对账单 JSON 文件不符合本模板格式。'); }
    if (uploadRef.current) uploadRef.current.value = '';
  };
  return <div className="space-y-4">
    <style dangerouslySetInnerHTML={{ __html: styles }} />
    <div className="statement-toolbar flex flex-wrap justify-between items-start gap-3">
      <div>
        <p className="text-xs text-gray-500">HongdaOS / 商务单据中心</p>
        <h1 className="text-xl font-bold">客户月度对账单 · 中文版</h1>
        <p className="text-xs text-gray-500">操作人：{userName} · 复用中文报价单抬头</p>
      </div>
      <div className="flex flex-wrap gap-2">
        <Link className="btn-secondary btn-sm"
          href="/commercial-documents/library?type=statement">
          草稿 / 已开具
        </Link>
        <button type="button" className="btn-primary btn-sm"
          disabled={busy}
          onClick={() => void print()}>
          {busy ? '处理中…' : '打印 / 保存为 PDF'}
        </button>
        <details className="relative">
          <summary className="btn-secondary btn-sm cursor-pointer">更多</summary>
          <div className="absolute right-0 z-20 mt-1 flex min-w-44 flex-col gap-1 rounded border bg-white p-2 shadow">
            <button type="button" className="btn-secondary btn-sm" onClick={saveJson}>下载 JSON 草稿</button>
            <button type="button" className="btn-secondary btn-sm"
              onClick={() => uploadRef.current?.click()}>导入草稿</button>
          </div>
        </details>
        <input type="file" aria-label="导入对账单草稿" accept="application/json,.json"
          className="hidden" ref={uploadRef} onChange={e => void load(e.target.files?.[0])} />
      </div>
    </div>
    <p className="statement-toolbar bg-amber-50 border border-amber-200 rounded p-3 text-xs text-amber-900">
      收款额必须由业务/财务核对后填写。编辑内容会自动保存到云端草稿；打印前会先正式归档。
    </p>
    {cloudStatus && <p className="statement-toolbar rounded border border-blue-200 bg-blue-50 p-3 text-xs text-blue-900"
      role="status">{cloudStatus}</p>}
    {statementId && statementVersions.length > 0 && (
      <section aria-label="已开具对账单历史版本"
        className="statement-toolbar rounded-lg border border-blue-200 bg-blue-50 p-3">
        <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
          <strong className="text-xs text-blue-950">已开具历史版本</strong>
          <span className="text-[11px] text-blue-800">切换只读快照；重新打印不会生成新版本</span>
        </div>
        <div className="flex flex-wrap gap-2">
          {statementVersions.map(version => {
            const total = statementClosingCents(version.snapshot);
            return (
              <button key={version.id || version.version} type="button"
                className={version.version === statementVersion
                  ? 'btn-primary btn-sm'
                  : 'btn-secondary btn-sm'}
                disabled={busy}
                onClick={() => void openStatementVersion(version.version)}>
                V{version.version}
                {total !== null && <span className="ml-2 font-normal">¥{money(total)}</span>}
                {version.issued_at && (
                  <span className="ml-2 font-normal opacity-75">
                    {new Date(version.issued_at).toLocaleString('zh-CN', {
                      timeZone: 'Asia/Shanghai',
                    })}
                  </span>
                )}
              </button>
            );
          })}
        </div>
      </section>
    )}
    {error && <div className="statement-toolbar bg-red-50 text-red-700 p-3 rounded text-sm" role="alert">{error}</div>}
    <div className="grid xl:grid-cols-[minmax(0,1fr)_minmax(0,1.1fr)] gap-4 items-start">
      <fieldset disabled={readOnly} className="statement-toolbar space-y-4 bg-white border rounded-lg p-4">
        <h2 className="font-bold">01 · 对账基础资料</h2>
        <div className="grid sm:grid-cols-2 gap-3">
          <div className="relative sm:col-span-2">
            <label htmlFor="statement-customer" className="block mb-1 text-sm text-gray-700">客户全称 *</label>
            <input id="statement-customer" className={input} autoComplete="off" maxLength={300}
              value={draft.customer} placeholder="搜索已有客户，或直接输入新客户名称"
              onChange={event => {
                setDraft(previous => ({ ...previous, customer: event.target.value, customerReferenceId: '' }));
                setCustomerSearchOpen(true);
                setError('');
              }}
              onFocus={() => { if (!draft.customerReferenceId) setCustomerSearchOpen(true); }}
              onBlur={() => setCustomerSearchOpen(false)} />
            {draft.customerReferenceId && <p className="mt-1 text-xs text-green-700">已选中客户池现有客户；修改名称将取消关联</p>}
            {customerSearchOpen && draft.customer.trim() && !draft.customerReferenceId && (
              <div role="listbox" aria-label="已有客户搜索结果"
                className="absolute left-0 right-0 top-full z-20 mt-1 max-h-60 overflow-y-auto rounded-lg border border-gray-200 bg-white shadow-md">
                {customerLoading && <p className="p-3 text-xs text-gray-500">正在查询客户池…</p>}
                {!customerLoading && customerError && <p className="p-3 text-xs text-amber-700">{customerError}</p>}
                {!customerLoading && !customerError && customerOptions.length === 0 && <p className="p-3 text-xs text-gray-500">暂无匹配客户，可直接填写新客户名称</p>}
                {!customerLoading && !customerError && customerOptions.map(option => (
                  <button key={option.id} type="button" role="option" aria-selected={false}
                    onMouseDown={event => event.preventDefault()}
                    onClick={() => {
                      setDraft(previous => ({ ...previous, customer: option.name, customerReferenceId: option.id }));
                      setCustomerSearchOpen(false);
                      setCustomerOptions([]);
                      setCustomerError('');
                    }}
                    className="w-full border-b border-gray-100 px-3 py-2 text-left text-sm text-gray-800 hover:bg-blue-50 last:border-0">
                    {option.name}
                  </button>
                ))}
              </div>
            )}
            <p className="mt-1 text-xs text-gray-500">仅查询当前账号有权查看的客户；手填新客户不会修改客户池。</p>
          </div>
          {field('客户联系人', 'contact')}
          {field('对账月份 *', 'month', 'month')}
          {field('出单日期 *', 'issueDate', 'date')}
          <label className="block text-sm text-gray-700">
            <span className="block mb-1">对账单编号 *</span>
            <input
              className={input}
              value={draft.documentNo}
              disabled={Boolean(statementId && draftId)}
              onChange={event => patch('documentNo', event.target.value)}
            />
          </label>
          {field('期初未结余额（元）', 'opening')}
        </div>
        <h2 className="font-bold">02 · 本月发生明细</h2>
        <p className="text-xs text-gray-500">每行可填写一笔出货/加工费用及该笔对应收款。无收款时留空。金额统一按人民币元计算。</p>
        {draft.entries.map((row, index) => <div key={row.id} className="rounded border p-3 space-y-2">
          <div className="flex items-center justify-between text-sm font-semibold"><span>明细 {index + 1}</span><button className="text-red-700 text-xs" type="button" disabled={draft.entries.length === 1} onClick={() => patch('entries', draft.entries.filter(e => e.id !== row.id))}>删除</button></div>
          <div className="grid sm:grid-cols-2 gap-2">
            {([['日期','date','date'],['出货单号/单据号','reference','text'],['产品 / 费用说明','description','text'],['数量','quantity','text'],['单位','unit','text'],['含税/约定单价（元）','price','text'],['本次收款（元）','receipt','text'],['备注','remark','text']] as const).map(([label,key,type]) =>
              <label key={key} className="text-xs">{label}<input className={input} type={type} value={row[key]} onChange={e => patchEntry(row.id,key,e.target.value)} /></label>)}
          </div>
          <p className="text-xs text-right">发生金额：¥{money(itemCents(row) ?? 0)}</p>
        </div>)}
        <button type="button" className="btn-secondary btn-sm w-full" onClick={() => patch('entries',[...draft.entries, freshEntry()])}>+ 新增明细</button>
        <label className="block text-sm">对账说明 / 付款备注<textarea rows={3} className={input} value={draft.notes} onChange={e => patch('notes',e.target.value)} /></label>
      </fieldset>
      <section className="min-w-0 overflow-x-auto">
        <article className="statement-paper mx-auto w-full min-w-[520px] max-w-[810px] bg-white border shadow-sm p-7 text-gray-900">
          <img src="/document-headers/hongda-quotation-header-zh.png" width={2047} height={515} alt="宏达印业中文报价单抬头" className="block w-full h-auto" />
          <h2 className="text-center text-xl font-bold py-4">客户对账单</h2>
          <div className="grid grid-cols-2 gap-2 text-xs pb-3">
            <p><b>客户名称：</b>{draft.customer || '—'}</p>
            <p><b>对账月份：</b>{draft.month}</p>
            <p><b>联系人：</b>{draft.contact || '—'}</p>
            <p><b>出单日期：</b>{draft.issueDate}</p>
            <p className="col-span-2"><b>对账单编号：</b>{draft.documentNo}</p>
          </div>
          <table className="w-full border-collapse text-[11px] table-fixed">
            <thead><tr className="bg-gray-100 border-y border-gray-300">
              <th className="p-1 text-left w-[13%]">日期</th><th className="p-1 text-left w-[18%]">单据号</th>
              <th className="p-1 text-left w-[23%]">产品 / 费用</th><th className="p-1 text-right w-[11%]">数量</th>
              <th className="p-1 text-right w-[11%]">单价</th><th className="p-1 text-right w-[12%]">发生金额</th>
              <th className="p-1 text-right w-[12%]">收款金额</th>
            </tr></thead>
            <tbody>{draft.entries.map(row => <tr key={row.id} className="border-b align-top">
              <td className="p-1">{row.date || '—'}</td><td className="p-1 break-all">{row.reference || '—'}</td>
              <td className="p-1 break-words">{row.description || '—'}{row.remark && <p className="text-gray-500">{row.remark}</p>}</td>
              <td className="p-1 text-right">{row.quantity || '—'} {row.unit}</td>
              <td className="p-1 text-right">{row.price || '—'}</td>
              <td className="p-1 text-right">{itemCents(row) === null ? '—' : money(itemCents(row)!)}</td>
              <td className="p-1 text-right">{row.receipt.trim() ? money(toCents(row.receipt) ?? 0) : '—'}</td>
            </tr>)}</tbody>
          </table>
          <div className="mt-4 border rounded text-xs">
            <div className="flex justify-between p-2 border-b"><span>期初未结余额</span><b>¥ {opening === null ? '—' : money(opening)}</b></div>
            <div className="flex justify-between p-2 border-b"><span>本月应收发生额</span><b>¥ {money(billed)}</b></div>
            <div className="flex justify-between p-2 border-b"><span>本月已收款</span><b>¥ {money(received)}</b></div>
            <div className="flex justify-between p-3 bg-red-700 text-white font-bold text-sm"><span>期末应收余额</span><span>¥ {money(closing)}</span></div>
          </div>
          <p className="text-xs whitespace-pre-wrap mt-4"><b>对账说明：</b>{draft.notes || '请核对上述明细，如有差异请及时联系我司。'}</p>
          <div className="grid grid-cols-2 gap-8 mt-8 text-xs">
            <div className="border-t pt-2">宏达印业确认（签字/盖章）：<p className="mt-10">日期：____________</p></div>
            <div className="border-t pt-2">客户确认（签字/盖章）：<p className="mt-10">日期：____________</p></div>
          </div>
          <p className="text-[10px] text-gray-500 mt-5">本对账单依据录入数据生成，请与实际出货、收款及双方往来账核对后使用；不自动构成收款确认。</p>
        </article>
      </section>
    </div>
  </div>;
}
