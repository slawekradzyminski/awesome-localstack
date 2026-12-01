#!/usr/bin/env bash
# Contract check of the PostgreSQL major upgrade (roles/postgres_major_upgrade,
# make ansible-postgres-major-upgrade) on a disposable Compose project:
#
# 1. PostgreSQL 16 with the real service roles (postgres/service-roles.sh),
#    backend-rs's migrated and seeded schema, and one table per service schema
#    owned by its role;
# 2. the deployed Compose file switches to PostgreSQL 19 on a new volume and the
#    real Ansible role moves the data (ansible/tests/postgres-major-upgrade.yml);
# 3. checks: the server is 19, the old volume still holds the 16 data, row
#    counts match, the service roles keep their passwords, ownership and
#    isolation, a rerun is a no-op, the plain-deploy guard refuses 16 and passes
#    19, and backend-rs starts on the new server with its seeded users.
#
# Needs Docker, ansible-playbook and python3. Uses no host ports.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OLD_IMAGE="postgres:16.14-bookworm@sha256:92620daddcd947f8d5ab5ba66e848702fe443d87fed30c4cea8e389fd78dfc55"
NEW_IMAGE="$(sed -n 's/^ *image: \(postgres:19[^ ]*\)$/\1/p' "$ROOT/docker-compose.server.yml" | head -1)"
BACKEND_IMAGE="$(sed -n 's/^ *image: \(slawekradzyminski\/backend-rs:[^ ]*\)$/\1/p' "$ROOT/lightweight-docker-compose.yml" | head -1)"
[ -n "$NEW_IMAGE" ] && [ -n "$BACKEND_IMAGE" ] || { echo "cannot read the pinned images" >&2; exit 1; }

PROJECT="pg-major-upgrade-test-$$"
FIXTURE="$(mktemp -d)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1 -- ${2:-}"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected '$3', got '$2'"; fi; }

compose() { docker compose -p "$PROJECT" -f "$FIXTURE/docker-compose.yml" "$@"; }
psql_new() { compose exec -T postgres psql -U postgres -tAc "$@"; }
cleanup() {
  status=$?
  [ "$status" -ne 0 ] && compose logs --no-color --tail=80 2>/dev/null || true
  compose down --volumes --remove-orphans >/dev/null 2>&1 || true
  docker run --rm -v "$FIXTURE:/f" alpine:3.22 rm -rf /f/backups >/dev/null 2>&1 || true
  rm -rf -- "$FIXTURE"
  exit "$status"
}
trap cleanup EXIT

write_compose() {  # image, data mount
  cat > "$FIXTURE/docker-compose.yml" <<EOF
services:
  postgres:
    image: $1
    environment:
      POSTGRES_DB: testdb
      POSTGRES_USER: postgres
      POSTGRES_PASSWORD: superuser-secret
    volumes:
      - $2
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U postgres -d testdb"]
      interval: 2s
      retries: 60
  postgres-roles:
    image: $1
    entrypoint: ["bash", "/scripts/service-roles.sh"]
    restart: "no"
    environment:
      PGHOST: postgres
      PGDATABASE: testdb
      PGUSER: postgres
      PGPASSWORD: superuser-secret
      WAREHOUSE_DB_PASSWORD: warehouse-secret
      PAYMENT_DB_PASSWORD: payment-secret
      NOTIFICATION_DB_PASSWORD: notification-secret
      DELIVERY_DB_PASSWORD: delivery-secret
    volumes:
      - $ROOT/postgres:/scripts:ro
    depends_on:
      postgres:
        condition: service_healthy
  aitesters-postgres:
    image: $1
    environment:
      POSTGRES_DB: aitesters
      POSTGRES_USER: aitesters
      POSTGRES_PASSWORD: sandbox-secret
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U aitesters -d aitesters"]
      interval: 2s
      retries: 60
  aitesters-postgres-roles:
    image: $1
    entrypoint: ["true"]
    restart: "no"
  backend:
    image: $BACKEND_IMAGE
    environment:
      SPRING_PROFILES_ACTIVE: local
      SPRING_DATASOURCE_URL: jdbc:postgresql://postgres:5432/testdb
      SPRING_DATASOURCE_USERNAME: postgres
      SPRING_DATASOURCE_PASSWORD: superuser-secret
      WAREHOUSE_URL: http://warehouse-service:4003
    depends_on:
      postgres:
        condition: service_healthy
    healthcheck:
      test: ["CMD", "bash", "-ec", "exec 3<>/dev/tcp/127.0.0.1/4001; printf 'GET /actuator/health HTTP/1.0\\\\r\\\\n\\\\r\\\\n' >&3; read -r _ s _ <&3; test \"\$\$s\" = 200"]
      interval: 2s
      retries: 90
volumes:
  postgres-data:
  postgres19-data:
EOF
}

echo "== PostgreSQL 16 with roles, backend-rs schema and service tables"
write_compose "$OLD_IMAGE" "postgres-data:/var/lib/postgresql/data"
compose up -d --wait --wait-timeout 300 postgres aitesters-postgres backend >/dev/null
compose run --rm postgres-roles >/dev/null
for role in warehouse payment notification delivery; do
  compose exec -T postgres psql -U postgres -d testdb -v ON_ERROR_STOP=1 -q -c "
    SET ROLE $role;
    CREATE TABLE $role.upgrade_fixture (id int PRIMARY KEY, note text);
    INSERT INTO $role.upgrade_fixture SELECT g, '$role-' || g FROM generate_series(1, 25) g;"
done
compose stop backend >/dev/null
old_users="$(compose exec -T postgres psql -U postgres -d testdb -tAc 'SELECT count(*) FROM app_user')"
old_tables="$(compose exec -T postgres psql -U postgres -d testdb -tAc 'SELECT count(*) FROM pg_stat_user_tables')"
[ "$old_users" -gt 0 ] && [ "$old_tables" -gt 30 ] || { echo "fixture is too small ($old_tables tables, $old_users users)" >&2; exit 1; }
echo "  fixture: $old_tables tables, $old_users users"

echo "== The deployed Compose file switches to PostgreSQL 19; the role moves the data"
write_compose "$NEW_IMAGE" "postgres19-data:/var/lib/postgresql"
run_role() {
  ANSIBLE_CONFIG="$ROOT/ansible/ansible.cfg" COMPOSE_PROJECT_NAME="$PROJECT" \
    ansible-playbook -i localhost, "$ROOT/ansible/tests/postgres-major-upgrade.yml" \
    -e "pg_upgrade_fixture=$FIXTURE" "$@"
}
if (cd "$ROOT/ansible" && run_role -e pg_upgrade_guard_only=true > "$FIXTURE/guard.log" 2>&1); then
  bad "a plain deploy is refused while 16 runs" "the guard passed"
else
  grep -q "Run make ansible-postgres-major-upgrade instead" "$FIXTURE/guard.log" \
    && ok "a plain deploy is refused while 16 runs" || { cat "$FIXTURE/guard.log"; bad "a plain deploy is refused while 16 runs"; }
fi
(cd "$ROOT/ansible" && run_role > "$FIXTURE/upgrade.log" 2>&1) || { cat "$FIXTURE/upgrade.log"; exit 1; }
grep -q "carried over to PostgreSQL 19" "$FIXTURE/upgrade.log" && ok "row counts compared by the role" || bad "row counts compared by the role"

echo "== Checks"
check "server major" "$(psql_new 'SHOW server_version_num' | cut -c1-2)" "19"
check "service tables restored" "$(psql_new 'SELECT count(*) FROM pg_stat_user_tables' -d testdb)" "$old_tables"
check "warehouse schema owner" "$(psql_new "SELECT nspowner::regrole FROM pg_namespace WHERE nspname='warehouse'" -d testdb)" "warehouse"
check "fixture owned by its role" "$(psql_new "SELECT tableowner FROM pg_tables WHERE schemaname='payment' AND tablename='upgrade_fixture'" -d testdb)" "payment"
for role in warehouse payment notification delivery; do
  got="$(compose exec -T -e PGPASSWORD="$role-secret" postgres psql -h 127.0.0.1 -U "$role" -d testdb -tAc "SELECT count(*) FROM $role.upgrade_fixture" 2>&1)"
  check "$role logs in with its old password and reads its table" "$got" "25"
done
denied="$(compose exec -T -e PGPASSWORD=warehouse-secret postgres psql -h 127.0.0.1 -U warehouse -d testdb -tAc 'SELECT count(*) FROM public.app_user' 2>&1 || true)"
case "$denied" in *"permission denied"*) ok "warehouse still cannot read public.app_user" ;; *) bad "warehouse still cannot read public.app_user" "$denied" ;; esac
old_volume="$(docker volume ls -q --filter "label=com.docker.compose.project=$PROJECT" --filter label=com.docker.compose.volume=postgres-data)"
check "old volume kept" "$(docker run --rm -v "$old_volume:/d:ro" alpine:3.22 cat /d/PG_VERSION)" "16"
dumps="$(docker run --rm -v "$FIXTURE:/f:ro" alpine:3.22 sh -c 'ls /f/backups/major-upgrade | wc -l')"
check "roles and testdb dumps kept" "$(echo "$dumps" | tr -d ' ')" "2"

(cd "$ROOT/ansible" && run_role > "$FIXTURE/rerun.log" 2>&1) || { cat "$FIXTURE/rerun.log"; exit 1; }
grep -q "PostgreSQL 19 already runs; nothing to upgrade" "$FIXTURE/rerun.log" && ok "rerun is a no-op" || bad "rerun is a no-op"
(cd "$ROOT/ansible" && run_role -e pg_upgrade_guard_only=true > "$FIXTURE/guard2.log" 2>&1) \
  && ok "a plain deploy passes the guard on 19" || { cat "$FIXTURE/guard2.log"; bad "a plain deploy passes the guard on 19"; }

compose up -d --wait --wait-timeout 300 backend >/dev/null && ok "backend-rs starts on PostgreSQL 19" || bad "backend-rs starts on PostgreSQL 19"
check "seeded users kept" "$(psql_new 'SELECT count(*) FROM app_user' -d testdb)" "$old_users"
signin="$(compose exec -T backend bash -ec 'exec 3<>/dev/tcp/127.0.0.1/4001; body="{\"username\":\"client\",\"password\":\"client\"}"; printf "POST /api/v1/users/signin HTTP/1.0\r\nContent-Type: application/json\r\nContent-Length: ${#body}\r\n\r\n%s" "$body" >&3; read -r _ s _ <&3; echo $s')"
check "seeded client signs in after the upgrade" "$signin" "200"

echo
echo "Result: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
