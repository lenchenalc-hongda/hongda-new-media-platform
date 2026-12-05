import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const page = readFileSync(
  'src/app/workshop-orders/page.tsx',
  'utf8',
);
const migration = readFileSync(
  'supabase/migrations/20261205220000_wos_v1_trigger_execute_lockdown.sql',
  'utf8',
);
const pg17Runner = readFileSync(
  'tests/sql/run-wos-v1-batch-delivery-corrective-pg17.sh',
  'utf8',
);
const releaseRunbook = readFileSync(
  'docs/workshop-order-system/production-readiness/WOS_V1_BATCH_DELIVERY_RELEASE_RUNBOOK_20261205.md',
  'utf8',
);
const firstOrderUat = readFileSync(
  'docs/workshop-order-system/production-readiness/WOS_V1_FIRST_REAL_ORDER_UAT_20261205.md',
  'utf8',
);

const triggerFunctions = [
  'wos_v1_batch_allocate_run_number',
  'wos_v1_batch_machine_window_guard',
  'wos_v1_batch_resource_update_guard',
  'wos_v1_batch_terminal_child_guard',
  'wos_v1_batch_terminal_transition_guard',
] as const;

test('production WOS home does not present QA-only status copy', () => {
  assert.doesNotMatch(page, /本地集成|QA Gate/);
  assert.match(page, /WOS V1 已上线/);
  assert.match(page, /按角色与任务状态受控/);
});

test('trigger execute lockdown removes direct client execution', () => {
  for (const functionName of triggerFunctions) {
    assert.match(migration, new RegExp(`public\\.${functionName}\\(\\)`));
    assert.match(
      migration,
      new RegExp(
        `REVOKE ALL ON FUNCTION public\\.${functionName}\\(\\) FROM anon;`,
      ),
    );
    assert.match(
      migration,
      new RegExp(
        `REVOKE ALL ON FUNCTION public\\.${functionName}\\(\\) FROM authenticated;`,
      ),
    );
  }
  assert.match(migration, /prorettype[\s\S]*pg_catalog\.trigger/);
  assert.match(migration, /pg_trigger/);
});

test('PG17 batch-delivery suite installs and asserts the lockdown migration', () => {
  assert.match(
    pg17Runner,
    /20261205220000_wos_v1_trigger_execute_lockdown\.sql/,
  );
  assert.match(
    pg17Runner,
    /wos-trigger-execute-lockdown-pg17-assertions\.sql/,
  );
});

test('release runbook carries the post-release lockdown migration', () => {
  assert.match(
    releaseRunbook,
    /TRIGGER_EXECUTE_LOCKDOWN_MIGRATION=supabase\/migrations\/20261205220000_wos_v1_trigger_execute_lockdown\.sql/,
  );
  assert.match(
    releaseRunbook,
    /TRIGGER_EXECUTE_LOCKDOWN_MIGRATION_SHA256=36b3b75cacc7c6277e867232c937678709286321c687ef0fc74e13948f826a9d/,
  );
  assert.match(
    releaseRunbook,
    /ONLY step 7: 20261205220000_wos_v1_trigger_execute_lockdown\.sql/,
  );
  assert.doesNotMatch(releaseRunbook, /between the six migrations/);
});

test('public UAT guide does not embed live customer or order identifiers', () => {
  assert.doesNotMatch(firstOrderUat, /厦门灵溪山茗韵茶叶有限公司/);
  assert.doesNotMatch(firstOrderUat, /WOS-20261129-5D4ADC73FBDF/);
  assert.doesNotMatch(
    firstOrderUat,
    /12417c57-6b32-4f66-b5f9-6beb30366b8c/,
  );
  assert.doesNotMatch(firstOrderUat, /amqpvxrurenevniilhtl/);
  assert.doesNotMatch(firstOrderUat, /dpl_HTxH3yVFPfXuFu6B9HubZnKaUCji/);
});
