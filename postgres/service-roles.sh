#!/usr/bin/env bash
# Entry point of the one-shot postgres-roles services: prepares the database
# role and schema of every service that shares the backend database
# (postgres/service-role.sh). Runs before every warehouse-, payment-,
# notification- and delivery-service start.
#
# Environment: PGHOST, PGDATABASE, PGUSER and PGPASSWORD (superuser connection),
# WAREHOUSE_DB_PASSWORD, PAYMENT_DB_PASSWORD and NOTIFICATION_DB_PASSWORD (role
# passwords), and DELIVERY_DB_PASSWORD where the stack runs delivery-service.
set -euo pipefail

: "${WAREHOUSE_DB_PASSWORD:?}" "${PAYMENT_DB_PASSWORD:?}" "${NOTIFICATION_DB_PASSWORD:?}"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SERVICE_ROLE=warehouse SERVICE_SCHEMA=warehouse SERVICE_DB_PASSWORD="$WAREHOUSE_DB_PASSWORD" \
  bash "$script_dir/service-role.sh"
SERVICE_ROLE=payment SERVICE_SCHEMA=payment SERVICE_DB_PASSWORD="$PAYMENT_DB_PASSWORD" \
  bash "$script_dir/service-role.sh"
SERVICE_ROLE=notification SERVICE_SCHEMA=notification SERVICE_DB_PASSWORD="$NOTIFICATION_DB_PASSWORD" \
  bash "$script_dir/service-role.sh"
# delivery-service is not part of every stack (the course compatibility stack runs
# without it), so its role is prepared only when a password is given. The server's
# deploy requires one (Ansible asserts delivery_postgres_password).
if [[ -n "${DELIVERY_DB_PASSWORD:-}" ]]; then
  SERVICE_ROLE=delivery SERVICE_SCHEMA=delivery SERVICE_DB_PASSWORD="$DELIVERY_DB_PASSWORD" \
    bash "$script_dir/service-role.sh"
fi
