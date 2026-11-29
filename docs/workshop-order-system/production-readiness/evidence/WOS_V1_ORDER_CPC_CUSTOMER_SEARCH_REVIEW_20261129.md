# WOS V1 Order CPC Customer Search Review

## Scope

Review of the production order customer/project integration:

- search existing CPC customers from `cpc_customer_references`;
- select only a real customer ID;
- load active, non-archived projects for the selected customer;
- bind `customerId`, `customerName`, `projectId`, `projectName`, and
  `projectOwnerProfileId` as one coherent selection;
- remove the duplicate bottom CPC selector from the production form.

## Source review

- Customer results are server-searched by keyword with a limit of 25.
- The new read-only route authenticates a real profile and restricts callers to
  the WOS office roles `admin`, `manager`, and `sales`.
- Every customer query is scoped to the caller's organization and filtered to
  `active` or `pending_review`.
- Project queries are scoped to both organization and selected customer, with
  `status=active` and `archived_at IS NULL`.
- Project owners are rechecked as active office profiles in the same
  organization.
- No service-role client, direct table write, RLS change, or database grant is
  introduced.
- Handwritten text is held only in the search input. The order draft receives a
  customer name and project name only after real CPC selections are made.
- Customer changes synchronously clear the previous project ID.
- `CREATE_ORDER` receives IDs and snapshots from the same `WosV1CpcSelection`.
- `ProductionOfficeWorkflow` rejects inconsistent names or IDs before its
  existing CREATE_ORDER transaction.
- The customer dropdown uses an abortable 280 ms search, monotonic request
  sequence guards, keyboard navigation, Escape, pointer/touch selection, and
  bounded scrolling.
- The independent Commercial Documents customer-options implementation is
  unchanged.

## Verification

- TypeScript check: PASS
- Full WOS contract suite: PASS
- Next.js production build: PASS
- Customer search API contract and malformed-response checks: PASS
- Customer selection and project filtering: PASS
- Customer switch clears project: PASS
- Keyboard Arrow/Enter and Escape: PASS
- 1280px screenshot: PASS
- 390px screenshot: PASS
- 360px screenshot: PASS
- No production SQL required.

## Findings

- P0: 0
- P1: 0
- Residual release condition: the source is ready for a new exact-HEAD PR and
  CI run; merge and Production deployment still require Owner action.
