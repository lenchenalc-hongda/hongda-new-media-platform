import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { initialDraft, isDraftShape, type CommercialDocumentDraft } from '../../src/lib/commercial-documents/template';
import { safeDraft, draftMetadata } from '../../src/lib/commercial-documents/cloud-draft-validation';

const blank = initialDraft('Sales');
assert.equal(blank.buyerName, '');
assert.deepEqual(blank.sections, [], 'New quotations start without a preselected pricing category');
assert(isDraftShape(blank), 'Blank, incomplete quote is still a valid draft shape');
const saved = safeDraft(blank, 'Sales');
assert(saved, 'Cloud saves must accept incomplete quotation drafts');
assert.equal(saved.buyerName, '');
assert.deepEqual(saved.sections, [], 'An incomplete zero-section cloud draft must remain savable');
assert.deepEqual(draftMetadata(saved), {
  document_no: blank.documentNo, buyer_name: '',
  project_name: '', language: 'zh',
});
const english: CommercialDocumentDraft = { ...blank, language: 'en' };
assert.equal(safeDraft(english, 'Sales')?.language, 'en');
assert(safeDraft({ ...blank, kind: 'machine_contract' }, 'Sales'),
  'Machine contracts must support cloud drafts in the unified lifecycle');
assert.equal(safeDraft({ ...blank, accountDetails: 'FORGED_ACCOUNT' }, 'Sales')?.accountDetails, '',
  'Client JSON must not inject manually entered account details');
assert.equal(safeDraft({ ...blank, sellerName: 'Forged seller' }, 'Sales')?.sellerName, '广东宏达印业股份有限公司');
assert.equal(safeDraft({ ...blank, buyerName: 'A'.repeat(220_000) }, 'Sales'), null);
const api = readFileSync(new URL('../../src/app/api/commercial-documents/drafts/route.ts', import.meta.url), 'utf8');
const detail = readFileSync(new URL('../../src/app/api/commercial-documents/drafts/[id]/route.ts', import.meta.url), 'utf8');
const db = readFileSync(new URL('../../supabase/migrations/20261027073000_commercial_quotation_drafts.sql', import.meta.url), 'utf8');
const ui = readFileSync(new URL('../../src/components/commercial-documents/DocumentWorkbench.tsx', import.meta.url), 'utf8');
assert(api.includes('draftContext()') && detail.includes('draftContext()'));
assert(api.includes("owner_profile_id") && detail.includes("owner_profile_id"));
assert(detail.includes(".eq('revision', payload.revision as number)"), 'No last-write-wins draft updates');
assert(detail.includes('REVISION_CONFLICT') && detail.includes('409'));
assert(detail.includes("status: 'deleted'"), 'Draft deletion is only a soft delete');
assert(db.includes('enable row level security') && db.includes('quotation_drafts_select'));
assert(db.includes('quotation_drafts_update') && db.includes('p.id=commercial_quotation_drafts.owner_profile_id'));
assert(ui.includes('立即保存草稿'), 'Draft save must remain available from the secondary menu');
assert(ui.includes('输入将在停止后自动保存'), 'Workbench must expose automatic draft save status');
assert(ui.includes('setCloudId') && ui.includes('setCloudRevision'));
assert(!api.includes('localStorage') && !detail.includes('localStorage'));
const historyMigration = readFileSync(new URL('../../supabase/migrations/20261027080000_commercial_quotation_draft_revisions.sql', import.meta.url), 'utf8');
const historyApi = readFileSync(new URL('../../src/app/api/commercial-documents/drafts/[id]/revisions/route.ts', import.meta.url), 'utf8');
assert(historyMigration.includes('unique(draft_id, revision)'));
assert(historyMigration.includes('record_commercial_draft_revision'));
assert(historyMigration.includes('after insert or update'));
assert(historyMigration.includes('security definer') && historyMigration.includes('commercial_audit'));
assert(historyMigration.includes('revoke all on function commercial_audit'));
assert(historyApi.includes('draftContext()'));
assert(historyApi.includes(".eq('org_id', ctx.profile.org_id)"));
assert(ui.includes('历史修订') && ui.includes('基于此版本继续修改'));
assert(ui.includes('setCloudRevision(v.canEdit ? v.revision : 0)'));

const navigation = readFileSync(new URL('../../src/lib/constants/navigation.ts', import.meta.url), 'utf8');
const draftPage = readFileSync(new URL('../../src/app/commercial-documents/drafts/page.tsx', import.meta.url), 'utf8');
assert(navigation.includes("{ label: '草稿 / 已开具', path: '/commercial-documents/library'"),
  'Sidebar must expose the unified draft and issued destination');
assert(navigation.indexOf("path: '/commercial-documents/statement'") <
  navigation.indexOf("path: '/commercial-documents/library'"),
  'Unified library must appear after monthly statements');
assert(!ui.includes('            云端草稿箱</button>'),
  'The workbench top bar should not duplicate the sidebar cloud-draft entry');
const library = readFileSync(new URL('../../src/components/commercial-documents/CloudDraftLibrary.tsx', import.meta.url), 'utf8');
assert(draftPage.includes('CloudDraftLibrary') && draftPage.includes('getCurrentUserReadOnly'),
  'Dedicated draft route must use a standalone library and authenticated session');
assert(library.includes('void load()') && library.includes('云端草稿箱'),
  'Dedicated inbox must load cloud drafts on entry');
assert(library.includes("scope === 'team'") && library.includes('currentProfileId'),
  'Admin team/mine scope must not grant mutation of others drafts');
assert(ui.includes("params.get('draftId')") && ui.includes('setLastSavedSnapshot'),
  'Editor must support direct deep-link and visible unsaved changes');
console.log('commercial-cloud-drafts.test.ts: PASS');
