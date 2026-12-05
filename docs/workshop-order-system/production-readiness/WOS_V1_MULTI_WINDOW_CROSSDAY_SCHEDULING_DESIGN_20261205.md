# WOS Multi-Window Cross-Workday Scheduling Design

## Scope

This increment extends the released PR #322 formal scheduling model. It does
not change the order workflow, M2 evidence chain, start-release boundary, login
roles or workshop-worker model.

The release candidate must support:

- multiple non-overlapping work windows per weekday;
- a whole order running on one machine and one selected worker set across
  multiple workdays;
- immutable ordered work segments under one schedule revision;
- exact-minute capacity planning without per-window rounding losses;
- machine and worker reservations for productive segments only;
- atomic publish, reschedule and invalidation across every segment.

## Confirmed Machine 19 Calendar

- Timezone: `Asia/Shanghai`
- Machine code: `19`
- Machine name: `19号机`
- Capacity source: manual estimate
- Capacity: `50` pieces/hour
- Working days: Monday through Saturday
- Sunday: no work window
- Morning: `07:30-11:45` (`255` minutes)
- Afternoon: `13:45-17:30` (`225` minutes)
- Effective time per full working day: `480` minutes (`8` hours)

Capacity calculations use decimal intermediate values and round only after
summing effective minutes:

```text
255 minutes x 50 pieces/hour / 60 = 212.5 pieces
225 minutes x 50 pieces/hour / 60 = 187.5 pieces
480 minutes x 50 pieces/hour / 60 = 400 pieces
```

The system must not round each window first and produce `212 + 187 = 399`.

## Whole-Order Planning

Required effective minutes are computed as:

```text
ceil(plannedQuantity x 60 / capacityPerHour)
```

For `3500` pieces at `50` pieces/hour:

```text
requiredMinutes = 4200
requiredHours = 70
segmentCount = 18
workingDayCount = 9
finalWorkdayEnd = 15:30
```

Planning starts from the selected local start time, moves forward through
configured weekly windows, and creates an ordered segment for each productive
part of a window. Lunch, overnight periods, Sunday and any weekday without a
window are excluded.

If the requested start is not a productive minute, the preview returns both
the requested start and the adjusted effective start. The adjustment must be
visible before publication.

Limits:

- maximum calendar search: 370 days;
- maximum generated segments per plan: 1000;
- failure returns a specific calendar/segment-limit error instead of truncating
  quantity or inventing a sub-order.

## Persistence

`wos_production_schedule_revisions` remains the immutable parent revision.
New summary fields:

- `requested_start`
- `start_adjusted`
- `start_adjustment_reason`
- `effective_minutes`
- `working_day_count`
- `segment_count`
- `configuration_snapshot`

`wos_production_schedule_segments` stores ordered productive parts:

- schedule revision;
- sequence;
- local work date and weekday;
- source window and window boundary snapshot;
- absolute start/end;
- effective minutes;
- capacity snapshot.

`planned_quantity` exists only on the parent revision. Segments do not copy or
multiply order quantity.

## Resource Reservations

Every segment creates:

- one `MACHINE` reservation for the selected machine;
- one `WORKER` reservation for every selected primary/assistant worker.

Reservations use the exact productive segment interval. They do not reserve
lunch, overnight spans or Sunday.

The old resource uniqueness rule
`(schedule_revision, resource_type, resource_id)` is replaced by
`(segment, resource_type, resource_id)`. This permits multiple segments under
one revision while retaining duplicate protection.

## Publication

The preview RPC is read-only. It returns:

- plan summary;
- all ordered segments;
- the machine `configurationRevision` used to calculate the plan;
- all machine/worker conflicts, including conflicting order and revision.

Publication never trusts a client-provided end time or segment array. It:

1. validates actor, order version, acceptance, proof set and blockers;
2. reloads machine calendar and worker roster;
3. recomputes required minutes and every segment;
4. atomically writes parent, segments, workers, resources, assignment and
   receipt;
5. increments the order transaction version once;
6. returns the immutable revision snapshot.

The v3 publish/reschedule contracts require the preview's
`configurationRevision`. Publication locks the machine row, rejects
`WOS_V1_SCHEDULE_PREVIEW_STALE` if the live revision differs, and holds that
row lock through planning and commit. A concurrent capacity/work-window save
therefore either wins before publication and forces a fresh preview, or waits
until the complete schedule transaction commits.

Any conflict rejects the entire transaction.

## Reschedule And Invalidation

Reschedule creates a new revision containing a complete new segment set. Old
revision, segments and reservations remain in history. Old reservations are
released and new reservations inserted in the same transaction.

A failed reschedule leaves the old revision and every active reservation
unchanged.

Evidence invalidation cancels the current revision and releases all active
resource rows for every segment.

## Legacy Compatibility

Existing single-window schedules are not reinterpreted:

- migration backfills one segment per existing revision;
- old parent start/end, resources, quantity and audit remain unchanged;
- current and historical reads include the backfilled segment.

The legacy machine-save RPC remains callable only when the machine still has a
single window per weekday. A machine containing multiple daily windows returns
`WOS_V1_SCHEDULE_MACHINE_VERSIONED_RPC_REQUIRED` rather than silently deleting
the additional windows.

The v3 publish/reschedule RPCs are used by the new application. The unfixed v2
publish signatures cannot carry the preview configuration revision and are no
longer executable by application roles. Legacy start/end wrappers remain
available only for one-window calendars and only when the complete
server-recomputed plan fits inside the submitted interval; multi-window calls fail closed with
`WOS_V1_SCHEDULE_MACHINE_VERSIONED_RPC_REQUIRED`, and mismatched intervals fail
with `WOS_V1_SCHEDULE_PLAN_END_MISMATCH`.

## UI

Machine configuration:

- weekly rows for Monday-Sunday;
- multiple start/end windows within each day;
- batch preset for the confirmed morning/afternoon windows;
- Sunday remains empty by default;
- overlap and configuration-version feedback.

Scheduling:

- select order, machine, primary worker, assistants and start time;
- generate a server-validated preview;
- display quantity, hourly capacity, required minutes/hours, working days,
  segment count, effective start/end and conflicts;
- expand daily segments;
- publish only after a schedulable preview.

Office list, manufacturing overview, order detail and scheduling workspace use
the same effective-hours/working-days/segment-count summary.

## Security And Concurrency

- only Manager/Admin may save machine calendars;
- Operator/Manager/Admin may preview and publish/reschedule;
- Sales retains read-only scope;
- Viewer, anonymous and cross-organization access remain denied;
- request idempotency, order CAS, revision CAS, ordered advisory locks,
  worker activation locks and shared write gate remain mandatory;
- `canStart` and `productionStarted` remain `false`.
