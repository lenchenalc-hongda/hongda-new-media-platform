# WOS V1 Batch Delivery Stage Matrix

## Parent Order Filters

| UI filter | Aggregate condition |
| --- | --- |
| All | Parent order is readable in the actor organization |
| Waiting material | At least one task lacks material readiness |
| Material ready | Tasks are ready to schedule |
| Scheduled | A current schedule exists |
| Released | A task is released but not running |
| In production | A task run is open and not paused |
| Paused | A root run is paused while holding its machine |
| Pending shipment | Good quantity exists but delivery remains outstanding |
| Delivery complete | All delivery obligations are fulfilled and closure is ready |
| Closed | Parent workflow status is `CLOSED` |

Counts are parent-order counts, not task counts.

## Task Actions

| Action | Required state | Role | Result |
| --- | --- | --- | --- |
| Create task | Active parent order | Admin, Manager | `WAITING_MATERIAL` task |
| Receive material | Waiting material | Operator, Manager, Admin | Immutable arrival |
| Allocate material | Arrival has remaining quantity | Operator, Manager, Admin | Reserved task quota |
| Confirm task material | All lines covered and baseline current | Manager, Admin | `MATERIAL_READY` |
| Preview schedule | Material-ready task | Operator, Manager, Admin | Read-only conflict-checked plan |
| Publish schedule | Material-ready task | Operator, Manager, Admin | Immutable current revision |
| Release | Scheduled task | Manager, Admin | Active release, `RELEASED` |
| Start | Released with active release | Operator, Manager, Admin | Open run, `IN_PRODUCTION` |
| Pause | Running run | Operator, Manager, Admin | `PAUSED`, machine held |
| Resume | Paused root run and current recovery authorization | Operator, Manager, Admin | Existing run continues |
| Report | Open run | Operator, Manager, Admin | Append-only good/defect delta |
| Finish normal | Good quantity meets target | Operator, Manager, Admin | `COMPLETED` |
| Finish short | Open run and written reason | Manager, Admin | `SHORT_CLOSED` |
| Allocate goods | Unallocated good quantity remains | Operator, Manager, Admin | Batch-specific allocation |
| Ship | Allocation available | Operator, Manager, Admin | Shipment item |
| Correct shipment | Existing shipment item and reason | Manager, Admin | Append-only correction |
| Prepare insertion | Paused root and same-machine released task | Manager, Admin | Scheduled insertion relationship |
| Start insertion | Prepared insertion | Operator, Manager, Admin | Inserted run starts; root stays paused |
| Resume root | Inserted run ended | Operator, Manager, Admin | Root run continues |
| Close parent | No unfinished task, run or obligation | Manager, Admin | Immutable closure snapshot |

Every mutating action re-checks the locked parent order. For `CLOSED` or
`CANCELLED`, the action is rejected even when the child row still has an older
status. A historical idempotency receipt may be replayed, but it does not
restore execution authority.

## Material Recovery Matrix

| Situation | Required path | Preserved facts |
| --- | --- | --- |
| Normal consumption | Record `CONSUME` | Current material revision and release remain valid |
| Return creates a shortage | `RETURN` revokes release and blocks readiness | Prior consumption, return and release audit remain |
| Additional material required | Receive, allocate, Manager recheck | New arrival/allocation plus prior material history |
| Material changed after scheduling | Recheck, repair current schedule if needed, Manager release, start | Published historical revision remains immutable |
| Material changed while paused | Recheck, optional time-window repair, `RECOVERY` release, resume | Same run ID, `started_at`, machine/worker identity, reports and original release |

`canStart` and `canResume` use the same eligibility result as the write path.
The write function repeats the check after all relevant parent, task, schedule,
machine, worker and actual-occupancy locks are held.

Sales can read orders under the existing owner rule but never receives
execution eligibility. A replay of release/start/resume/insertion-start is
accepted only for the same actor, organization, aggregate and payload; its
current execution flags are returned as false.

For a paused task, `canRelease=false` when the current schedule machine or
worker set differs from the open run. The read model returns
`RECOVERY_RESOURCE_CHANGE_REQUIRES_NEW_RUN`; changing the actual resource
identity is not presented as a normal resume.

## Insertion Lifecycle

```text
A RUNNING
  -> PAUSE A (machine held, actual workers released)
  -> PREPARE B (prepared run, no started_at)
  -> START B
  -> FINISH B
  -> RESUME A
```

If B is prepared but not started, cancellation:

1. ends the prepared attempt and preserves its run number;
2. cancels only B's bound release, schedule revision and resources;
3. leaves A paused with its machine hold;
4. returns B to a reschedulable state;
5. makes the next preparation allocate the next run number.

## Preservation Boundaries

- Split and merge operate only on unstarted tasks.
- Short close never decreases the original task target or customer demand.
- A shortfall remains a visible delivery obligation until a supplement or other
  completed task fulfills it.
- Shipment corrections preserve the original quantity and append the correction.
- Closure does not imply financial settlement or customer receipt.
- A terminal parent never causes automatic machine release, task rewrite or
  deletion of an anomalous open run.
