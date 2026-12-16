from __future__ import annotations

import uuid
from datetime import date
from unittest.mock import MagicMock

import pytest

from pipeline_dimensional_data import config, flow as flow_module, tasks
from pipeline_dimensional_data.flow import DimensionalDataFlow, build_task_plan

TASK_NAMES = [spec.name for spec in build_task_plan()]
DIMENSIONS = [t["task"] for t in config.DIMENSION_TASKS]
OK = {"success": True, "rows_read": 1, "rows_inserted": 1, "rows_updated": 0, "rows_deleted": 0,
      "rows_quarantined": 0}


@pytest.fixture
def patched(mocker):
    mocker.patch("utils.load_db_config", return_value={"database": "ORDER_DDS"})
    connections = [MagicMock(name="audit_conn"), MagicMock(name="work_conn")]
    mocker.patch("utils.get_connection", side_effect=connections)
    task_mocks = {name: mocker.patch.object(tasks, name, return_value=dict(OK)) for name in TASK_NAMES}
    audit = {name: mocker.patch.object(tasks, name) for name in
             ("register_pipeline_run", "finish_pipeline_run", "log_task_start", "log_task_end", "log_task_skipped")}
    audit["log_task_start"].side_effect = range(1, 100)
    return {"tasks": task_mocks, "audit": audit, "connections": connections}


def _skipped(patched):
    return [c.args[2] for c in patched["audit"]["log_task_skipped"].call_args_list]


def test_execution_id_generated_in_init_via_utils(mocker):
    mocker.patch("utils.generate_execution_id", return_value="fixed-id")
    assert DimensionalDataFlow().execution_id == "fixed-id"


def test_execution_id_is_a_uuid():
    assert uuid.UUID(DimensionalDataFlow().execution_id)


def test_task_plan_order_and_dependencies():
    plan = {spec.name: spec for spec in build_task_plan()}
    assert TASK_NAMES[:2] == ["ingest_staging", "validate_staging"]
    assert TASK_NAMES[-2:] == ["update_fact", "update_fact_error"]
    assert set(plan["update_fact"].depends_on) == set(DIMENSIONS)
    assert "update_dim_region" in plan["update_dim_territories"].depends_on
    assert {"update_dim_categories", "update_dim_suppliers"} <= set(plan["update_dim_products"].depends_on)
    for spec in plan.values():   # every prerequisite runs earlier in the list
        for dep in spec.depends_on:
            assert TASK_NAMES.index(dep) < TASK_NAMES.index(spec.name)


def test_all_tasks_succeed(patched):
    flow = DimensionalDataFlow()
    result = flow.exec("1996-07-01", "1998-05-31")
    assert result["success"] is True and result["status"] == "SUCCESS"
    for name in TASK_NAMES:
        patched["tasks"][name].assert_called_once()
    patched["audit"]["register_pipeline_run"].assert_called_once_with(
        patched["connections"][0], flow.execution_id, date(1996, 7, 1), date(1998, 5, 31))
    finish_args = patched["audit"]["finish_pipeline_run"].call_args[0]
    assert finish_args[2] == "SUCCESS"
    assert patched["audit"]["log_task_end"].call_count == len(TASK_NAMES)
    patched["audit"]["log_task_skipped"].assert_not_called()


def test_tasks_get_work_connection_and_window(patched):
    flow = DimensionalDataFlow()
    flow.exec("1997-01-01", "1997-12-31")
    kwargs = patched["tasks"]["update_fact"].call_args.kwargs
    assert kwargs["conn"] is patched["connections"][1]
    assert kwargs["start_date"] == date(1997, 1, 1) and kwargs["end_date"] == date(1997, 12, 31)
    assert kwargs["execution_id"] == flow.execution_id
    assert kwargs["database_name"] == "ORDER_DDS"


def test_ingest_failure_skips_everything_downstream(patched):
    patched["tasks"]["ingest_staging"].return_value = {"success": False, "error": "file missing"}
    result = DimensionalDataFlow().exec("1997-01-01", "1997-12-31")
    assert result["success"] is False
    assert _skipped(patched) == TASK_NAMES[1:]
    for name in TASK_NAMES[1:]:
        patched["tasks"][name].assert_not_called()
    assert patched["audit"]["finish_pipeline_run"].call_args[0][2] == "FAILED"


def test_validation_halt_skips_dimensions_and_facts(patched):
    patched["tasks"]["validate_staging"].return_value = {"success": False, "error": "Validation HALT"}
    result = DimensionalDataFlow().exec("1997-01-01", "1997-12-31")
    assert result["success"] is False
    assert _skipped(patched) == TASK_NAMES[2:]
    assert result["tasks"]["update_fact"] == {"success": False, "skipped": True}
    assert "validate_staging" in result["error"]


def test_failed_dimension_skips_only_its_dependents(patched):
    patched["tasks"]["update_dim_region"].return_value = {"success": False, "error": "deadlock"}
    result = DimensionalDataFlow().exec("1997-01-01", "1997-12-31")
    assert result["success"] is False
    assert set(_skipped(patched)) == {"update_dim_territories", "update_fact", "update_fact_error"}
    patched["tasks"]["update_dim_customers"].assert_called_once()   # independent branch still runs
    patched["tasks"]["update_fact"].assert_not_called()


def test_failed_fact_does_not_block_fact_error(patched):
    patched["tasks"]["update_fact"].return_value = {"success": False, "error": "FK violation"}
    result = DimensionalDataFlow().exec("1997-01-01", "1997-12-31")
    patched["tasks"]["update_fact_error"].assert_called_once()
    assert result["status"] == "FAILED"


def test_task_exception_is_treated_as_failure(patched):
    patched["tasks"]["update_dim_categories"].side_effect = RuntimeError("unexpected")
    result = DimensionalDataFlow().exec("1997-01-01", "1997-12-31")
    assert result["tasks"]["update_dim_categories"]["success"] is False
    assert "update_dim_products" in _skipped(patched)


def test_task_with_invalid_return_value_fails(patched):
    patched["tasks"]["update_dim_shippers"].return_value = None
    result = DimensionalDataFlow().exec("1997-01-01", "1997-12-31")
    assert result["tasks"]["update_dim_shippers"]["success"] is False


@pytest.mark.parametrize("start,end", [(None, "1997-01-01"), ("1997-01-01", None), ("bad", "1997-01-01"),
                                       ("1998-01-01", "1997-01-01")])
def test_invalid_dates_fail_before_connecting(mocker, start, end):
    connect = mocker.patch("utils.get_connection")
    result = DimensionalDataFlow().exec(start, end)
    assert result["success"] is False
    connect.assert_not_called()


def test_missing_config_file_fails_gracefully(mocker):
    mocker.patch("utils.load_db_config", side_effect=FileNotFoundError("sql_server_config.cfg"))
    result = DimensionalDataFlow().exec("1997-01-01", "1997-12-31")
    assert result["success"] is False
    assert "sql_server_config.cfg" in result["error"]


def test_connection_error_fails_gracefully(mocker, pyodbc_error):
    mocker.patch("utils.load_db_config", return_value={"database": "ORDER_DDS"})
    mocker.patch("utils.get_connection", side_effect=pyodbc_error("08001", "cannot reach server"))
    result = DimensionalDataFlow().exec("1997-01-01", "1997-12-31")
    assert result["success"] is False


def test_connections_closed_after_run(patched):
    DimensionalDataFlow().exec("1997-01-01", "1997-12-31")
    for conn in patched["connections"]:
        conn.close.assert_called_once()


def test_log_lines_carry_execution_id(patched, isolated_log_file):
    flow = DimensionalDataFlow()
    flow.exec("1997-01-01", "1997-12-31")
    lines = [line for line in isolated_log_file.read_text(encoding="utf-8").splitlines() if line.strip()]
    assert lines and all(flow.execution_id in line for line in lines)


def test_main_cli_parses_arguments(mocker):
    import main

    exec_mock = mocker.patch.object(flow_module.DimensionalDataFlow, "exec",
                                    return_value={"execution_id": "x", "success": True, "status": "SUCCESS",
                                                  "tasks": {}})
    assert main.main(["--start_date=1997-01-01", "--end_date=1997-12-31"]) == 0
    exec_mock.assert_called_once_with(date(1997, 1, 1), date(1997, 12, 31))


def test_main_cli_rejects_reversed_dates():
    import main

    with pytest.raises(SystemExit):
        main.parse_args(["--start_date=1998-01-01", "--end_date=1997-01-01"])
