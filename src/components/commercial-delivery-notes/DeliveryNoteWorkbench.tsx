'use client';

import { useEffect, useRef, useState, type ReactNode } from 'react';
import Link from 'next/link';
import { createClient } from '@/lib/supabase/client';
import DeliveryNotePreview from './DeliveryNotePreview';
import {
  createDeliveryDocumentNo,
  DELIVERY_DOCUMENT_NO_MAX_LENGTH,
  DELIVERY_UNITS,
  deliveryTotalThousandths,
  deliveryPhotoPath,
  formatDeliveryMoney,
  initialDeliveryNote,
  isDeliveryNoteSnapshot,
  newDeliveryItem,
  shouldIssueBeforeDeliveryPrint,
  validateDeliveryNote,
  type DeliveryDraftSummary,
  type DeliveryItem,
  type DeliveryLanguage,
  type DeliveryNoteSnapshot,
  type DeliveryNoteSummary,
  type DeliveryNoteVersion,
} from '@/lib/commercial-delivery-notes/contract';

const IMAGE_BUCKET = 'commercial-delivery-note-item-images';

type DeliveryIssueReceipt = {
  noteId: string;
  documentNo: string;
  version: number;
  workflowStatus: string;
  snapshot: DeliveryNoteSnapshot;
};

function Field({
  label,
  value,
  onChange,
  placeholder,
  multiline = false,
  required = false,
  disabled = false,
  type = 'text',
  maxLength,
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  placeholder?: string;
  multiline?: boolean;
  required?: boolean;
  disabled?: boolean;
  type?: string;
  maxLength?: number;
}) {
  return (
    <label className="block min-w-0">
      <span className="mb-1 block text-xs font-medium text-slate-600">
        {label}{required && <span className="ml-1 text-red-600">*</span>}
      </span>
      {multiline ? (
        <textarea
          rows={2}
          value={value}
          disabled={disabled}
          onChange={event => onChange(event.target.value)}
          placeholder={placeholder}
          maxLength={maxLength ?? 2000}
          className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm disabled:bg-slate-100"
        />
      ) : (
        <input
          type={type}
          value={value}
          disabled={disabled}
          onChange={event => onChange(event.target.value)}
          placeholder={placeholder}
          maxLength={maxLength ?? 300}
          className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm disabled:bg-slate-100"
        />
      )}
    </label>
  );
}

function Card({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section className="space-y-3 rounded-lg border border-slate-200 bg-white p-4">
      <h2 className="text-sm font-semibold text-slate-900">{title}</h2>
      {children}
    </section>
  );
}

function dateTimeLocalValue(date = new Date()): string {
  const shifted = new Date(date.getTime() - date.getTimezoneOffset() * 60000);
  return shifted.toISOString().slice(0, 16);
}

async function waitForPrintReady() {
  if (document.fonts?.ready) await document.fonts.ready;
  const images = Array.from(
    document.querySelectorAll<HTMLImageElement>('#commercial-print img'),
  );
  await Promise.race([
    Promise.all(images.map(image => image.decode().catch(() => undefined))),
    new Promise(resolve => window.setTimeout(resolve, 3000)),
  ]);
  await new Promise<void>(resolve =>
    window.requestAnimationFrame(() =>
      window.requestAnimationFrame(() => resolve())));
}

async function compressDeliveryPhoto(file: File): Promise<File> {
  if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.type)) {
    throw new Error('只支持 JPG、PNG 或 WebP');
  }
  if (file.size > 3 * 1024 * 1024) {
    throw new Error('图片不能超过 3MB');
  }
  if (file.type === 'image/jpeg' && file.size <= 800 * 1024) return file;
  const bitmap = await createImageBitmap(file);
  const scale = Math.min(1, 1600 / Math.max(bitmap.width, bitmap.height));
  const canvas = document.createElement('canvas');
  canvas.width = Math.max(1, Math.round(bitmap.width * scale));
  canvas.height = Math.max(1, Math.round(bitmap.height * scale));
  const context = canvas.getContext('2d');
  if (!context) throw new Error('图片处理失败');
  context.fillStyle = '#ffffff';
  context.fillRect(0, 0, canvas.width, canvas.height);
  context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  bitmap.close();
  const blob = await new Promise<Blob | null>(resolve =>
    canvas.toBlob(resolve, 'image/jpeg', 0.86));
  if (!blob) throw new Error('图片压缩失败');
  return new File([blob], 'delivery-photo.jpg', {
    type: 'image/jpeg',
    lastModified: Date.now(),
  });
}

export default function DeliveryNoteWorkbench({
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
  const [snapshot, setSnapshot] = useState<DeliveryNoteSnapshot>(
    () => initialDeliveryNote(userName),
  );
  const [draftId, setDraftId] = useState('');
  const [draftRevision, setDraftRevision] = useState(0);
  const [sourceNoteId, setSourceNoteId] = useState('');
  const [sourceNoteVersion, setSourceNoteVersion] = useState(0);
  const [draftRevisions, setDraftRevisions] = useState<Array<{
    revision: number;
    editor_profile_id: string;
    created_at: string;
  }>>([]);
  const [noteId, setNoteId] = useState('');
  const [noteVersion, setNoteVersion] = useState(0);
  const [noteStatus, setNoteStatus] = useState('');
  const [revising, setRevising] = useState(false);
  const [lastSavedSnapshot, setLastSavedSnapshot] = useState('');
  const [cloudReadOnly, setCloudReadOnly] = useState(false);
  const [activePane, setActivePane] = useState<'edit' | 'preview'>('edit');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const [errors, setErrors] = useState<string[]>([]);
  const [drafts, setDrafts] = useState<DeliveryDraftSummary[]>([]);
  const [notes, setNotes] = useState<DeliveryNoteSummary[]>([]);
  const [libraryOpen, setLibraryOpen] = useState(false);
  const [libraryTab, setLibraryTab] = useState<'drafts' | 'notes'>('drafts');
  const [libraryQuery, setLibraryQuery] = useState('');
  const [versions, setVersions] = useState<DeliveryNoteVersion[]>([]);
  const [customerOpen, setCustomerOpen] = useState(false);
  const [customerLoading, setCustomerLoading] = useState(false);
  const [customerError, setCustomerError] = useState('');
  const [customers, setCustomers] = useState<Array<{ id: string; name: string }>>([]);
  const [projects, setProjects] = useState<Array<{ id: string; title: string }>>([]);
  const [photoUrls, setPhotoUrls] = useState<Record<string, string>>({});
  const [photoBusy, setPhotoBusy] = useState('');
  const [receiptOpen, setReceiptOpen] = useState(false);
  const [receipt, setReceipt] = useState({
    receivedByName: '',
    receivedAt: dateTimeLocalValue(),
    receivedQuantity: '',
    differenceNote: '',
    evidenceSource: '纸质签收回单',
  });
  const photoInput = useRef<HTMLInputElement | null>(null);
  const photoItemId = useRef('');
  const saveRequest = useRef<{ fingerprint: string; requestId: string } | null>(null);
  const issueRequest = useRef<{ fingerprint: string; requestId: string } | null>(null);
  const issueInFlight = useRef(false);
  const printInFlight = useRef(false);
  const unsaved = Boolean(
    lastSavedSnapshot
    && JSON.stringify(snapshot) !== lastSavedSnapshot
    && noteStatus !== 'ISSUED'
    && noteStatus !== 'RECEIPT_RECORDED'
    && noteStatus !== 'VOID',
  );

  const patch = <K extends keyof DeliveryNoteSnapshot>(
    key: K,
    value: DeliveryNoteSnapshot[K],
  ) => {
    setSnapshot(previous => ({ ...previous, [key]: value }));
    setErrors([]);
    setMessage('');
  };

  async function loadLibraries() {
    const [draftResult, noteResult] = await Promise.all([
      fetch('/api/commercial-documents/delivery-notes/drafts', { cache: 'no-store' }),
      fetch('/api/commercial-documents/delivery-notes', { cache: 'no-store' }),
    ]);
    const draftJson = await draftResult.json().catch(() => null);
    const noteJson = await noteResult.json().catch(() => null);
    if (draftResult.ok && draftJson?.ok) setDrafts(draftJson.drafts ?? []);
    if (noteResult.ok && noteJson?.ok) setNotes(noteJson.notes ?? []);
  }

  useEffect(() => {
    void loadLibraries();
  }, []);

  useEffect(() => {
    const params = new URLSearchParams(window.location.search);
    const draftIdParam = params.get('draftId') || '';
    const noteIdParam = params.get('noteId') || '';
    if (draftIdParam) void openDraft(draftIdParam, params.get('readonly') === '1');
    else if (noteIdParam) void openNote(noteIdParam);
    // Deep links are resolved once for this mounted workbench.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    setSnapshot(previous => previous.documentNo.trim()
      ? previous
      : { ...previous, documentNo: createDeliveryDocumentNo() });
  }, []);

  useEffect(() => {
    const pathKey = snapshot.items.map(item => item.photoPath || '').filter(Boolean).join('|');
    if (!pathKey) {
      setPhotoUrls({});
      return;
    }
    let cancelled = false;
    const client = createClient();
    if (!client) return;
    void Promise.all(snapshot.items.map(async item => {
      if (!item.photoPath) return null;
      const result = await client.storage.from(IMAGE_BUCKET)
        .createSignedUrl(item.photoPath, 3600);
      return result.data?.signedUrl
        ? [item.photoPath, result.data.signedUrl] as const
        : null;
    })).then(rows => {
      if (!cancelled) {
        setPhotoUrls(Object.fromEntries(rows.filter(
          (row): row is readonly [string, string] => row !== null,
        )));
      }
    });
    return () => { cancelled = true; };
  }, [snapshot.items]);

  useEffect(() => {
    const term = snapshot.customerName.trim();
    if (!customerOpen || snapshot.customerReferenceId || term.length < 1) {
      setCustomers([]);
      setCustomerLoading(false);
      return;
    }
    const controller = new AbortController();
    const timer = window.setTimeout(async () => {
      setCustomerLoading(true);
      setCustomerError('');
      try {
        const response = await fetch(
          '/api/commercial-documents/delivery-notes/customer-options?q='
          + encodeURIComponent(term),
          { cache: 'no-store', signal: controller.signal },
        );
        const json = await response.json();
        if (!response.ok || !json.ok) {
          setCustomers([]);
          setCustomerError(json.message || '客户池暂不可用，可手动填写');
        } else {
          setCustomers(json.customers ?? []);
        }
      } catch {
        if (!controller.signal.aborted) {
          setCustomers([]);
          setCustomerError('客户池读取失败，可手动填写');
        }
      } finally {
        if (!controller.signal.aborted) setCustomerLoading(false);
      }
    }, 260);
    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [customerOpen, snapshot.customerName, snapshot.customerReferenceId]);

  useEffect(() => {
    if (!snapshot.customerReferenceId) {
      setProjects([]);
      return;
    }
    const controller = new AbortController();
    void fetch(
      '/api/commercial-documents/delivery-notes/customer-options?customerId='
      + encodeURIComponent(snapshot.customerReferenceId),
      { cache: 'no-store', signal: controller.signal },
    ).then(async response => {
      const json = await response.json().catch(() => null);
      if (!controller.signal.aborted) {
        setProjects(response.ok && json?.ok ? json.projects ?? [] : []);
      }
    }).catch(() => {
      if (!controller.signal.aborted) setProjects([]);
    });
    return () => controller.abort();
  }, [snapshot.customerReferenceId]);

  function newDocument() {
    setSnapshot(initialDeliveryNote(userName, createDeliveryDocumentNo()));
    setDraftId('');
    setCloudReadOnly(false);
    setDraftRevision(0);
    setSourceNoteId('');
    setSourceNoteVersion(0);
    setDraftRevisions([]);
    setNoteId('');
    setNoteVersion(0);
    setNoteStatus('');
    setRevising(false);
    setLastSavedSnapshot('');
    setErrors([]);
    setMessage('');
    setVersions([]);
  }

  function updateItem(id: string, change: Partial<DeliveryItem>) {
    patch('items', snapshot.items.map(item =>
      item.id === id ? { ...item, ...change } : item));
  }

  function addItem() {
    patch('items', [...snapshot.items, newDeliveryItem(crypto.randomUUID())]);
  }

  function removeItem(id: string) {
    if (snapshot.items.length === 1) {
      setMessage('至少保留一条产品明细');
      return;
    }
    patch('items', snapshot.items.filter(item => item.id !== id));
  }

  function moveItem(id: string, direction: -1 | 1) {
    const index = snapshot.items.findIndex(item => item.id === id);
    const target = index + direction;
    if (index < 0 || target < 0 || target >= snapshot.items.length) return;
    const next = [...snapshot.items];
    [next[index], next[target]] = [next[target], next[index]];
    patch('items', next);
  }

  function selectCustomer(customer: { id: string; name: string }) {
    setSnapshot(previous => ({
      ...previous,
      customerReferenceId: customer.id,
      customerName: customer.name,
      shipToCompany: previous.shipToCompany || customer.name,
      cpcProjectId: '',
      projectName: '',
    }));
    setCustomerOpen(false);
    setCustomers([]);
    setErrors([]);
  }

  function changeCustomerName(value: string) {
    setSnapshot(previous => ({
      ...previous,
      customerName: value,
      customerReferenceId: '',
      cpcProjectId: '',
      projectName: '',
    }));
    setCustomerOpen(true);
  }

  async function saveDraft(): Promise<{ id: string; revision: number } | null> {
    if (busy) return null;
    const fingerprint = JSON.stringify({ draftId, revision: draftRevision, snapshot });
    const requestId = saveRequest.current?.fingerprint === fingerprint
      ? saveRequest.current.requestId
      : crypto.randomUUID();
    saveRequest.current = { fingerprint, requestId };
    setBusy(true);
    setMessage(draftId ? '正在保存草稿修订…' : '正在创建云端草稿…');
    try {
      const response = await fetch(
        draftId
          ? '/api/commercial-documents/delivery-notes/drafts/' + encodeURIComponent(draftId)
          : '/api/commercial-documents/delivery-notes/drafts',
        {
          method: draftId ? 'PATCH' : 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            draftId: draftId || null,
            revision: draftRevision,
            requestId,
            snapshot,
          }),
          cache: 'no-store',
        },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) {
        setMessage(json?.message || '草稿保存失败，请保留当前内容');
        return null;
      }
      const id = String(draftId || json.draftId || json.result?.draftId || '');
      const revision = Number(json.revision || json.result?.revision || 0);
      if (!id || revision < 1) {
        setMessage('草稿回执不完整，请刷新后核对');
        return null;
      }
      setDraftId(id);
      setDraftRevision(revision);
      setDraftRevisions(previous => [
        {
          revision,
          editor_profile_id: profileId,
          created_at: new Date().toISOString(),
        },
        ...previous.filter(row => row.revision !== revision),
      ].sort((a, b) => b.revision - a.revision));
      setLastSavedSnapshot(JSON.stringify(snapshot));
      setMessage('草稿已保存');
      saveRequest.current = null;
      await loadLibraries();
      return { id, revision };
    } catch {
      setMessage('网络结果未知；保持内容不变重试会复用请求号');
      return null;
    } finally {
      setBusy(false);
    }
  }

  useEffect(() => {
    const meaningful = Boolean(
      snapshot.customerName.trim()
      || snapshot.shipToCompany.trim()
      || snapshot.items.some(item =>
        item.name.trim()
        || item.specification.trim()
        || item.quantity !== '1'),
    );
    if ((noteId && noteVersion > 0 && !revising)
      || cloudReadOnly
      || noteStatus === 'ISSUED' || noteStatus === 'RECEIPT_RECORDED'
      || noteStatus === 'VOID' || !meaningful || busy
      || JSON.stringify(snapshot) === lastSavedSnapshot) return;
    const timer = window.setTimeout(() => {
      void saveDraft();
    }, 1200);
    return () => window.clearTimeout(timer);
    // saveDraft follows the current immutable delivery snapshot.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [snapshot, noteId, noteVersion, revising, noteStatus, lastSavedSnapshot, busy, cloudReadOnly]);

  async function issueDocument({
    openLibraryAfter = false,
  }: {
    openLibraryAfter?: boolean;
  } = {}): Promise<DeliveryIssueReceipt | null> {
    if (cloudReadOnly) {
      setMessage('只读草稿不能开具或修改');
      return null;
    }
    if (issueInFlight.current) return null;
    const validation = validateDeliveryNote(snapshot);
    if (validation.length > 0) {
      setErrors(validation);
      setMessage('正式开具前请修正必填项');
      return null;
    }

    issueInFlight.current = true;
    setBusy(true);
    try {
      let targetDraftId = draftId;
      let targetVersion = noteId ? noteVersion : draftRevision;
      if (!noteId) {
        const draftIsCurrent = Boolean(
          draftId
          && draftRevision > 0
          && lastSavedSnapshot === JSON.stringify(snapshot),
        );
        if (!draftIsCurrent) {
          const saved = await saveDraft();
          if (!saved) return null;
          targetDraftId = saved.id;
          targetVersion = saved.revision;
        }
      }

      const fingerprint = JSON.stringify({
        draftId: targetDraftId || null,
        noteId: noteId || null,
        sourceNoteId: sourceNoteId || null,
        version: targetVersion,
        sourceNoteVersion: sourceNoteId ? sourceNoteVersion : null,
        snapshot,
      });
      const requestId = issueRequest.current?.fingerprint === fingerprint
        ? issueRequest.current.requestId
        : crypto.randomUUID();
      issueRequest.current = { fingerprint, requestId };
      setBusy(true);
      setMessage(sourceNoteId
        ? '正在重新开具并保存正式版本…'
        : '正在执行正式开具事务…');
      const response = await fetch('/api/commercial-documents/delivery-notes', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          draftId: targetDraftId || null,
          noteId: noteId || null,
          sourceNoteId: sourceNoteId || null,
          expectedVersion: targetVersion,
          expectedRevision: sourceNoteId ? targetVersion : null,
          expectedNoteVersion: sourceNoteId ? sourceNoteVersion : null,
          requestId,
          snapshot,
        }),
        cache: 'no-store',
      });
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) {
        setMessage(json?.message || '正式开具失败，事务已回滚');
        setErrors(json?.errors ?? []);
        return null;
      }
      const result = json.result as Record<string, unknown>;
      const issuedNo = String(result.documentNo ?? '');
      const issuedVersion = Number(result.version ?? 1);
      const issuedSnapshot = isDeliveryNoteSnapshot(result.snapshot)
        ? result.snapshot
        : {
          ...snapshot,
          documentNo: issuedNo || snapshot.documentNo,
        };
      const workflowStatus = String(result.workflowStatus ?? 'ISSUED');
      const issuedNoteId = String(result.noteId ?? '');
      setSnapshot(issuedSnapshot);
      setNoteId(issuedNoteId);
      setNoteVersion(issuedVersion);
      setNoteStatus(workflowStatus);
      setRevising(false);
      setLastSavedSnapshot(JSON.stringify(issuedSnapshot));
      setDraftId('');
      setCloudReadOnly(false);
      setDraftRevision(0);
      setSourceNoteId('');
      setSourceNoteVersion(0);
      setDraftRevisions([]);
      setMessage('已正式开具 ' + issuedNo + ' · V' + issuedVersion);
      issueRequest.current = null;
      void loadLibraries();
      if (openLibraryAfter) {
        setLibraryOpen(true);
        setLibraryTab('notes');
      }
      return {
        noteId: issuedNoteId,
        documentNo: issuedNo,
        version: issuedVersion,
        workflowStatus,
        snapshot: issuedSnapshot,
      };
    } catch {
      setMessage('网络结果未知；保持内容不变重试会复用请求号');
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
      const alreadyIssued = !shouldIssueBeforeDeliveryPrint({
        noteId,
        noteVersion,
        revising,
        unsaved,
        noteStatus,
      });
      if (!alreadyIssued) {
        const issued = await issueDocument();
        if (!issued) return;
        setMessage(
          '已正式开具 ' + issued.documentNo + ' · V' + issued.version
          + '，正在打开打印；若窗口未弹出，再次点击不会重复开具',
        );
      } else {
        setBusy(true);
        setMessage('正在准备打印当前正式版本…');
      }
      await waitForPrintReady();
      window.print();
      if (!alreadyIssued) {
        setMessage('打印窗口已打开；如未显示，可再次点击，系统只会重印当前版本');
      }
    } catch {
      setMessage('单据已保存，但打印窗口操作失败；可再次点击打印，不会重复开具');
    } finally {
      setBusy(false);
      printInFlight.current = false;
    }
  }

  async function openDraft(id: string, detailOnly = false) {
    setBusy(true);
    setMessage('正在读取草稿…');
    try {
      const response = await fetch(
        '/api/commercial-documents/delivery-notes/drafts/' + encodeURIComponent(id),
        { cache: 'no-store' },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok || !isDeliveryNoteSnapshot(json.draft)) {
        setMessage(json?.message || '草稿读取失败');
        return;
      }
      const draft = {
        ...json.draft,
        templateVersion: 'delivery_note_v2' as const,
        documentNo: json.draft.documentNo.trim()
          ? json.draft.documentNo
          : createDeliveryDocumentNo(),
      };
      setSnapshot(draft);
      setDraftId(json.id);
      setDraftRevision(json.revision);
      setCloudReadOnly(json.canEdit !== true || detailOnly);
      setSourceNoteId(json.sourceNoteId || '');
      setSourceNoteVersion(Number(json.sourceNoteVersion ?? 0));
      setDraftRevisions(json.revisions ?? []);
      setLastSavedSnapshot(JSON.stringify(draft));
      setNoteId('');
      setNoteVersion(0);
      setNoteStatus('');
      setRevising(false);
      setLibraryOpen(false);
      setMessage(detailOnly ? '草稿详情已载入 · 只读查看，不会自动保存' : '草稿已载入');
    } finally {
      setBusy(false);
    }
  }

  async function openNote(id: string, version?: number) {
    setBusy(true);
    setMessage('正在读取正式送货单…');
    try {
      const response = await fetch(
        '/api/commercial-documents/delivery-notes/' + encodeURIComponent(id)
        + (version ? '?version=' + version : ''),
        { cache: 'no-store' },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok || !isDeliveryNoteSnapshot(json.selected?.snapshot)) {
        setMessage(json?.message || '送货单读取失败');
        return;
      }
      setSnapshot(json.selected.snapshot);
      setNoteId(json.note.id);
      setNoteVersion(json.selected.version);
      setNoteStatus(json.note.status);
      setRevising(false);
      setVersions(json.versions ?? []);
      setDraftId('');
      setCloudReadOnly(false);
      setDraftRevision(0);
      setSourceNoteId('');
      setSourceNoteVersion(0);
      setDraftRevisions([]);
      setLastSavedSnapshot(JSON.stringify(json.selected.snapshot));
      setLibraryOpen(false);
      setMessage('已载入 ' + json.note.document_no + ' · V' + json.selected.version);
    } finally {
      setBusy(false);
    }
  }

  async function returnNoteToDraft(id: string, version: number) {
    const confirmed = window.confirm(
      '确定将这张已开具送货单退回草稿箱吗？退回后可以继续修改，原开具记录和历史版本将保留。',
    );
    if (!confirmed) return;
    setBusy(true);
    setMessage('正在将送货单退回草稿箱…');
    try {
      const response = await fetch(
        '/api/commercial-documents/delivery-notes/' + encodeURIComponent(id),
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            action: 'RETURN_TO_DRAFT',
            expectedVersion: version,
            requestId: crypto.randomUUID(),
          }),
        },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) {
        setMessage(json?.message || '退回草稿箱失败');
        return;
      }
      const result = json.result as Record<string, unknown>;
      setLibraryTab('drafts');
      await loadLibraries();
      const returnedDraftId = String(result.draftId ?? '');
      if (returnedDraftId) {
        await openDraft(returnedDraftId);
        setMessage(
          '已退回草稿箱，原单号 ' + String(result.documentNo ?? '')
          + ' 保持不变；重新开具后生成 V' + (Number(result.sourceVersion) + 1),
        );
      } else {
        setMessage('已退回草稿箱');
      }
    } catch {
      setMessage('网络结果未知，请刷新草稿箱核对后再操作');
    } finally {
      setBusy(false);
    }
  }

  async function deleteIssuedNote(id: string, version: number) {
    const confirmed = window.confirm(
      '确定删除这张已开具送货单吗？删除后不会再出现在正常列表中，原历史版本和审计记录仍会保留。',
    );
    if (!confirmed) return;
    setBusy(true);
    setMessage('正在删除送货单…');
    try {
      const response = await fetch(
        '/api/commercial-documents/delivery-notes/' + encodeURIComponent(id),
        {
          method: 'DELETE',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            expectedVersion: version,
            requestId: crypto.randomUUID(),
          }),
        },
      );
      const json = await response.json().catch(() => null);
      if (!response.ok || !json?.ok) {
        setMessage(json?.message || '删除失败');
        return;
      }
      if (noteId === id) newDocument();
      await loadLibraries();
      setLibraryTab('notes');
      setMessage('送货单已删除，历史版本和审计记录继续保留');
    } catch {
      setMessage('网络结果未知，请刷新列表核对后再操作');
    } finally {
      setBusy(false);
    }
  }

  async function deleteDraft(id: string, revision: number) {
    if (!window.confirm('将草稿移入回收状态？历史修订会保留。')) return;
    const response = await fetch(
      '/api/commercial-documents/delivery-notes/drafts/' + encodeURIComponent(id),
      {
        method: 'DELETE',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ revision }),
      },
    );
    const json = await response.json().catch(() => null);
    if (!response.ok || !json?.ok) {
      setMessage(json?.message || '草稿删除失败');
      return;
    }
    if (draftId === id) newDocument();
    await loadLibraries();
  }

  async function voidNote() {
    if (!noteId || !['admin', 'manager', 'sales'].includes(userRole)) return;
    const reason = window.prompt('请输入作废原因（5 至 500 字）');
    if (!reason || reason.trim().length < 5) return;
    const response = await fetch(
      '/api/commercial-documents/delivery-notes/' + encodeURIComponent(noteId),
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          action: 'VOID',
          expectedVersion: noteVersion,
          requestId: crypto.randomUUID(),
          reason,
        }),
      },
    );
    const json = await response.json().catch(() => null);
    if (!response.ok || !json?.ok) {
      setMessage(json?.message || '作废失败');
      return;
    }
    setNoteStatus('VOID');
    setRevising(false);
    setMessage('送货单已作废，历史版本保留');
    await loadLibraries();
  }

  async function recordReceipt() {
    if (!noteId || receipt.receivedByName.trim().length === 0
      || receipt.evidenceSource.trim().length < 3) return;
    const receivedAt = new Date(receipt.receivedAt);
    if (Number.isNaN(receivedAt.getTime())) {
      setMessage('请填写正确的实际签收时间');
      return;
    }
    const response = await fetch(
      '/api/commercial-documents/delivery-notes/' + encodeURIComponent(noteId),
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          action: 'RECEIPT',
          expectedVersion: noteVersion,
          requestId: crypto.randomUUID(),
          receivedByName: receipt.receivedByName,
          receivedAt: receivedAt.toISOString(),
          receivedQuantity: receipt.receivedQuantity,
          differenceNote: receipt.differenceNote,
          evidenceSource: receipt.evidenceSource,
        }),
      },
    );
    const json = await response.json().catch(() => null);
    if (!response.ok || !json?.ok) {
      setMessage(json?.message || '签收登记失败');
      return;
    }
    setNoteStatus('RECEIPT_RECORDED');
    setReceiptOpen(false);
    setMessage('内部签收记录已登记');
    await loadLibraries();
  }

  function startPhotoUpload(itemId: string) {
    photoItemId.current = itemId;
    photoInput.current?.click();
  }

  async function uploadPhoto(file: File) {
    const itemId = photoItemId.current;
    if (!itemId) return;
    setPhotoBusy(itemId);
    setMessage('正在压缩并上传产品照片…');
    try {
      const client = createClient();
      if (!client) throw new Error('Storage 暂不可用');
      const compressed = await compressDeliveryPhoto(file);
      // Every upload gets a new immutable object key so replacing a photo in a
      // later revision never rewrites an earlier formal version.
      const path = deliveryPhotoPath(orgId, profileId, itemId);
      const upload = await client.storage.from(IMAGE_BUCKET).upload(path, compressed, {
        contentType: compressed.type,
        upsert: false,
      });
      if (upload.error) throw new Error(upload.error.message);
      updateItem(itemId, { photoPath: path });
      setMessage('产品照片已上传');
    } catch (error) {
      setMessage(error instanceof Error ? error.message : '照片上传失败');
    } finally {
      setPhotoBusy('');
      photoItemId.current = '';
      if (photoInput.current) photoInput.current.value = '';
    }
  }

  const amountTotal = deliveryTotalThousandths(snapshot);
  const readOnly = Boolean(cloudReadOnly || (noteId && noteVersion > 0 && !revising));
  const libraryTerm = libraryQuery.trim().toLocaleLowerCase('zh-CN');
  const visibleDrafts = drafts.filter(row =>
    !libraryTerm
    || [row.customer_name, row.project_name]
      .some(value => value.toLocaleLowerCase('zh-CN').includes(libraryTerm)));
  const visibleNotes = notes.filter(row =>
    !libraryTerm
    || [row.document_no, row.customer_name, row.project_name, row.status]
      .some(value => value.toLocaleLowerCase('zh-CN').includes(libraryTerm)));

  return (
    <section className="commercial-root space-y-4">
      <input
        ref={photoInput}
        type="file"
        accept="image/png,image/jpeg,image/webp"
        className="hidden"
        onChange={event => {
          const file = event.target.files?.[0];
          if (file) void uploadPhoto(file);
        }}
      />
      <header className="commercial-top-bar flex flex-wrap items-center justify-between gap-3 rounded-lg border border-slate-200 bg-white p-4">
        <div>
          <p className="text-xs text-slate-500">HongdaOS / 商务单据</p>
          <h1 className="text-xl font-semibold text-slate-950">送货单</h1>
          <p className="mt-1 text-xs text-slate-600">
            {sourceNoteId
              ? '退回草稿 · 原单 ' + snapshot.documentNo + ' · 基于 V' + sourceNoteVersion
                + ' · 修订 V' + draftRevision
              : draftId ? '云端草稿 · 修订 V' + draftRevision : noteId
              ? (snapshot.documentNo || '已开具送货单') + ' · V' + noteVersion
              : '未正式开具'}
            {unsaved ? ' · 有未保存修改' : ''}
          </p>
        </div>
        <div className="flex flex-wrap gap-2">
          <Link className="btn-secondary btn-sm" href="/commercial-documents/library?type=delivery">
            草稿箱 / 已开具
          </Link>
          <button type="button" className="btn-secondary btn-sm" disabled={busy}
            onClick={() => { void printDocument(); }}>
            {busy ? '归档中…' : '打印 / 保存为 PDF'}
          </button>
          <details className="relative">
            <summary className="btn-secondary btn-sm cursor-pointer">更多</summary>
            <div className="absolute right-0 z-30 mt-1 flex min-w-40 flex-col gap-1 rounded border bg-white p-2 shadow">
              <button type="button" className="btn-secondary btn-sm" onClick={newDocument}>新建</button>
              <button type="button" className="btn-secondary btn-sm"
                onClick={() => setSnapshot(previous => ({
                  ...previous,
                  language: previous.language === 'zh' ? 'en' : 'zh',
                }))}>
                {snapshot.language === 'zh' ? '切换 English' : '切换中文'}
              </button>
              {noteId && noteStatus === 'ISSUED' && (
                <button type="button" className="btn-secondary btn-sm"
                  disabled={busy}
                  onClick={() => { void voidNote(); }}>
                  作废
                </button>
              )}
            </div>
          </details>
        </div>
      </header>

      <div className="commercial-pane-switch flex items-center gap-2 rounded-lg border border-slate-200 bg-white p-2 lg:hidden">
        {(['edit', 'preview'] as const).map(pane => (
          <button key={pane} type="button"
            className={'flex-1 rounded-md px-3 py-2 text-xs font-semibold '
              + (activePane === pane ? 'bg-slate-900 text-white' : 'text-slate-700')}
            onClick={() => setActivePane(pane)}>
            {pane === 'edit' ? '填写送货单' : 'A4 预览'}
          </button>
        ))}
      </div>

      {message && (
        <p role="status"
          className="commercial-status rounded-md border border-blue-200 bg-blue-50 p-3 text-xs text-blue-900">
          {message}
        </p>
      )}
      {errors.length > 0 && (
        <div role="alert" className="commercial-errors rounded-md border border-red-200 bg-red-50 p-3 text-xs text-red-900">
          <ul className="list-disc pl-4">{errors.map(error => <li key={error}>{error}</li>)}</ul>
        </div>
      )}

      <div className="commercial-workspace grid gap-4 xl:grid-cols-[minmax(0,0.95fr)_minmax(520px,1.05fr)]">
        <div className={'commercial-editor space-y-4 ' + (activePane === 'edit' ? '' : 'hidden lg:block')}>
          <Card title="01 基本信息">
            <div className="grid gap-3 sm:grid-cols-2">
              <Field label="送货单编号" value={snapshot.documentNo} required
                maxLength={DELIVERY_DOCUMENT_NO_MAX_LENGTH}
                disabled={Boolean(noteId || sourceNoteId)}
                onChange={value => patch('documentNo', value)} />
              <Field label="送货日期" type="date" value={snapshot.date} required
                disabled={readOnly} onChange={value => patch('date', value)} />
              <Field label="业务负责人" value={snapshot.salespersonName} disabled onChange={() => {}} />
              <Field label="客户订单编号" value={snapshot.customerOrderNo}
                disabled={readOnly} onChange={value => patch('customerOrderNo', value)} />
            </div>
          </Card>

          <Card title="02 客户及收货信息">
            <div className="relative"
              onKeyDown={event => {
                if (event.key === 'Escape') {
                  setCustomerOpen(false);
                  setCustomers([]);
                  setCustomerError('');
                }
              }}>
              <Field label="客户名称" value={snapshot.customerName} required
                disabled={readOnly}
                placeholder="输入关键字搜索 CPC 客户，也可手动填写"
                onChange={changeCustomerName} />
              {snapshot.customerReferenceId && (
                <span className="mt-2 inline-flex rounded-full bg-emerald-50 px-2 py-1 text-[11px] font-medium text-emerald-800">
                  已关联 CPC 客户池
                </span>
              )}
              {customerOpen && !readOnly && snapshot.customerName.trim() && (
                <div className="absolute z-30 mt-1 max-h-64 w-full overflow-auto rounded-md border border-slate-200 bg-white p-1 shadow-lg">
                  {customerLoading && <p className="p-3 text-xs text-slate-500">搜索客户池中…</p>}
                  {!customerLoading && customerError && (
                    <p className="p-3 text-xs text-amber-800">{customerError}</p>
                  )}
                  {!customerLoading && !customerError && customers.length === 0 && (
                    <p className="p-3 text-xs text-slate-600">
                      没有匹配客户。可手动填写，或先到 CPC 建立客户。
                    </p>
                  )}
                  {customers.map(customer => (
                    <button key={customer.id} type="button"
                      className="block w-full rounded px-3 py-2 text-left text-sm hover:bg-slate-100"
                      onMouseDown={event => event.preventDefault()}
                      onClick={() => selectCustomer(customer)}>
                      {customer.name}
                    </button>
                  ))}
                </div>
              )}
            </div>
            <div className="grid gap-3 sm:grid-cols-2">
              <Field label="收货单位" value={snapshot.shipToCompany}
                disabled={readOnly} onChange={value => patch('shipToCompany', value)} />
              <Field label="联系电话" value={snapshot.phone}
                disabled={readOnly} onChange={value => patch('phone', value)} />
              <label className="block">
                <span className="mb-1 block text-xs font-medium text-slate-600">关联 CPC 项目</span>
                <select className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm"
                  value={snapshot.cpcProjectId} disabled={readOnly || !snapshot.customerReferenceId}
                  onChange={event => {
                    const project = projects.find(row => row.id === event.target.value);
                    setSnapshot(previous => ({
                      ...previous,
                      cpcProjectId: project?.id ?? '',
                      projectName: project?.title ?? '',
                    }));
                  }}>
                  <option value="">不关联项目</option>
                  {projects.map(project => (
                    <option key={project.id} value={project.id}>{project.title}</option>
                  ))}
                </select>
              </label>
            </div>
          </Card>

          <Card title="03 送货产品明细">
            <div className="flex flex-wrap items-center justify-between gap-3 rounded-md bg-slate-50 p-3">
              <label className="flex items-center gap-2 text-xs font-medium text-slate-700">
                <input type="checkbox" checked={snapshot.showAmounts} disabled={readOnly}
                  onChange={event => patch('showAmounts', event.target.checked)} />
                显示单价及金额
              </label>
              {snapshot.showAmounts && (
                <select value={snapshot.currency} disabled={readOnly}
                  onChange={event => patch('currency', event.target.value as DeliveryNoteSnapshot['currency'])}
                  className="rounded-md border border-slate-300 bg-white px-2 py-1 text-xs">
                  <option value="CNY">CNY</option>
                  <option value="USD">USD</option>
                  <option value="EUR">EUR</option>
                </select>
              )}
              <span className="text-xs text-slate-600">
                {snapshot.showAmounts && amountTotal !== null
                  ? '合计 ' + formatDeliveryMoney(amountTotal, snapshot.currency)
                  : '无金额送货单'}
              </span>
            </div>
            <div className="space-y-3">
              {snapshot.items.map((item, index) => (
                <div key={item.id} className="rounded-md border border-slate-200 p-3">
                  <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
                    <strong className="text-xs text-slate-800">明细 {index + 1}</strong>
                    <div className="flex gap-1">
                      <button type="button" className="btn-secondary btn-sm" disabled={readOnly || index === 0}
                        onClick={() => moveItem(item.id, -1)}>↑</button>
                      <button type="button" className="btn-secondary btn-sm"
                        disabled={readOnly || index === snapshot.items.length - 1}
                        onClick={() => moveItem(item.id, 1)}>↓</button>
                      <button type="button" className="btn-secondary btn-sm" disabled={readOnly}
                        onClick={() => removeItem(item.id)}>删除</button>
                    </div>
                  </div>
                  <div className="grid gap-2 sm:grid-cols-2">
                    <Field label="产品名称" value={item.name} required disabled={readOnly}
                      onChange={value => updateItem(item.id, { name: value })} />
                    <Field label="规格 / 型号" value={item.specification} disabled={readOnly}
                      onChange={value => updateItem(item.id, { specification: value })} />
                    <Field label="材质 / 工艺" value={item.material} disabled={readOnly}
                      onChange={value => updateItem(item.id, { material: value })} />
                    <Field label="客户料号" value={item.customerPartNo} disabled={readOnly}
                      onChange={value => updateItem(item.id, { customerPartNo: value })} />
                    <Field label="生产批次" value={item.batch} disabled={readOnly}
                      onChange={value => updateItem(item.id, { batch: value })} />
                    <Field label="送货数量" value={item.quantity} required disabled={readOnly}
                      onChange={value => updateItem(item.id, { quantity: value })} />
                    <label className="block">
                      <span className="mb-1 block text-xs font-medium text-slate-600">数量单位</span>
                      <input list="delivery-units" value={item.unit} disabled={readOnly}
                        onChange={event => updateItem(item.id, { unit: event.target.value })}
                        className="w-full rounded-md border border-slate-300 bg-white p-2 text-sm" />
                    </label>
                    {snapshot.showAmounts && (
                      <Field label="单价" value={item.unitPrice} disabled={readOnly}
                        onChange={value => updateItem(item.id, { unitPrice: value })} />
                    )}
                    <div className="sm:col-span-2">
                      <Field label="备注" value={item.note} multiline disabled={readOnly}
                        onChange={value => updateItem(item.id, { note: value })} />
                    </div>
                  </div>
                  <div className="mt-2 flex flex-wrap items-center gap-2 text-xs">
                    <button type="button" className="btn-secondary btn-sm"
                      disabled={readOnly || photoBusy === item.id}
                      onClick={() => startPhotoUpload(item.id)}>
                      {photoBusy === item.id ? '上传中…' : item.photoPath ? '更换照片' : '上传产品照片'}
                    </button>
                    {item.photoPath && !readOnly && (
                      <button type="button" className="btn-secondary btn-sm"
                        onClick={() => updateItem(item.id, { photoPath: undefined })}>
                        移除照片
                      </button>
                    )}
                    {item.photoPath && photoUrls[item.photoPath] && (
                      <img src={photoUrls[item.photoPath]} alt="产品缩略图"
                        className="h-12 w-12 rounded border border-slate-200 object-cover" />
                    )}
                  </div>
                </div>
              ))}
            </div>
            <datalist id="delivery-units">
              {DELIVERY_UNITS.map(unit => <option key={unit} value={unit} />)}
            </datalist>
            {!readOnly && (
              <button type="button" className="btn-secondary btn-sm" onClick={addItem}>
                增加产品明细
              </button>
            )}
          </Card>

          <Card title="04 送货信息">
            <div className="grid gap-3 sm:grid-cols-2">
              <div className="sm:col-span-2">
                <Field label="送货信息" value={snapshot.deliveryAddress} multiline required
                  disabled={readOnly} onChange={value => patch('deliveryAddress', value)} />
              </div>
              <Field label="包装方式" value={snapshot.logistics.packaging}
                disabled={readOnly}
                onChange={value => setSnapshot(previous => ({
                  ...previous,
                  logistics: { ...previous.logistics, packaging: value },
                }))} />
              <Field label="箱/件数" value={snapshot.logistics.packageCount}
                disabled={readOnly}
                onChange={value => setSnapshot(previous => ({
                  ...previous,
                  logistics: { ...previous.logistics, packageCount: value },
                }))} />
            </div>
          </Card>

          {readOnly && noteStatus === 'ISSUED' && (
            <Card title="内部签收登记">
              <p className="text-xs text-slate-600">
                正式开具不等于已签收。本记录仅登记员工收到的人工签收凭据，
                不代表系统验证了客户电子签名。只有取得真实凭据后才能登记。
              </p>
              <button type="button" className="btn-secondary btn-sm"
                onClick={() => setReceiptOpen(open => !open)}>
                {receiptOpen ? '收起签收登记' : '登记内部签收'}
              </button>
              {receiptOpen && (
                <div className="grid gap-3 sm:grid-cols-2">
                  <Field label="签收人名称" required value={receipt.receivedByName}
                    onChange={value => setReceipt(row => ({ ...row, receivedByName: value }))} />
                  <Field label="实际签收时间" type="datetime-local" required value={receipt.receivedAt}
                    onChange={value => setReceipt(row => ({ ...row, receivedAt: value }))} />
                  <Field label="实收信息" value={receipt.receivedQuantity}
                    onChange={value => setReceipt(row => ({ ...row, receivedQuantity: value }))} />
                  <Field label="数量差异 / 异常" value={receipt.differenceNote}
                    onChange={value => setReceipt(row => ({ ...row, differenceNote: value }))} />
                  <Field label="签收凭据来源" required value={receipt.evidenceSource}
                    onChange={value => setReceipt(row => ({ ...row, evidenceSource: value }))} />
                  <button type="button" className="btn-primary self-end"
                    onClick={() => { void recordReceipt(); }}>
                    确认登记签收
                  </button>
                </div>
              )}
            </Card>
          )}

          {draftId && draftRevisions.length > 0 && (
            <Card title="草稿修订历史">
              <div className="space-y-2">
                {draftRevisions.map(row => (
                  <div key={row.revision}
                    className="flex flex-wrap items-center justify-between gap-2 rounded border border-slate-200 px-3 py-2 text-xs text-slate-600">
                    <strong className="text-slate-800">修订 V{row.revision}</strong>
                    <span>{new Date(row.created_at).toLocaleString('zh-CN', {
                      timeZone: 'Asia/Shanghai',
                    })}</span>
                  </div>
                ))}
              </div>
            </Card>
          )}

          {noteId && versions.length > 0 && (
            <Card title="历史版本">
              <div className="flex flex-wrap gap-2">
                {versions.map(version => (
                  <button key={version.id} type="button"
                    className="btn-secondary btn-sm"
                    onClick={() => { void openNote(noteId, version.version); }}>
                    V{version.version}
                  </button>
                ))}
              </div>
            </Card>
          )}
        </div>

        <aside className={'commercial-preview-shell min-w-0 ' + (activePane === 'preview' ? '' : 'hidden lg:block')}>
          <div className="commercial-preview-inner sticky top-3 max-h-[calc(100vh-1.5rem)] overflow-hidden rounded-lg border border-slate-200 bg-slate-100">
            <div className="commercial-preview-help flex flex-wrap items-center justify-between gap-2 border-b border-slate-200 bg-white p-3 text-xs text-slate-600">
              <span>A4 实时预览 · {snapshot.language === 'zh' ? '中文' : 'English'}</span>
              <span>{snapshot.showAmounts ? '金额版' : '无金额版'}</span>
            </div>
            <div className="commercial-preview-scroll max-h-[calc(100vh-5rem)] overflow-auto p-3">
              <DeliveryNotePreview
                snapshot={snapshot}
                imageUrls={photoUrls}
                version={noteVersion || sourceNoteVersion || undefined}
              />
            </div>
          </div>
        </aside>
      </div>

      {libraryOpen && (
        <div className="fixed inset-0 z-50 flex items-center justify-center bg-slate-950/40 p-3">
          <section className="max-h-[90vh] w-full max-w-5xl overflow-auto rounded-lg bg-white shadow-2xl">
            <header className="sticky top-0 z-10 flex flex-wrap items-center justify-between gap-3 border-b bg-white p-4">
              <div className="flex gap-2">
                <button type="button"
                  className={libraryTab === 'drafts' ? 'btn-primary btn-sm' : 'btn-secondary btn-sm'}
                  onClick={() => setLibraryTab('drafts')}>
                  草稿箱
                </button>
                <button type="button"
                  className={libraryTab === 'notes' ? 'btn-primary btn-sm' : 'btn-secondary btn-sm'}
                  onClick={() => setLibraryTab('notes')}>
                  已开具送货单
                </button>
              </div>
              <div className="flex flex-1 justify-end gap-2">
                <input
                  value={libraryQuery}
                  onChange={event => setLibraryQuery(event.target.value)}
                  placeholder="搜索客户、项目或单号"
                  className="min-w-0 flex-1 rounded-md border border-slate-300 px-3 py-2 text-sm sm:max-w-xs"
                />
                <button type="button" className="btn-secondary btn-sm"
                  onClick={() => setLibraryOpen(false)}>关闭</button>
              </div>
            </header>
            <div className="p-4">
              {libraryTab === 'drafts' && (
                <div className="space-y-2">
                  {visibleDrafts.length === 0 && <p className="p-6 text-center text-sm text-slate-500">暂无匹配草稿</p>}
                  {visibleDrafts.map(row => (
                    <div key={row.id} className="flex flex-wrap items-center justify-between gap-3 rounded-md border p-3 text-sm">
                      <div>
                        <strong>{row.customer_name || '客户未填写'}</strong>
                        <p className="text-xs text-slate-500">
                          {row.project_name || '无项目'}
                          {row.source_note_id
                            ? ' · 已退回正式单 · 基于 V' + row.source_note_version
                            : ''}
                          {' '}· 修订 V{row.revision} ·
                          {' '}{new Date(row.updated_at).toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })}
                        </p>
                      </div>
                      <div className="flex gap-2">
                        <button type="button" className="btn-secondary btn-sm"
                          onClick={() => { void openDraft(row.id); }}>打开</button>
                        {row.owner_profile_id === profileId && !row.source_note_id && (
                          <button type="button" className="btn-secondary btn-sm"
                            onClick={() => { void deleteDraft(row.id, row.revision); }}>移入回收</button>
                        )}
                      </div>
                    </div>
                  ))}
                </div>
              )}
              {libraryTab === 'notes' && (
                <div className="space-y-2">
                  {visibleNotes.length === 0 && <p className="p-6 text-center text-sm text-slate-500">暂无匹配送货单</p>}
                  {visibleNotes.map(row => (
                    <div key={row.id} className="flex flex-wrap items-center justify-between gap-3 rounded-md border p-3 text-sm">
                      <div>
                        <strong>{row.document_no}</strong>
                        <p className="text-xs text-slate-500">
                          {row.customer_name} · {row.project_name || '无项目'} ·
                          {' '}V{row.latest_version} · {row.status}
                        </p>
                      </div>
                      <div className="flex flex-wrap gap-2">
                        <button type="button" className="btn-secondary btn-sm"
                          disabled={busy}
                          onClick={() => { void openNote(row.id); }}>查看 / 打印</button>
                        {row.status === 'ISSUED'
                          && (row.owner_profile_id === profileId
                            || ['admin', 'manager'].includes(userRole)) && (
                          <>
                            <button type="button" className="btn-secondary btn-sm"
                              disabled={busy}
                              onClick={() => {
                                void returnNoteToDraft(row.id, row.latest_version);
                              }}>
                              退回草稿箱
                            </button>
                            <button type="button" className="btn-danger btn-sm"
                              disabled={busy}
                              onClick={() => {
                                void deleteIssuedNote(row.id, row.latest_version);
                              }}>
                              删除
                            </button>
                          </>
                        )}
                      </div>
                    </div>
                  ))}
                </div>
              )}
            </div>
          </section>
        </div>
      )}
    </section>
  );
}
