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

## Compatibility

The migration is additive. It does not modify the released formal-scheduling
functions or existing order snapshots. Existing single- and multi-window
schedule revisions remain readable. Existing QA order data is backfilled with
planning tasks only; no run, release, shipment or production report is created
by the migration.
