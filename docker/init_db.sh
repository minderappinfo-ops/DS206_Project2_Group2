#!/usr/bin/env bash
set -euo pipefail

CFG_FILE="/init/sql_server_config.cfg"
CFG_USER="sa"
CFG_PASS=""

if [ -f "${CFG_FILE}" ]; then
    CFG_USER=$(awk -F'=' '/^username[[:space:]]*=/{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2}' "${CFG_FILE}")
    CFG_PASS=$(awk -F'=' '/^password[[:space:]]*=/{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2}' "${CFG_FILE}")
fi

HOST="${MSSQL_HOST:-sqlserver}"
USER="${MSSQL_USER:-${CFG_USER}}"
PASS="${MSSQL_SA_PASSWORD:-${CFG_PASS}}"

if [ -z "${PASS}" ]; then
    echo "ERROR: no SQL Server password: set MSSQL_SA_PASSWORD or the password in sql_server_config.cfg." >&2
    exit 1
fi

if [ -x "/opt/mssql-tools/bin/sqlcmd" ]; then
    SQLCMD="/opt/mssql-tools/bin/sqlcmd"
    EXTRA_FLAGS="-I"
elif [ -x "/opt/mssql-tools18/bin/sqlcmd" ]; then
    SQLCMD="/opt/mssql-tools18/bin/sqlcmd"
    EXTRA_FLAGS="-C -I"
else
    echo "ERROR: sqlcmd binary not found." >&2
    exit 1
fi

echo "Waiting for SQL Server at ${HOST}..."
for i in {1..30}; do
    if ${SQLCMD} -S "${HOST}" -U "${USER}" -P "${PASS}" ${EXTRA_FLAGS} -Q "SELECT 1" >/dev/null 2>&1; then
        echo "SQL Server is ready."
        break
    fi
    sleep 2
done

DDL_FILES=(
    "/infrastructure_initiation/dimensional_db_creation.sql"
    "/infrastructure_initiation/staging_raw_table_creation.sql"
    "/infrastructure_initiation/dimensional_db_table_creation.sql"
)

for ddl in "${DDL_FILES[@]}"; do
    echo "Executing ${ddl}..."
    ${SQLCMD} -S "${HOST}" -U "${USER}" -P "${PASS}" ${EXTRA_FLAGS} -b -i "${ddl}"
done

echo "ORDER_DDS initialization completed successfully."
