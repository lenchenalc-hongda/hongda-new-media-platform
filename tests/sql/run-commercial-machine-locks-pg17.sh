#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${PG17_IMAGE:-postgres:17-alpine}"
CONTAINER="${SUPPLIER_MACHINE_LOCK_PG17_CONTAINER:-codex-supplier-machine-lock-pg17-$$}"
DATABASE="wos_prod_bootstrap_ci"

fail() {
  printf 'COMMERCIAL_MACHINE_LOCK_PG17_FAILED=%s\n' "$1" >&2
  exit 1
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

[[ "$CONTAINER" =~ ^codex-supplier-machine-lock-pg17-[A-Za-z0-9_.-]+$ ]] \
  || fail CONTAINER_NAME_NOT_OWNED

docker run -d \
  --name "$CONTAINER" \
  --network none \
  -v "$ROOT:/work:ro" \
  --label com.hongda.supplier-machine-lock.pg17=true \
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
psql_db -q -f /work/supabase/migrations/20261031110000_commercial_supplier_order_drafts.sql
psql_db -q -f /work/supabase/migrations/20261031120000_commercial_supplier_order_versions.sql
psql_db -q -f /work/supabase/migrations/20261031133000_commercial_supplier_order_rpc_hardening.sql
psql_db -q -f /work/supabase/migrations/20261202190000_commercial_supplier_management_v1.sql
psql_db -q -f /work/supabase/migrations/20261202200000_commercial_supplier_version_read_scope.sql
psql_db -q -f /work/supabase/migrations/20261203100000_commercial_supplier_machine_locks.sql
psql_db -q -f /work/tests/sql/commercial-machine-locks-pg17-assertions.sql

echo 'COMMERCIAL_MACHINE_LOCKS_PG17=PASS'
echo 'COMMERCIAL_MACHINE_LOCKS_RLS=PASS'
echo 'COMMERCIAL_MACHINE_LOCKS_PASSWORD_HISTORY=PASS'
echo 'COMMERCIAL_MACHINE_LOCKS_IDEMPOTENCY=PASS'
