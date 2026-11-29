# Independent Technical and Safety Review

## Scope

Reviewed the automatic order number migration, office correction transaction,
version-label comparison, image hash preflight, workflow resubmit behavior,
M2 digest changes and rollback guard.

## Findings

- No client-controlled order number reaches the inserted WOS order.
- Order number uniqueness is still enforced by
  `UNIQUE (organization_id, order_number)`, with bounded retry.
- Create idempotency is bound to request ID, actor and normalized payload.
- Draft recovery stores only request/order/image UUIDs and selected project
  bindings in tab-scoped storage; it stores no credential, token or business
  secret.
- No-change correction performs no order mutation and no new production
  version.
- Field and image changes produce one business-label increment per correction.
- Internal workflow version and business production version remain separate.
- Workflow resubmit cannot change `version_label`.
- Revision snapshots retain the legacy `versionLabel` compatibility field used
  by the existing Operator review transaction.
- New-version image uploads still require trusted Storage bytes, object identity
  and Edge-issued Proof.
- Old image, baseline, signature and release evidence cannot silently become
  current for a new label.
- M2 digest no longer depends on numeric workflow version or Proof refresh time,
  but still changes when real field values, image SHA-256, object identity or
  object version changes.
- Rollback restores exact captured functions when no new business data exists
  and fails closed after any production-order mutation.
- No JWT validation weakening, direct table-write grant, role escalation,
  Production change, automatic start or PR merge is included.

## Result

- P0: 0
- P1 found in QA and fixed: 1; current P1: 0
- Residual P2: Production installation, employee browser smoke and release are
  outside this development authorization and require a separate exact-head gate.
