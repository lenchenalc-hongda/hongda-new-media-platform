# WOS Multi-Window Cross-Workday Release Plan

## Exact Release Inputs

```ini
BASE_MASTER=f6167cce4d4ba18be57f4edf72f87a9931071dde
PR=323
MIGRATION_1=supabase/migrations/20261205140000_wos_v1_multi_window_crossday_scheduling.sql
MIGRATION_1_SHA256=5e811d80b29d5cbf9a9da4fbc24a27c53cc02d6d50106558fa6c6fe31b4fcba1
MIGRATION_2=supabase/migrations/20261205150000_wos_v1_schedule_preview_binding.sql
MIGRATION_2_SHA256=352bc89faf1c00771a1b99652dc9adcfe62745a40dd6096faa5ca5d7c7f5b6a2
RECOVERY_FILE=docs/workshop-order-system/production-readiness/sql/WOS_V1_MULTI_WINDOW_CROSSDAY_STOP_WRITE_WITH_DATA_NOT_AUTHORIZED.sql
RECOVERY_SHA256=3df7284fab3d767be759ec0ea260d368ecd452a254874084ea022299e5f8d566
```

Recompute every hash against the final source HEAD immediately before release.

## Required Gates

1. Verify PR #323 is still open, Ready, mergeable, and its live HEAD is the
   Owner-authorized final HEAD.
2. Verify CI is SUCCESS on that exact HEAD and P0/P1 are zero.
3. Verify Production does not already contain either migration and record live
   order, worker, machine, schedule, segment, resource, assignment and audit
   fingerprints.
4. Confirm a tested recoverable Supabase backup/PITR restore point and retain
   the existing Vercel Production deployment as the application rollback point.
5. Put formal-scheduling writes behind the existing shared write gate.
6. Install exactly the two listed migrations, in timestamp order, once each.
7. Verify migration ledger count 2, v3 RPC ACLs, revoked v2 RPCs, RLS on the
   request-binding table, legacy single-window compatibility, segment/resource
   constraints and unchanged business fingerprints.
8. Merge with the normal protected GitHub merge only when the live HEAD still
   equals the authorized source HEAD.
9. Wait for Master CI SUCCESS on the real merge SHA.
10. Deploy that exact Master SHA to Vercel Production and verify `/api/health`,
    domain binding, runtime logs and read-only WOS pages.

## Migration Order

```text
20261205140000_wos_v1_multi_window_crossday_scheduling.sql
20261205150000_wos_v1_schedule_preview_binding.sql
```

The second migration is mandatory. It binds publication to the previewed
machine configuration, rejects stale previews, revokes the non-bindable v2
publish/reschedule wrappers, and restricts legacy publish semantics to
single-window machines with a server-recomputed plan inside the submitted
interval.

## Production Verification

- 19号机: Monday-Saturday, `07:30-11:45` and `13:45-17:30`, Sunday empty.
- 3500 pieces at 50 pieces/hour = 4200 effective minutes = 70 hours.
- Expected plan: 9 working days, 18 segments, final workday 15:30.
- One CURRENT revision; every segment owns its machine/worker reservations.
- Any all-segment conflict rejects the complete transaction.
- Reschedule and invalidation preserve history and release/rebuild every
  applicable reservation atomically.
- Operators retain normal production-order access without gaining any machine
  configuration or cross-organization privilege.

## Protection And Recovery

Do not create a Production test machine, quantity, schedule revision or worker.
Do not modify the released PR #321/#322 migrations. Do not use the recovery file
automatically.

If a P0/P1 occurs, stop new formal-scheduling writes and compare live business,
schedule and receipt fingerprints with the pre-release record. Application
rollback may use only the retained pre-release Vercel deployment. Database
rollback requires a separate impact review because already-created multi-window
revisions must remain readable and must not be silently rewritten.

## QA Evidence

```ini
QA_PROJECT=xulmpqaknlwqqculbsek
QA_MIGRATION_1_INSTALLED=YES
QA_MIGRATION_2_INSTALLED=YES
QA_MIGRATION_COUNT=2
QA_PREVIEW_STALE_RPC=WOS_V1_SCHEDULE_PREVIEW_STALE
QA_V2_PUBLISH_AUTHENTICATED_EXECUTE=false
QA_V3_PUBLISH_AUTHENTICATED_EXECUTE=true
QA_BINDING_TABLE_RLS=true
QA_BINDING_TABLE_AUTHENTICATED_SELECT=false
QA_UAT_ORDER_A=83879a8e-4589-420f-8d14-f0cb1cf77322
QA_UAT_ORDER_B=a0897863-0f1f-4a04-894e-487e2b8b17eb
QA_UAT_MACHINE=5cc481df-7883-42f8-a8b1-0ba64b1a83eb
```

Hosted browser evidence and temporary QA Gate restoration are recorded in the
final PR receipt.
