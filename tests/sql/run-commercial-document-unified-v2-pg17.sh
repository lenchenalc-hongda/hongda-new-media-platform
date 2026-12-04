#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${PG17_IMAGE:-postgres:17-alpine}"
CONTAINER="${COMMERCIAL_DOCUMENT_UNIFIED_PG17_CONTAINER:-codex-commercial-document-unified-pg17-$$}"
DATABASE="wos_prod_bootstrap_ci"

fail() {
  printf 'COMMERCIAL_DOCUMENT_UNIFIED_PG17_FAILED=%s\n' "$1" >&2
  exit 1
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

[[ "$CONTAINER" =~ ^codex-commercial-document-unified-pg17-[A-Za-z0-9_.-]+$ ]] \
  || fail CONTAINER_NAME_NOT_OWNED

docker run -d \
  --name "$CONTAINER" \
  --network none \
  -v "$ROOT:/work:ro" \
  --label com.hongda.commercial-document-unified.pg17=true \
  -e POSTGRES_PASSWORD=postgres \
  "$IMAGE" >/dev/null

ready=0
stable_checks=0
for _ in {1..90}; do
  if docker exec "$CONTAINER" psql -X -U postgres -d postgres \
    -Atqc 'select 1' >/dev/null 2>&1
  then
    stable_checks=$((stable_checks + 1))
    if [[ "$stable_checks" -ge 3 ]]; then
      ready=1
      break
    fi
  else
    stable_checks=0
  fi
  sleep 1
done
if [[ "$ready" -ne 1 ]]; then
  docker logs --tail 80 "$CONTAINER" >&2 || true
  fail POSTGRES_NOT_READY
fi

psql_db() {
  docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
    -U postgres -d "$DATABASE" "$@"
}

docker exec "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
  -U postgres -d postgres -c "CREATE DATABASE $DATABASE" >/dev/null
psql_db -q -f /work/tests/sql/wos_production_bootstrap_fixture.sql
psql_db -q -1 -f /work/supabase/production-bootstrap/20261123_app_schema.sql
psql_db -q -f /work/supabase/migrations/20261202170000_commercial_supplier_order_foundation.sql
psql_db -q -f /work/supabase/migrations/20261202190000_commercial_supplier_management_v1.sql
psql_db -q -f /work/supabase/migrations/20261202200000_commercial_supplier_version_read_scope.sql
psql_db -q -f /work/supabase/migrations/20261203110000_commercial_supplier_order_lock_permissions.sql
psql_db -q -f /work/supabase/migrations/20261203120000_commercial_supplier_order_multi_locks.sql
psql_db -q -f /work/supabase/migrations/20261203140000_commercial_document_unified_v2.sql
psql_db -q -f /work/supabase/migrations/20261204100000_commercial_statement_amount_validation.sql
psql_db -q -f /work/supabase/migrations/20261204110000_commercial_statement_decimal_cents_fix.sql
psql_db -q -f /work/tests/sql/commercial-document-unified-v2-pg17-assertions.sql
psql_db -q -f /work/tests/sql/commercial-statement-amount-validation-pg17.sql
psql_db -q -f /work/tests/sql/commercial-statement-decimal-cents-fix-pg17.sql

echo 'COMMERCIAL_DOCUMENT_UNIFIED_V2_PG17=PASS'
echo 'MACHINE_CONTRACT_LIFECYCLE=PASS'
echo 'SUPPLIER_ORDER_LIFECYCLE=PASS'
echo 'STATEMENT_LIFECYCLE=PASS'
echo 'STATEMENT_AMOUNT_VALIDATION=PASS'
echo 'STATEMENT_DECIMAL_CENTS_FIX=PASS'
