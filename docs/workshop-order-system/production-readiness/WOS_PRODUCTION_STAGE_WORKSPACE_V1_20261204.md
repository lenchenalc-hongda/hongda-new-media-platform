# WOS Production Stage Workspace V1

## Scope

This release adds the first-stage production-order workspace:

- Nine real filters: All plus eight workflow stages.
- One shared eight-stage presentation model.
- One shared keyboard-readable progress component.
- Server-side stage filtering, exact counts, search, delivery-date and
  manager/admin sales-owner filtering.
- Cursor pagination over the full authorized result set, not the loaded page.
- History-anchored stages for `NEEDS_INFORMATION` and `BLOCKED`.
- Shared presentation in workshop Inbox, office order list, manufacturing
  order overview and order detail.

It does not add scheduling, production start, output recording, completion,
shipment, close-order or any other business write.

## Fixed Base

`BASE_MASTER=f1f3cfa3284dbe1859765bdc1c32073820d54699`

## Migration

Forward:

`supabase/migrations/20261204180000_workshop_order_system_production_stage_workspace.sql`

`SHA256=9298e216d17605ecc0f65b1f77a8b48e6ee84f553a7b2902a031551b6cc080be`

Protected rollback:

`docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_NOT_AUTHORIZED.sql`

`SHA256=68d09e959efe240f67a3b276c51f780e6c91334525387d80afd666dd5df4eb4d`

The forward migration:

- Is read-only and transaction wrapped.
- Uses `SECURITY INVOKER`.
- Does not change tables, workflow status, business rows, base-table grants or
  RLS policies.
- Does not grant direct access to assignments, workers, manufacturing-project
  tables or any other restricted base table.

## Stage Semantics

`SUBMITTED` maps to 待接单.

`WORKSHOP_REVIEW` maps to 资料核对.

`WAITING_MATERIAL` and `READINESS_CHECK` map to 待物料.

`READY_TO_SCHEDULE` maps to 待排产.

`SCHEDULED` and `READY_TO_START` map to 待开工.

`IN_PRODUCTION` and `PAUSED` map to 生产中.

`PRODUCTION_COMPLETED` and `READY_FOR_SHIPMENT` map to 待出货.

`CLOSED` maps to 已完成.

`NEEDS_INFORMATION` and `BLOCKED` use the latest transition into the current
status. Missing or unrecognized history remains visible in All as
「阶段待确认」.

All excludes `DRAFT`, `CLOSED` and `CANCELLED`. Completed contains only
`CLOSED`. Cancelled records remain available in office/project history
queries.

## QA Evidence

- Local PG17: 16-status matrix, nine count buckets, history anchors, over-50
  cursor pagination, sales scope, cross-organization isolation, viewer and
  anonymous denial, read-only assertion and protected rollback.
- Hosted QA RPC: installed once, exact ACL checked, real Admin/Sales/Viewer/
  cross-organization role assertions passed.
- Browser QA: real QA admin login, nine filters, server-side stage changes,
  exact search, progress bars, 1280/390/360 viewports and no page-level
  horizontal overflow.
- Existing WOS Suite, Typecheck and production Build passed.

The browser screenshots are stored under:

- `output/playwright/wos-production-stage-v1-1280.png`
- `output/playwright/wos-production-stage-v1-390.png`
- `output/playwright/wos-production-stage-v1-360.png`

## Production Boundary

Production remains unchanged by this development task. A future release must
install the exact forward SHA above before merging/deploying code that calls
the new RPC. The rollback remains protected and is not authorized for
automatic execution.
