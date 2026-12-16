from __future__ import annotations

from datetime import date, datetime
from decimal import Decimal
from unittest.mock import MagicMock

import pytest

from pipeline_dimensional_data import config, tasks

EXEC_ID = "11111111-2222-4333-8444-555555555555"


# --- execute_sql_script / run_sql_task -------------------------------------
def test_execute_sql_script_returns_counts(mock_conn, mock_cursor):
    counts = tasks.execute_sql_script(
        mock_conn, config.QUERIES_DIR / "update_dim_categories.sql",
        {"database_name": "ORDER_DDS", "schema_name": "dbo", "table_name": "DimCategories", "staging_schema": "dbo"},
    )
    assert counts == {"rows_read": 10, "rows_inserted": 3, "rows_updated": 2, "rows_deleted": 1}
    sql = mock_cursor.execute.call_args[0][0]
    assert "[ORDER_DDS].[dbo].[DimCategories]" in sql
    assert "{" not in sql


def test_execute_sql_script_reads_last_result_set(mock_conn, mock_cursor):
    mock_cursor.nextset.side_effect = [True, False]
    mock_cursor.fetchall.side_effect = [[(1, 1, 1, 1)], [(7, 0, 0, 0)]]
    counts = tasks.execute_sql_script(
        mock_conn, config.QUERIES_DIR / "update_dim_categories.sql",
        {"database_name": "D", "schema_name": "dbo", "table_name": "T", "staging_schema": "dbo"},
    )
    assert counts["rows_read"] == 7


def test_execute_sql_script_without_result_set_raises(mock_conn, mock_cursor):
    mock_cursor.description = None
    with pytest.raises(RuntimeError):
        tasks.execute_sql_script(
            mock_conn, config.QUERIES_DIR / "update_dim_categories.sql",
            {"database_name": "D", "schema_name": "dbo", "table_name": "T", "staging_schema": "dbo"},
        )


@pytest.mark.parametrize("task_name", [t["task"] for t in config.DIMENSION_TASKS])
def test_dimension_task_success_commits(mock_conn, task_name):
    result = getattr(tasks, task_name)(mock_conn, database_name="ORDER_DDS", execution_id=EXEC_ID)
    assert result["success"] is True
    assert result["rows_inserted"] == 3
    mock_conn.commit.assert_called_once()
    mock_conn.rollback.assert_not_called()


def test_dimension_task_pyodbc_error_rolls_back(mock_conn, mock_cursor, pyodbc_error):
    mock_cursor.execute.side_effect = pyodbc_error("42S02", "Invalid object name")
    result = tasks.update_dim_customers(mock_conn, database_name="ORDER_DDS", execution_id=EXEC_ID)
    assert result["success"] is False
    assert "Invalid object name" in result["error"]
    mock_conn.rollback.assert_called_once()
    mock_conn.commit.assert_not_called()


def test_missing_sql_file_returns_failure(mock_conn, mocker, tmp_path):
    mocker.patch.object(config, "QUERIES_DIR", tmp_path)
    result = tasks.update_dim_region(mock_conn, database_name="ORDER_DDS", execution_id=EXEC_ID)
    assert result["success"] is False
    assert "not found" in result["error"]
    mock_conn.cursor.assert_not_called()


def test_invalid_database_name_is_rejected_before_execution(mock_conn):
    result = tasks.update_dim_shippers(mock_conn, database_name="ORDER_DDS]; DROP DATABASE x;--",
                                       execution_id=EXEC_ID)
    assert result["success"] is False
    mock_conn.cursor.assert_not_called()


def test_fact_task_binds_window_parameters(mock_conn, mock_cursor):
    result = tasks.update_fact(mock_conn, database_name="ORDER_DDS", execution_id=EXEC_ID,
                               start_date=date(1997, 1, 1), end_date=date(1997, 12, 31))
    assert result["success"] is True
    sql, params = mock_cursor.execute.call_args[0]
    assert params == (date(1997, 1, 1), date(1997, 12, 31), EXEC_ID)
    assert "DECLARE @start_date   DATE             = ?;" in sql
    assert "[ORDER_DDS].[dbo].[FactOrders]" in sql


@pytest.mark.parametrize("func", [tasks.update_fact, tasks.update_fact_error])
@pytest.mark.parametrize("start,end", [(None, date(1997, 1, 1)), (date(1997, 1, 1), None), (None, None)])
def test_fact_tasks_with_null_dates_fail_without_db_call(mock_conn, func, start, end):
    result = func(mock_conn, database_name="ORDER_DDS", execution_id=EXEC_ID, start_date=start, end_date=end)
    assert result["success"] is False
    mock_conn.cursor.assert_not_called()


def test_execute_sql_script_rejects_null_param(mock_conn):
    with pytest.raises(ValueError, match="Null"):
        tasks.execute_sql_script(
            mock_conn, config.QUERIES_DIR / "update_fact.sql",
            {"database_name": "D", "schema_name": "dbo", "table_name": "FactOrders", "staging_schema": "dbo"},
            (date(1997, 1, 1), None, EXEC_ID),
        )


def test_task_result_always_has_success_and_counts(mock_conn):
    result = tasks.update_dim_categories(mock_conn, database_name="ORDER_DDS", execution_id=EXEC_ID)
    for key in ("success", "rows_read", "rows_inserted", "rows_updated", "rows_deleted", "rows_quarantined"):
        assert key in result


# --- ingest_staging --------------------------------------------------------
def test_ingest_staging_missing_file(mock_conn, tmp_path):
    result = tasks.ingest_staging(mock_conn, EXEC_ID, raw_data_path=tmp_path / "missing.xlsx")
    assert result["success"] is False
    assert "not found" in result["error"]
    mock_conn.rollback.assert_called_once()


def test_ingest_staging_database_error_rolls_back(mock_conn, mock_cursor, mocker, pyodbc_error):
    import pandas as pd

    sheets = {t: pd.DataFrame({"A": [1]}) for t in config.STAGING_TABLES}
    mocker.patch("pandas.read_excel", return_value=sheets)
    mocker.patch("pathlib.Path.is_file", return_value=True)
    mock_cursor.execute.side_effect = pyodbc_error("08S01", "connection lost")
    result = tasks.ingest_staging(mock_conn, EXEC_ID, raw_data_path="raw.xlsx")
    assert result["success"] is False
    mock_conn.rollback.assert_called_once()


@pytest.mark.parametrize("value,sql_type,scale,expected", [
    (float("nan"), "nvarchar", None, None),
    (12209.0, "nvarchar", None, "12209"),
    ("ALFKI", "nchar", None, "ALFKI"),
    (5.0, "int", None, 5),
    (True, "bit", None, True),
    (0.05, "decimal", 4, Decimal("0.0500")),
    (datetime(1996, 7, 4), "datetime2", None, datetime(1996, 7, 4)),
])
def test_convert_cell(value, sql_type, scale, expected):
    assert tasks.convert_cell(value, sql_type, scale) == expected


# --- validate_staging ------------------------------------------------------
def _staging_cursor(rows_by_table):
    cursor = MagicMock()
    state = {"rows": []}

    def execute(sql, *args):
        state["rows"] = []
        for table, rows in rows_by_table.items():
            if f"[{table}]" in sql and sql.startswith("SELECT"):
                state["rows"] = rows
        names = list(state["rows"][0].keys()) if state["rows"] else ["staging_raw_id_sk"]
        cursor.description = [(n,) for n in names]

    cursor.execute.side_effect = execute
    cursor.fetchall.side_effect = lambda: [tuple(r.values()) for r in state["rows"]]
    return cursor


def test_validate_staging_quarantines_few_invalid_rows(valid_order_detail):
    good = [dict(valid_order_detail, staging_raw_id_sk=i, ProductID=i) for i in range(1, 100)]
    bad = dict(valid_order_detail, staging_raw_id_sk=100, ProductID=100, Quantity=0)
    cursor = _staging_cursor({"OrderDetails": good + [bad]})
    conn = MagicMock()
    conn.cursor.return_value = cursor

    result = tasks.validate_staging(conn, EXEC_ID, threshold=0.05)

    assert result["success"] is True
    assert result["rows_quarantined"] == 1
    inserted = cursor.executemany.call_args_list[0][0][1]
    assert inserted[0][0] == EXEC_ID and inserted[0][2] == 100 and inserted[0][6] == "QUARANTINE"
    delete_sql, delete_params = cursor.executemany.call_args_list[1][0]
    assert delete_sql.startswith("DELETE FROM [dbo].[OrderDetails]")
    assert delete_params == [(100,)]
    conn.commit.assert_called_once()


def test_validate_staging_halts_when_threshold_exceeded(valid_order_detail):
    rows = [dict(valid_order_detail, staging_raw_id_sk=i, ProductID=i, Discount=Decimal("2")) for i in range(1, 11)]
    cursor = _staging_cursor({"OrderDetails": rows})
    conn = MagicMock()
    conn.cursor.return_value = cursor

    result = tasks.validate_staging(conn, EXEC_ID, threshold=0.05)

    assert result["success"] is False
    assert "HALT" in result["error"]
    assert cursor.executemany.call_count == 1          # errors logged, nothing deleted
    assert cursor.executemany.call_args[0][1][0][6] == "HALT"
    conn.commit.assert_called_once()                     # the error log is kept


def test_validate_staging_database_error(pyodbc_error):
    conn = MagicMock()
    conn.cursor.return_value.execute.side_effect = pyodbc_error("HY000", "boom")
    result = tasks.validate_staging(conn, EXEC_ID)
    assert result["success"] is False
    conn.rollback.assert_called_once()


# --- audit logging ---------------------------------------------------------
def test_register_pipeline_run_inserts_running_row(mock_conn, mock_cursor):
    tasks.register_pipeline_run(mock_conn, EXEC_ID, date(1997, 1, 1), date(1997, 12, 31))
    sql, params = mock_cursor.execute.call_args[0]
    assert "INSERT INTO audit.pipeline_runs" in sql and "'RUNNING'" in sql
    assert params == (EXEC_ID, date(1997, 1, 1), date(1997, 12, 31))


def test_finish_pipeline_run_sets_status(mock_conn, mock_cursor):
    tasks.finish_pipeline_run(mock_conn, EXEC_ID, "FAILED", "x" * 5000)
    sql, params = mock_cursor.execute.call_args[0]
    assert "UPDATE audit.pipeline_runs" in sql
    assert params[0] == "FAILED" and len(params[1]) == 4000 and params[2] == EXEC_ID


def test_log_task_start_returns_identity(mock_conn, mock_cursor):
    mock_cursor.fetchone.return_value = (42,)
    assert tasks.log_task_start(mock_conn, EXEC_ID, "update_fact", "Orders", "FactOrders") == 42


def test_log_task_end_writes_counts_and_status(mock_conn, mock_cursor):
    tasks.log_task_end(mock_conn, 42, {"success": False, "rows_read": 5, "rows_quarantined": 2})
    params = mock_cursor.execute.call_args[0][1]
    assert params == (5, 0, 0, 0, 2, "FAILED", 42)


def test_log_task_skipped(mock_conn, mock_cursor):
    tasks.log_task_skipped(mock_conn, EXEC_ID, "update_fact", "Orders", "FactOrders")
    assert "'SKIPPED'" in mock_cursor.execute.call_args[0][0]
