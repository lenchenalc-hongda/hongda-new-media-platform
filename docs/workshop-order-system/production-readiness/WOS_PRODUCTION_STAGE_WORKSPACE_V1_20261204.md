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

## Corrective Findings

Independent QA found three release-blocking defects in the initial stage
workspace implementation:

1. `wos_v1_production_stage_origins` and the origin lookup inside
   `wos_v1_production_order_workspace` treated an
   `NEEDS_INFORMATION -> NEEDS_INFORMATION` office-save history event as the
   latest origin. Saving a correction without resubmitting could therefore
   move an order to `UNKNOWN` and remove it from its real stage filter.
2. The frontend exception-origin allow-list included `PAUSED`, but the normal
   status map did not. `BLOCKED <- PAUSED` and
   `NEEDS_INFORMATION <- PAUSED` rendered as `阶段待确认` while SQL classified
   both as `PRODUCTION`.
3. The protected rollback used `<> 'yes'`. In a fresh database session the
   unset custom setting is `NULL`, so the denial branch did not execute.

The correction:

- Selects the latest real inbound transition using
  `history.previous_status IS DISTINCT FROM history.next_status`.
- Selects the latest inbound row before deciding whether its origin is valid,
  so a newer NULL, empty or unknown origin cannot fall back to older history.
- Uses one deterministic ordering in both SQL lookups:
  `created_at DESC, id DESC`.
- Consumes the workspace's `origin_status` in the list response, rather than
  fetching origins a second time after stage counts were computed.
- Gives exceptional origins a dedicated mapping with
  `PAUSED -> PRODUCTION` while retaining the direct-`PAUSED` branch and its
  pause-specific label.
- Uses `IS DISTINCT FROM 'yes'` for rollback authorization.

## Migrations

Original forward migration, unchanged:

`supabase/migrations/20261204180000_workshop_order_system_production_stage_workspace.sql`

`SHA256=9298e216d17605ecc0f65b1f77a8b48e6ee84f553a7b2902a031551b6cc080be`

Corrective forward migration:

`supabase/migrations/20261205100000_workshop_order_system_production_stage_origin_fix.sql`

`SHA256=a5c82cdcf6cdad4b9634d44b2e04c9ab4d44a2016062bf53679ce749ff3b0145`

Protected rollback:

`docs/workshop-order-system/production-readiness/sql/WOS_V1_PRODUCTION_STAGE_WORKSPACE_ROLLBACK_NOT_AUTHORIZED.sql`

`SHA256=31f2c7ed9513196be3b5776ed3a9014931c67e8562dee92c9b9e269c6694e1fe`

The original and corrective forward migrations:

- Are read-only and transaction wrapped.
- Use `SECURITY INVOKER` and a fixed empty `search_path`.
- Do not change tables, workflow status, business rows, base-table grants or
  RLS policies.
- Do not grant direct access to assignments, workers, manufacturing-project
  tables or any other restricted base table.

## Installation Order

Shared QA `xulmpqaknlwqqculbsek` already had the original migration. The
verified upgrade path was:

1. Verify the original migration record and installed functions.
2. Install the corrective migration once.
3. Verify both migration records occur exactly once.
4. Verify final function security, `search_path`, ACL and origin-selection
   source.

QA verification completed with:

- Original migration count: `1`.
- Corrective migration count: `1`.
- `wos_v1_production_order_workspace`,
  `wos_v1_production_stage_origins` and
  `wos_v1_production_stage_key`: `SECURITY INVOKER`.
- Final function configuration: fixed empty `search_path`.
- All three functions are `SECURITY INVOKER` with exact ACL checks.
- Both stage-reading functions contain the non-self-loop origin predicate.
- `authenticated`: `EXECUTE`; `anon`: no `EXECUTE`.

Production has not installed either migration. A future release must install
the original migration first and the corrective migration second, and verify
the resulting functions, before merging or deploying application code that
calls them.

## Stage Semantics

`SUBMITTED` maps to 待接单.

`WORKSHOP_REVIEW` maps to 资料核对.

`WAITING_MATERIAL` and `READINESS_CHECK` map to 待物料.

`READY_TO_SCHEDULE` maps to 待排产.

`SCHEDULED` and `READY_TO_START` map to 待开工.

`IN_PRODUCTION` and `PAUSED` map to 生产中.

`PRODUCTION_COMPLETED` and `READY_FOR_SHIPMENT` map to 待出货.

`CLOSED` maps to 已完成.

`NEEDS_INFORMATION` and `BLOCKED` use the latest real transition into the
current status. Missing, empty or unrecognized origins remain visible in All
as `阶段待确认`. A direct `PAUSED` order remains in 生产中 with its pause label.

All excludes `DRAFT`, `CLOSED` and `CANCELLED`. Completed contains only
`CLOSED`. Cancelled records remain available in office/project history
queries.

## QA Evidence

- Local PG17 fresh install: original migration then corrective migration,
  followed by the full assertion suite.
- Local PG17 upgrade/rollback: protected rollback denied for unset, empty and
  `no` authorization; target mismatch denied; explicit `yes` succeeded only
  in a disposable database; denial paths preserved functions and business
  data; success path preserved orders and status history.
- Hosted QA RPC: exact migration counts, final function properties, ACL,
  Admin/Sales scope, viewer denial, anonymous denial and cross-organization
  isolation passed.
- Real QA browser path: the existing synthetic order
  `08e85931-2e55-4c08-bdd8-9b42c501f215`
  (`QA-NONPROD-43a12974-bb25-4af3-93cf-83c26d6dc801`) was saved as an office
  correction without resubmission.
- After that save the order remained `NEEDS_INFORMATION`, version `5`,
  version label `V2`; its latest history row was the same-status
  `P2_OFFICE_SAVE_CORRECTION`, while the server returned
  `status_origin=WORKSHOP_REVIEW` and `stage_key=DOCUMENT_REVIEW`.
- The Inbox document-review search returned the order, the card showed
  `资料核对` and `资料退回 · 待补充`, and the progress bar reported
  `第 2 / 8 阶段`.
- Browser checks passed at 1280, 390 and 360 widths without page-level
  horizontal overflow.

The resubmit leg of that browser scenario is `NOT_EXECUTED`: after the version
increment the synthetic order had only one current image, so the existing
image-set guard prevented a safe resubmit. Resubmit behavior remains covered
by the HTTP contract and PG17 fixtures; it is not claimed as hosted browser
evidence for this intermediate-state correction.

The browser screenshots are stored under:

- `output/playwright/wos-stage-save-without-resubmit-1280.png`
- `output/playwright/wos-stage-save-without-resubmit-390.png`
- `output/playwright/wos-stage-save-without-resubmit-360.png`

## Production Boundary

Production remains unchanged by this development task. No Production SQL,
merge or deployment is authorized by this document. A release application
must use a new exact Owner authorization bound to the final PR HEAD, both
forward migration hashes and the updated rollback hash.

The rollback remains protected and is not authorized for automatic execution.
