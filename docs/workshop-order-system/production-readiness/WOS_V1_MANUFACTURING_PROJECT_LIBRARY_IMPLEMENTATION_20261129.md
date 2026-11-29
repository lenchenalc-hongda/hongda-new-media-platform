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

## Historical Data

No historical import path is exposed in the WOS user interface. The project
library starts from new WOS manufacturing projects created after release.

The current three pilot orders remain legacy CPC-linked WOS orders. They are
not backfilled, relabeled, or presented as imported manufacturing projects.

The initial implementation contains dormant source-metadata columns, but this
release does not expose or use an Excel, production-sheet, CPC-project, or
legacy-order import workflow.

## Cross-Customer Order Overview

`wos_v1_manufacturing_order_list(uuid,uuid,text,text,date,date,text,integer,integer)`
provides a bounded, searchable view across manufacturing orders in the current
organization. It excludes legacy WOS pilot orders that have no manufacturing
project link.

The overview supports customer/project/product/order-number search, status,
date range, and salesperson name. Order creation time is labeled separately
from submission time. No `created_at` value is represented as actual
production start or completion.

`wos_v1_manufacturing_order_get(uuid)` provides a shared read-only order detail
for authorized office users and operators. Sales access still requires current
CPC customer access, so another authorized salesperson can open a shared
manufacturing order without borrowing the original salesperson's identity.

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

An existing manufacturing project can be selected and reused by any office
user who can read the linked CPC customer. `owner_profile_id` is audit and
responsibility metadata, not a private-access boundary.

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
