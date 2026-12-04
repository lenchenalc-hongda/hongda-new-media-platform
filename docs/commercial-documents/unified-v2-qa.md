# Commercial Documents Unified V2 QA

## Release candidate

- Base master: `5f5c7ab386a6b7606e837857577161018901e913`
- Base migration: `supabase/migrations/20261203140000_commercial_document_unified_v2.sql`
- Base migration SHA-256: `409ae1bcd8496589330cfbd0c0f2de48c496c1c7feb93e01da0129e412d31e37`
- Follow-up migration: `supabase/migrations/20261204100000_commercial_statement_amount_validation.sql`
- Follow-up migration SHA-256: `8a5d33f1401eef513c21b63a641d3dc76f185f79d142d1dd3a71995bf2e04505`
- Decimal-cents fix: `supabase/migrations/20261204110000_commercial_statement_decimal_cents_fix.sql`
- Decimal-cents fix SHA-256: `ebfbad11315f2e59ebca97e502d8388b5ab5945b47b08704062673e48ccdc6bb`
- Production status: not installed, not merged, not deployed.

## Production read-only baseline

Verified against Supabase project `amqpvxrurenevniilhtl` before QA installation:

- Latest migration: `20261203120000`
- Confirmed quotes: `32`
- Confirmed quote versions: `51`
- Active quotation drafts: `15`
- Delivery notes: `1`
- Supplier orders: `0`
- Suppliers: `1`
- Supplier products: `6`
- Quote header fingerprint: `3ce72f9b8c99c9f18f4d5d9ff93e4dac`
- Quote version fingerprint: `378c958b7358ff574590968637b5d67b`
- Quotation draft fingerprint: `6c451318254192032e3ca760b55198e7`
- PR migrations installed: `false` for `20261203140000`, `20261204100000` and `20261204110000`
- Statement tables present: `false`

The source query reads the original quote and version rows directly. It does not copy or rewrite production quotations.

## Isolated QA installation

Installed only on Supabase project `xulmpqaknlwqqculbsek`:

- `20261203140000` migration history count: `1`
- `20261204100000` migration history count: `1`
- `20261204110000` migration history count: `1`
- RLS enabled: quotation/order event tables and all four statement tables
- Existing QA data before and after: quotes `1`, versions `1`, active drafts `3`, supplier orders `22`
- Old authenticated supplier RPC execution: revoked
- New transactional supplier issue RPC execution: granted
- Statement computed-total helper, issue RPC validation and version INSERT trigger: installed

## Verification

Passed:

- `pnpm typecheck`
- `pnpm next build`
- bundle secret audit
- CI smoke suites
- commercial quotation, delivery, supplier-order, catalog, image and Operator permission unit tests
- Chromium PDF fixtures for 14 Chinese/English quotation variants, delivery notes and three-lock supplier orders
- PG17 replay from the production supplier baseline through the new migration
- PG17 machine contract, supplier order and statement V1 -> return-to-draft -> V2 -> logical-delete lifecycles
- PG17 owner, admin, viewer and cross-organization read scopes
- 60-row Chromium PDF output: 5 A4 pages, no blank pages, repeated table headings
- PG17 statement amount validation: forged total rejected, transaction rolled back, draft remains active and no formal version is written
- PG17 statement amount edge cases: valid negative closing balance, half-cent rounding, invalid quantity and safe-integer overflow
- Direct Supabase RPC test on isolated QA: forged total denied; valid negative balance issued
- Decimal-cents parity with TypeScript `statementCents()` for integer, one-decimal, two-decimal and negative values
- Complete decimal statement `-1.5 + (1 × 10.5) - 0.5 = 850` cents through database calculation, RPC and version trigger
- QA decimal test: forged total rolled back, draft preserved, valid total issued one version and replay remained idempotent

PDF first-visible-content measurements at 150dpi:

- Chinese quotation: about `15.8mm`
- English quotation fixture: about `11.9-17.4mm`
- Machine contract: about `16.8mm`
- Delivery note: about `11.9-17.1mm`
- Supplier order with three locks: about `11.9-16.4mm`
- Statement: about `11.9-17.1mm`

## Hosted QA browser flows

Performed in Chromium against the branch app connected to the isolated QA database:

- Chinese quote autosave, reload, issue-before-print, return-to-draft and V2 issue
- English quote V1 and machine contract V1
- Delivery-note autosave, issue, return and V2
- Equipment supplier order with three independent 8-digit passwords, issue, return, password preservation and V2
- Statement autosave, issue, return and V2
- Unified draft/issued library, subtype search and logical deletion
- Chinese, English and machine-contract draft details
- Delivery-note, supplier-order and statement draft details
- Draft detail controls disabled with no client write request and no revision/timestamp change
- Quotation V1/V2/V3 switching and historical reprint without a new version
- Statement V1/V2 switching and historical reprint without a new version
- Delivery-note V1/V2 and supplier-order V1-V4 history selectors
- Fresh-tab browser console errors: `0`

No Production SQL, migration repair, feature flag change, merge or deployment was performed.

## Production release plan

Before a separately authorized production release:

1. Recheck the exact source HEAD and migration SHA-256.
2. Record a current production backup or verified recoverable restore point.
3. Requery production counts and fingerprints.
4. Install `20261203140000` after the current production migration baseline.
5. Install `20261204100000` immediately after `20261203140000`.
6. Install `20261204110000` immediately after `20261204100000`.
7. Recheck migration history, table/RLS/function/trigger state and unchanged business-data fingerprints.
8. Merge only the exact approved HEAD and wait for Master CI.
9. Deploy the resulting exact Master SHA and complete production read-only UAT.
