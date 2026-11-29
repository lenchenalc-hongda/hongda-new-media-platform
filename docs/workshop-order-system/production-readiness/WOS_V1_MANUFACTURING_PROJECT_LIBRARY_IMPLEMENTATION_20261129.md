# WOS V1 Manufacturing Project Library

Date: 2026-11-29
Base master: `d604b343d7df75acbc29ce7684ef9c5dda4c2278`
Status: repository implementation complete, Production installation not authorized.

## Business Model

The production archive is independent from CPC sales projects:

```text
CPC customer
  -> manufacturing project
    -> product variant
      -> confirmed specification revision
        -> production order
```

`cpc_customer_references` remains the only customer source. The existing
`wos_production_orders.project_id` column continues to mean the legacy CPC
sales project. New manufacturing orders set `project_id = NULL` and use:

- `manufacturing_project_id`
- `manufacturing_variant_id`
- `manufacturing_spec_revision_id`

Existing orders are not backfilled or reinterpreted.

## Status Rules

Projects, variants, and specifications use explicit status:

- `DRAFT`: archive work in progress; not valid for order creation.
- `CONFIRMED`: verified and valid for order creation.
- `ARCHIVED` / `SUPERSEDED`: retained for history, not current ordering.

Creating a confirmed specification supersedes the previous confirmed revision.
The previous row remains readable and its business content is not rewritten.

## Specification Snapshot

An order stores its own text and quantity snapshot, including:

- material, surface treatment, pattern scope, seam tolerance, position;
- customer acceptance, packaging, carton quantity and label rules;
- material notes, film specification notes, and fixture notes.

Editing a current order does not update the long-term archive. Saving edited
form values as a new confirmed specification is an explicit operator action.

## Historical Import Readiness

Projects retain:

- `source_kind`
- `source_reference`
- `verification_status`
- `imported_by_profile_id`
- `imported_at`

Supported sources include existing WOS orders, legacy production records,
confirmed production sheets, Excel history, Owner-confirmed archives, and
other trusted records. Non-manual sources require a source reference. A
project cannot be confirmed while verification is pending or rejected.

The current three pilot orders are not automatically treated as a complete
enterprise history. Import remains a controlled future data operation.

## Authorization

Direct browser table access is revoked. Authenticated users access the archive
only through RPC-backed APIs with organization and CPC-customer checks.

- `admin`, `manager`: archive read/write in their organization.
- `sales`: read/write only for customers they may already read in CPC.
- `operator`: read-only archive and production-instruction access.
- `viewer`, anonymous, and cross-organization users: denied.

## Order Creation Contract

`wos_create_production_order(uuid,jsonb)` accepts both paths:

1. Manufacturing path: confirmed project, confirmed variant, confirmed spec.
2. Legacy path: active CPC project, retained only for compatibility.

The manufacturing path validates customer, organization, project, variant,
spec revision, product-name snapshot, and project owner. The database writes
the authoritative project name and owner; client-provided owner fields are not
trusted.

## Rollback

The rollback snapshot captures the prior `wos_create_production_order`
definition before replacement. Rollback is refused while any manufacturing
project, variant, specification, event, or linked order exists. On an empty
installation it restores the exact prior function definition and ACL, removes
the manufacturing columns/tables, and can be reinstalled.

Rollback file:

`docs/workshop-order-system/production-readiness/sql/WOS_V1_MANUFACTURING_PROJECT_LIBRARY_ROLLBACK_NOT_AUTHORIZED.sql`

## Safety

- Production SQL installation: not executed.
- Production data changes: not executed.
- New orders: not created.
- Business Gate: unchanged.
- `productionStarted=false`
- `canStart=false`
