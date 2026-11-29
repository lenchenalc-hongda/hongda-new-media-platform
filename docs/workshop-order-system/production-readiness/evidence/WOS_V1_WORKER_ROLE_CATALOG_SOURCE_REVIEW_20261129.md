# WOS V1 Worker Role Catalog Source Review

## Scope

Review of the owner-confirmed worker role expansion:

- add `WORKSHOP_SUPERVISOR`, `QC_SUPERVISOR`, and `QUALITY_INSPECTOR`;
- keep the existing four worker role codes unchanged;
- restrict active primary assignment to `MACHINE_OPERATOR`;
- verify role changes cannot invalidate an active primary assignment;
- preserve the data-retaining rollback path.

No order version, Proof, Baseline, Office/Workshop signoff, M2 receipt,
start-release, Storage, Edge, or login-account behavior is changed.

## Database review

- The role change is a transactional CHECK-constraint replacement with an
  explicit migration authorization guard.
- The migration fails if any existing active assignment already points to a
  non-machine-operator primary worker.
- `wos_v1_workshop_worker_save` retains its existing authentication, role,
  organization, idempotency, locking, deactivation, and immutable-audit logic.
- A primary-role trigger rejects non-machine-operator active primary workers.
- A worker-role trigger rejects demoting an active primary worker away from
  `MACHINE_OPERATOR`.
- Assignment save already locks selected worker rows `FOR SHARE`; worker save
  uses `FOR UPDATE`, so assignment and role/deactivation changes serialize.
- The rollback removes only the new role guards and restores the four-role
  catalog. It refuses to run while owner-confirmed extended-role rows exist and
  never deletes worker, event, assignment, or history data.
- No grant is added to `anon`, and no direct table write permission is added.

## Application review

- Request schemas accept only the seven explicit worker role codes.
- The roster editor displays all seven roles in Chinese.
- `PRODUCTION_WORKER` is displayed as `普工`; its code and meaning remain
  compatible.
- Primary-worker selection is filtered to active `MACHINE_OPERATOR` workers.
- All active roles remain available as assistants.
- The existing order version and signoff independence notices remain intact.

## Verification

- TypeScript check: PASS
- Full WOS contract suite: PASS
- Next.js production build: PASS
- PG17 expanded role catalog: PASS
- PG17 selective primary rejection: PASS
- PG17 active-primary demotion rejection: PASS
- PG17 two-session assignment/role-change race, both lock orders: PASS
- PG17 data-retaining role rollback and reinstall: PASS
- Existing assignment concurrency, idempotency, CAS, and deactivation races:
  PASS

## Findings

- P0: 0
- P1: 0
- Residual P2 before production use: the migration and the eight real employee
  records have not been written to Production because that requires the exact
  Owner release authorization.

## Conclusion

The source and isolated database changes are ready for one exact-HEAD
Production release decision. No production SQL has been installed and no real
employee row has been created in this review.
