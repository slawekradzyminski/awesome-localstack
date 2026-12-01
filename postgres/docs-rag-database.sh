#!/usr/bin/env bash
# Entry point of the docs-rag-db one-shot in docker-compose.rag.yml (ADR 11): gives
# docs-rag its own database, `docs_rag`, owned by its own role, `docs_rag`, on the
# stack's PostgreSQL server. As the owner, the role creates the pg_trgm extension and
# its tables itself; other roles cannot connect to `docs_rag`. Idempotent: it runs
# before every docs-rag start.
#
# Environment: PGHOST, PGDATABASE and PGUSER/PGPASSWORD (superuser connection) and
# DOCS_RAG_DB_PASSWORD (the role's password).
set -euo pipefail

: "${PGHOST:?}" "${PGDATABASE:?}" "${PGUSER:?}" "${DOCS_RAG_DB_PASSWORD:?}"

for _ in $(seq 1 60); do
  pg_isready -q && break
  sleep 1
done

psql -v ON_ERROR_STOP=1 -v role_password="$DOCS_RAG_DB_PASSWORD" <<'SQL'
SELECT NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'docs_rag') AS create_role \gset
\if :create_role
CREATE ROLE docs_rag LOGIN;
\endif
ALTER ROLE docs_rag WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD :'role_password';

SELECT NOT EXISTS (SELECT FROM pg_database WHERE datname = 'docs_rag') AS create_database \gset
\if :create_database
CREATE DATABASE docs_rag OWNER docs_rag;
\endif
ALTER DATABASE docs_rag OWNER TO docs_rag;
REVOKE ALL ON DATABASE docs_rag FROM PUBLIC;
GRANT CONNECT, CREATE, TEMPORARY ON DATABASE docs_rag TO docs_rag;
SQL
echo "docs-rag database and role ready"
