# WOS V1.1 Quantity, Material and Long-Term Specification UX Readiness

Date: 2026-11-30

## Scope

- Base master: `8512b2e2423206c3ba893423da67a3886b63e010`
- Branch: `codex/wos-quantity-template-ux-20261129`
- Production deployment: not performed
- Production SQL: not installed
- Production business records: not modified
- Merged: no
- Final branch HEAD, CI, Preview and fingerprints are appended after the
  reviewed commit; no Production approval is implied by this evidence.

## Business Contract

- `requested_quantity` is the customer order quantity.
- `incoming_material_quantity` is the agreed incoming quantity and is required
  for orders created after installation.
- The delivery plan is stored atomically in `wos_production_order_batches`.
- A single-batch order stores one batch whose quantity equals the total order
  quantity.
- A split order derives the first-batch quantity as
  `requested_quantity - sum(follow-up batches)`, requires at least one follow-up
  batch, enforces chronological dates, and stores each order version separately.
- The current batch quantity always equals the computed first batch quantity.
- Customer incoming material records quantity, date and status separately from
  the order quantity and current batch quantity.
- Film records quantity plus unit, date and status. Fixture and roller states are
  exclusive and conditional dates are validated by both browser and database.
- Roller defaults to not required and never changes the core M2 four-category
  material contract when not needed.
- The spare rate is derived only in the UI:
  `(incomingMaterialQuantity - requestedQuantity) / requestedQuantity * 100`.
- Rates at or above 3% are normal.
- Rates from 1.5% up to, but not including, 3% are yellow warnings.
- Rates below 1.5% are red warnings.
- The warning never changes WOS gates, readiness, signatures, release, start,
  or automatic-start behavior.

## Long-Term Specification Contract

- Long-term product specification revisions and order business versions remain
  independent.
- Applying or reloading a long-term template does not create a revision.
- Editing only the current order does not change the long-term template.
- Updating the long-term template requires an explicit operator action and a
  change reason.
- Updating an existing long-term template does not rebind the current order.
  The order keeps its reviewed revision until the user explicitly reloads it.
- A first confirmed specification for a new variant is bound to that new order
  so the order can proceed without duplicate entry.
- Repeating an unchanged save returns `NO_CHANGE` and does not create a new
  revision.
- `NO_CHANGE` requests are bound to their request ID and reject a different
  payload.
- Existing long-term revisions remain immutable and available.
- Quantity, incoming quantity, delivery date, images, and order version are not
  stored in the long-term specification template.
- The “接缝限距” field is absent from new-order input, required-field checks and
  create/correction payloads. The database column remains only for historical
  compatibility.
- Carton quantity and label marking rule are optional. Carton quantity can be
  cleared to `NULL` during an authorized Office correction.

## SQL Safety

- Forward:
  `supabase/migrations/20261129200000_wos_v1_incoming_material_and_spec_ux.sql`
- Rollback:
  `docs/workshop-order-system/production-readiness/sql/WOS_V1_INCOMING_MATERIAL_AND_SPEC_UX_ROLLBACK_NOT_AUTHORIZED.sql`
- Forward SHA-256:
  `cd891e33619927d200c83344378a778a1eaca5b33a3f48b102dd51d3ea174032`
- Rollback SHA-256:
  `314b80659a8ec5de86453647adfbaaf984111ad46d892efdf1dffef26760a14d`
- The Forward SQL requires transaction-local authorization:
  `wos_v1.incoming_material_migration_authorized=YES`.
- The rollback requires:
  `wos_v1.incoming_material_rollback_authorized=YES`.
- The batch table is immutable. Sales direct-read access is limited by a
  security-definer ownership predicate to the orders they created or own;
  Admin/Manager/Operator retain organization-scoped access.
- Additional image policies are limited to private `wos-private` objects,
  current order/version paths, Office roles and editable draft/revision states.
- Additional images use category `OTHER` and cannot become a fifth mandatory M2
  image.
- Rollback is blocked when any order contains recorded incoming/material data,
  any delivery batch, or any no-change correction receipt.
- Existing null incoming quantities remain null and produce the legacy digest,
  preserving existing M2 evidence compatibility.
- No Production SQL was installed or modified in this task.

## Automated Evidence

- `pnpm typecheck`: PASS
- Full `tests/unit/workshop-order-suite.test.ts`: PASS
- `pnpm build`: PASS
- New PG17 suite:
  `tests/sql/run-wos-v1-incoming-material-spec-ux-pg17.sh`: PASS
- Existing auto-order PG17 regression:
  `tests/sql/run-wos-v1-auto-order-business-version-pg17.sh`: PASS
- `git diff --check`: PASS

The new PG17 suite verifies:

- unapproved Forward execution fails before schema changes
- incoming quantity persistence
- split delivery creation and atomic batch persistence
- first-batch calculation and correction to the material/batch plan
- direct INSERT rejection when incoming quantity is absent
- direct INSERT rejection when batch quantity differs from order quantity
- JSON null rejection for create and correction
- create idempotency and request replay
- Office correction versioning and no-change request binding
- long-term specification `NO_CHANGE`
- same-request long-term specification replay
- different-request and same-request CAS conflict behavior
- legacy null incoming quantity detail reads
- legacy M2 digest compatibility
- Sales own-order batch read, same-organization foreign Sales denial, and
  Operator organization-scoped batch read under real PostgreSQL RLS
- additional private image registration/archive and proof removal
- exact function and ACL restoration after rollback
- rollback blocking with retained data
- exact reinstall after a clean rollback

## Browser Evidence

- 1280px full form, split-delivery plan, yellow spare-rate warning, fixture
  expected-date and roller conditional state captured.
- 390px and 360px split-delivery and material/roller states captured.
- Evidence directory:
  `docs/workshop-order-system/production-readiness/evidence/wos-v1.1-quantity-material-ux-20261130/`
- The local page intentionally does not expose authenticated WOS live records, so
  the long-term-template panel requires a real authenticated Vercel Preview
  session for visual acceptance.

## Open Release Gate

This branch is being finalized as Draft PR review/release-preparation only.
Production migration, merge, Preview promotion, and Production deployment
require a separate Owner approval bound to the final HEAD and file fingerprints.
