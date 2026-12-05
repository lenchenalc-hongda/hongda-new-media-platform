# WOS V1 Batch Delivery Release Runbook

## Release Inputs

```ini
PR=324
BASE_MASTER=3836b6e53f86c0c005287413f44bb4a4df3822e8
EXACT_RELEASE_HEAD=PENDING_OWNER_APPROVAL
ORIGINAL_MIGRATION=supabase/migrations/20261205160000_wos_v1_batch_delivery_production.sql
ORIGINAL_MIGRATION_SHA256=4010933fddadb5572f1a3385f3b97767bd311ba8b133333b9959bc5c2df0b2f9
CORRECTIVE_MIGRATION=supabase/migrations/20261205170000_wos_v1_batch_delivery_corrective.sql
CORRECTIVE_MIGRATION_SHA256=604c188225a6078bf1f7963df3cf58bb855661a31994291e760e2d0ede3afe75
CORRECTIVE_R2_MIGRATION=supabase/migrations/20261205180000_wos_v1_batch_delivery_corrective_r2.sql
CORRECTIVE_R2_MIGRATION_SHA256=49bd6a9338cbc49e237022958e60013d6384bb3efaecfad433c8a657d30398fd
CORRECTIVE_R3_MIGRATION=supabase/migrations/20261205190000_wos_v1_batch_delivery_corrective_r3.sql
CORRECTIVE_R3_MIGRATION_SHA256=5c2ee619d8a0e6e0795fe58a39243351d35678119ccef4b025e15c2f3f242f4e
CORRECTIVE_R4_MIGRATION=supabase/migrations/20261205200000_wos_v1_batch_delivery_finish_workers.sql
CORRECTIVE_R4_MIGRATION_SHA256=83d0abd6d55727c60ff172b819568c7149c8546c543716445e8803d24a563036
CORRECTIVE_R5_MIGRATION=supabase/migrations/20261205210000_wos_v1_batch_delivery_finish_replay.sql
CORRECTIVE_R5_MIGRATION_SHA256=46e7bbf808b0a439da651f423296c135b32b4ed8fc4ff2133971eb2896e8205e
SECURITY_HARDENING_PR=325
TRIGGER_EXECUTE_LOCKDOWN_MIGRATION=supabase/migrations/20261205220000_wos_v1_trigger_execute_lockdown.sql
TRIGGER_EXECUTE_LOCKDOWN_MIGRATION_SHA256=36b3b75cacc7c6277e867232c937678709286321c687ef0fc74e13948f826a9d
STOP_WRITE_SQL=docs/workshop-order-system/production-readiness/sql/WOS_V1_BATCH_DELIVERY_STOP_WRITE_WITH_DATA_NOT_AUTHORIZED.sql
STOP_WRITE_SHA256=59f559352041125e4cf46d10efe00f9b9109eea00b763c402b36b8045d1a7bb0
PRODUCTION_SUPABASE=amqpvxrurenevniilhtl
PRODUCTION_VERCEL_PROJECT=prj_y1JAqsnwxlIAJANknRQ0JHWsn8tG
CURRENT_RELEASE_PR=325
```

The Owner must authorize the final source head and every listed migration hash.
A later commit does not inherit this approval.

## Write Containment During Installation

The application runtime write gate is not sufficient as the database
installation boundary. Before the first Production migration:

1. record migration history and business fingerprints;
2. preserve the current Vercel Production deployment as the rollback point;
3. put the batch-delivery API behind the approved maintenance write stop so no
   new task mutation can enter between the migrations still pending at the
   release point;
4. verify a fresh database restore point covering the transition;
5. keep all read-only WOS surfaces available.

The preferred controlled window is:

```text
app write stop
  -> original migration
  -> corrective migration
  -> RLS/ACL/RPC verification
  -> app deployment and reopen
```

Pending security hardening runs after the first six released migrations:

```text
app write stop
  -> trigger EXECUTE lockdown
  -> ACL / trigger-path verification
  -> app deployment and reopen
```

If the original migration is already installed and new facts exist, do not
reinstall it or edit its migration row. Install only the corrective migration
while writes are stopped or while the runtime gate plus database verification
proves no mutation can enter.

## Required Preflight

The following preflight applies to the current post-release Trigger EXECUTE
hardening:

1. Verify PR #325 head, Ready state, mergeability, CI and zero unresolved
   review threads.
2. Recompute every listed migration hash from checked-out bytes.
3. Verify migrations 1 through 6 are present exactly once in Production
   history and migration 7 is absent.
4. Verify Production has the PR #321/#322/#323 scheduling schema and required
   dependencies.
5. Confirm a tested recoverable backup or PITR restore point.
6. Record counts and fingerprints for orders, batches, planning tasks,
   schedules, releases, reports, shipments, insertions, closures and audit rows.
7. Confirm the retained Vercel deployment and current Production build SHA.
8. Confirm `P0=0`, `P1=0`.

The earlier PR #324 preflight remains historical evidence only. Do not apply
its "corrective migration absent" condition to the already installed corrective
layers.

Stop on any exact-head, schema, backup, permission, drift or data-integrity
failure.

## Migration Order

Production order is fixed:

```text
1. 20261205160000_wos_v1_batch_delivery_production.sql
2. 20261205170000_wos_v1_batch_delivery_corrective.sql
3. 20261205180000_wos_v1_batch_delivery_corrective_r2.sql
4. 20261205190000_wos_v1_batch_delivery_corrective_r3.sql
5. 20261205200000_wos_v1_batch_delivery_finish_workers.sql
6. 20261205210000_wos_v1_batch_delivery_finish_replay.sql
7. 20261205220000_wos_v1_trigger_execute_lockdown.sql
```

Do not install a QA-only script, an earlier abandoned machine-lock migration or
any unrelated historical migration. Each file must execute once in one database
transaction and be recorded exactly once.

The first six entries are already installed in Production. The current
post-release hardening action is only:

```text
ONLY step 7: 20261205220000_wos_v1_trigger_execute_lockdown.sql
```

Do not reinstall steps 1 through 6.

The first file requires the reviewed session authorization:

```sql
SET wos_v1.batch_delivery_production_authorized = 'YES';
```

The corrective file requires:

```sql
SET wos_v1.batch_delivery_corrective_authorized = 'YES';
```

The R2 file requires:

```sql
SET wos_v1.batch_delivery_corrective_r2_authorized = 'YES';
```

The R3 file requires:

```sql
SET wos_v1.batch_delivery_corrective_r3_authorized = 'YES';
```

The R4 file requires:

```sql
SET wos_v1.batch_delivery_actual_workers_finish_authorized = 'YES';
```

The R5 file requires:

```sql
SET wos_v1.batch_delivery_finish_replay_authorized = 'YES';
```

The Trigger EXECUTE lockdown has no transaction authorization setting. It
validates the five named functions, verifies that each returns `trigger` and is
attached, and then revokes direct client execution.

These settings are release guards, not business gates. They must be scoped to
the approved migration transaction and must not remain set on application
sessions.

## Post-Install Verification

- migration ledger contains exactly one row for each authorized version;
- direct `anon` and `authenticated` EXECUTE is false for the five trigger
  functions, while their table triggers remain attached and functional;
- all 23 task-related tables have RLS enabled;
- direct select/insert/update/delete remains unavailable to `anon` and
  `authenticated`;
- authenticated RPC execution is limited by active profile, role and
  organization;
- Operator receives `42501` for `MATERIAL_READY` and `PREPARE_INSERTION`;
- Manager/Admin release and recovery paths remain available;
- Viewer, anonymous and cross-organization access remains denied;
- closed/cancelled parent write attempts fail without changing child facts;
- effective machine/window/worker/resource conflicts are visible to both the
  released scheduler and the new task scheduler;
- existing orders, batches, images, proofs, M2 evidence, manager releases and
  historical schedules retain IDs, counts and contents;
- original backfill creates no run, release, report, shipment or closure fact;
- `productionStarted=false` and `canStart=false` until an authorized employee
  performs the real business action.

## Merge And Deploy

After database verification:

1. re-read the PR head;
2. merge only when it equals the Owner-authorized SHA;
3. wait for Master CI SUCCESS on the real merge SHA;
4. deploy that exact Master SHA to Vercel Production;
5. verify `/api/health`, domain binding and deployment SHA;
6. perform read-only UAT of batch execution and existing WOS surfaces;
7. inspect runtime logs for new 5xx or transaction errors.

Do not create a Production test order, test task, test worker, test schedule or
test shipment. Real business E2E remains `NOT_EXECUTED` until an authorized
employee acts on a real order.

## Recovery Boundary

The corrective layer adds columns, triggers, wrappers and two audit tables. It
does not provide a safe destructive rollback once runs, releases, recoveries or
insertions exist.

If a P0/P1 occurs after task facts exist:

1. stop new writes using the separately approved stop-write SQL;
2. preserve all task, run, material, schedule, release, shipment and closure
   facts;
3. inspect application/database compatibility before changing the app;
4. use the retained Vercel deployment only if that older app can read and
   safely display the new schema without editing;
5. require a separate impact review before any database rollback.

The destructive rollback review must cover open runs and held machines,
recovery releases, material revisions, insertion relationships, delivery
obligations, immutable receipts and terminal-parent exceptions.
