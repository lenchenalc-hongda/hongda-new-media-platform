# WOS V1 Quantity and Long-Term Specification UX Readiness

Date: 2026-11-29

## Scope

- Base master: `8512b2e2423206c3ba893423da67a3886b63e010`
- Branch: `codex/wos-quantity-template-ux-20261129`
- Production deployment: not performed
- Production SQL: not installed
- Production business records: not modified
- Merged: no

## Business Contract

- `requested_quantity` is the customer order quantity.
- `incoming_material_quantity` is the agreed incoming quantity and is required
  for orders created after installation.
- The current single-batch contract is
  `current_batch_quantity = requested_quantity`.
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
- Repeating an unchanged save returns `NO_CHANGE` and does not create a new
  revision.
- `NO_CHANGE` requests are bound to their request ID and reject a different
  payload.
- Existing long-term revisions remain immutable and available.
- Quantity, incoming quantity, delivery date, images, and order version are not
  stored in the long-term specification template.

## SQL Safety

- Forward:
  `supabase/migrations/20261129200000_wos_v1_incoming_material_and_spec_ux.sql`
- Rollback:
  `docs/workshop-order-system/production-readiness/sql/WOS_V1_INCOMING_MATERIAL_AND_SPEC_UX_ROLLBACK_NOT_AUTHORIZED.sql`
- Forward SHA-256:
  `8e43ccba38bb1ca77c54b02591de06b46881fb50f97a2a3c3ec0872e1770861e`
- Rollback SHA-256:
  `1f9d8e08aa07ac1805ff9a69734e75b243ce9a5bc13549c96cda96674fcad634`
- The Forward SQL requires transaction-local authorization:
  `wos_v1.incoming_material_migration_authorized=YES`.
- The rollback requires:
  `wos_v1.incoming_material_rollback_authorized=YES`.
- Rollback is blocked when any order contains a recorded incoming quantity.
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
- QA P2 gate scope PG17 suite: PASS
- `git diff --check`: PASS

The new PG17 suite verifies:

- unapproved Forward execution fails before schema changes
- incoming quantity persistence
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
- exact function and ACL restoration after rollback
- rollback blocking with retained data
- exact reinstall after a clean rollback

## Browser Evidence

- 1280px normal, yellow, red, and quantity-shortfall states captured.
- 390px yellow state captured.
- 360px red shortfall state captured.
- The local page intentionally does not expose authenticated WOS live records, so
  the long-term-template panel requires a real authenticated Vercel Preview
  session for visual acceptance.

## Open Release Gate

This branch is ready for Draft PR review only. Production migration, merge,
Preview promotion, and Production deployment require a separate Owner approval
bound to the final HEAD and file fingerprints.
