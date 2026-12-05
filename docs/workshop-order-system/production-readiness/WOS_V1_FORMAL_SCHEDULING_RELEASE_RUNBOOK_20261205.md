# WOS Formal Scheduling V1 Release Runbook

## Exact Artifacts

Install in this order:

1. `supabase/migrations/20261205113000_wos_v1_formal_scheduling.sql`
   - SHA-256:
     `233de6d49b407c426c2f24e51e937c7d51cb35df2c4895bb0de49924eaf70f6c`
2. `supabase/migrations/20261205130000_wos_v1_formal_scheduling_corrective.sql`
   - SHA-256:
     `90350920575e266e5bdafeb50e30f0b20d228a96d63e363d9ae0f3c07c204c31`

Protection SQL:

- Empty-data rollback:
  `docs/workshop-order-system/production-readiness/sql/WOS_V1_FORMAL_SCHEDULING_ROLLBACK_NOT_AUTHORIZED.sql`
  - SHA-256:
    `3a106d84a3d8726980cfbf16a28566b56c00acbc147eaf30e0d429416082fa9c`
  - Retained for artifact compatibility. It predates the corrective write gate
    and must not be used after installing the corrective migration.
- Corrective empty-data rollback V2:
  `docs/workshop-order-system/production-readiness/sql/WOS_V1_FORMAL_SCHEDULING_EMPTY_DATA_ROLLBACK_V2_NOT_AUTHORIZED.sql`
  - SHA-256:
    `62bb1197300de985e75d933eeb591fec85122025e818a8f0fa13c5a1a9f3910d`
- Data-retaining stop-write:
  `docs/workshop-order-system/production-readiness/sql/WOS_V1_FORMAL_SCHEDULING_STOP_WRITE_WITH_DATA_NOT_AUTHORIZED.sql`
  - SHA-256:
    `b3afe9edbadab50979400bfe551225aa1f01543548e0893fec65f6af7c3a14c4`

Do not reinstall or repair PR #321 migrations. Their Production ledger versions
are `20261205024940` and `20261205024952`; source filenames are not the ledger
keys.

## Pre-install Checks

1. Verify the source HEAD and protected merge conditions.
2. Verify the two migration hashes independently.
3. Confirm both scheduling migrations are absent from the Production ledger.
4. Record the Production database backup/PITR recovery point and business
   fingerprints for orders, assignments, images, proofs, Baselines, M2 receipts
   and START_RELEASE receipts.
5. Confirm no obsolete standalone machine-lock migration is required.

No Production environment variables are required.

Hosted QA was deliberately exercised with branch-scoped Preview flags in
`hongda-wos-p00202-qa-preview`; those branch flags were closed to `false`
after acceptance. They are not part of the Production release package.

## Installation

Set `wos_v1.formal_scheduling_authorized='YES'` only inside the original
migration transaction.

After the original migration succeeds, set
`wos_v1.formal_scheduling_corrective_authorized='YES'` only inside the
corrective migration transaction.

Verify:

- exactly one ledger row for each source migration;
- original migration hash remains unchanged;
- corrective cancellation columns, worker-set trigger and write-gate trigger
  exist;
- authenticated cannot execute the private write-gate helper;
- anon has no scheduling mutation or base-table access;
- existing orders and history are unchanged.

## Old/New Application Compatibility

Before any `READY_TO_SCHEDULE` or `SCHEDULED` order exists, the old application
can still read existing orders. It does not know the new scheduling actions.

After new-stage orders exist, do not roll the application back to an older
build that cannot render those stages. The database trigger blocks new
`READINESS_CHECK -> READY_TO_START` bypasses even if the old UI is shown.

Use the stop-write procedure first, retain new data, and then decide whether to
forward-fix or deploy a compatible application.

## Empty-Data Rollback

The corrective V2 rollback file is valid only while both conditions hold:

```ini
SCHEDULING_ACCEPTANCES=0
SCHEDULING_REVISIONS=0
```

The file intentionally rejects when data exists. It also requires:

```sql
SET wos_v1.formal_scheduling_rollback_authorized='YES';
SET wos_v1.formal_scheduling_rollback_target='<verified project ref>';
```

With explicit authorization it:

- revokes the formal scheduling mutation RPCs;
- removes the legacy start-release bypass trigger;
- re-enables the shared scheduling write gate so ordinary assignment writes are
  not left blocked after a prior stop-write;
- retains the assignment active-worker-set guard;
- keeps scheduling tables and audit schema in place.

It is a stop-write/old-entry restoration, not a destructive schema rollback.

## Data-Retaining Stop-Write

Use:

`WOS_V1_FORMAL_SCHEDULING_STOP_WRITE_WITH_DATA_NOT_AUTHORIZED.sql`

Required session settings:

```sql
SET wos_v1.formal_scheduling_stop_write_authorized='YES';
SET wos_v1.formal_scheduling_stop_write_target='<verified project ref>';
```

The single write-gate row is locked by all scheduling mutation receipts and by
the active assignment worker-set guard. Turning the gate off therefore waits
for in-flight writes to finish and causes queued/new writes to fail with
`WOS_V1_SCHEDULING_WRITES_STOPPED`.

The operation preserves all tables, revisions, receipts, assignments,
reservations and audit history. It does not modify Production data by itself
and is not authorized in this development round.

## Recovery Decision

- Migration failed before commit: no change; fix forward.
- Original installed, corrective not installed: stop writes, then install the
  exact corrective migration.
- Corrective installed, application deployment failed: use data-retaining
  stop-write if writes must stop; never restore the old application blindly
  after new-stage data exists.
- Evidence invalidation: let the same transaction cancel acceptance/revision
  and release resources; re-verify images/Proof/add resources, rerun M2,
  reaccept and republish. Revision numbers must continue monotonically.
