# Next-Phase Codex Prompt

Status: the formal scheduling scope in this document is implemented in PR
#322. Final hosted-QA, browser verification and a new exact Production
authorization remain pending. Future work starts at
`SCHEDULED -> READY_TO_START`.

Implement the first real formal-scheduling bridge for HongdaOS WOS without
changing the already released PR #321 stage-workspace behavior.

Repository:

`lenchenalc-hongda/hongda-new-media-platform`

Read:

- Current master and the WOS control issue.
- Repository `AGENTS.md` files.
- `WOS_EIGHT_STAGE_ACTION_MATRIX_20261205.md`.
- `WOS_FORMAL_SCHEDULING_DESIGN_20261205.md`.

## Goal

Implement these two atomic transitions:

`READINESS_CHECK -> READY_TO_SCHEDULE`

`READY_TO_SCHEDULE -> SCHEDULED`

The first action is Manager/Admin scheduling acceptance after M2 final
readiness. The second is Workshop Supervisor/Manager/Admin publication of a
real machine/person/time schedule.

Do not implement:

- `SCHEDULED -> READY_TO_START`.
- `READY_TO_START -> IN_PRODUCTION`.
- Pause/resume, output, completion, shipment or close.
- Any change that makes `canStart=true`.

## Required Data And RPC Design

Use immutable schedule revisions and normalized timezone handling:

- `wos_production_schedule_revisions`
- `wos_production_schedule_workers`

Implement atomic, service-side RPCs:

- `wos_v1_accept_for_scheduling`
- `wos_v1_publish_schedule_revision`
- a reschedule variant that requires `expected_schedule_revision`

Every RPC must enforce:

- Same organization and active actor.
- Manager/Admin for scheduling acceptance.
- Workshop Supervisor/Manager/Admin for schedule publication.
- Current order version CAS.
- Request ID idempotency.
- Expected schedule-revision CAS for reschedule.
- Current M2 proof-set and visual-baseline validity.
- No open blockers.
- Machine overlap rejection with an interval exclusion constraint or
  equivalent serialized database enforcement.
- Worker overlap rejection.
- Start before end, no past start, working-window and capacity checks.
- One `CURRENT` schedule revision per order.
- Append-only status and schedule history.
- No direct workflow status update endpoint.

## Compatibility

- Existing `READY_TO_START` orders remain visible and unchanged.
- Do not invent a schedule for legacy `READY_TO_START` orders.
- Preserve old `START_RELEASE` receipts.
- Keep `canStart=false`.
- Any schedule change must not silently preserve a future start release.
- A future image/proof/baseline invalidation must block or cancel scheduling.

## UI And API

Add a real Manager/Admin `受理排产` action on `READINESS_CHECK` in the order
detail/readiness surface.

Replace the fixture-only scheduling view with:

- Authorized real order read model.
- `READY_TO_SCHEDULE` and `SCHEDULED` filters.
- Machine/person/time selection.
- Visible conflict and capacity blockers.
- Publish and reschedule controls.
- 1280 / 390 / 360 layouts.

Add same-origin HTTP routes:

- `GET /api/workshop-orders/v1/scheduling?view=board`
- `GET /api/workshop-orders/v1/scheduling?view=order&orderId=...`
- `POST /api/workshop-orders/v1/scheduling`

## Verification

Run and document:

- Typecheck and Build.
- Full WOS Suite.
- PG17 fresh/upgrade tests.
- Real RPC role, ACL and RLS tests.
- Concurrency: one success and one conflict.
- Replay and conflicting replay.
- Machine and worker overlap denial.
- Proof/baseline invalidation denial.
- Legacy `READY_TO_START` compatibility.
- Hosted QA install and real RPC assertions.
- Browser QA at 1280, 390 and 360 using an explicitly synthetic QA order.
- The released PR #321 stage filters/progress regression.

Stop before Production SQL, merge or deployment until a new exact Owner
authorization is issued.
