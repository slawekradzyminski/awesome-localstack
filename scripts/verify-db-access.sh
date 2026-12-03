#!/usr/bin/env bash
# Contract check of database access for manual testers: pgweb at /db/ through the
# gateway and the read-only tester login, on the local profiles (lightweight and
# full); the lightweight profile also publishes PostgreSQL on 127.0.0.1:15432.
#
# Static (no Docker, beyond `docker compose config`):
#   - production never mentions pgweb or the tester login (the server Compose file,
#     Ansible, the server gateway and edge configuration),
#   - on both local profiles pgweb publishes no port of its own, keeps --readonly,
#     --lock-session and --prefix=db, and connects as tester, not the superuser,
#   - the lightweight PostgreSQL port listens on 127.0.0.1 only.
#
# --live also starts postgres, the tester-role one-shot, pgweb and the gateway of
# the lightweight profile in its own Compose project and on its own host ports,
# and asserts that:
#   - tester reads a table created after the role (as a later migration would),
#   - tester cannot write, not even after SET default_transaction_read_only = off,
#   - postgres / postgres still logs in through the published port,
#   - pgweb answers a SELECT and refuses a DELETE, directly and through /db/,
#   - /db redirects to /db/ and the UI page loads through the gateway.
#
#   bash scripts/verify-db-access.sh          # static checks
#   bash scripts/verify-db-access.sh --live   # static checks and the live run
#
# Environment for --live: COMPOSE_PROJECT_NAME (default db-verify), DB_HOST_PORT
# (25432) and DB_VERIFY_GATEWAY_PORT (28081).
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

production=(docker-compose.server.yml ansible nginx/conf.d/app-gateway.conf nginx/conf.d/edge-gateway.conf)
if hits=$(grep -rnE 'pgweb|db-tester-role|tester-role\.sh|/db/' "${production[@]}" 2>/dev/null); then
  fail "database access for testers appears in production configuration:"$'\n'"$hits"
fi

service_json() {
  docker compose -f "$1" config --format json \
    | python3 -c 'import json, sys; print(json.dumps(json.load(sys.stdin)["services"].get(sys.argv[1])))' "$2"
}

for profile in lightweight-docker-compose.yml docker-compose.yml; do
  pgweb=$(service_json "$profile" pgweb)
  if [[ "$pgweb" == null ]]; then
    fail "$profile has no pgweb service"
    continue
  fi
  python3 - "$profile" "$pgweb" <<'PY' || failures=$((failures + 1))
import json, sys
profile, service = sys.argv[1], json.loads(sys.argv[2])
problems = []
command = service.get("command") or []
for flag in ("--readonly", "--lock-session", "--prefix=db"):
    if flag not in command:
        problems.append(f"pgweb must run with {flag}")
if service.get("ports"):
    problems.append("pgweb publishes a port; it is reached through the gateway at /db/ only")
url = (service.get("environment") or {}).get("PGWEB_DATABASE_URL", "")
if not url.startswith("postgres://tester:"):
    problems.append("pgweb must connect as the read-only tester, not the superuser")
if "db-tester-role" not in (service.get("depends_on") or {}):
    problems.append("pgweb must wait for the db-tester-role one-shot")
for problem in problems:
    print(f"FAIL: {profile}: {problem}", file=sys.stderr)
sys.exit(1 if problems else 0)
PY
done

postgres_ports=$(service_json lightweight-docker-compose.yml postgres \
  | python3 -c 'import json, sys; print("\n".join("%s %s" % (p.get("host_ip", ""), p.get("published", "")) for p in json.load(sys.stdin).get("ports") or []))')
[[ "$postgres_ports" == "127.0.0.1 15432" ]] \
  || fail "lightweight postgres must publish 127.0.0.1:15432 only, got: ${postgres_ports:-nothing}"

grep -qE '^[[:space:]]+location /db/' nginx/conf.d/lightweight-app-gateway.conf \
  || fail "the local gateway has no /db/ location for pgweb"

if [[ $failures -gt 0 ]]; then
  echo "$failures database access check(s) failed" >&2
  exit 1
fi
echo "database access: local profiles only, pgweb read-only as tester behind /db/, postgres on 127.0.0.1:15432"

[[ "${1:-}" == --live ]] || exit 0

export COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-db-verify}"
export DB_HOST_PORT="${DB_HOST_PORT:-25432}"
GATEWAY_PORT="${DB_VERIFY_GATEWAY_PORT:-28081}"
work="$(mktemp -d)"
cat > "$work/verify-ports.yml" <<EOF
services:
  gateway:
    ports: !override
      - "127.0.0.1:$GATEWAY_PORT:80"
EOF
compose=(docker compose -f lightweight-docker-compose.yml -f "$work/verify-ports.yml")
psql_image=$(service_json lightweight-docker-compose.yml postgres | python3 -c 'import json, sys; print(json.load(sys.stdin)["image"])')

cleanup() {
  result=$?
  if [[ $result -ne 0 ]]; then
    "${compose[@]}" ps --all || true
    "${compose[@]}" logs --no-color --tail=100 postgres db-tester-role pgweb gateway || true
  fi
  "${compose[@]}" down --volumes --remove-orphans >/dev/null 2>&1 || true
  rm -rf "$work"
  exit "$result"
}
trap cleanup EXIT

"${compose[@]}" up -d --wait --wait-timeout 180 postgres db-tester-role pgweb
# The gateway alone: its upstreams are resolved per request, so it starts without
# the backend and the frontend, and /db/ reaches pgweb.
"${compose[@]}" up -d --no-deps gateway

# Through the published port, as a tester's database client would connect.
host_psql() {
  local url="postgresql://$1@127.0.0.1:$DB_HOST_PORT/testdb"
  if command -v psql >/dev/null; then
    psql "$url" -v ON_ERROR_STOP=1 -Atc "$2"
  elif [[ "$(uname -s)" == Linux ]]; then
    # The port listens on the host's 127.0.0.1 only, which a bridged container cannot reach.
    docker run --rm --network host "$psql_image" psql "$url" -v ON_ERROR_STOP=1 -Atc "$2"
  else
    # Docker Desktop forwards host.docker.internal to the host's loopback.
    docker run --rm "$psql_image" \
      psql "postgresql://$1@host.docker.internal:$DB_HOST_PORT/testdb" -v ON_ERROR_STOP=1 -Atc "$2"
  fi
}

"${compose[@]}" exec -T postgres psql -U postgres -d testdb -v ON_ERROR_STOP=1 -q -c \
  "CREATE SCHEMA db_verify; CREATE TABLE db_verify.later (id int); INSERT INTO db_verify.later VALUES (42);"

[[ "$(host_psql tester:tester 'SELECT id FROM db_verify.later')" == 42 ]] \
  || { echo "FAIL: tester cannot read a table created after the role" >&2; exit 1; }
echo "tester reads a table created after the role"

if host_psql tester:tester 'INSERT INTO db_verify.later VALUES (1)' 2>/dev/null; then
  echo "FAIL: tester wrote a row" >&2; exit 1
fi
if host_psql tester:tester 'SET default_transaction_read_only = off; INSERT INTO db_verify.later VALUES (1)' 2>/dev/null; then
  echo "FAIL: tester wrote a row after turning read-only transactions off" >&2; exit 1
fi
echo "tester cannot write"

[[ "$(host_psql postgres:postgres 'SELECT current_user')" == postgres ]] \
  || { echo "FAIL: the superuser cannot log in through 127.0.0.1:$DB_HOST_PORT" >&2; exit 1; }
echo "postgres logs in through 127.0.0.1:$DB_HOST_PORT"

# pgweb directly (inside its container) and through the gateway.
direct_query() {
  "${compose[@]}" exec -T pgweb curl --silent http://127.0.0.1:8081/db/api/query --data-urlencode "query=$1"
}
gateway_query() {
  curl --silent "http://127.0.0.1:$GATEWAY_PORT/db/api/query" --data-urlencode "query=$1"
}
for route in direct gateway; do
  for _ in $(seq 1 15); do
    "${route}_query" 'SELECT 1' | grep -qF '"rows"' && break
    sleep 1
  done
  "${route}_query" 'SELECT id FROM db_verify.later' | grep -F '"rows":[[42]]' >/dev/null \
    || { echo "FAIL: pgweb ($route) did not answer the SELECT" >&2; exit 1; }
  "${route}_query" 'DELETE FROM db_verify.later' | grep -F 'not allowed in read-only mode' >/dev/null \
    || { echo "FAIL: pgweb ($route) did not refuse a DELETE" >&2; exit 1; }
done
[[ "$("${compose[@]}" exec -T postgres psql -U postgres -d testdb -Atc 'SELECT count(*) FROM db_verify.later')" == 1 ]] \
  || { echo "FAIL: the table changed" >&2; exit 1; }
echo "pgweb answers SELECT and refuses DELETE, directly and through /db/"

[[ "$(curl --silent --output /dev/null --write-out '%{http_code} %{redirect_url}' "http://127.0.0.1:$GATEWAY_PORT/db")" \
   == "301 http://127.0.0.1:$GATEWAY_PORT/db/" ]] \
  || { echo "FAIL: /db does not redirect to /db/" >&2; exit 1; }
curl --fail --silent --show-error "http://127.0.0.1:$GATEWAY_PORT/db/" | grep -qi 'pgweb' \
  || { echo "FAIL: the pgweb page does not load through the gateway" >&2; exit 1; }
echo "the pgweb UI loads at http://127.0.0.1:$GATEWAY_PORT/db/"
