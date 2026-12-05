# WOS Formal Scheduling V1 QA Evidence

Date: 2026-12-05

Final source HEAD:

`3ea202eb1fe4d585a7aa54a89c0fefe6873be826`

CI run:

`47477773970 / SUCCESS`

## Scope

Implemented and verified:

`WAITING_MATERIAL -> READINESS_CHECK -> READY_TO_SCHEDULE -> SCHEDULED`

Manager/Admin scheduling acceptance, Operator/Manager/Admin publication and
reschedule, persisted machine/work-window configuration, immutable revisions,
resource reservations, request-id replay, evidence invalidation and UI
integration are included.

Not implemented:

- `SCHEDULED -> READY_TO_START`
- Actual production start
- Pause/resume, output, completion, shipment or close

## Artifacts

Forward migration:

`supabase/migrations/20261205113000_wos_v1_formal_scheduling.sql`

SHA-256:

`233de6d49b407c426c2f24e51e937c7d51cb35df2c4895bb0de49924eaf70f6c`

Protected stop-write rollback:

`docs/workshop-order-system/production-readiness/sql/WOS_V1_FORMAL_SCHEDULING_ROLLBACK_NOT_AUTHORIZED.sql`

SHA-256:

`3a106d84a3d8726980cfbf16a28566b56c00acbc147eaf30e0d429416082fa9c`

## PostgreSQL 17

Local runner:

`tests/sql/run-wos-v1-formal-scheduling-pg17.sh`

Passed:

- Fresh baseline and repeat-install compatibility.
- Manager accept; Operator accept denied.
- Operator publication; Sales/Viewer/Anonymous write denial.
- Cross-order machine conflict.
- Cross-order Worker conflict.
- Adjacent `[start,end)` interval allowed.
- Concurrent publication: exactly one winner.
- Strict request replay after order-version/state changes.
- Same request ID with a different payload rejected.
- Reschedule creates V2 and releases V1 resources.
- Evidence invalidation cancels the current revision and releases resources.
- M2 final receipt and current Baseline stay valid across pure scheduling
  transaction-version increments.
- Existing assignment remains current across pure scheduling version changes.
- Base scheduling tables deny direct authenticated SELECT.
- Legacy `READINESS_CHECK -> READY_TO_START` is blocked.

## Hosted QA

QA project: `xulmpqaknlwqqculbsek`

Target migration ledger count: `1`

Pre-existing QA baseline before installation:

```ini
ORDERS=151
ASSIGNMENTS=2
WORKERS=2
IMAGES=194
BASELINES=24
M2_RECEIPTS=6
START_RELEASES=1
ORDER_DIGEST=c0877d9dd938230427bad9c9e12913ab
```

The same pre-existing order digest was reproduced after installation and
synthetic QA activity, excluding rows numbered `QA-SCHEDULING-*`.

Successful synthetic path:

```ini
ORDER_A=b7b4cc65-1f14-4545-ac75-18ef19c58d18
ORDER_B=246ce956-2617-42d8-91dd-1b11f7c86838
MACHINE=46346b40-6d3d-44aa-b0fa-6c0f4c959d79
```

Hosted RPC checks passed:

- Real `wos_v1_m2_action` transitions prepared both orders.
- Operator could not accept for scheduling.
- Manager accepted both orders.
- Operator saved synthetic machine configuration through the RPC.
- Operator published Order A.
- Order B machine conflict was rejected without a half-write.
- Operator rescheduled Order A to immutable V2.
- Order B was published in the adjacent interval.
- Viewer and cross-organization Manager writes were denied.
- Proof evidence change invalidated Order A, cancelled V2 and released
  resources while Order B remained `SCHEDULED`.
- M2 final receipt digest did not change during pure scheduling steps.
- Existing assignment remained `CURRENT`.
- Full M2 specification digest is now required at scheduling acceptance.
- Sales receives machine configuration but no workforce roster or employee
  notes.
- Active machine reservations block work-window rewrite.

Temporary QA M2 execute grant used for the synthetic RPC path was revoked.
Final privilege check:

```ini
AUTHENTICATED_EXECUTE=false
ANON_EXECUTE=false
```

## Browser

Local Chromium connected to the isolated QA Supabase project:

- 1280: manager view loaded real machines and scheduled orders; a pending
  synthetic order was published through the UI, then rescheduled through the UI.
- 390 / 360: key controls remained usable and `scrollWidth === innerWidth`.
- Final schedule page console: zero errors and zero warnings.
- Published state displayed `已排产，等待开工放行`.
- Reschedule displayed the success receipt and produced an immutable next
  revision while keeping the previous revision.

Screenshots:

- `output/playwright/wos-formal-scheduling-1280.png`
- `output/playwright/wos-formal-scheduling-390.png`
- `output/playwright/wos-formal-scheduling-360.png`
- `output/playwright/wos-formal-scheduling-1280-viewport.png`
- `output/playwright/wos-formal-scheduling-390-viewport.png`
- `output/playwright/wos-formal-scheduling-360-viewport.png`

The GitHub QA Preview build was skipped by the project's Ignored Build Step.
Two manual Preview deployment attempts failed with
`api.vercel.com` connection timeouts. Hosted Preview browser verification is
therefore `NOT_EXECUTED`; the successful browser run above is local Chromium
against the hosted QA database.

## Independent Review

First independent review found one P1 wrong-order submission race and five P2
issues. All were corrected:

- Selected-order detail is cleared while loading and submission rechecks the
  selected order ID.
- Final M2 receipt must match the current full specification digest.
- Active reservations block work-window rewrite.
- Order identity and mutation CAS responses are exact.
- Impossible calendar dates reject instead of normalizing.
- Sales can read machine configuration but not the workforce roster or notes.

A second review then found the cancelled-schedule republish collision. The
implementation now allocates `max(historical revision) + 1`, and PG17 directly
checks cancellation followed by republish. Final focused review found no P0 or
P1.

## Production

```ini
PRODUCTION_SQL=NOT_EXECUTED
PRODUCTION_DEPLOYED=NO
PR_MERGED=NO
```
