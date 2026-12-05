# WOS V1 Batch Delivery Release Runbook

## Release Inputs

```ini
PR=324
MIGRATION=supabase/migrations/20261205160000_wos_v1_batch_delivery_production.sql
MIGRATION_SHA256=4010933fddadb5572f1a3385f3b97767bd311ba8b133333b9959bc5c2df0b2f9
RECOVERY_SQL=docs/workshop-order-system/production-readiness/sql/WOS_V1_BATCH_DELIVERY_STOP_WRITE_WITH_DATA_NOT_AUTHORIZED.sql
RECOVERY_SHA256=db8221c87fc3836820a4cc421184f92910fce66f07326788b1e3ce2fd89bf3d0
PRODUCTION_SUPABASE=amqpvxrurenevniilhtl
PRODUCTION_VERCEL_PROJECT=prj_y1JAqsnwxlIAJANknRQ0JHWsn8tG
```

The Owner must authorize the exact final source head and exact migration hash.

## Required Preflight

1. Verify PR #324 HEAD, Ready state, mergeability, CI and zero unresolved review
   threads.
2. Recompute the migration SHA-256 from the checked-out bytes.
3. Verify the migration is absent from Production migration history.
4. Verify Production has the required PR #321/#322/#323 scheduling schema and
   current baseline prerequisites.
5. Confirm a tested recoverable Supabase backup or PITR restore point.
6. Record Production counts and fingerprints for orders, batches, planning
   tasks, schedules, releases, reports, shipments and audit rows.
7. Keep the current Production Vercel deployment as the application rollback
   point.
8. Confirm `P0=0`, `P1=0`.

Stop if any exact-head, schema, backup, permission or data-integrity condition
differs.

## Install

Install only:

```text
20261205160000_wos_v1_batch_delivery_production.sql
```

The migration must execute once in one transaction. Do not install a QA-only
script or any historical machine-lock migration.

## Post-Install Verification

- migration ledger contains exactly one matching row;
- all 21 new tables have RLS enabled;
- direct table read/write remains unavailable to `anon` and `authenticated`;
- all task RPCs are unavailable to `anon`;
- authenticated execution is limited by active profile, role and organization;
- existing orders and batches retain counts, identifiers and contents;
- backfilled planning tasks create no run, release, report or shipment;
- `productionStarted=false` and `canStart=false`;
- existing WOS inbox, M2, schedule, proof, baseline and Manager release paths
  remain available;
- the application runtime write gate remains controlled by environment.

## Merge And Deploy

After database verification:

1. re-read the PR head;
2. merge only when it still equals the Owner-authorized SHA;
3. wait for Master CI SUCCESS on the real merge SHA;
4. deploy that exact Master SHA to Vercel Production;
5. verify `/api/health`, domain binding and deployment SHA;
6. perform read-only UAT of the batch execution page and existing WOS surfaces;
7. inspect runtime logs for new 5xx or WOS transaction errors.

Do not create a Production test order, test task, test worker or test schedule.
Real business E2E remains `NOT_EXECUTED` until an authorized employee performs
it on a real order.

## Recovery Boundary

The database migration is additive. An application rollback may only use the
retained pre-release Vercel deployment.

If a P0/P1 occurs after tasks or schedules exist, first stop new writes using
the separately approved stop-write SQL. Do not drop the new tables while they
contain business facts, and do not replace them with an empty schema.

Any destructive database rollback requires a separate impact review covering:

- open task runs and held machines;
- manager releases;
- delivery obligations and shipment records;
- insertion relationships;
- audit evidence and idempotency receipts;
- application and database compatibility after rollback.
