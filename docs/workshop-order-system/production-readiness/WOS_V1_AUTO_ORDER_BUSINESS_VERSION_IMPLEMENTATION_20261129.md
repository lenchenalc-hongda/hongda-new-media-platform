# WOS V1 Automatic Order Number and Business Version

## Delivered

- Formal WOS order numbers are generated inside the database as
  `WOS-YYYYMMDD-XXXXXXXXXXXX` using Asia/Shanghai date and cryptographic UUID
  entropy.
- Client-supplied order numbers are accepted only for rolling-deploy
  compatibility and are ignored.
- Order numbers are immutable after insertion.
- Create retries and concurrent requests reuse the create receipt and generate
  distinct numbers without exposing an uncommitted number.
- New orders always start at business label `V1`.
- Office correction compares normalized database values before changing the
  business label.
- A no-op correction returns `NO_CHANGE` without a new production version.
- Multiple field and image changes in one correction produce one label bump.
- Workflow transitions and resubmits continue to increment the internal numeric
  transaction version without changing `version_label`.
- Office revision snapshots retain the legacy camelCase `versionLabel` field
  required by the existing Operator review transaction.
- Figure and closeout invalidation remains version-bound. A new production
  version cannot reuse old image proofs, baselines, signatures or release
  evidence.
- The M2 specification digest excludes numeric workflow version and proof
  refresh timestamps while retaining image IDs, content SHA-256, storage object
  identity and object version.

## Frontend

- Production employees no longer type an order number or production version.
- The production form shows read-only automatic identity and `V1`.
- The created database order number is displayed with a copy action.
- Interrupted draft recovery no longer searches by a client-entered order
  number. It matches the normalized payload and current create receipt state.
- The current create request ID, draft order ID and image IDs are held in
  tab-scoped `sessionStorage` for 24 hours so a refresh during image upload
  resumes the same order without creating another one.
- Office correction UI covers all supported production fields.
- Four replacement PNGs are hashed before a production version bump. Identical
  four-image hashes preserve the current version.

## Database

- Forward migration:
  `supabase/migrations/20261129193000_wos_v1_auto_order_business_version.sql`
- Rollback:
  `docs/workshop-order-system/production-readiness/sql/WOS_V1_AUTO_ORDER_BUSINESS_VERSION_ROLLBACK_NOT_AUTHORIZED.sql`
- The rollback captures exact prior function definitions and refuses if any
  production order was created or changed after migration.
- No Production database change is performed by this development package.

## Verification

- TypeScript check and WOS suite.
- PG17 create collision/retry, idempotency and two-session concurrent creation.
- PG17 no-change, multi-field single bump, image-only bump, CAS conflict and
  resubmit label stability.
- PG17 exact function rollback and populated-data rollback refusal.
- Existing manufacturing project, legacy order, image proof, baseline and M2
  compatibility tests remain green.
- Local Playwright checks at 1280px, 390px and 360px show no horizontal page
  overflow. Screenshots are stored under `output/playwright/`.
