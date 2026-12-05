# WOS V1 Batch Delivery QA Evidence

## Environment

```ini
QA_SUPABASE=xulmpqaknlwqqculbsek
PRODUCTION_SUPABASE=amqpvxrurenevniilhtl
PRODUCTION_CHANGED=NO
```

The synthetic QA orders and their tasks exist only in the QA project. No
Production order, worker, machine, task, shipment or report was created.

## Source And Migration

```ini
PR=324
BASE_MASTER=3836b6e53f86c0c005287413f44bb4a4df3822e8
MIGRATION=supabase/migrations/20261205160000_wos_v1_batch_delivery_production.sql
MIGRATION_SHA256=4010933fddadb5572f1a3385f3b97767bd311ba8b133333b9959bc5c2df0b2f9
QA_MIGRATION_COUNT=1
```

The exact final source head is recorded in PR #324 after the final QA follow-up
commit. A later head does not inherit an earlier release approval.

## Database Verification

```ini
NEW_TABLE_COUNT=21
NEW_TABLES_WITH_RLS=21/21
AUTHENTICATED_DIRECT_TABLE_SELECT=false
AUTHENTICATED_DIRECT_TABLE_INSERT=false
ANON_DIRECT_TABLE_SELECT=false
ANON_DIRECT_TABLE_INSERT=false
AUTHENTICATED_RPC_EXECUTE=true
ANON_RPC_EXECUTE=false
```

The role matrix, cross-organization denial, idempotency, order-version CAS,
worker activation lock, material over-consumption, schedule conflict,
short-close authorization, shipment over-allocation, insertion depth and parent
closure negative cases are executed by the PG17 suite.

## Hosted QA

Initial Hosted Preview:

```ini
SOURCE_HEAD=e20e98405abcae0773e9a842d70200550115dc31
DEPLOYMENT=dpl_EUj5XkkvzjZKDDAhzmEVaixkR3SR
STATE=READY
ACTOR=QA_MANAGER
```

Main synthetic order:

```ini
ORDER_ID=b1000000-0000-4000-8000-000000000001
ORDER_NUMBER=WOS-QA-BATCH-V1-20261205
DEMAND=3500
BATCHES=1000/1000/1500
TASKS=1000/1000/1500
NORMAL_COMPLETION=1000+1500
SHORT_COMPLETION=950
SUPPLEMENT=50
FINAL_GOOD=3500
FINAL_SHIPPED=3500
FINAL_OUTSTANDING=0
FINAL_STATE=CLOSED
```

Insertion synthetic order:

```ini
ORDER_ID=b1000000-0000-4000-8000-000000000002
ORDER_NUMBER=WOS-QA-INSERT-V1-20261205
ROOT_TASK=170
INSERTED_TASK=30
FLOW=PAUSE_A -> PREPARE_B -> START_B -> COMPLETE_B -> MANUAL_RESUME_A -> COMPLETE_A
FINAL_GOOD=200
FINAL_SHIPPED=200
FINAL_STATE=CLOSED
```

The insertion run exposed a UI defect: the prepared insertion ID was returned by
the server but not carried into the start field. The final source fixes this by
setting the identifier directly from the successful prepare response.

## Automated Gates

```ini
TYPECHECK=PASS
WOS_UNIT_SUITE=PASS
BUILD=PASS
PG17_FRESH=PASS
PG17_UPGRADE_WITH_RELEASED_DATA=PASS
PG17_FULL_BUSINESS_FLOW=PASS
```

The PG17 flow verifies:

- 3500 split into 1000, 1000 and 1500;
- material receipt and quota allocation;
- multi-window schedule preview and publish;
- normal completion;
- short close with an explicit 50-piece supplement;
- same-machine A/B/A insertion with manual root resume;
- partial and final shipment;
- aggregate close.

## Known QA Advisory

Supabase QA reports four pre-existing tables with RLS disabled:

```text
public.wos_auto_order_version_migration_snapshots
public.wos_manufacturing_migration_snapshots
public.wos_operator_optional_note_migration_snapshots
public.wos_operator_optional_note_runtime_gate
```

They are outside PR #324 and are not modified by this migration. Enabling RLS
without appropriate policies would block existing access, so the warning is
surfaced for Owner decisions rather than auto-remediated.

## Production Boundary

```ini
PRODUCTION_SQL=NOT_EXECUTED
PRODUCTION_DATA_CHANGED=NO
PR_MERGED=NO
PRODUCTION_DEPLOYED=NO
REAL_BUSINESS_E2E=NOT_EXECUTED
```
