# Next-Phase Codex Prompt

Implement the first real post-readiness workflow bridge for HongdaOS WOS,
without expanding the scope of PR #321.

Repository:

`lenchenalc-hongda/hongda-new-media-platform`

Read the current master, WOS control issue, AGENTS files and the action matrix:

`docs/workshop-order-system/production-readiness/WOS_EIGHT_STAGE_ACTION_MATRIX_20261205.md`

## Goal

Implement a production-ready, non-production-tested formal scheduling flow:

`READY_TO_SCHEDULE -> SCHEDULED`

Do not implement production start, pause/resume, completion, shipment or close
in this task.

## Required Behavior

- Replace the fixture-only scheduling page as the source of truth with a real
  authorized read model for `READY_TO_SCHEDULE` and `SCHEDULED` orders.
- Add an atomic service-side RPC to publish one schedule revision with
  machine/resource, start/end time, timezone, shift and operator/producer
  context.
- Enforce capacity and overlapping-booking conflicts in the database, not
  only in the browser.
- Move exactly one order from `READY_TO_SCHEDULE` to `SCHEDULED` with CAS on
  `expected_version`.
- Require a caller-provided request ID and make retries idempotent. A replay
  with the same payload returns the original receipt; a conflicting payload
  fails closed.
- Append immutable scheduling history and status history. Never overwrite an
  earlier schedule revision silently.
- Preserve organization isolation, current proof/baseline validity, open
  blocker denial and existing Actor role rules.
- Keep viewer, anonymous and cross-organization callers denied.
- Keep direct base-table writes unavailable. Do not widen RLS merely to make
  the UI work.

## Explicit Non-Goals

- No start-production action.
- No change to `canStart=false`.
- No production write, Production SQL or deployment.
- No generic workflow status endpoint.
- No PR #321 read-only stage component rewrite.
- No synthetic Production order.

## Delivery

Use a new bounded branch and PR based on current master. Include:

- Read-only migration/forward migration and protected rollback where needed.
- PG17 fixture and concurrency tests.
- HTTP contract tests for validation, CAS, idempotency, role denial and
  organization denial.
- Hosted QA install and real RPC assertions.
- Browser QA at 1280, 390 and 360 widths using an explicitly synthetic QA
  order.
- Exact migration hashes, QA version, final HEAD, CI run and residual risks.

Stop before Production SQL, merge or deployment until a new exact Owner
authorization is provided.
