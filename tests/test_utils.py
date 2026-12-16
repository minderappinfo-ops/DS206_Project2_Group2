from __future__ import annotations

import sys
import uuid
from datetime import date, datetime
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest

import utils


# --- generate_execution_id -------------------------------------------------
def test_generate_execution_id_is_unique_uuid4():
    first, second = utils.generate_execution_id(), utils.generate_execution_id()
    assert uuid.UUID(first).version == 4
    assert first != second


# --- load_db_config --------------------------------------------------------
def test_load_db_config_success(config_file):
    cfg = utils.load_db_config(config_file)
    assert cfg["server"] == "localhost,1433"
    assert cfg["database"] == "ORDER_DDS"
    assert cfg["password"] == "Test#Passw0rd"


def test_load_db_config_missing_file_raises_file_not_found(tmp_path):
    with pytest.raises(FileNotFoundError):
        utils.load_db_config(tmp_path / "does_not_exist.cfg")


def test_load_db_config_mocked_filesystem_missing(mocker):
    mocker.patch("utils.Path.is_file", return_value=False)
    with pytest.raises(FileNotFoundError):
        utils.load_db_config("/any/path/sql_server_config.cfg")


def test_load_db_config_empty_file_raises(tmp_path):
    empty = tmp_path / "empty.cfg"
    empty.write_text("   \n", encoding="utf-8")
    with pytest.raises(ValueError, match="empty"):
        utils.load_db_config(empty)


def test_load_db_config_missing_section_raises(tmp_path):
    path = tmp_path / "other.cfg"
    path.write_text("[other]\nkey = value\n", encoding="utf-8")
    with pytest.raises(ValueError, match="Section"):
        utils.load_db_config(path)


def test_load_db_config_missing_key_raises(tmp_path, valid_config_text):
    path = tmp_path / "no_password.cfg"
    path.write_text(valid_config_text.replace("password = Test#Passw0rd\n", ""), encoding="utf-8")
    with pytest.raises(ValueError, match="password"):
        utils.load_db_config(path)


def test_load_db_config_placeholder_password_rejected(tmp_path, valid_config_text):
    path = tmp_path / "template.cfg"
    path.write_text(valid_config_text.replace("Test#Passw0rd", "CHANGE_ME"), encoding="utf-8")
    with pytest.raises(ValueError, match="placeholder"):
        utils.load_db_config(path)


def test_load_db_config_environment_overrides(config_file, monkeypatch):
    monkeypatch.setenv("MSSQL_SA_PASSWORD", "FromEnv#123")
    monkeypatch.setenv("MSSQL_PORT", "14333")
    monkeypatch.setenv("MSSQL_DATABASE", "ORDER_DDS_TEST")
    cfg = utils.load_db_config(config_file)
    assert cfg["password"] == "FromEnv#123"
    assert cfg["server"] == "localhost,14333"
    assert cfg["database"] == "ORDER_DDS_TEST"


def test_load_db_config_uses_env_path(config_file, monkeypatch):
    monkeypatch.setenv("SQL_SERVER_CONFIG", str(config_file))
    assert utils.load_db_config()["username"] == "sa"


def test_config_template_is_committed_without_secret():
    template = utils.PROJECT_ROOT / "sql_server_config.cfg.example"
    assert template.is_file()
    assert "password = CHANGE_ME" in template.read_text(encoding="utf-8")


# --- connection string / connection ----------------------------------------
def test_build_connection_string(config_file):
    conn_str = utils.build_connection_string(utils.load_db_config(config_file))
    assert "DRIVER={ODBC Driver 18 for SQL Server}" in conn_str
    assert "SERVER=localhost,1433" in conn_str
    assert "TrustServerCertificate=yes" in conn_str
    assert "PWD={Test#Passw0rd}" in conn_str


def test_build_connection_string_empty_config_raises():
    with pytest.raises(ValueError):
        utils.build_connection_string({})


def test_get_connection_calls_pyodbc_connect(config_file, mocker):
    fake = SimpleNamespace(connect=MagicMock(return_value="conn"), Error=Exception)
    mocker.patch.dict(sys.modules, {"pyodbc": fake})
    assert utils.get_connection(utils.load_db_config(config_file), autocommit=True) == "conn"
    _, kwargs = fake.connect.call_args
    assert kwargs["autocommit"] is True


def test_get_connection_propagates_pyodbc_error(config_file, mocker, pyodbc_error):
    fake = SimpleNamespace(connect=MagicMock(side_effect=pyodbc_error("08001", "server not found")),
                           Error=pyodbc_error)
    mocker.patch.dict(sys.modules, {"pyodbc": fake})
    with pytest.raises(pyodbc_error):
        utils.get_connection(utils.load_db_config(config_file))


# --- load_query ------------------------------------------------------------
def test_load_query_reads_file(tmp_path):
    sql_file = tmp_path / "q.sql"
    sql_file.write_text("SELECT 1;", encoding="utf-8")
    assert utils.load_query(sql_file) == "SELECT 1;"


def test_load_query_missing_file_raises(tmp_path):
    with pytest.raises(FileNotFoundError):
        utils.load_query(tmp_path / "missing.sql")


def test_load_query_empty_file_raises(tmp_path):
    sql_file = tmp_path / "empty.sql"
    sql_file.write_text("", encoding="utf-8")
    with pytest.raises(ValueError):
        utils.load_query(sql_file)


def test_all_project_queries_exist_and_are_not_empty():
    queries = utils.PROJECT_ROOT / "pipeline_dimensional_data" / "queries"
    names = sorted(p.name for p in queries.glob("*.sql"))
    assert len(names) == 10
    for name in names:
        assert utils.load_query(queries / name).strip()


# --- render_query / validate_identifier ------------------------------------
def test_render_query_replaces_identifiers():
    sql = "SELECT * FROM [{database_name}].[{schema_name}].[{table_name}];"
    assert utils.render_query(sql, database_name="ORDER_DDS", schema_name="dbo", table_name="DimRegion") == \
        "SELECT * FROM [ORDER_DDS].[dbo].[DimRegion];"


@pytest.mark.parametrize("bad", ["dbo]; DROP TABLE x;--", "1table", "my table", "", None, 5])
def test_validate_identifier_rejects_injection(bad):
    with pytest.raises(ValueError):
        utils.validate_identifier(bad)


def test_render_query_null_parameter_raises():
    with pytest.raises(ValueError, match="None"):
        utils.render_query("SELECT * FROM {table_name}", table_name=None)


def test_render_query_unfilled_placeholder_raises():
    with pytest.raises(ValueError, match="Unfilled"):
        utils.render_query("SELECT * FROM [{database_name}].[{table_name}]", database_name="ORDER_DDS")


def test_render_query_empty_sql_raises():
    with pytest.raises(ValueError):
        utils.render_query("   ", table_name="x")


# --- parse_date ------------------------------------------------------------
def test_parse_date_variants():
    assert utils.parse_date("1997-01-31") == date(1997, 1, 31)
    assert utils.parse_date(date(1997, 1, 31)) == date(1997, 1, 31)
    assert utils.parse_date(datetime(1997, 1, 31, 10, 0)) == date(1997, 1, 31)


@pytest.mark.parametrize("bad", [None, "", "31-01-1997", "1997-02-30", "yesterday"])
def test_parse_date_invalid(bad):
    with pytest.raises(ValueError):
        utils.parse_date(bad)
