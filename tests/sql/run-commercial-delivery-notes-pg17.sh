#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${PG17_IMAGE:-postgres:17-alpine}"
CONTAINER="${COMMERCIAL_DELIVERY_PG17_CONTAINER:-codex-commercial-delivery-pg17-$$}"
DATABASE="wos_prod_bootstrap_ci"

fail() {
  printf 'COMMERCIAL_DELIVERY_NOTES_PG17_FAILED=%s\n' "$1" >&2
  exit 1
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

[[ "$CONTAINER" =~ ^codex-commercial-delivery-pg17-[A-Za-z0-9_.-]+$ ]] \
  || fail CONTAINER_NAME_NOT_OWNED

docker run -d \
  --name "$CONTAINER" \
  --network none \
  -v "$ROOT:/work:ro" \
  --label com.hongda.commercial-delivery.pg17=true \
  -e POSTGRES_PASSWORD=postgres \
  "$IMAGE" >/dev/null

for _ in {1..90}; do
  if docker exec "$CONTAINER" pg_isready -U postgres >/dev/null 2>&1; then break; fi
  sleep 1
done
docker exec "$CONTAINER" pg_isready -U postgres >/dev/null 2>&1 \
  || fail POSTGRES_NOT_READY

psql_db() {
  docker exec -i "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
    -U postgres -d "$DATABASE" "$@"
}

docker exec "$CONTAINER" psql -X -v ON_ERROR_STOP=1 \
  -U postgres -d postgres -c "CREATE DATABASE $DATABASE" >/dev/null
psql_db -q -f /work/tests/sql/wos_production_bootstrap_fixture.sql
psql_db -q -1 -f /work/supabase/production-bootstrap/20261123_app_schema.sql
psql_db -q -f /work/supabase/migrations/20261201110000_commercial_delivery_notes.sql
psql_db -q -f /work/supabase/migrations/20261202110000_commercial_delivery_editable_document_no.sql
psql_db -q -f /work/supabase/migrations/20261202160000_commercial_delivery_draft_actions.sql
psql_db -q -f /work/tests/sql/commercial-delivery-notes-pg17-assertions.sql
psql_db -q -f /work/tests/sql/commercial-delivery-notes-draft-actions-pg17-assertions.sql
psql_db -q -f /work/tests/sql/commercial-delivery-notes-concurrency-seed.sql

run_pair() {
  local mode="$1"
  psql_db -q -v "mode=$mode" -v "label=$mode-a" \
    -f /work/tests/sql/commercial-delivery-notes-concurrency-worker.sql &
  local first_pid=$!
  psql_db -q -v "mode=$mode" -v "label=$mode-b" \
    -f /work/tests/sql/commercial-delivery-notes-concurrency-worker.sql &
  local second_pid=$!
  wait "$first_pid"
  wait "$second_pid"
}

for mode in save-create save-conflict save-cas issue issue-conflict revise receipt void return reissue delete; do
  run_pair "$mode"
done
psql_db -q -f /work/tests/sql/commercial-delivery-notes-concurrency-assertions.sql

echo 'COMMERCIAL_DELIVERY_NOTES_PG17=PASS'
echo 'COMMERCIAL_DELIVERY_NOTES_TWO_SESSION_CONCURRENCY=PASS'
echo 'COMMERCIAL_DELIVERY_NOTES_NO_CLOUD_CONNECTION=PASS'
