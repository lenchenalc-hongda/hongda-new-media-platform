# WOS V1 Batch Delivery And Production Execution Design

## Scope

This increment adds task-level execution beneath an existing WOS production
order. It does not replace the order workflow, M2 evidence chain, role model,
manager release boundary or the released multi-window scheduler.

The parent order remains the commercial and delivery authority. Production
tasks are execution commitments linked to one or more existing delivery
batches. A task cannot create, rewrite or delete a delivery batch.

## Data Model

The forward migration adds:

- production tasks and task-to-delivery-batch links;
- task material requirements, arrivals, allocations, consumption and returns;
- task schedule revisions, segments, resources and preview bindings;
- manager releases and task runs;
- incremental production reports and short-close records;
- good-quantity allocations, shipment items and shipment corrections;
- single-level insertion relationships;
- parent-order closure snapshots and idempotency receipts.

All new application tables have RLS enabled. Direct table access is revoked from
`anon` and `authenticated`; the browser uses only server routes and validated
`SECURITY DEFINER` RPCs.

## Task Invariants

- A task target cannot overcommit the parent order.
- Task material requirements are generated from the accepted order snapshot.
- Material cannot be consumed beyond an allocated, unconsumed quantity.
- A task cannot become material-ready until every required line is covered and
  the current accepted baseline exists.
- Published schedules are immutable revisions.
- A release points at one current schedule revision and cannot start work alone.
- A task has at most one unended run.
- Reports and corrections are append-only.
- Normal completion requires good quantity at least equal to target quantity.
- Short completion requires Manager/Admin authority, a written reason and a
  preserved short-closure record.
- Goods allocation cannot exceed unallocated good quantity.
- Shipment cannot exceed allocation or batch obligation.
- Parent close requires every task to be completed, short-closed or cancelled,
  every delivery batch to be fulfilled and no run or active insertion to remain.

## State Flow

```text
WAITING_MATERIAL
  -> MATERIAL_READY
  -> SCHEDULED
  -> RELEASED
  -> IN_PRODUCTION
  -> PAUSED (optional)
  -> IN_PRODUCTION (manual resume)
  -> COMPLETED | SHORT_CLOSED
```

Production task state is separate from the parent order workflow state. The
parent order read model aggregates task and shipment facts into:

```text
WAITING_MATERIAL
MATERIAL_READY
SCHEDULED
RELEASED
IN_PRODUCTION
PAUSED
PENDING_SHIPMENT
DELIVERY_COMPLETE
CLOSED
```

## Controlled Insertion

Insertion is deliberately narrower than general rescheduling:

- one paused root run, holding the same machine;
- one released inserted task on that machine;
- no nested insertion;
- inserted task completion does not automatically resume the root task;
- the operator must explicitly resume the original run;
- all relationships and receipts remain auditable.

The UI automatically carries the prepared insertion identifier into the start
operation. The identifier remains visible for retry and support diagnostics.

## Shipment And Closure

Good quantities are first allocated to one delivery batch, then shipped through
an explicit shipment record. Corrections append signed net adjustments; they do
not overwrite the original item.

Closing the parent order writes an immutable aggregate snapshot. It does not
create an invoice, customer receipt, financial settlement or accounting entry.

## Security

- Admin/Manager: task management, schedule publication, release, short close,
  shipment correction and parent close.
- Operator: execute material, start/pause/resume, report and finish work within
  existing organizational and order permissions.
- Sales: read-only access where the existing order owner scope already allows.
- Viewer, anonymous and cross-organization requests: denied.
- Machine configuration remains Manager/Admin-only.
- All mutating routes enforce same-origin checks, authenticated identities,
  active profiles, role checks, request idempotency and database authorization.

`productionStarted` and `canStart` remain false in this release. Creating or
releasing a task does not automatically start an operator's work.

## Corrective Transaction Boundary

The installed original migration is preserved. The forward migration
`20261205170000_wos_v1_batch_delivery_corrective.sql` closes the core audit gaps
without deleting task, run, report, shipment or closure facts. A second
forward-only increment,
`20261205180000_wos_v1_batch_delivery_corrective_r2.sql`, tightens replay
identity binding, Sales execution capabilities, recovery resource identity and
late-completion reservation cleanup after independent review. A final read-only
increment, `20261205190000_wos_v1_batch_delivery_corrective_r3.sql`, aligns the
paused-run release capability with that resource guard.
The final correction,
`20261205200000_wos_v1_batch_delivery_finish_workers.sql`, releases actual
worker occupancy when the existing finish transaction reaches a terminal run
state and backfills the derived occupancy flag on already ended runs.
Its forward follow-up,
`20261205210000_wos_v1_batch_delivery_finish_replay.sql`, preserves R4 in the
QA ledger and makes terminal-order FINISH replay a pure historical read.

The corrective layer establishes these shared rules:

- Every task mutation resolves its parent from trusted task/run/delivery data,
  obtains the parent-order lock, and re-checks the current parent status.
- `CLOSED` and `CANCELLED` parents seal normal task execution. Existing facts
  stay readable and any anomalous open run is recorded in a recovery-exception
  ledger rather than silently released or rewritten.
- Shipment correction and parent close use the same parent-order serialization
  boundary. Correct-after-close is rejected; correction-before-close forces
  close to recompute delivery and fail when a shortfall exists.
- Normal start, insertion start and resume all call one eligibility function
  after resource locks are held. A valid preview, stale release, released
  reservation or earlier configuration check is not sufficient to start.
- Resource arbitration uses the same order/resource advisory keys as the
  released formal scheduler. Primary and assistant workers are locked one by
  one in sorted order, so `{A}` conflicts with `{A,B}` and `{A,B}` conflicts
  with `{B,C}`.
- Planned conflicts, open machine holds and actual worker occupancy are read
  through one unified conflict model. A task overrunning its planned window
  continues to block the machine and actual workers.
- `CONSUME` preserves a valid release. An insufficient `RETURN` revokes the
  active release and blocks material readiness until replacement material is
  received, allocated and rechecked.
- A paused run may use a new `RECOVERY` release and a repaired future schedule,
  but resume keeps the same run ID, original `started_at`, reports, material
  history and original release. It does not create a replacement production
  run.
- A paused run can keep or repair time windows, but machine and worker identity
  must match the original run. A resource change requires a separate new-run
  decision and cannot silently move actual occupancy.
- A cancelled prepared insertion ends its prepared run, keeps its run number,
  cancels only its bound release/revision/resources, and leaves the inserted
  task available for a normal reschedule or a new insertion preparation.
- A successful finish ends the run, releases its active schedule reservations,
  clears actual worker occupancy and preserves the original receipt and parent
  history.

## Parent And Capability Rules

Terminal history remains readable, but task and parent capabilities are
computed from current status rather than role alone. For a closed or cancelled
parent, `canManageTasks`, `canRelease`, `canExecute`, `canShortClose`,
`canShip` and `canCloseOrder` are false. The same read model exposes material,
schedule, release and insertion-preparation capabilities to the UI so an action
is not shown when the current database contract would reject it.

The corrected role matrix is:

- `MATERIAL_READY` and `PREPARE_INSERTION`: Manager/Admin only.
- Material receive, allocate, consume and return: Operator/Manager/Admin where
  the existing task and order scope permits.
- Start, pause, resume, report and finish: Operator/Manager/Admin where the
  current run and order scope permits.
- Schedule preview/publish: Operator/Manager/Admin where the task is material
  ready and not sealed.
- Release, short close, shipment correction, split, merge and parent close:
  Manager/Admin.
- Viewer, anonymous and cross-organization requests: denied.
- Sales read models never expose execution eligibility, even when the sales
  owner can read the order.

## Compatibility

All six migrations are forward-only in the release runbook. The corrective
layers do not replace the released formal scheduler, rewrite published schedule
revisions or delete existing task facts. It adds compatibility triggers,
wrappers, metadata columns, advisory resource locks and two audit tables.
Existing single- and multi-window schedule revisions remain readable.

Execution-sensitive replay validates the original organization, actor,
aggregate and payload fingerprint. A valid replay returns a historical receipt
with `canStart`, `canResume`, `productionStarted` and actual-hold flags forced
false, so replay cannot restore current execution authority.

The original migration backfills planning tasks for non-draft/non-cancelled
orders. The corrective migration additionally seals tasks under terminal
parents. It creates no run, release, report, shipment or production fact.
