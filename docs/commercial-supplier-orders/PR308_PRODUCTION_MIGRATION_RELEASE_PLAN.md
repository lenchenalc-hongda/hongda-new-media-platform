# PR #308 Production Migration Release Plan

Status: approval pending. No Production SQL has been executed.

## Fixed baseline

- Supabase project: `amqpvxrurenevniilhtl`
- PostgreSQL: 17.6
- Latest applied migration: `20261202160000_commercial_delivery_draft_actions`
- Missing supplier objects confirmed:
  - `public.commercial_supplier_order_drafts`
  - `public.commercial_supplier_orders`
  - `public.commercial_supplier_order_versions`
  - `public.save_supplier_order_version(uuid,uuid,integer,jsonb,bigint)`

## Reconciliation decision

Do not run `supabase db push --include-all`.

The remote migration history contains older remote-only timestamps that do not
map one-to-one to local filenames. Applying every missing local migration would
replay obsolete changes and could damage the current Production baseline.

Do not run `supabase migration repair` for the three 20261031 supplier
migrations. Those migrations were never applied to Production, and their
historical version-read RLS policy is intentionally not part of the new plan.

Production will receive one explicit forward sequence:

1. `20261202170000_commercial_supplier_order_foundation.sql`
   - SHA-256 `2a94f5e58cdc5fc622cbfeb18e0a94a1787e2f59825afb2c6657da73cb6bb8b4`
   - Creates the missing base tables, indexes, constraints, base writer,
     grants, immutable trigger, and final owner-scoped version RLS.
2. `20261202190000_commercial_supplier_management_v1.sql`
   - SHA-256 `2c19baa0066d8dccd0259daa13d3a8e56e57e73b1b5f42049420175550afa709`
   - Adds supplier masters, product and price history, line snapshots, storage,
     and the supplier-aware transactional writer.
3. `20261202200000_commercial_supplier_version_read_scope.sql`
   - SHA-256 `6d8e4c609f429dbd36a4791720a78f05194c79178daae5191ae16fb76a4044b5`
   - Reasserts the final owner/Admin/Manager version read policy.

The target migration history must contain exactly one row for each of these
three versions. A version is recorded only after its equivalent SQL has
actually succeeded. No history-only receipt may be inserted.

## Required preflight

- Confirm PR HEAD and all three file hashes against the approved release SHA set.
- Confirm Production latest migration is still `20261202160000`.
- Confirm the three supplier tables and base writer are absent.
- Confirm `organizations`, `profiles`, `storage.buckets`, and the current
  delivery-note migrations are present.
- Capture a current Production baseline fingerprint and a recoverable backup.
- Confirm no supplier data exists that could be overwritten.

Stop if any supplier object exists partially or the Production migration
baseline has changed.

## Required apply behavior

- Execute the three files in order without editing their contents.
- Each migration must run under the existing approved database execution
  mechanism with its SQL transaction and the matching migration-history receipt
  treated as one controlled release operation.
- Stop immediately on any SQL or history error.
- Do not continue to PR merge or Vercel release after a database failure.

## Required postflight

- Exactly one history row exists for versions 17:00, 19:00, and 20:00.
- All supplier tables, RPCs, indexes, constraints, triggers, RLS policies,
  table ACLs, function ACLs, and the private storage bucket exist.
- Anonymous and Viewer cannot read supplier versions.
- Another same-organization Sales user cannot read a non-owned order version.
- The order owner and same-organization Admin/Manager can read it.
- Existing delivery-note, CPC, quotation, WOS, organization, profile, and
  unrelated site data fingerprints are unchanged.
- No test supplier or production production-order records were created.

## Vercel environment plan

No feature variable is changed during migration preparation.

After Production SQL, protected PR merge, and Master CI succeed, create these
variables for the Production target only:

- `FEATURE_SUPPLIER_ORDERS=true`
- `SUPPLIER_ORDERS_PRODUCTION_APPROVED=true`
- `NEXT_PUBLIC_FEATURE_SUPPLIER_ORDERS=true`

Before creating them, recheck team-shared environment variables and remove or
scope any conflicting Preview/Development value. After creation, confirm the
three effective Production values, then rebuild/redeploy the exact final
Master SHA so `NEXT_PUBLIC_FEATURE_SUPPLIER_ORDERS` is compiled into the browser
bundle. Do not enable the server gate before the database is ready.

## Verification commands

The clean replay is implemented by:

```bash
bash tests/sql/run-commercial-supplier-production-baseline-pg17.sh
```

It starts from `20261202160000`, runs the Foundation migration, verifies its
standalone RLS/RPC/trigger behavior, then runs the supplier-aware migration and
final RLS migration and executes the complete supplier regression suite.
