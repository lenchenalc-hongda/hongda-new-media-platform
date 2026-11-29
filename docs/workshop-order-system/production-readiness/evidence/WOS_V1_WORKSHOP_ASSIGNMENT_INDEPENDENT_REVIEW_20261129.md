# WOS V1 Workshop Assignment Independent Review

## Verdict

- P0: 0
- P1: 0
- P2: 0 for source release readiness

## Reviewed surfaces

- `supabase/migrations/20261129110000_wos_workshop_worker_assignment.sql`
- `WOS_V1_WORKSHOP_ASSIGNMENT_ROLLBACK_NOT_AUTHORIZED.sql`
- `production-assignment-contract.ts`
- `production-assignment-handler.ts`
- `production-assignment-client.ts`
- `ProductionAssignmentPanel.tsx`
- Production and QA assignment API routes
- Inbox and Office integration points
- PG17 assignment assertions and rollback/reinstall test

## Security findings

- Worker, assignment, and history tables are not directly granted to
  `anon` or `authenticated`; all access is through reviewed RPCs.
- Every RPC derives the actor from `auth.uid()` and an active `profiles`
  row. Client-supplied role or profile IDs are not authorization inputs.
- Operator, Manager, and Admin are the only write roles. Sales is limited
  to owned-order read access. Viewer and cross-organization access fail
  closed.
- Worker and order references are checked against the actor's organization
  inside the same database transaction.
- Selected worker rows are locked in fixed UUID order with `FOR SHARE`, then
  rechecked for active state before the assignment write. Worker deactivation
  uses `FOR UPDATE` and rechecks active assignments under that lock.
- Request-ID advisory locks precede replay lookup. Same-ID retries serialize;
  identical payloads return `REPLAYED`, while changed payloads return an
  idempotency conflict.
- Assignment CAS uses an independent `assignment_revision`; assignment
  changes do not update `wos_production_orders.version`.
- Request IDs are fingerprinted and bound to the actor and order. A replay
  cannot return another payload or another organization's result.
- Assignment and worker audit rows have immutable update/delete triggers.
- Inactive workers cannot be selected. Deactivation is rejected while an
  active assignment still references the worker.
- Order version changes leave the old assignment as historical evidence
  and expose `REASSIGNMENT_REQUIRED` until the current version is confirmed.
- `READY_TO_START` assignment changes require a reason and do not rewrite
  the old Manager release receipt.
- The browser assignment loader aborts and ignores stale responses when the
  order version changes.
- Real two-session PG17 tests cover assignment-first and deactivation-first
  interleavings, same-request concurrent replay, same-request different
  payload conflict, and different-request CAS conflict.

## Regression findings

- The migration contains no `UPDATE` against `wos_production_orders`.
- No M2, Proof, Storage, Baseline, sign-off, or start-release RPC is
  replaced.
- The new tables are additive and the rollback preserves all rows.
- The rollback keeps both immutable-history triggers installed, so removing
  the business RPCs cannot turn audit evidence into mutable data.
- `productionStarted=false` and `canStart=false` remain explicit in the
  response contracts.

## QA evidence

- QA project: `xulmpqaknlwqqculbsek`
- Synthetic worker rows: 2
- Assignment rows: 2 active/superseded history rows
- Assignment history rows: 2
- Core business digest before/after assignment:
  `4d0a8da7c12becb740c56412971907d4917cd4308ae6688d2855c58ceefe76f1`
- Digest equality: PASS
- QA rollback/reinstall retained all three sets of rows

## Residual release notes

- No Production SQL was installed by this review.
- No Production deployment or PR merge is authorized by this artifact.
- Synthetic QA worker names are intentionally retained for QA evidence.

