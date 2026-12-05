# WOS Eight-Stage Action Matrix

This matrix describes the code and database capabilities present at PR #321's
stage-workspace baseline. A visible stage filter does not imply that the
business action which enters or leaves that stage already exists.

The detailed formal scheduling design is in:

`WOS_FORMAL_SCHEDULING_DESIGN_20261205.md`

## Current End-to-End Position

Implemented real business writes stop at:

`WAITING_MATERIAL -> READINESS_CHECK -> READY_TO_START`

The M2 flow records material and proof evidence and records a Manager/Admin
start-release authorization. It deliberately returns
`productionStarted=false` and `canStart=false`. There is no production-start
RPC or UI.

The scheduling page is a non-production fixture preview. It does not read or
write real order schedules. There are no implemented RPCs or UIs for formal
scheduling, production start, pause/resume, output recording, completion,
shipment or close-order transitions.

## Matrix

### 1. 待接单

- Workflow status: `SUBMITTED`.
- Enter: office creates and submits an order.
- Leave: Operator/Admin/Manager accepts it and moves to `WORKSHOP_REVIEW`, or
  returns it for information.
- Existing UI/API/RPC: workshop Inbox; WOS v1 action route;
  `wos_v1_operator_action` / QA counterpart; office submission flow.
- Implemented: create, submit, Inbox read, accept and return.
- Missing: no additional capability required for this stage.
- Guards: organization and role scope, CAS version, request idempotency,
  append-only status history.
- Acceptance: synthetic QA order submit, Inbox visibility, accept, stale
  version conflict and replay.

### 2. 资料核对

- Workflow statuses: `WORKSHOP_REVIEW`, plus
  `NEEDS_INFORMATION` anchored to this stage.
- Enter: accepted order, or office resubmits a corrected order.
- Leave: `REVIEW_DOCUMENTS` moves to `WAITING_MATERIAL`; return moves to
  `NEEDS_INFORMATION`; office save without resubmit remains
  `NEEDS_INFORMATION` at this stage.
- Existing UI/API/RPC: workshop actions, office revision panel, blocker and
  history reads, stage-origin RPC.
- Implemented: accept, document review, return with required reason, office
  save correction, resubmit, stage filtering and shared progress.
- Missing: no additional capability required for this stage.
- Guards: operator/admin/manager review roles; office ownership for sales;
  latest real inbound transition; same-status save excluded from origin;
  version and idempotency checks.
- Acceptance: PR #321 corrective browser path, HTTP contract and PG17
  intermediate-state fixtures.

### 3. 待物料

- Workflow statuses: `WAITING_MATERIAL`, `READINESS_CHECK`.
- Enter: document review completes.
- Leave: M2 records the required film, fixture, incoming material and signed
  sample evidence; dual visual-baseline confirmations and final readiness
  confirmation move the order to `READINESS_CHECK`; Manager/Admin release
  moves it to `READY_TO_START`.
- Existing UI/API/RPC: M2 workbench and routes;
  `wos_v1_m2_action`; `wos_v1_authorize_production_start`; assignment and
  proof/baseline read models.
- Implemented: M2 evidence, dual signoff, final readiness, start-release
  authorization, resource and proof guards.
- Missing: no formal `READY_TO_SCHEDULE` transition yet. The current release
  path deliberately moves from `READINESS_CHECK` to `READY_TO_START`.
- Guards: four-image current proof set, version-bound evidence, active roster,
  organization scope, open-blocker prohibition, CAS, request idempotency,
  Manager/Admin-only release.
- Acceptance: PG17 real RPC flow, hosted QA RPC/ACL checks, no automatic
  production start.

### 4. 待排产

- Workflow status: `READY_TO_SCHEDULE`.
- Enter: Manager/Admin accept the `READINESS_CHECK` order for scheduling via
  the future `wos_v1_accept_for_scheduling` RPC.
- Leave: a real scheduling action must move to `SCHEDULED`.
- Existing UI/API/RPC: `src/app/workshop-orders/schedule/page.tsx` and
  `WorkshopSchedulePreview` are fixture-only previews. No order schedule
  read/write RPC exists.
- Implemented: domain transition declaration and display mapping only.
- Missing: machine/date selection, capacity/conflict enforcement,
  persisted schedule revision, atomic `READY_TO_SCHEDULE -> SCHEDULED`
  command, audit/history, UI.
- Guards still required: current readiness/proof baseline, active resources,
  active organization workers, CAS, request idempotency, Manager/workshop
  authorization, no direct mutation of restricted base tables.
- Acceptance: real PG17 and hosted QA writes for new schedule, replay,
  stale-version conflict, capacity conflict, cross-organization denial,
  viewer/anonymous denial and read-after-refresh.
- Business sequence: M2 completion is not scheduling approval; scheduling is
  not Manager start release; Manager start release is not actual production
  start.

### 5. 待开工

- Workflow statuses: `SCHEDULED`, `READY_TO_START`.
- Enter: a schedule is published (`SCHEDULED`), or the existing M2/release
  flow authorizes start (`READY_TO_START`).
- Leave: a real start-production command must move to `IN_PRODUCTION`.
- Existing UI/API/RPC: assignment UI/RPC and M2 start-release exist. No
  start-production RPC or UI exists.
- Implemented: start eligibility presentation and M2 release authorization.
- Missing: final start checkpoint, actual start timestamp/actor, machine and
  shift binding, atomic `READY_TO_START -> IN_PRODUCTION`, UI.
- Guards: `canStart=false` today; manager release evidence; current proof
  baseline; no open blockers; primary producer and helpers; CAS and
  idempotency.
- Acceptance: real PG17 and hosted QA start flow, stale release denial,
  current-baseline invalidation denial, cross-organization denial, replay,
  no duplicate production start.

### 6. 生产中

- Workflow statuses: `IN_PRODUCTION`, `PAUSED`; exceptional
  `NEEDS_INFORMATION`/`BLOCKED` records inherit `PAUSED` origin when paused.
- Enter: real start-production command.
- Leave: pause, block, resume or production-complete commands.
- Existing UI/API/RPC: display mapping and progress only.
- Implemented: stage classification and direct-pause/exception-origin
  presentation.
- Missing: pause reason, resume, block/unblock, output/progress records,
  production-complete command, all write UIs and audit-backed RPCs.
- Guards: version/CAS, idempotency, actor/organization scope, immutable
  status history, proof baseline remains current, no stage display alone
  grants write access.
- Acceptance: PG17 and hosted QA for pause/resume/block/complete, replay,
  conflict, permissions and read-after-refresh.

### 7. 待出货

- Workflow statuses: `PRODUCTION_COMPLETED`, `READY_FOR_SHIPMENT`.
- Enter: production-complete command; then shipment readiness.
- Leave: `READY_FOR_SHIPMENT -> CLOSED`.
- Existing UI/API/RPC: display mapping only.
- Implemented: stage classification and progress.
- Missing: completion evidence, output quantity reconciliation, shipment
  readiness, delivery record, close-order command and UI.
- Guards: no completion without actual production records; no shipment
  without required QC/proof evidence; CAS, idempotency and organization
  scope.
- Acceptance: PG17/hosted QA for production completion, shipment readiness,
  close, stale version, duplicate commands and unauthorized roles.

### 8. 已完成

- Workflow status: `CLOSED`.
- Enter: authorized close-order transition from `READY_FOR_SHIPMENT`.
- Leave: none.
- Existing UI/API/RPC: completed-list read/display mapping only.
- Implemented: completed filter, counts and presentation.
- Missing: real close-order RPC/UI and final audit receipt.
- Guards: immutable completion/close history; no reopening through generic
  update paths; CAS and idempotency.
- Acceptance: PG17/hosted QA close flow, duplicate close, unauthorized close,
  history preservation and no resurrection.

## Recommended Next-Phase Order

1. Formal scheduling: `READY_TO_SCHEDULE -> SCHEDULED`. It is the first
   missing bridge and replaces the fixture-only scheduling page.
2. Formal start: `READY_TO_START -> IN_PRODUCTION`. It closes the existing
   M2 and Manager-release gap without changing release semantics.
3. Pause/resume/block: production exceptions require a truthful state history.
4. Completion: `IN_PRODUCTION -> PRODUCTION_COMPLETED`, including output
   evidence and quantity reconciliation.
5. Shipment readiness: `PRODUCTION_COMPLETED -> READY_FOR_SHIPMENT`.
6. Close order: `READY_FOR_SHIPMENT -> CLOSED`.

This order avoids showing a later-stage button before the prior state has a
real, auditable write path. Each step must ship as an atomic RPC plus a thin
UI adapter, with PG17, hosted QA, role/RLS, conflict, idempotency and replay
tests. No step should update the workflow status through a generic table
write.

## Current Production Safety Facts

- `canStart=false` is hard-coded in the current read/action responses.
- M2 start release returns `productionStarted=false` and `canStart=false`.
- The schedule page is explicitly a preview and must not be represented as
  formal scheduling.
- PR #321 adds read-only stage navigation and does not add any new production
  write.
