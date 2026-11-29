# Manufacturing Project Library Source Review

Date: 2026-11-29
Scope: uncommitted feature branch on base `d604b343d7df75acbc29ce7684ef9c5dda4c2278`

## Verdict

Repository/source review: PASS
Open P0: 0
Open P1: 0
Production installation: NOT AUTHORIZED

## Reviewed Boundaries

- CPC customer remains the customer authority.
- Legacy `project_id` is not repurposed.
- New order creation can use a confirmed manufacturing project without a CPC
  sales project.
- Project, variant, and spec status are checked in the database transaction.
- Product name, project name, and owner are derived from approved archive rows.
- Direct table access is revoked; RPC-only authenticated access is used.
- Sales visibility still depends on existing CPC customer access.
- Operator archive access is read-only; write RPCs reject operator.
- Viewer, anonymous, and cross-organization access fail closed.
- Spec revisions preserve history and use locked revision/CAS serialization.
- Event rows reject update/delete.
- Rollback refuses populated archives and restores the prior create-order
  function on an empty installation.
- Existing order, Proof, Baseline, M2 signoff, release, and start semantics were
  not modified by this feature.

## Verification Evidence

- TypeScript typecheck: PASS
- WOS unit/integration suite: PASS
- Production build: PASS
- PG17 installation and assertions: PASS
- Two-session specification CAS: PASS
- Populated rollback refusal: PASS
- Empty rollback exact function restoration: PASS
- Rollback reinstall: PASS
- Browser QA: 1280px, 390px, and 360px with zero page-level horizontal overflow.

Screenshots are stored under:

`output/wos-manufacturing-project-library-20261129/`

## Residual Risk

- Existing pilot orders remain legacy until a separately verified archive-link
  decision is made.
- Historical Excel / production-sheet import execution is not included in this
  source change; only the controlled metadata and UI readiness are included.
- Production installation, Edge deployment, Vercel deployment, PR merge, and
  employee use require the next exact Owner Gate.
