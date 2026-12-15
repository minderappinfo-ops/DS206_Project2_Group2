#!/usr/bin/env bash
# Reads the SQL Server connection settings from sql_server_config.cfg and runs
# docker compose with them, so no password is written in docker-compose.yml.
#
# Usage (from the repository root):
#   ./docker/start.sh            # same as: up -d
#   ./docker/start.sh logs -f db-init
#   ./docker/start.sh down
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CFG_FILE="${SQL_SERVER_CONFIG:-${SCRIPT_DIR}/../sql_server_config.cfg}"

if [ ! -f "${CFG_FILE}" ]; then
    echo "ERROR: config file not found: ${CFG_FILE}" >&2
    exit 1
fi

# Prints the value of "key = value" from the [sql_server] section.
cfg_get() {
    awk -F'=' -v key="$1" '
        /^[[:space:]]*\[/ { in_section = ($0 ~ /^[[:space:]]*\[sql_server\]/) ; next }
        in_section {
            k = $1; gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
            if (k == key) {
                v = substr($0, index($0, "=") + 1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
                print v; exit
            }
        }' "${CFG_FILE}"
}

CFG_PASSWORD="$(cfg_get password)"
CFG_USER="$(cfg_get username)"
CFG_SERVER="$(cfg_get server)"     # e.g. localhost,1433

if [ -z "${CFG_PASSWORD}" ]; then
    echo "ERROR: 'password' is missing in the [sql_server] section of ${CFG_FILE}" >&2
    exit 1
fi

# An environment variable that is already set wins over the config file.
export MSSQL_SA_PASSWORD="${MSSQL_SA_PASSWORD:-${CFG_PASSWORD}}"
export MSSQL_USER="${MSSQL_USER:-${CFG_USER:-sa}}"
case "${CFG_SERVER}" in
    *,*) export MSSQL_PORT="${MSSQL_PORT:-${CFG_SERVER##*,}}" ;;
esac

if [ "$#" -eq 0 ]; then
    set -- up -d
fi

exec docker compose -f "${SCRIPT_DIR}/docker-compose.yml" "$@"
