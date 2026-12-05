# WOS V1 Batch Delivery QA Evidence

## Environment

```ini
PR=324
START_HEAD=cb56ea4a60272b438a1f2024dfa4f5ff60ddbe3c
BASE_MASTER=3836b6e53f86c0c005287413f44bb4a4df3822e8
QA_SUPABASE=xulmpqaknlwqqculbsek
PRODUCTION_SUPABASE=amqpvxrurenevniilhtl
PRODUCTION_CHANGED=NO
```

Synthetic QA data is isolated in `hongda-review-dev`. No Production order,
worker, machine, task, run, release, shipment or report was created or changed.

## Migration Identity

```ini
ORIGINAL_MIGRATION=supabase/migrations/20261205160000_wos_v1_batch_delivery_production.sql
ORIGINAL_MIGRATION_SHA256=4010933fddadb5572f1a3385f3b97767bd311ba8b133333b9959bc5c2df0b2f9
CORRECTIVE_MIGRATION=supabase/migrations/20261205170000_wos_v1_batch_delivery_corrective.sql
CORRECTIVE_MIGRATION_SHA256=604c188225a6078bf1f7963df3cf58bb855661a31994291e760e2d0ede3afe75
CORRECTIVE_R2_MIGRATION=supabase/migrations/20261205180000_wos_v1_batch_delivery_corrective_r2.sql
CORRECTIVE_R2_MIGRATION_SHA256=49bd6a9338cbc49e237022958e60013d6384bb3efaecfad433c8a657d30398fd
CORRECTIVE_R3_MIGRATION=supabase/migrations/20261205190000_wos_v1_batch_delivery_corrective_r3.sql
CORRECTIVE_R3_MIGRATION_SHA256=5c2ee619d8a0e6e0795fe58a39243351d35678119ccef4b025e15c2f3f242f4e
QA_ORIGINAL_MIGRATION_COUNT=1
QA_CORRECTIVE_MIGRATION_COUNT=3
```

The original migration and installed corrective `170000` bytes were not
changed. R2 and R3 are separate forward migrations installed atomically after
`170000`; all corrective versions occur once in
`supabase_migrations.schema_migrations`.

## Original P0/P1 Closure

| Finding | Result | Evidence |
| --- | --- | --- |
| P0-01 terminal parent and backfill guard | PASS | `WOS_V1_BATCH_DELIVERY_CORRECTIVE_PARENT_GUARD`; closed/cancelled task sealing and terminal-child triggers |
| P0-02 close/correction one transaction boundary | PASS | close-first and correction-first multi-session series |
| P0-03 start/insertion/resume current eligibility | PASS | stale release, schedule, material, machine and worker start rejection |
| P1-01 role parity | PASS | API and direct RPC deny Operator `MATERIAL_READY`/`PREPARE_INSERTION`; PG17 role matrix |
| P1-02 old/new resource arbitration | PASS | `WOS_V1_BATCH_DELIVERY_CORRECTIVE_RESOURCE_PARITY`; shared scheduler resource keys |
| P1-03 per-worker lock overlap | PASS | `{A}` vs `{A,B}` and `{A,B}` vs `{B,C}` multi-session conflicts |
| P1-04 material recovery | PASS | returned material, replacement receive/allocate/recheck, recovery release, original run resume |
| P1-05 insertion cancel/restart | PASS | cancelled prepared run retained, task rescheduled/reprepared, next run number advanced |

Related same-source corrections are covered by the same suites:

- closed parent rejects correction and all normal child writes;
- historical receipt replay is read-only and current eligibility is rechecked;
- normal `CONSUME` does not invalidate release;
- insufficient `RETURN` revokes release;
- machine/worker deactivation and configuration changes share resource locks;
- normal start and resume reject stale actual occupancy;
- terminal capability fields are false even for a Manager/Admin role.
- Sales read models cannot expose start/resume execution capabilities.
- release/start/resume/insertion-start replay is scoped to the same
  organization, actor, aggregate and payload; replay returns historical
  receipts with current execution flags forced false.
- recovery release/resume reject a changed machine or worker set and require a
  new-run decision instead of silently moving actual occupancy.
- the paused-run read model sets `canRelease=false` and exposes
  `RECOVERY_RESOURCE_CHANGE_REQUIRES_NEW_RUN` when the current schedule no
  longer matches the original run resources.
- worker-overlap concurrency tasks run under separate parent orders, so the
  conflict is proven by shared worker locks rather than serialized by one
  parent-order advisory lock.
- late completion releases every remaining active reservation for the finished
  task.

## Isolation PG17

The corrective runner builds a PG17 database from the released scheduling
fixture, installs the original migration, installs the corrective migration,
and executes business, security and multi-session tests.

```ini
WOS_V1_BATCH_DELIVERY_SCHEMA=PASS
WOS_V1_BATCH_DELIVERY_FULL_BUSINESS_FLOW=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_PARENT_GUARD=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_ROLE_PARITY=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_START_REVALIDATION=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_INSERTION_CANCEL_RESTART=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_MATERIAL_RECOVERY=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_RESOURCE_PARITY=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_MULTI_SESSION_PG17=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_CLOSE_CORRECTION_SERIES=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_WORKER_SET_CONCURRENCY=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_ACTUAL_WORKER_CONCURRENCY=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_R2=PASS
WOS_V1_BATCH_DELIVERY_CORRECTIVE_R3=PASS
```

The earlier formal-scheduling PG17 suite also passed on a PR #322/#323-shaped
database:

```ini
WOS_V1_FORMAL_SCHEDULING_PG17=PASS
WOS_V1_MULTI_WINDOW_MULTI_SEGMENT_CONFLICTS=PASS
WOS_V1_MULTI_SEGMENT_ATOMIC_PUBLISH=PASS
WOS_V1_MULTI_SEGMENT_ATOMIC_RESCHEDULE=PASS
WOS_V1_FORMAL_SCHEDULING_CONCURRENCY=PASS
WOS_V1_FORMAL_SCHEDULING_WORKER_DEACTIVATION_CONCURRENCY=PASS
```

## Hosted QA Migration State

```ini
TASK_RELATED_TABLE_COUNT=23
RLS_ENABLED=23/23
AUTHENTICATED_DIRECT_TABLE_SELECT=false
AUTHENTICATED_DIRECT_TABLE_WRITE=false
ANON_DIRECT_TABLE_SELECT=false
ANON_RPC_EXECUTE=false
CORRECTIVE_GATE_AFTER_INSTALL=null
PRODUCTION_MIGRATION_GATE_AFTER_INSTALL=null
```

All browser writes remain through authenticated `SECURITY DEFINER` RPCs. The
new corrective audit tables also have RLS enabled and direct table grants
revoked.

## Preserved Paused-QA Run Recovery

The pre-upgrade QA task/run/release/material snapshot was read before installing
the corrective migration. The same order was then recovered through real
Manager/Operator identities and RPCs.

```ini
ORDER_NUMBER=WOS-QA-AUTOFILL-V1-20261205
ORDER_ID=b1000000-0000-4000-8000-000000000003
TASK_ID=5cc18fee-96af-4f7a-8c39-0b5137a94e9d
ORIGINAL_RUN_ID=27d12278-0a62-4255-ac23-2da695f4760a
ORIGINAL_STARTED_AT=2026-12-05T11:12:37.742+00:00
ORIGINAL_RELEASE_ID=e0283521-1d11-4316-9735-830661a7b069
ORIGINAL_SCHEDULE_REVISION_ID=9d123a04-e514-448e-804b-47094ebabf40
RECOVERY_RELEASE_ID=d5e75672-c4d9-497f-84f3-03bcee5537a5
RECOVERY_RELEASE_KIND=RECOVERY
TASK_COUNT_BEFORE=2
TASK_COUNT_AFTER=2
RUN_COUNT_BEFORE=1
RUN_COUNT_AFTER=1
REPORT_COUNT_BEFORE=0
REPORT_COUNT_AFTER=0
INSERTION_COUNT_BEFORE=0
INSERTION_COUNT_AFTER=0
```

The recovery path returned the required signed sample, received and allocated a
replacement, performed a Manager material recheck, issued a `RECOVERY` release,
resumed the original run as Operator, and then paused it again to release actual
worker occupancy while retaining the machine hold.

```ini
OPERATOR_MATERIAL_READY_DENIED=PASS
OPERATOR_INSERTION_PREPARE_DENIED=PASS
DENIED_ACTION_RECEIPT_COUNT=0
VIEWER_TASK_ORDER_READ_DENIED=PASS
CROSS_ORG_TASK_ORDER_READ_DENIED=PASS
ORIGINAL_RUN_ID_AND_STARTED_AT_PRESERVED=PASS
ORIGINAL_RUN_REUSED=PASS
ACTUAL_WORKERS_HELD_AFTER_RESUME=PASS
FINAL_STATE=PAUSED_WITH_MACHINE_HELD
EVIDENCE=output/uat/WOS_V1_BATCH_DELIVERY_CORRECTIVE_QA_RECOVERY_20261205.json
```

## Automated Gates

```ini
WOS_UNIT_SUITE=PASS
TYPECHECK=PASS
BUILD=PASS
PG17_FRESH=PASS
PG17_UPGRADE_WITH_RELEASED_DATA=PASS
PG17_FULL_BUSINESS_FLOW=PASS
HOSTED_QA_FINAL_HEAD=PENDING_FINAL_COMMIT
CI=PENDING_FINAL_COMMIT
PDF_VISUAL_QA=NOT_EXECUTED
```

The batch-delivery work does not change PDF rendering. PDF visual QA remains
`NOT_EXECUTED` for this increment rather than being inferred from unrelated
earlier evidence.

## Known QA Advisory

Supabase QA reports four pre-existing tables with RLS disabled:

```text
public.wos_auto_order_version_migration_snapshots
public.wos_manufacturing_migration_snapshots
public.wos_operator_optional_note_migration_snapshots
public.wos_operator_optional_note_runtime_gate
```

They are outside PR #324 and were not modified. Enabling RLS without policies
would block existing access, so the warning remains an explicit environment
decision rather than an unreviewed remediation.

## Production Boundary

```ini
PRODUCTION_SQL=NOT_EXECUTED
PRODUCTION_DATA_CHANGED=NO
PR_MERGED=NO
PRODUCTION_DEPLOYED=NO
PRODUCTION_REAL_BUSINESS_E2E=NOT_EXECUTED
```
