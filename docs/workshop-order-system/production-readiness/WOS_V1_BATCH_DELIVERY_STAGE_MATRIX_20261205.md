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
| Create task | Non-closed parent order | Admin, Manager | `WAITING_MATERIAL` task |
| Receive material | Waiting material | Operator, Manager, Admin | Immutable arrival |
| Allocate material | Arrival has remaining quantity | Operator, Manager, Admin | Reserved task quota |
| Confirm task material | All lines covered and baseline current | Manager, Admin | `MATERIAL_READY` |
| Preview schedule | Material-ready task | Operator, Manager, Admin | Read-only conflict-checked plan |
| Publish schedule | Material-ready task | Operator, Manager, Admin | Immutable current revision |
| Release | Scheduled task | Manager, Admin | Active release, `RELEASED` |
| Start | Released with active release | Operator, Manager, Admin | Open run, `IN_PRODUCTION` |
| Pause | Running run | Operator, Manager, Admin | `PAUSED`, machine held |
| Resume | Paused root run | Operator, Manager, Admin | Existing run continues |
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

## Preservation Boundaries

- Split and merge operate only on unstarted tasks.
- Short close never decreases the original task target or customer demand.
- A shortfall remains a visible delivery obligation until a supplement or other
  completed task fulfills it.
- Shipment corrections preserve the original quantity and append the correction.
- Closure does not imply financial settlement or customer receipt.
