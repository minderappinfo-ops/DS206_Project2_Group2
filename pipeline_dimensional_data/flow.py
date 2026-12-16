from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Optional

import utils
from logger import get_logger
from pipeline_dimensional_data import config, tasks

ALL_DIMENSIONS = [task["task"] for task in config.DIMENSION_TASKS]


@dataclass(frozen=True)
class TaskSpec:
    name: str
    source_table: str
    target_table: str
    depends_on: tuple[str, ...] = field(default_factory=tuple)


def build_task_plan() -> list[TaskSpec]:
    plan = [
        TaskSpec("ingest_staging", "raw_data_source.xlsx", "staging raw tables"),
        TaskSpec("validate_staging", "staging raw tables", "audit.validation_errors", ("ingest_staging",)),
    ]
    extra_deps = {
        "update_dim_territories": ("update_dim_region",),
        "update_dim_products": ("update_dim_categories", "update_dim_suppliers"),
    }
    for dim in config.DIMENSION_TASKS:
        plan.append(TaskSpec(dim["task"], dim["source"], dim["table"],
                             ("validate_staging",) + extra_deps.get(dim["task"], ())))
    plan.append(TaskSpec(config.FACT_TASK["task"], config.FACT_TASK["source"], config.FACT_TASK["table"],
                         tuple(ALL_DIMENSIONS)))
    plan.append(TaskSpec(config.FACT_ERROR_TASK["task"], config.FACT_ERROR_TASK["source"],
                         config.FACT_ERROR_TASK["table"], tuple(ALL_DIMENSIONS)))
    return plan


class DimensionalDataFlow:

    def __init__(self, config_path: Optional[str | Path] = None,
                 raw_data_path: Optional[str | Path] = None) -> None:
        self.execution_id: str = utils.generate_execution_id()
        self.config_path = config_path
        self.raw_data_path = Path(raw_data_path) if raw_data_path else config.RAW_DATA_PATH
        self.logger = get_logger(self.execution_id, "flow")
        self.task_plan = build_task_plan()

    def _call_task(self, name: str, conn, database_name: str, start_date, end_date) -> dict[str, Any]:
        func = getattr(tasks, name)
        kwargs = dict(conn=conn, database_name=database_name, execution_id=self.execution_id,
                      start_date=start_date, end_date=end_date, logger=self.logger)
        if name == "ingest_staging":
            kwargs["raw_data_path"] = self.raw_data_path
        try:
            result = func(**kwargs)
        except Exception as exc:  # a task must never crash the orchestrator
            self.logger.exception("Task %s raised an unexpected error", name)
            result = {"success": False, "error": str(exc)}
        if not isinstance(result, dict) or "success" not in result:
            result = {"success": False, "error": f"Task {name} returned an invalid result: {result!r}"}
        return result

    def exec(self, start_date, end_date) -> dict[str, Any]:
        summary: dict[str, Any] = {"execution_id": self.execution_id, "success": False, "tasks": {}}
        try:
            start = utils.parse_date(start_date)
            end = utils.parse_date(end_date)
            if start > end:
                raise ValueError(f"start_date {start} is after end_date {end}")
        except ValueError as exc:
            self.logger.error("Invalid run parameters: %s", exc)
            summary["error"] = str(exc)
            return summary
        summary.update(start_date=start.isoformat(), end_date=end.isoformat())

        work_conn = audit_conn = None
        try:
            db_cfg = utils.load_db_config(self.config_path)
            database_name = utils.validate_identifier(db_cfg["database"])
            audit_conn = utils.get_connection(db_cfg, autocommit=True)
            work_conn = utils.get_connection(db_cfg, autocommit=False)
        except Exception as exc:  # FileNotFoundError, ValueError, pyodbc.Error
            self.logger.error("Cannot connect to SQL Server: %s", exc)
            summary["error"] = str(exc)
            for conn in (work_conn, audit_conn):
                if conn is not None:
                    conn.close()
            return summary

        self.logger.info("Pipeline started on %s for window %s .. %s", database_name, start, end)
        status, first_error = "SUCCESS", None
        try:
            tasks.register_pipeline_run(audit_conn, self.execution_id, start, end)
            for spec in self.task_plan:
                failed_deps = [d for d in spec.depends_on if not summary["tasks"].get(d, {}).get("success")]
                if failed_deps:
                    self.logger.warning("Skipping %s: prerequisite(s) did not succeed: %s",
                                        spec.name, ", ".join(failed_deps))
                    tasks.log_task_skipped(audit_conn, self.execution_id, spec.name,
                                           spec.source_table, spec.target_table)
                    summary["tasks"][spec.name] = {"success": False, "skipped": True}
                    status = "FAILED"
                    continue

                task_log_id = tasks.log_task_start(audit_conn, self.execution_id, spec.name,
                                                   spec.source_table, spec.target_table)
                self.logger.info("Task %s started", spec.name)
                result = self._call_task(spec.name, work_conn, database_name, start, end)
                tasks.log_task_end(audit_conn, task_log_id, result)
                summary["tasks"][spec.name] = result
                if result["success"]:
                    self.logger.info("Task %s succeeded: read=%s inserted=%s updated=%s deleted=%s quarantined=%s",
                                     spec.name, result.get("rows_read", 0), result.get("rows_inserted", 0),
                                     result.get("rows_updated", 0), result.get("rows_deleted", 0),
                                     result.get("rows_quarantined", 0))
                else:
                    status = "FAILED"
                    first_error = first_error or f"{spec.name}: {result.get('error', 'failed')}"
                    self.logger.error("Task %s failed: %s", spec.name, result.get("error"))
        except Exception as exc:
            status = "FAILED"
            first_error = first_error or str(exc)
            self.logger.exception("Pipeline aborted: %s", exc)
        finally:
            try:
                tasks.finish_pipeline_run(audit_conn, self.execution_id, status, first_error)
            except Exception as exc:
                self.logger.error("Could not finalize audit.pipeline_runs: %s", exc)
            work_conn.close()
            audit_conn.close()

        summary["success"] = status == "SUCCESS"
        summary["status"] = status
        if first_error:
            summary["error"] = first_error
        self.logger.info("Pipeline finished with status %s", status)
        return summary
