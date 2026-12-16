#!/usr/bin/env bash
# Usage: ./docker/start.sh [compose args]   (default: up -d)
# Creates sql_server_config.cfg from the template with a random password on first run.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
CFG_FILE="${SQL_SERVER_CONFIG:-${REPO_DIR}/sql_server_config.cfg}"
CFG_TEMPLATE="${REPO_DIR}/sql_server_config.cfg.example"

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

export MSSQL_SA_PASSWORD="${MSSQL_SA_PASSWORD:-${CFG_PASSWORD}}"
export MSSQL_USER="${MSSQL_USER:-${CFG_USER:-sa}}"
case "${CFG_SERVER}" in
    *,*) export MSSQL_PORT="${MSSQL_PORT:-${CFG_SERVER##*,}}" ;;
esac

if [ "$#" -eq 0 ]; then
    set -- up -d
fi

if docker compose version >/dev/null 2>&1; then
    exec docker compose -f "${SCRIPT_DIR}/docker-compose.yml" "$@"
elif command -v docker-compose >/dev/null 2>&1; then
    exec docker-compose -f "${SCRIPT_DIR}/docker-compose.yml" "$@"
else
    echo "ERROR: Docker Compose not found (install Docker Desktop, or: brew install docker-compose)." >&2
    exit 1
fi
