# WOS V1 Workshop Review to Material Release Package

Date: 2026-12-01

## Scope

Adds the missing normal workshop workflow step:

`WORKSHOP_REVIEW -> WAITING_MATERIAL`

The action only confirms that the current order documents may enter material
preparation. It does not mark image Proof as verified, does not complete M2
material signoff, does not release production and does not start production.

The existing Office revision resubmission path keeps its dedicated
`REVIEW_CORRECTION` action.

## Base

`BASE_MASTER=4490453a7da7a9f0abaf353152b4eb509f61eeec`

## Production SQL

Forward:

`supabase/migrations/20261201090000_workshop_order_system_review_documents.sql`

`FORWARD_SHA256=3f02ea9ce04bdfc264850cff65a2292db6c8c699f056c0559807638b36b04225`

Rollback:

`docs/workshop-order-system/production-readiness/sql/WOS_V1_WORKSHOP_REVIEW_TO_MATERIAL_ROLLBACK_NOT_AUTHORIZED.sql`

`ROLLBACK_SHA256=74956aaca03ed1fe3a952ed60f681dd83cdf50f8b5951ad93bb660ac0bedbe6a`

Production installation is not authorized by this package. Any production
execution must be separately approved against the exact merged or PR HEAD and
these file fingerprints.

## Verification

- Typecheck: PASS
- Full WOS suite: PASS
- Next.js production build: PASS under the repository CI Node 20 contract
- Isolated PostgreSQL 17 transaction suite: PASS
- 1280px browser validation: PASS, no horizontal overflow
- 390px browser validation: PASS, no horizontal overflow
- 360px browser validation: PASS, no horizontal overflow

PG17 covers:

- normal `SUBMITTED -> WORKSHOP_REVIEW -> WAITING_MATERIAL`
- same-request replay
- same-request/different-content conflict
- stale expected-version conflict
- open document blocker rejection
- incomplete current image set rejection
- preserved `RETURN_FOR_INFORMATION` behavior
- Sales, Viewer and cross-organization rejection
- M2 and Manager release functions unchanged
- rollback refusal after any `REVIEW_DOCUMENTS` receipt or audit record
- clean-environment rollback restores the previous function and constraint

## Release Boundary

- Existing production order:
  `WOS-20261129-5D4ADC73FBDF`
- No production order was updated by this work.
- `productionStarted=false`
- `canStart=false`
- No production SQL, RLS, ACL, environment variable, secret, Edge function,
  user role or production deployment change was performed.
