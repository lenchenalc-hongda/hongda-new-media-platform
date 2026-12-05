import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

function read(relativePath: string): string {
  return fs.readFileSync(path.resolve(process.cwd(), relativePath), 'utf8');
}

function sha256(value: string): string {
  return createHash('sha256').update(value).digest('hex');
}

const originalMigrationPath =
  'supabase/migrations/20261205113000_wos_v1_formal_scheduling.sql';
const originalMigration = read(originalMigrationPath);
assert.equal(
  sha256(originalMigration),
  '233de6d49b407c426c2f24e51e937c7d51cb35df2c4895bb0de49924eaf70f6c',
);

const corrective = read(
  'supabase/migrations/20261205130000_wos_v1_formal_scheduling_corrective.sql',
);
assert.match(corrective, /cancel_reason text/);
assert.match(corrective, /cancelled_by_profile_id uuid/);
assert.match(corrective, /FROM public\.wos_workshop_workers worker/);
assert.match(corrective, /ORDER BY worker\.id\s+FOR SHARE/);
assert.match(corrective, /wos_v1_assignment_active_worker_set_guard/);
assert.match(corrective, /wos_v1_schedule_receipt_write_gate/);
assert.match(corrective, /WOS_V1_SCHEDULING_WRITES_STOPPED/);
assert.doesNotMatch(
  corrective,
  /note\s*=\s*COALESCE\(acceptance\.note\s*\|\|/,
);

const stopWrite = read(
  'docs/workshop-order-system/production-readiness/sql/'
    + 'WOS_V1_FORMAL_SCHEDULING_STOP_WRITE_WITH_DATA_NOT_AUTHORIZED.sql',
);
assert.match(stopWrite, /formal_scheduling_stop_write_target/);
assert.match(stopWrite, /SET enabled = false/);
const executableStopWrite = stopWrite.replace(/--.*$/gm, '');
assert.doesNotMatch(executableStopWrite, /DROP\s+TABLE/i);
assert.doesNotMatch(executableStopWrite, /DELETE\s+FROM/i);

const workspace = read(
  'src/components/workshop-orders/ProductionSchedulingWorkspace.tsx',
);
assert.match(workspace, /appliedFocusedOrderId/);
assert.match(
  workspace,
  /appliedFocusedOrderId\.current !== focusedOrderId/,
);
assert.match(workspace, /orderDetail\.order\.id === selectedOrderId/);
assert.match(workspace, /!detailLoading/);

console.log('WOS_V1_FORMAL_SCHEDULING_CORRECTIVE_CONTRACT=PASS');
console.log('WOS_V1_FORMAL_SCHEDULING_ORIGINAL_MIGRATION_UNCHANGED=PASS');
console.log('WOS_V1_FORMAL_SCHEDULING_DEEP_LINK_GUARD=PASS');
