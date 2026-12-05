# WOS Formal Scheduling Design V1

## Decision

Formal scheduling is a controlled chain of separate business decisions:

1. M2 completes material, proof and visual-baseline checks.
2. Manager/Admin accepts the order for scheduling.
3. Workshop Supervisor publishes a concrete machine/person/time schedule.
4. Manager/Admin separately authorizes start after reviewing that schedule.

Scheduling must not be combined with the existing M2 final-readiness action.
It also must not activate a machine or set `canStart=true`.

## Target Transition Sequence

```text
WAITING_MATERIAL
  -> READINESS_CHECK              M2 final readiness confirmation
  -> READY_TO_SCHEDULE            Manager/Admin scheduling acceptance
  -> SCHEDULED                    Operator/Manager/Admin publishes schedule
  -> READY_TO_START               Manager/Admin scheduled-start release
  -> IN_PRODUCTION                future separate production-start action
```

The next scheduling task implements only:

- `READINESS_CHECK -> READY_TO_SCHEDULE`
- `READY_TO_SCHEDULE -> SCHEDULED`

It does not implement `SCHEDULED -> READY_TO_START` or
`READY_TO_START -> IN_PRODUCTION`. Those remain separate, bounded actions.

## Roles

| Action | Allowed roles | Denied roles |
| --- | --- | --- |
| M2 final readiness confirmation | Active Operator/Admin/Manager in the order organization | Sales, Viewer, anonymous |
| Scheduling acceptance | Active Manager/Admin in the order organization | Operator, Sales, Viewer, anonymous |
| Publish/reschedule schedule | Active Operator/Manager/Admin in the order organization | Sales, Viewer, anonymous |
| Scheduled-start release | Active Manager/Admin, separate future action | Operator, Sales, Viewer, anonymous |
| Production start | Not yet implemented | Everyone |

The production schema uses organization roles `admin`, `manager`, `sales` and
`operator`. Schedule publication uses the same workshop account boundary as
the existing production assignment command. Workshop worker roles live in the
personnel roster and do not grant login or scheduling-write permission.

## Scheduling Acceptance

RPC:

`public.wos_v1_accept_for_scheduling(...)`

Required inputs:

- Order ID.
- Expected order version.
- Request ID.
- Manager/Admin note or decision reason.
- Current visual-baseline ID and proof-set digest.

Required database checks:

- Order is `READINESS_CHECK`.
- Actor is active, same organization and Manager/Admin.
- Current proof baseline is current and complete.
- No open blockers.
- M2 final-readiness receipt exists for the current order version.
- Expected order version matches.
- Request ID is idempotent.

Effects:

- Atomically move `READINESS_CHECK -> READY_TO_SCHEDULE`.
- Increment order transaction version once.
- Append status history.
- Append a scheduling-acceptance receipt bound to order version and proof
  digest.

Acceptance also compares the final M2 receipt's `after_spec_digest` with the
live `wos_v1_m2_spec_digest(order_id)`, so the receipt is bound to both the
full production specification and the live proof set.

## Schedule Revision

Implemented tables:

### Machine configuration

Formal scheduling V1 does not assume Production already has a machine or shift
catalog. It adds:

- `wos_production_machines`
- `wos_production_machine_windows`

Machines carry a stable ID, organization, name/code, active state and a
`MANUAL_ESTIMATE` capacity rate. Weekly windows persist local start/end times
for `Asia/Shanghai`. Only Manager/Admin may change this configuration.

V1 publishes one continuous work-session interval for the whole order. The
interval must fit inside one configured local-date work window. Multi-window,
split-order, multi-machine and automatic optimization remain future work.

### `wos_production_schedule_revisions`

- `id uuid primary key`
- `organization_id uuid not null`
- `order_id uuid not null`
- `order_version integer not null`
- `version_label text not null`
- `revision integer not null`
- `status` in `CURRENT`, `SUPERSEDED`, `CANCELLED`
- `machine_id uuid not null`
- `machine_label_snapshot text not null`
- `scheduled_start timestamptz not null`
- `scheduled_end timestamptz not null`
- `timezone text not null default 'Asia/Shanghai'`
- `shift_code text not null`
- `primary_worker_id uuid null`
- `capacity_quantity integer not null`
- `capacity_per_hour_snapshot integer not null`
- `estimated_hours numeric not null`
- `planned_quantity integer not null`
- `proof_set_digest text not null`
- `request_id uuid not null`
- `created_by_profile_id uuid not null`
- `created_at timestamptz not null`

Only one revision per order may be `CURRENT`.

### `wos_production_schedule_workers`

- Schedule revision ID.
- Workshop worker ID (`wos_workshop_workers.id`).
- Role snapshot.
- `PRIMARY` or `ASSISTANT`.

Workers must be active at save time, in the same organization and not
duplicated across primary/assistant roles. Worker name, code and role are
snapshotted into the immutable revision.

### `wos_production_schedule_resources`

Every current schedule creates active `MACHINE` and `WORKER` reservations for
its `[scheduled_start, scheduled_end)` interval. Base-table writes are revoked.
Publication and reschedule serialize checks with ordered transaction-level
advisory locks, release the order's own old reservations, then check and insert
new reservations in the same transaction.

### Conflict Protection

- Use ordered database advisory locks plus active reservation rows to reject
  overlapping machine and worker intervals across orders.
- Enforce start less than end.
- Reject past schedule starts.
- Reject schedule outside configured working windows.
- Reject quantities over the current machine/capacity estimate.
- Apply the same checks in the RPC even if the UI already filters candidates.

Use `Asia/Shanghai` for business display and persist absolute timestamps.
Never infer timezone from the browser.

## Publish And Reschedule

RPC:

`public.wos_v1_publish_schedule_revision(...)`

Required inputs:

- Order ID.
- Expected order version.
- Expected current schedule revision, nullable for first publication.
- Request ID.
- Machine and schedule interval.
- Worker/assistant IDs.
- Capacity quantity.
- Reason/note.

Atomic behavior:

1. Lock the order and current schedule revision.
2. Revalidate Manager scheduling acceptance.
3. Revalidate current proof digest and open blockers.
4. Create the new immutable schedule revision.
5. Supersede the previous current revision.
6. Move exactly one order from `READY_TO_SCHEDULE` to `SCHEDULED`.
7. Increment the order transaction version once.
8. Append status and scheduling history.
9. Store the request receipt in the same transaction.

Rescheduling of a `SCHEDULED` order uses the same RPC with an expected current
revision and remains `SCHEDULED`. It creates a new revision and supersedes the
old one. It never updates a revision in place.

The forward migration exposes separate public wrappers:

- `wos_v1_publish_schedule_revision(...)`
- `wos_v1_reschedule_schedule_revision(...)`

Both call one internal transaction implementation. `PUBLISH_SCHEDULE` requires
`READY_TO_SCHEDULE` and no current revision. `RESCHEDULE_SCHEDULE` requires
`SCHEDULED`, the expected current revision and a 5–500 character reason.

Every new revision uses `max(historical revision) + 1`. A cancelled revision
therefore cannot collide with a later republish after evidence is restored and
the order passes a new M2 acceptance.

## Invalidation Rules

- Any office revision, image change, visual-baseline change, proof-set change
  or material readiness invalidation cancels the current schedule and requires
  scheduling acceptance again.
- A schedule change alone does not invalidate M2 proof or material evidence,
  but it invalidates any later start-release authorization.
- Schedule publication does not change `canStart`; it remains `false`.
- If a schedule is changed after a future start release exists, the database
  must revoke/supersede that release and return the order to
  `READY_TO_SCHEDULE` or require a new Manager release. It must not silently
  preserve a release tied to an obsolete schedule.
- No schedule deletion is allowed as history cleanup. Use `CANCELLED` or
  `SUPERSEDED`.

The existing M2 evidence-invalidation trigger now also cancels
`READY_TO_SCHEDULE` and `SCHEDULED` orders, marks the current acceptance and
revision cancelled, and releases active machine/person reservations in the
same transaction.

Active machine reservations block changes to machine identity, capacity,
weekdays or work-window times. Existing schedule revisions retain their
snapshotted configuration.

## Legacy `READY_TO_START` Compatibility

Existing `READY_TO_START` orders created by
`wos_v1_authorize_production_start` remain readable and unchanged.

- Do not automatically demote them.
- Do not fabricate schedule revisions for them.
- Do not delete historical `START_RELEASE` receipts.
- Keep `canStart=false`.
- Display them as legacy released orders until an explicitly reviewed
  migration/relink action exists.
- Future production start must reject a legacy release that has no valid
  schedule binding unless Owner defines a compatibility exception.

A database trigger rejects any new `READINESS_CHECK -> READY_TO_START` update.
Existing start-release receipts remain readable, but the legacy RPC cannot
bypass scheduling for a new request.

## Normal Entry And UI

The real entry is the existing order detail/readiness page, not a direct table
write:

1. After M2 final readiness, show a Manager/Admin-only
   `受理排产` action on `READINESS_CHECK`.
2. After acceptance, show the order in the real scheduling workspace under
   `READY_TO_SCHEDULE`.
3. The scheduling workspace loads real authorized orders and machine/resource
   availability from server APIs.
4. Publishing a schedule calls the atomic RPC and refreshes the same order.
5. No UI action may directly update `workflow_status`.
6. `canStart=false` remains visible throughout.

## Required API Surface

- `GET /api/workshop-orders/v1/scheduling?view=board`
- `GET /api/workshop-orders/v1/scheduling?view=order&orderId=...`
- `GET /api/workshop-orders/v1/scheduling?view=resources`
- `POST /api/workshop-orders/v1/scheduling`
  - `ACCEPT_FOR_SCHEDULING`
  - `PUBLISH_SCHEDULE`
  - `RESCHEDULE_SCHEDULE`
  - `SAVE_MACHINE`

The HTTP layer validates same-origin, bounded bodies, replay IDs, roles and
response contracts. The Supabase RPC remains authoritative.

## Required Tests

- All existing 16 workflow statuses retain their stage mapping.
- `READINESS_CHECK -> READY_TO_SCHEDULE` only by Manager/Admin.
- Operators, Sales, Viewer, anonymous and cross-organization callers denied.
- `READY_TO_SCHEDULE -> SCHEDULED` requires a valid current schedule.
- Machine overlap, worker overlap, invalid interval, past time and capacity
  overrun denied.
- Concurrent publication yields exactly one success.
- Repeated request ID returns the original receipt.
- Same request ID with different payload conflicts.
- Reschedule creates V2 and preserves V1.
- Proof/baseline invalidation blocks scheduling.
- Schedule change invalidates a future start release.
- Existing `READY_TO_START` orders remain readable with `canStart=false`.
- Real browser flows at 1280, 390 and 360.

## Production Boundary

The scheduling task may install migrations only in isolated QA. It must not:

- Modify existing Production orders.
- Install Production SQL.
- Merge or deploy.
- Enable actual production start.
- Set `canStart=true`.
