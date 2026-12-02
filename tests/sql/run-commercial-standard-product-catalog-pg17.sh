#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${PG17_IMAGE:-postgres:17-alpine}"
CONTAINER="${STANDARD_PRODUCT_CATALOG_PG17_CONTAINER:-codex-standard-product-catalog-pg17-$$}"
DATABASE="wos_prod_bootstrap_ci"

fail() {
  printf 'COMMERCIAL_STANDARD_PRODUCT_CATALOG_PG17_FAILED=%s\n' "$1" >&2
  exit 1
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

[[ "$CONTAINER" =~ ^codex-standard-product-catalog-pg17-[A-Za-z0-9_.-]+$ ]] \
  || fail CONTAINER_NAME_NOT_OWNED

docker run -d \
  --name "$CONTAINER" \
  --network none \
  -v "$ROOT:/work:ro" \
  --label com.hongda.standard-product-catalog.pg17=true \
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

# Replay the reviewed Production baseline and the complete supplier chain.
psql_db -q -f /work/tests/sql/wos_production_bootstrap_fixture.sql
psql_db -q -1 -f /work/supabase/production-bootstrap/20261123_app_schema.sql
psql_db -q -f /work/supabase/migrations/20261201110000_commercial_delivery_notes.sql
psql_db -q -f /work/supabase/migrations/20261202110000_commercial_delivery_editable_document_no.sql
psql_db -q -f /work/supabase/migrations/20261202160000_commercial_delivery_draft_actions.sql
psql_db -q -f /work/tests/sql/commercial-supplier-production-baseline-prepare.sql
psql_db -q -f /work/supabase/migrations/20261202170000_commercial_supplier_order_foundation.sql
psql_db -q -f /work/supabase/migrations/20261202190000_commercial_supplier_management_v1.sql
psql_db -q -f /work/supabase/migrations/20261202200000_commercial_supplier_version_read_scope.sql
psql_db -q -f /work/tests/sql/commercial-supplier-management-pg17-assertions.sql

# New quotation V2 catalogue migration and focused assertions.
psql_db -q -f /work/supabase/migrations/20261202210000_commercial_quote_standard_product_catalog.sql
psql_db -q -f /work/tests/sql/commercial-standard-product-catalog-assertions.sql

echo 'COMMERCIAL_STANDARD_PRODUCT_CATALOG_PG17=PASS'
echo 'STANDARD_UNIT_DEFAULT_BLANK=PASS'
echo 'STANDARD_SALES_PRICE_HISTORY=PASS'
echo 'STANDARD_ADDON_CYCLE_GUARD=PASS'
echo 'STANDARD_CATALOG_COST_ISOLATION=PASS'
