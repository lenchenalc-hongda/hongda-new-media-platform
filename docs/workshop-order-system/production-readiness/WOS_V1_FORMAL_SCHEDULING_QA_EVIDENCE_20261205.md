# WOS Formal Scheduling V1 QA Evidence

Date: 2026-12-05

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

Corrective migration:

`supabase/migrations/20261205130000_wos_v1_formal_scheduling_corrective.sql`

SHA-256:

`90350920575e266e5bdafeb50e30f0b20d228a96d63e363d9ae0f3c07c204c31`

Protected stop-write rollback:

`docs/workshop-order-system/production-readiness/sql/WOS_V1_FORMAL_SCHEDULING_ROLLBACK_NOT_AUTHORIZED.sql`

SHA-256:

`3a106d84a3d8726980cfbf16a28566b56c00acbc147eaf30e0d429416082fa9c`

Corrective empty-data rollback:

`docs/workshop-order-system/production-readiness/sql/WOS_V1_FORMAL_SCHEDULING_EMPTY_DATA_ROLLBACK_V2_NOT_AUTHORIZED.sql`

SHA-256:

`62bb1197300de985e75d933eeb591fec85122025e818a8f0fa13c5a1a9f3910d`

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
- 500-character acceptance notes survive both acceptance-only and published
  schedule invalidation; cancellation reason is stored separately.
- Worker deactivation-first rejects assignment; assignment/publish-first makes
  concurrent deactivation wait and then reject while an ACTIVE assignment
  exists.
- Empty-data rollback authorization guards and restoration pass.
- With-data rollback rejects without mutation.
- Data-retaining stop-write serializes behind in-flight writes and rejects
  queued/new writes, including a real `wos_v1_schedule_save_machine` RPC entry
  with unchanged machine/assignment/schedule fingerprints.
- Empty-data rollback V2 restores the shared write gate after stop-write,
  keeps the assignment worker-set guard, revokes formal scheduling mutations
  and removes the legacy start bypass.
- Upgrade from a PR #321-shaped schema with existing orders, assignment,
  images, Baseline, M2 receipt and START_RELEASE preserves the business
  fingerprint and stage read model.

## Hosted QA

QA project: `xulmpqaknlwqqculbsek`

Target migration ledger count: `2`

QA Preview project:

`hongda-wos-p00202-qa-preview`

Runtime environment binding:

`NEXT_PUBLIC_SUPABASE_URL=https://xulmpqaknlwqqculbsek.supabase.co`

Final functional-code deployment:

- Deployment:
  `dpl_7TsWnJWRReN6hpcD4iHwpjB8CgH4`
- Code SHA:
  `3fcf47e13b623bd8eba7fcd809e4a81dd5f71c00`
- Preview URL:
  `https://hongda-wos-p00202-qa-preview-r4psn48zj-lens-projects-3fc386bd.vercel.app`

Final exact-code smoke deployment:

- Deployment:
  `dpl_J61VPuAkiSx5p4JsmzPJxY9aVnCP`
- Code SHA:
  `d6cc74a88b26bd256f1184bfce66f46f02b75068`
- Preview URL:
  `https://hongda-wos-p00202-qa-preview-3a5hylds6-lens-projects-3fc386bd.vercel.app`

The `d6cc74a` change only aligned the expired-deep-link fallback tab with the
fallback order. It was smoke-tested on the exact deployment. The complete
double-account business flow was executed on `3fcf47e`, whose application code
is otherwise identical.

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
ORDER_A=a15d6b71-b90d-4dc5-b7b8-5e27fe20f937
ORDER_B=8dca0b8d-3b89-4dd8-b70a-0f0c7f09c157
MACHINE=d32cd828-5e5c-48bc-ac8d-92f54fd84696
```

Hosted RPC checks passed:

- Real `wos_v1_m2_action` transitions prepared both orders.
- Operator could not accept for scheduling.
- Manager accepted both orders.
- Operator saved synthetic machine configuration through the RPC.
- Operator machine configuration writes were separately verified as denied;
  only Manager/Admin save machine configuration.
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
- The 500-character acceptance note remained unchanged after invalidation, and
  a separate cancellation reason was recorded.
- Invalidation released all active reservations.
- Replacement verified image evidence was used to rerun M2, Manager reaccepted,
  and Operator republished with monotonically increasing revision history.

Hosted browser checks passed on the Preview above:

- Manager logged in and accepted the prepared `READINESS_CHECK` order through
  the order-detail UI.
- Operator logged in, opened the deep link, and published the formal schedule.
- Operator rescheduled the order; the UI retained the previous immutable
  revisions and displayed `SCHEDULED`.
- Reloading the page preserved `SCHEDULED`, the selected tab, order, machine,
  worker, date and time.
- Manual selection after an A deep link moved to B and stayed on B.
- Delayed A/B detail responses followed by rapid switching ended with the
  final UI operation target matching B.
- An expired/non-board `orderId` fell back to the first schedulable row, set the
  matching `已排产` tab, and still allowed manual selection.
- A Proof change invalidated the active schedule, set the order back to
  `WAITING_MATERIAL`, and released its active reservations.
- After M2 was repeated through the supported business RPC, Manager accepted
  again and Operator republished through the browser.
- Final database state has exactly one `CURRENT` revision, historical revisions
  preserved and active reservations for the new current revision only.

Responsive Hosted QA:

- 1280px: complete Manager acceptance, Operator publish/reschedule, recovery
  and rapid-switch flow.
- 390px: `clientWidth=390`, `scrollWidth=390`; key tabs, order list, schedule
  summary and form remained usable.
- 360px: `clientWidth=360`, `scrollWidth=360`; no horizontal overflow.

Temporary QA M2 execute grant used for the synthetic RPC path was revoked.
Final privilege check:

```ini
AUTHENTICATED_EXECUTE=false
ANON_EXECUTE=false
```

The QA Preview application write flags and branch-only feature flags were
closed to `false` after acceptance. The deployed immutable Preview remains
available as evidence. The QA Edge function secret still hashes to `false` for
`WOS_V1_EDGE_WRITES_ENABLED`; its fail-closed response remains active.

## Four-Table Advisor Review

The Supabase Advisor warning applies to the QA project
`xulmpqaknlwqqculbsek`. Direct privilege inspection for all four named tables
shows RLS disabled but zero effective `SELECT`, `INSERT`, `UPDATE` or `DELETE`
privileges for `PUBLIC`, `anon` and `authenticated`.

- No public views depend on the tables.
- The only related callable functions are the authorized operator business RPCs
  that use the runtime gate internally.
- No actual direct/indirect exposure was found, so no RLS change was applied and
  Production was not modified.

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

Hosted Preview browser verification was completed for the deployments listed
above. Local Chromium remains an additional pre-hosted check.

## Independent Review

First independent review found one P1 wrong-order submission race and five P2
issues. The second focused review of the corrective diff found one additional
P1: an expired `orderId` could repeatedly reclaim the selection after a user
chose another visible order. It was corrected with a tested pure selection
resolver, and the exact final deployment was smoke-tested.

All identified P0/P1 issues were corrected:

- Selected-order detail is cleared while loading and submission rechecks the
  selected order ID.
- A focused URL only drives selection once; missing order IDs fall back to the
  current tab's first visible order without trapping later manual selections.
- Final M2 receipt must match the current full specification digest.
- Active reservations block work-window rewrite.
- Order identity and mutation CAS responses are exact.
- Impossible calendar dates reject instead of normalizing.
- Sales can read machine configuration but not the workforce roster or notes.

A second review then found the cancelled-schedule republish collision. The
implementation now allocates `max(historical revision) + 1`, and PG17 directly
checks cancellation followed by republish. Final focused review found no P0 or
P1.

A final re-review of `d6cc74a` confirmed `P0=0`, `P1=0`. It also identified two
non-blocking P2 evidence improvements:

- Stop-write uses a real `wos_v1_schedule_save_machine` entry and the receipt /
  assignment triggers for the other write paths, rather than invoking every
  mutation RPC separately.
- Hosted browser results are recorded as deployment IDs, UI state, database
  state and screenshots rather than a stored Playwright transcript.

The stop-write -> empty-data rollback transition is now executed in the same
PG17 database (`enabled=false -> enabled=true`), removing the earlier P2 gap in
that specific recovery test.

## Production

```ini
PRODUCTION_SQL=NOT_EXECUTED
PRODUCTION_DEPLOYED=NO
PR_MERGED=NO
```
