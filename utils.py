from __future__ import annotations

import configparser
import os
import re
import uuid
from datetime import date, datetime
from pathlib import Path
from typing import Any, Mapping

PROJECT_ROOT = Path(__file__).resolve().parent
DEFAULT_CONFIG_PATH = PROJECT_ROOT / "sql_server_config.cfg"
CONFIG_SECTION = "sql_server"
REQUIRED_CONFIG_KEYS = ("driver", "server", "database", "username", "password")
PLACEHOLDER_PASSWORDS = {"", "CHANGE_ME"}

ENV_OVERRIDES = {
    "ODBC_DRIVER": "driver",
    "MSSQL_DATABASE": "database",
    "MSSQL_USER": "username",
    "MSSQL_SA_PASSWORD": "password",
}

_IDENTIFIER_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_PLACEHOLDER_RE = re.compile(r"\{([A-Za-z_][A-Za-z0-9_]*)\}")


def generate_execution_id() -> str:
    return str(uuid.uuid4())


def load_db_config(config_path: str | os.PathLike | None = None,
                   section: str = CONFIG_SECTION) -> dict[str, str]:
    path = Path(config_path or os.environ.get("SQL_SERVER_CONFIG") or DEFAULT_CONFIG_PATH)
    if not path.is_file():
        raise FileNotFoundError(
            f"Database config not found: {path}. Run ./docker/start.sh once (it creates the file) "
            f"or copy sql_server_config.cfg.example to sql_server_config.cfg."
        )

    parser = configparser.ConfigParser()
    text = path.read_text(encoding="utf-8")
    if not text.strip():
        raise ValueError(f"Database config file is empty: {path}")
    parser.read_string(text)
    if not parser.has_section(section):
        raise ValueError(f"Section [{section}] not found in {path}")

    cfg = {key: value.strip() for key, value in parser.items(section)}

    for env_name, key in ENV_OVERRIDES.items():
        if os.environ.get(env_name):
            cfg[key] = os.environ[env_name]
    host = os.environ.get("MSSQL_HOST")
    port = os.environ.get("MSSQL_PORT")
    if host or port:
        current_host, _, current_port = cfg.get("server", "localhost,1433").partition(",")
        cfg["server"] = f"{host or current_host},{port or current_port or '1433'}"

    missing = [key for key in REQUIRED_CONFIG_KEYS if not cfg.get(key)]
    if missing:
        raise ValueError(f"Missing required config value(s) {missing} in [{section}] of {path}")
    if cfg["password"] in PLACEHOLDER_PASSWORDS:
        raise ValueError(
            "The password in the config is still the template placeholder. "
            "Run ./docker/start.sh to generate one, or set MSSQL_SA_PASSWORD."
        )
    return cfg


def build_connection_string(cfg: Mapping[str, str], database: str | None = None) -> str:
    if not cfg:
        raise ValueError("Empty database config")
    parts = [
        f"DRIVER={{{cfg['driver']}}}",
        f"SERVER={cfg['server']}",
        f"DATABASE={database or cfg['database']}",
        f"UID={cfg['username']}",
        f"PWD={{{cfg['password']}}}",
    ]
    if str(cfg.get("encrypt", "")).strip():
        parts.append(f"Encrypt={cfg['encrypt']}")
    if str(cfg.get("trust_server_certificate", "")).lower() in {"yes", "true", "1"}:
        parts.append("TrustServerCertificate=yes")
    return ";".join(parts) + ";"


def get_connection(cfg: Mapping[str, str], autocommit: bool = False, database: str | None = None):
    import pyodbc  # imported lazily so unit tests can run without the ODBC driver

    pyodbc.pooling = False
    return pyodbc.connect(build_connection_string(cfg, database), autocommit=autocommit, timeout=30)


def load_query(sql_path: str | os.PathLike) -> str:
    path = Path(sql_path)
    if not path.is_file():
        raise FileNotFoundError(f"SQL script not found: {path}")
    sql = path.read_text(encoding="utf-8")
    if not sql.strip():
        raise ValueError(f"SQL script is empty: {path}")
    return sql


def validate_identifier(name: Any) -> str:
    if not isinstance(name, str) or not _IDENTIFIER_RE.match(name):
        raise ValueError(f"Invalid SQL identifier: {name!r}")
    return name


def render_query(sql: str, **identifiers: str) -> str:
    if sql is None or not str(sql).strip():
        raise ValueError("SQL text is empty")
    for key, value in identifiers.items():
        if value is None:
            raise ValueError(f"SQL parameter '{key}' is None")
        sql = sql.replace("{" + key + "}", validate_identifier(value))
    leftover = sorted(set(_PLACEHOLDER_RE.findall(sql)))
    if leftover:
        raise ValueError(f"Unfilled SQL placeholder(s): {leftover}")
    return sql


def parse_date(value: Any) -> date:
    if value is None or value == "":
        raise ValueError("Date value is required (YYYY-MM-DD)")
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    try:
        return datetime.strptime(str(value), "%Y-%m-%d").date()
    except ValueError as exc:
        raise ValueError(f"Invalid date {value!r}; expected YYYY-MM-DD") from exc
