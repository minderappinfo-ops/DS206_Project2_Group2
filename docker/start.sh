#!/usr/bin/env bash
# Starts the Group 2 SQL Server 2019 container and initializes ORDER_DDS.
#
# Security: the SA password lives ONLY in sql_server_config.cfg, which is
# git-ignored. On the first run this script creates that file from
# sql_server_config.cfg.example and generates a random strong password, so a
# fresh clone / downloaded zip works with no secret written in the repository.
# The Python pipeline (utils.load_db_config) reads the same file, so Docker and
# Python always use the same credentials.
#
# Usage (from the repository root):
#   ./docker/start.sh                    # same as: up -d  (start + run DDL)
#   ./docker/start.sh logs -f db-init    # watch the DDL initialization
#   ./docker/start.sh ps
#   ./docker/start.sh down               # stop (data kept)
#   ./docker/start.sh down -v            # stop and delete the database volume
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
CFG_FILE="${SQL_SERVER_CONFIG:-${REPO_DIR}/sql_server_config.cfg}"
CFG_TEMPLATE="${REPO_DIR}/sql_server_config.cfg.example"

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

# SQL Server password policy: >= 8 chars with upper, lower, digit and symbol.
generate_password() {
    local core
    core="$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 20)"
    printf 'Ds206#%sa9' "${core}"
}

if [ ! -f "${CFG_FILE}" ]; then
    if [ ! -f "${CFG_TEMPLATE}" ]; then
        echo "ERROR: neither ${CFG_FILE} nor ${CFG_TEMPLATE} exists." >&2
        exit 1
    fi
    cp "${CFG_TEMPLATE}" "${CFG_FILE}"
    echo "Created ${CFG_FILE} from the template (git-ignored)."
fi

CFG_PASSWORD="$(cfg_get password)"
if [ -z "${CFG_PASSWORD}" ] || [ "${CFG_PASSWORD}" = "CHANGE_ME" ]; then
    NEW_PASSWORD="$(generate_password)"
    TMP_FILE="$(mktemp)"
    awk -v pw="${NEW_PASSWORD}" '
        /^[[:space:]]*\[/ { in_section = ($0 ~ /^[[:space:]]*\[sql_server\]/) }
        in_section && /^[[:space:]]*password[[:space:]]*=/ { print "password = " pw; next }
        { print }' "${CFG_FILE}" > "${TMP_FILE}"
    mv "${TMP_FILE}" "${CFG_FILE}"
    CFG_PASSWORD="${NEW_PASSWORD}"
    echo "Generated a random SA password and stored it in ${CFG_FILE} (never printed, never committed)."
    echo "NOTE: if an old ds206 database volume exists, reset it once with: ./docker/start.sh down -v"
fi
chmod 600 "${CFG_FILE}" 2>/dev/null || true

CFG_USER="$(cfg_get username)"
CFG_SERVER="$(cfg_get server)"     # e.g. localhost,1433

# An environment variable that is already set wins over the config file.
export MSSQL_SA_PASSWORD="${MSSQL_SA_PASSWORD:-${CFG_PASSWORD}}"
export MSSQL_USER="${MSSQL_USER:-${CFG_USER:-sa}}"
case "${CFG_SERVER}" in
    *,*) export MSSQL_PORT="${MSSQL_PORT:-${CFG_SERVER##*,}}" ;;
esac

if [ "$#" -eq 0 ]; then
    set -- up -d
fi

# Docker Desktop ships "docker compose"; Colima/Linux setups may only have "docker-compose".
if docker compose version >/dev/null 2>&1; then
    exec docker compose -f "${SCRIPT_DIR}/docker-compose.yml" "$@"
elif command -v docker-compose >/dev/null 2>&1; then
    exec docker-compose -f "${SCRIPT_DIR}/docker-compose.yml" "$@"
else
    echo "ERROR: Docker Compose not found (install Docker Desktop, or: brew install docker-compose)." >&2
    exit 1
fi
