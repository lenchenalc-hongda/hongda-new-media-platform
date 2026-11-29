import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  didWosVerifiedImageHashesChange,
  normalizeWosBusinessText,
  normalizeWosNullableBusinessText,
} from '../../src/lib/workshop-orders/office-business-version';
import { WOS_V1_IMAGE_CATEGORIES } from '../../src/lib/workshop-orders/production-app-contract';

assert.equal(normalizeWosBusinessText('  V1  '), 'V1');
assert.equal(normalizeWosNullableBusinessText('   '), null);
assert.equal(normalizeWosNullableBusinessText('  value  '), 'value');

const sameHashes = new Map<string, string>(
  WOS_V1_IMAGE_CATEGORIES.map(category => [category, 'a'.repeat(64)]),
);
assert.equal(didWosVerifiedImageHashesChange({
  currentHashes: sameHashes,
  replacementHashes: new Map(
    WOS_V1_IMAGE_CATEGORIES.map(category => [category, 'a'.repeat(64)]),
  ),
}), false);

const oneChanged = new Map(
  WOS_V1_IMAGE_CATEGORIES.map(category => [
    category,
    category === 'FILM_PATTERN' ? 'b'.repeat(64) : 'a'.repeat(64),
  ]),
);
assert.equal(didWosVerifiedImageHashesChange({
  currentHashes: sameHashes,
  replacementHashes: oneChanged,
}), true);
assert.throws(() => didWosVerifiedImageHashesChange({
  currentHashes: sameHashes,
  replacementHashes: new Map(),
}), /FOUR_VERIFIED_IMAGE_HASHES_REQUIRED/);

const migration = readFileSync(
  new URL(
    '../../supabase/migrations/20261129193000_wos_v1_auto_order_business_version.sql',
    import.meta.url,
  ),
  'utf8',
);
assert(migration.includes('wos_v1_generate_production_order_number'));
assert(migration.includes("'WOS-'"));
assert(migration.includes("AT TIME ZONE 'Asia/Shanghai'"));
assert(migration.includes('ORDER_NUMBER_IMMUTABLE'));
assert(migration.includes("'status', 'NO_CHANGE'"));
assert(migration.includes("v_next_label := 'V' || v_revision_number::text"));
assert(migration.includes("'versionLabel', v_order.version_label"));
assert(migration.includes("'versionLabel', v_after.version_label"));
assert(migration.includes("'objectVersion', proof.storage_object_version"));
assert(!migration.includes("'numericOrderVersion', o.version"));
assert(!migration.includes("'objectUpdatedAt'"));

const workflow = readFileSync(
  new URL(
    '../../src/components/workshop-orders/ProductionOfficeWorkflow.tsx',
    import.meta.url,
  ),
  'utf8',
);
assert(!workflow.includes("orderNumber=' + encodeURIComponent(draft.orderNumber)"));
assert(workflow.includes("query: '?view=office'"));
assert(workflow.includes("result.result?.orderNumber"));
assert(workflow.includes('正式订单编号：'));
assert(workflow.includes("'wos-v1-production-order-session-v1'"));
assert(workflow.includes('persistRequestSession()'));
assert(workflow.includes('clearProductionOrderWorkflowSession()'));

console.log('WOS_V1_AUTO_ORDER_AND_BUSINESS_VERSION_CONTRACT=PASS');
console.log('WOS_V1_IMAGE_HASH_COMPARISON=PASS');
