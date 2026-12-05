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

`70e60438da740326a073ebdae6d9ecff888d4ffbf1e1a86dc02458f0bd687862`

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
ORDER_A=33efadea-16c5-4204-911d-75a05c05118b
ORDER_B=edb50a05-0f35-4c04-b4e4-4b292ca7134b
MACHINE=eb6faf8b-fbee-4a36-b08c-b341c2dc023f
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

Temporary QA M2 execute grant used for the synthetic RPC path was revoked.
Final privilege check:

```ini
AUTHENTICATED_EXECUTE=false
ANON_EXECUTE=false
```

## Browser

Hosted Preview and 1280/390/360 Chromium browser verification remain required
before this PR can be marked ready for production release.

## Production

```ini
PRODUCTION_SQL=NOT_EXECUTED
PRODUCTION_DEPLOYED=NO
PR_MERGED=NO
```
