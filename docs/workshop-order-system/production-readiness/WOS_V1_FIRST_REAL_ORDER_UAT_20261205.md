# WOS V1 First Real Order UAT

Status:
`READY_FOR_REAL_EMPLOYEE_UAT`

This document records production readiness only. It does not authorize Codex
to perform material confirmation, scheduling, release, production start,
reporting, shipment, or order closure.

## Verified Baseline

Verified read-only on 2026-12-05:

| Item | Value |
| --- | --- |
| Master | `a14fa26c92a298772bb6c0fa7f75aad615557dad` |
| Production deployment | `dpl_HTxH3yVFPfXuFu6B9HubZnKaUCji` / `READY` |
| Production domain | `https://www.hongdaprinting.tech` |
| Health Build SHA | `a14fa26c92a298772bb6c0fa7f75aad615557dad` |
| Production database | `amqpvxrurenevniilhtl` |
| Active Admin / Manager / Operator / Sales | `1 / 0 / 1 / 9` |
| Active workshop roster | 8 |

Manager is currently zero. The existing Admin is the authorized stand-in for
Manager-only actions. This must remain an explicit business delegation rather
than an automatic role upgrade.

## Real Order

| Item | Value |
| --- | --- |
| Order | `WOS-20261129-5D4ADC73FBDF` |
| Order ID | `12417c57-6b32-4f66-b5f9-6beb30366b8c` |
| Customer | 厦门灵溪山茗韵茶叶有限公司 |
| Project / product | AG铁片 / 股份款 |
| Workflow | `WAITING_MATERIAL` / V4 |
| Quantity | 3500 pieces |
| Planned ship date | 2026-12-06 |
| Split delivery | false; zero structured delivery batch rows |
| Task | `T1 / DRAFT / 3500` |
| Material ready | false |
| Task runs / releases / schedules | `0 / 0 / 0` |
| Image metadata | four `READY` records |
| Verified proof records | four, but all expired on 2026-11-29 |
| Baseline / M2 receipts | `0 / 0` |

The four required material rows are `INCOMING_MATERIAL`, `FILM`, `FIXTURE`,
and `SIGNED_SAMPLE`. All four require physical checks and currently have zero
arrival records. Existing images and expired proofs must not be treated as
current physical acceptance.

## Read-Only Production UI

The authenticated Production Admin session was checked without submitting any
business action:

- `/workshop-orders/inbox` returned the real order in the `待物料` stage and
  displayed `下一步：完成 M2 物料验收`.
- The real order detail displayed V1/v4, 3500 pieces, all four image categories,
  seven current material gaps, Manager release `未记录`, no current Baseline,
  and `canStart=false`.
- The current image Proof was displayed as `UNVERIFIED`; page text explicitly
  states that it must not be shown as passed.
- The current WOS home still displayed the stale `WOS V1 本地集成` and
  `受独立 QA Gate 限制` copy. The separate fix in this branch replaces those
  labels without changing permissions or routes.
- Browser console errors on the order detail page: zero.
- Horizontal overflow at 1280, 390, and 360 CSS pixels: zero.

## Employee Route

### Office / Sales

1. Open `/workshop-orders/production/projects`.
2. Locate and open the existing AG铁片 project and the real order.
3. Confirm customer, product, 3500 quantity, 2026-12-06 delivery requirement,
   material specification, packaging, and the four current image references.
4. Correct the existing order if business facts changed. Do not create a
   duplicate customer order.
5. Refresh the image Proof for the current version where required.
6. Complete Office signoff only after the real current images and
   specifications are confirmed.

### Workshop / Operator

1. Open `/workshop-orders/inbox`.
2. Locate `WOS-20261129-5D4ADC73FBDF` and confirm the displayed V4 details.
3. Use the M2 material workbench to record actual received quantities and
   physical checks for `INCOMING_MATERIAL`, `FILM`, `FIXTURE`, and
   `SIGNED_SAMPLE`.
4. Confirm the current images and signed sample against the physical order.
5. Do not treat a screenshot, old proof, partial delivery, or office statement
   as final material readiness.
6. Operator may perform authorized execution actions but must not perform
   Manager-only final readiness, release, insertion approval, short closure,
   or order close.

### Admin / Authorized Manager

1. Review the real material and signoff evidence.
2. Complete final readiness and Manager release only when the real four
   material checks and current visual baseline are present.
3. Open `/workshop-orders/schedule` and confirm machine, workers, and the China
   time window. Machine 19 is active at 50 pieces/hour with the existing six
   workday two-window configuration.
4. Keep `productionStarted=false` and `canStart=false` until the operator
   performs an eligible physical start.
5. Use `/workshop-orders/execution` for controlled task execution, reporting,
   short closure, shipment, and order close.

## UAT Record

Record each executed step with order, role, page, expected result, actual
result, timestamp, business record ID, result, evidence path, issue owner, and
whether production may continue.

| Step | Role | Expected | Initial status |
| --- | --- | --- | --- |
| Confirm real order and V4 content | Office/Sales | Customer, product, quantity and delivery facts match | NOT_EXECUTED |
| Refresh current image Proof | Office/Sales | Four current images have valid current-version Proof | NOT_EXECUTED |
| Office current-version signoff | Office/Sales | Office signoff recorded without starting production | NOT_EXECUTED |
| Record four material arrivals | Workshop/Operator | Actual quantities and physical checks recorded | NOT_EXECUTED |
| Workshop visual/material signoff | Workshop/Operator | Current images and signed sample confirmed | NOT_EXECUTED |
| Final readiness | Admin/Manager | Material-ready transaction succeeds only after all evidence | NOT_EXECUTED |
| Formal schedule | Admin/Manager | Machine, workers and China-time window saved | NOT_EXECUTED |
| Release | Admin/Manager | Release recorded; no production start yet | NOT_EXECUTED |
| Physical start | Operator | Task enters production with actual resources | NOT_EXECUTED |
| Report and refresh | Operator | Good/defect totals survive refresh | NOT_EXECUTED |
| Pause and resume | Operator | Machine hold and history remain correct | NOT_EXECUTED |
| Good allocation and shipment | Authorized employee | Allocated/shipped quantities do not exceed actual goods | NOT_EXECUTED |
| Short closure | Admin/Manager | Only authorized short closure is accepted | NOT_EXECUTED |
| Order close | Admin/Manager | Historical facts remain immutable | NOT_EXECUTED |

## Advisory Classification

| Finding | Classification | Decision |
| --- | --- | --- |
| Five trigger functions have direct `anon/authenticated` EXECUTE | P2 defense-in-depth, no direct callable business RPC because all return `trigger` | Minimal QA migration created and installed; Production remains unchanged |
| Five private WOS snapshot/gate tables have RLS disabled | P2 environment advisory; effective `anon/authenticated` DML is false | Do not enable RLS without a policy/access review |
| 57 policies call `auth.uid()` in a per-row form | P2 query-performance advisory | Track for performance work; no authorization bypass found |
| WOS Security Definer `search_path` | PASS | 163/163 WOS functions use an empty `search_path` |
| Auth leaked-password protection | Owner/security configuration review | Not changed in this run; no account configuration was modified |

## Controlled Fix Package

The only database change prepared in this branch is:

```text
supabase/migrations/20261205220000_wos_v1_trigger_execute_lockdown.sql
SHA-256: 36b3b75cacc7c6277e867232c937678709286321c687ef0fc74e13948f826a9d
QA: INSTALLED_ONCE
Production: NOT_INSTALLED
```

The migration only revokes direct EXECUTE from `PUBLIC`, `anon`, and
`authenticated` on the five trigger functions. It does not change tables,
policies, application RPCs, business rows, or trigger definitions.

## Release Blockers

The real order is not ready for production start. The current business blockers
are:

- no material arrival records for any of the four required material types;
- four image Proof records expired on 2026-11-29;
- no current visual Baseline;
- no M2 receipt;
- no formal schedule or release;
- no independent active Manager account.

## Production Boundary

```ini
PRODUCTION_CHANGES_AUTHORIZED=NO
PRODUCTION_BUSINESS_WRITE_EXECUTED=NO
PRODUCTION_STARTED=false
CAN_START=false
PRODUCTION_REAL_BUSINESS_E2E=NOT_EXECUTED
P0_OPEN=0
P1_OPEN=0
```
