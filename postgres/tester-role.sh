#!/usr/bin/env bash
# Gives manual testers a read-only PostgreSQL login for the whole backend
# database (pgweb at /db/ and database clients on the local profiles). The role
# is a member of the predefined pg_read_all_data role, so it can read every
# table and sequence in every schema (public, warehouse, payment, notification, delivery), including tables
# a service creates after this script has run, and it can change nothing:
# no write grants, and every transaction it starts is read-only. Idempotent.
#
# Environment: PGHOST, PGDATABASE, PGUSER and PGPASSWORD (superuser connection),
# TESTER_ROLE (role name, default tester) and TESTER_DB_PASSWORD.
set -euo pipefail

: "${PGHOST:?}" "${PGDATABASE:?}" "${PGUSER:?}" "${TESTER_DB_PASSWORD:?}"
TESTER_ROLE="${TESTER_ROLE:-tester}"

identifier='^[a-z_][a-z0-9_]{0,62}$'
if [[ ! "$TESTER_ROLE" =~ $identifier || "$TESTER_ROLE" == postgres || "$TESTER_ROLE" == pg_* ]]; then
  echo "TESTER_ROLE must be a lower-case SQL identifier other than postgres and pg_*" >&2
  exit 1
fi

for _ in $(seq 1 60); do
  pg_isready -q && break
  sleep 1
done

psql -v ON_ERROR_STOP=1 \
  -v role="$TESTER_ROLE" \
  -v role_password="$TESTER_DB_PASSWORD" \
  -v database="$PGDATABASE" <<'SQL'
-- The same lock as in service-role.sh, which explains it: the two one-shots start
-- in parallel. Held until this psql session ends.
SELECT pg_advisory_lock(hashtext('awesome-localstack:database-roles')) AS _lock \gset

SELECT NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'role') AS create_role \gset
\if :create_role
CREATE ROLE :"role" LOGIN;
\endif
ALTER ROLE :"role" WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'role_password';
ALTER ROLE :"role" SET default_transaction_read_only = on;
GRANT CONNECT ON DATABASE :"database" TO :"role";
GRANT pg_read_all_data TO :"role";
SQL

echo "read-only role $TESTER_ROLE is ready on $PGDATABASE"
