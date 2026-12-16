from __future__ import annotations

import logging
from datetime import date, datetime
from decimal import Decimal
from pathlib import Path
from typing import Any, Iterable, Optional

import utils
from pipeline_dimensional_data import config
from pipeline_dimensional_data.validators import validate_records

COUNT_KEYS = ("rows_read", "rows_inserted", "rows_updated", "rows_deleted", "rows_quarantined")
_DEFAULT_LOGGER = logging.getLogger("dimensional_data_pipeline.tasks")


def _result(success: bool, **values: Any) -> dict[str, Any]:
    result: dict[str, Any] = {"success": success}
    for key in COUNT_KEYS:
        result[key] = int(values.pop(key, 0) or 0)
    result.update(values)
    return result


def _rollback(conn) -> None:
    try:
        conn.rollback()
    except Exception:  # connection may already be broken - nothing else to undo
        pass


def execute_sql_script(conn, sql_file: str | Path, identifiers: dict[str, str],
                       params: Iterable[Any] = ()) -> dict[str, int]:
    sql = utils.render_query(utils.load_query(sql_file), **identifiers)
    params = tuple(params)
    if any(value is None for value in params):
        raise ValueError(f"Null SQL parameter passed to {Path(sql_file).name}")

    cursor = conn.cursor()
    try:
        if params:
            cursor.execute(sql, params)
        else:
            cursor.execute(sql)
        row, columns = None, None
        while True:
            if cursor.description:
                columns = [col[0] for col in cursor.description]
                fetched = cursor.fetchall()
                if fetched:
                    row = fetched[-1]
            if not cursor.nextset():
                break
    finally:
        cursor.close()

    if row is None or columns is None:
        raise RuntimeError(f"{Path(sql_file).name} returned no row-count result set")
    counts = dict(zip(columns, row))
    return {key: int(counts.get(key) or 0) for key in COUNT_KEYS[:4]}


def run_sql_task(conn, task: dict[str, Any], database_name: str, execution_id: str,
                 start_date: Optional[date] = None, end_date: Optional[date] = None,
                 logger=None) -> dict[str, Any]:
    log = logger or _DEFAULT_LOGGER
    identifiers = {
        "database_name": database_name,
        "schema_name": config.DIM_SCHEMA,
        "table_name": task["table"],
        "staging_schema": config.STAGING_SCHEMA,
    }
    if task.get("history_table"):
        identifiers["history_table"] = task["history_table"]
    if task.get("needs_fact_table"):
        identifiers["fact_table"] = config.FACT_TABLE

    params: tuple = ()
    if task.get("windowed"):
        if start_date is None or end_date is None:
            log.error("Task %s needs start_date and end_date", task["task"])
            return _result(False, error=f"{task['task']}: start_date and end_date are required")
        params = (start_date, end_date, execution_id)

    try:
        counts = execute_sql_script(conn, config.QUERIES_DIR / task["sql"], identifiers, params)
        conn.commit()
    except Exception as exc:  # pyodbc.Error, FileNotFoundError, ValueError, ...
        _rollback(conn)
        log.error("Task %s failed and was rolled back: %s", task["task"], exc)
        return _result(False, error=str(exc))
    log.info("Task %s committed: %s", task["task"], counts)
    return _result(True, **counts)


def _dimension_task(name: str) -> dict[str, Any]:
    for task in config.DIMENSION_TASKS:
        if task["task"] == name:
            return task
    raise KeyError(name)


def update_dim_categories(conn, database_name, execution_id, logger=None, **_):
    return run_sql_task(conn, _dimension_task("update_dim_categories"), database_name, execution_id, logger=logger)


def update_dim_customers(conn, database_name, execution_id, logger=None, **_):
    return run_sql_task(conn, _dimension_task("update_dim_customers"), database_name, execution_id, logger=logger)


def update_dim_employees(conn, database_name, execution_id, logger=None, **_):
    return run_sql_task(conn, _dimension_task("update_dim_employees"), database_name, execution_id, logger=logger)


def update_dim_products(conn, database_name, execution_id, logger=None, **_):
    return run_sql_task(conn, _dimension_task("update_dim_products"), database_name, execution_id, logger=logger)


def update_dim_region(conn, database_name, execution_id, logger=None, **_):
    return run_sql_task(conn, _dimension_task("update_dim_region"), database_name, execution_id, logger=logger)


def update_dim_shippers(conn, database_name, execution_id, logger=None, **_):
    return run_sql_task(conn, _dimension_task("update_dim_shippers"), database_name, execution_id, logger=logger)


def update_dim_suppliers(conn, database_name, execution_id, logger=None, **_):
    return run_sql_task(conn, _dimension_task("update_dim_suppliers"), database_name, execution_id, logger=logger)


def update_dim_territories(conn, database_name, execution_id, logger=None, **_):
    return run_sql_task(conn, _dimension_task("update_dim_territories"), database_name, execution_id, logger=logger)


def update_fact(conn, database_name, execution_id, start_date=None, end_date=None, logger=None, **_):
    task = dict(config.FACT_TASK, windowed=True)
    return run_sql_task(conn, task, database_name, execution_id, start_date, end_date, logger)


def update_fact_error(conn, database_name, execution_id, start_date=None, end_date=None, logger=None, **_):
    task = dict(config.FACT_ERROR_TASK, windowed=True)
    return run_sql_task(conn, task, database_name, execution_id, start_date, end_date, logger)


def _staging_columns(cursor, table: str) -> list[tuple[str, str, Optional[int]]]:
    cursor.execute(
        "SELECT COLUMN_NAME, DATA_TYPE, NUMERIC_SCALE FROM INFORMATION_SCHEMA.COLUMNS "
        "WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ? "
        "AND COLUMN_NAME NOT IN ('staging_raw_id_sk', 'loaded_at') ORDER BY ORDINAL_POSITION",
        (config.STAGING_SCHEMA, table),
    )
    return [(row[0], row[1].lower(), row[2]) for row in cursor.fetchall()]


def convert_cell(value: Any, sql_type: str, scale: Optional[int] = None) -> Any:
    if value is None:
        return None
    try:
        if value != value:  # NaN / NaT
            return None
    except (TypeError, ValueError):
        pass
    if hasattr(value, "to_pydatetime"):
        value = value.to_pydatetime()
    if sql_type in {"nvarchar", "varchar", "nchar", "char"}:
        if isinstance(value, float) and value.is_integer():
            return str(int(value))
        return str(value)
    if sql_type in {"int", "bigint", "smallint", "tinyint"}:
        return int(value)
    if sql_type == "bit":
        return bool(value)
    if sql_type in {"decimal", "numeric"}:
        return round(Decimal(str(value)), scale or 0)
    if sql_type.startswith("datetime") or sql_type == "date":
        return value if isinstance(value, (datetime, date)) else datetime.fromisoformat(str(value))
    return value


def ingest_staging(conn, execution_id: str, raw_data_path: str | Path = config.RAW_DATA_PATH,
                   logger=None, **_) -> dict[str, Any]:
    import pandas as pd

    log = logger or _DEFAULT_LOGGER
    path = Path(raw_data_path)
    rows_read = rows_inserted = 0
    try:
        if not path.is_file():
            raise FileNotFoundError(f"Raw data file not found: {path}")
        sheets = pd.read_excel(path, sheet_name=None)
        missing = [t for t in config.STAGING_TABLES if t not in sheets]
        if missing:
            raise ValueError(f"Raw data file has no sheet(s) {missing}")

        cursor = conn.cursor()
        cursor.fast_executemany = True
        for table in config.STAGING_TABLES:
            utils.validate_identifier(table)
            frame = sheets[table]
            columns = _staging_columns(cursor, table)
            if not columns:
                raise ValueError(f"Staging table {config.STAGING_SCHEMA}.{table} does not exist")
            absent = [name for name, _, _ in columns if name not in frame.columns]
            if absent:
                raise ValueError(f"Sheet {table} is missing column(s) {absent}")
            records = [
                tuple(convert_cell(row[name], sql_type, scale) for name, sql_type, scale in columns)
                for row in frame.to_dict("records")
            ]
            cursor.execute(f"TRUNCATE TABLE [{config.STAGING_SCHEMA}].[{table}];")
            if records:
                col_list = ", ".join(f"[{name}]" for name, _, _ in columns)
                marks = ", ".join("?" for _ in columns)
                cursor.executemany(
                    f"INSERT INTO [{config.STAGING_SCHEMA}].[{table}] ({col_list}) VALUES ({marks});", records
                )
            rows_read += len(frame)
            rows_inserted += len(records)
            log.info("Staged %s rows into %s.%s", len(records), config.STAGING_SCHEMA, table)
        cursor.close()
        conn.commit()
    except Exception as exc:
        _rollback(conn)
        log.error("Staging ingestion failed and was rolled back: %s", exc)
        return _result(False, error=str(exc))
    return _result(True, rows_read=rows_read, rows_inserted=rows_inserted)


def validate_staging(conn, execution_id: str, threshold: float = config.VALIDATION_HALT_THRESHOLD,
                     logger=None, **_) -> dict[str, Any]:
    log = logger or _DEFAULT_LOGGER
    rows_read = rows_quarantined = 0
    halted: list[str] = []
    try:
        cursor = conn.cursor()
        for table in config.STAGING_TABLES:
            utils.validate_identifier(table)
            cursor.execute(f"SELECT * FROM [{config.STAGING_SCHEMA}].[{table}];")
            names = [col[0] for col in cursor.description]
            records = [dict(zip(names, row)) for row in cursor.fetchall()]
            rows_read += len(records)
            _, errors = validate_records(table, records)
            if not errors:
                continue

            bad_ids = sorted({e["staging_raw_id_sk"] for e in errors})
            ratio = len(bad_ids) / max(len(records), 1)
            severity = "HALT" if ratio > threshold else "QUARANTINE"
            cursor.executemany(
                "INSERT INTO audit.validation_errors (execution_id, staging_table, staging_raw_id_sk, natural_key, "
                "field_name, error_message, severity, raw_record) VALUES (?, ?, ?, ?, ?, ?, ?, ?);",
                [(execution_id, e["staging_table"], e["staging_raw_id_sk"], e["natural_key"], e["field_name"],
                  e["error_message"], severity, e["raw_record"]) for e in errors],
            )
            for err in errors:
                log.warning("Validation %s: %s staging_raw_id_sk=%s key=%s field=%s: %s", severity, table,
                            err["staging_raw_id_sk"], err["natural_key"], err["field_name"], err["error_message"])
            if severity == "HALT":
                halted.append(f"{table} ({len(bad_ids)}/{len(records)} invalid rows)")
                continue
            cursor.executemany(
                f"DELETE FROM [{config.STAGING_SCHEMA}].[{table}] WHERE staging_raw_id_sk = ?;",
                [(sk,) for sk in bad_ids],
            )
            rows_quarantined += len(bad_ids)
        cursor.close()
        conn.commit()
    except Exception as exc:
        _rollback(conn)
        log.error("Staging validation failed and was rolled back: %s", exc)
        return _result(False, rows_read=rows_read, error=str(exc))

    if halted:
        message = "Validation HALT, invalid share above threshold in: " + ", ".join(halted)
        log.error(message)
        return _result(False, rows_read=rows_read, rows_quarantined=rows_quarantined, error=message)
    log.info("Validation passed: %s rows checked, %s quarantined", rows_read, rows_quarantined)
    return _result(True, rows_read=rows_read, rows_quarantined=rows_quarantined)


def register_pipeline_run(audit_conn, execution_id: str, start_date: date, end_date: date) -> None:
    cursor = audit_conn.cursor()
    cursor.execute(
        "INSERT INTO audit.pipeline_runs (execution_id, start_date_param, end_date_param, started_at, status) "
        "VALUES (?, ?, ?, SYSDATETIME(), 'RUNNING');",
        (execution_id, start_date, end_date),
    )
    cursor.close()


def finish_pipeline_run(audit_conn, execution_id: str, status: str, error_message: Optional[str] = None) -> None:
    cursor = audit_conn.cursor()
    cursor.execute(
        "UPDATE audit.pipeline_runs SET ended_at = SYSDATETIME(), status = ?, error_message = ? "
        "WHERE execution_id = ?;",
        (status, error_message[:4000] if error_message else None, execution_id),
    )
    cursor.close()


def log_task_start(audit_conn, execution_id: str, task_name: str, source_table: str, target_table: str) -> int:
    cursor = audit_conn.cursor()
    cursor.execute(
        "SET NOCOUNT ON; INSERT INTO audit.task_logs (execution_id, task_name, source_table, target_table, "
        "started_at, status) OUTPUT INSERTED.task_log_id VALUES (?, ?, ?, ?, SYSDATETIME(), 'RUNNING');",
        (execution_id, task_name, source_table, target_table),
    )
    task_log_id = int(cursor.fetchone()[0])
    cursor.close()
    return task_log_id


def log_task_end(audit_conn, task_log_id: int, result: dict[str, Any]) -> None:
    cursor = audit_conn.cursor()
    cursor.execute(
        "UPDATE audit.task_logs SET ended_at = SYSDATETIME(), rows_read = ?, rows_inserted = ?, rows_updated = ?, "
        "rows_deleted = ?, rows_quarantined = ?, status = ? WHERE task_log_id = ?;",
        tuple(int(result.get(key, 0) or 0) for key in COUNT_KEYS)
        + ("SUCCESS" if result.get("success") else "FAILED", task_log_id),
    )
    cursor.close()


def log_task_skipped(audit_conn, execution_id: str, task_name: str, source_table: str, target_table: str) -> None:
    cursor = audit_conn.cursor()
    cursor.execute(
        "INSERT INTO audit.task_logs (execution_id, task_name, source_table, target_table, started_at, ended_at, "
        "status) VALUES (?, ?, ?, ?, SYSDATETIME(), SYSDATETIME(), 'SKIPPED');",
        (execution_id, task_name, source_table, target_table),
    )
    cursor.close()
