from __future__ import annotations

import os
import re
from pathlib import Path

import pytest

import utils
from pipeline_dimensional_data.flow import DimensionalDataFlow

pd = pytest.importorskip("pandas")

TEST_DB = "ORDER_DDS_TEST"
ROOT = Path(__file__).resolve().parents[1]
DDL_DIR = ROOT / "infrastructure_initiation"
RAW_DATA = ROOT / "data" / "raw_data_source.xlsx"
START, END = "1996-07-01", "1998-05-31"

pytestmark = pytest.mark.integration


def _run_ddl(conn, path: Path) -> None:
    sql = path.read_text(encoding="utf-8").replace("ORDER_DDS", TEST_DB)
    cursor = conn.cursor()
    for batch in re.split(r"^\s*GO\s*$", sql, flags=re.MULTILINE | re.IGNORECASE):
        if batch.strip():
            cursor.execute(batch)
            while cursor.nextset():
                pass
    cursor.close()


@pytest.fixture(scope="module")
def db(tmp_path_factory):
    try:
        cfg = utils.load_db_config()
        master = utils.get_connection(cfg, autocommit=True, database="master")
    except Exception as exc:  # no config / no driver / server down
        pytest.skip(f"SQL Server not reachable for integration tests: {exc}")

    cursor = master.cursor()
    cursor.execute(f"IF DB_ID(N'{TEST_DB}') IS NOT NULL BEGIN "
                   f"ALTER DATABASE [{TEST_DB}] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; "
                   f"DROP DATABASE [{TEST_DB}]; END")
    for name in ("dimensional_db_creation.sql", "staging_raw_table_creation.sql",
                 "dimensional_db_table_creation.sql"):
        _run_ddl(master, DDL_DIR / name)

    test_cfg = dict(cfg, database=TEST_DB)
    cfg_path = tmp_path_factory.mktemp("cfg") / "sql_server_config.cfg"
    cfg_path.write_text("[sql_server]\n" + "".join(f"{k} = {v}\n" for k, v in test_cfg.items()), encoding="utf-8")
    os.chmod(cfg_path, 0o600)

    yield cfg_path, test_cfg

    cursor.execute("USE master;")
    cursor.execute(f"ALTER DATABASE [{TEST_DB}] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [{TEST_DB}];")
    master.close()


@pytest.fixture(scope="module")
def query(db):
    _, cfg = db
    conn = utils.get_connection(cfg, autocommit=True)

    def run(sql, *params):
        cursor = conn.cursor()
        cursor.execute(sql, params) if params else cursor.execute(sql)
        rows = cursor.fetchall()
        cursor.close()
        return rows

    yield run
    conn.close()


@pytest.fixture(scope="module")
def sheets():
    return pd.read_excel(RAW_DATA, sheet_name=None)


def _write_excel(sheets_dict, path: Path) -> Path:
    with pd.ExcelWriter(path, engine="openpyxl") as writer:
        for name, frame in sheets_dict.items():
            frame.to_excel(writer, sheet_name=name, index=False)
    return path


def _run(db, raw=RAW_DATA, start=START, end=END):
    cfg_path, _ = db
    flow = DimensionalDataFlow(config_path=cfg_path, raw_data_path=raw)
    return flow.exec(start, end)


@pytest.fixture(scope="module")
def changed_source(sheets, tmp_path_factory):
    s = {name: frame.copy() for name, frame in sheets.items()}
    s["Categories"].loc[s["Categories"].CategoryID == 1, "Description"] = "SCD1 changed description"
    s["Customers"].loc[s["Customers"].CustomerID == "ALFKI", "City"] = "Hamburg"           # SCD2
    s["Products"].loc[s["Products"].ProductID == 1, "UnitPrice"] = 19.5                    # SCD2
    s["Suppliers"].loc[s["Suppliers"].SupplierID == 1, "ContactName"] = "New Contact"      # SCD3
    s["Region"].loc[s["Region"].RegionID == 1, "RegionDescription"] = "Eastern Changed"    # SCD4
    s["Territories"].loc[s["Territories"].TerritoryID == s["Territories"].TerritoryID.iloc[0],
                         "TerritoryDescription"] = "Territory Changed"                    # SCD4
    s["Shippers"] = pd.concat([s["Shippers"], pd.DataFrame(
        [{"ShipperID": 99, "CompanyName": "Temporary Shipper", "Phone": "000"}])], ignore_index=True)

    # fact_error: an order of an unknown customer, and a line of an unknown product
    base = s["Orders"].iloc[0].to_dict()
    s["Orders"] = pd.concat([s["Orders"], pd.DataFrame([dict(base, OrderID=99001, CustomerID="ZZZZZ")])],
                            ignore_index=True)
    line = s["OrderDetails"].iloc[0].to_dict()
    s["OrderDetails"] = pd.concat([s["OrderDetails"], pd.DataFrame([
        dict(line, OrderID=99001, ProductID=1),
        dict(line, OrderID=int(base["OrderID"]), ProductID=999),
        dict(line, OrderID=10249, ProductID=1, Quantity=0),            # invalid -> quarantined
    ])], ignore_index=True)
    return _write_excel(s, tmp_path_factory.mktemp("raw") / "changed.xlsx")


@pytest.fixture(scope="module")
def halting_source(sheets, tmp_path_factory):
    s = {name: frame.copy() for name, frame in sheets.items()}
    s["OrderDetails"].loc[s["OrderDetails"].index[:200], "Discount"] = 1.5   # ~9% invalid > 5% threshold
    return _write_excel(s, tmp_path_factory.mktemp("raw") / "halting.xlsx")


def test_01_initial_load(db, query, sheets):
    result = _run(db)
    assert result["success"] is True, result
    assert query("SELECT COUNT(*) FROM dbo.FactOrders")[0][0] == len(sheets["OrderDetails"])
    assert query("SELECT COUNT(*) FROM dbo.fact_error")[0][0] == 0
    assert query("SELECT COUNT(*) FROM dbo.DimCustomers")[0][0] == len(sheets["Customers"])
    assert query("SELECT COUNT(*) FROM dbo.DimProducts WHERE IsCurrent = 1")[0][0] == len(sheets["Products"])
    # every fact row carries SOR_SK + staging_raw_id_sk and a valid smart date key
    assert query("SELECT COUNT(*) FROM dbo.FactOrders f JOIN dbo.Dim_SOR s ON s.SOR_SK = f.SOR_SK "
                 "WHERE s.staging_raw_table_name = 'OrderDetails' AND f.staging_raw_id_sk > 0")[0][0] \
        == len(sheets["OrderDetails"])
    assert query("SELECT COUNT(*) FROM dbo.FactOrders WHERE order_date_sk <> "
                 "CONVERT(INT, CONVERT(CHAR(8), OrderDate, 112))")[0][0] == 0


def test_02_audit_rows_written(db, query):
    run = query("SELECT TOP 1 execution_id, status, start_date_param, end_date_param, ended_at "
                "FROM audit.pipeline_runs ORDER BY started_at DESC")[0]
    assert run[1] == "SUCCESS" and str(run[2]) == START and str(run[3]) == END and run[4] is not None
    logs = query("SELECT task_name, status FROM audit.task_logs WHERE execution_id = ?", run[0])
    assert len(logs) == 12 and all(status == "SUCCESS" for _, status in logs)


def test_03_rerun_is_idempotent(db, query):
    before = query("SELECT COUNT(*), SUM(NetSalesAmount) FROM dbo.FactOrders")[0]
    dims_before = query("SELECT (SELECT COUNT(*) FROM dbo.DimCustomers), (SELECT COUNT(*) FROM dbo.DimProducts), "
                        "(SELECT COUNT(*) FROM dbo.DimRegion_History)")[0]
    result = _run(db)
    assert result["success"] is True
    for name, task in result["tasks"].items():
        if name != "ingest_staging":
            assert task["rows_inserted"] == task["rows_updated"] == task["rows_deleted"] == 0, name
    assert query("SELECT COUNT(*), SUM(NetSalesAmount) FROM dbo.FactOrders")[0] == before
    assert query("SELECT (SELECT COUNT(*) FROM dbo.DimCustomers), (SELECT COUNT(*) FROM dbo.DimProducts), "
                 "(SELECT COUNT(*) FROM dbo.DimRegion_History)")[0] == dims_before


def test_04_changed_source_run(db, changed_source):
    result = _run(db, raw=changed_source)
    assert result["success"] is True, result
    assert result["tasks"]["validate_staging"]["rows_quarantined"] == 1


def test_05_scd1_overwrites_in_place(query):
    rows = query("SELECT Description FROM dbo.DimCategories WHERE CategoryID_nk = 1")
    assert len(rows) == 1 and rows[0][0] == "SCD1 changed description"
    assert query("SELECT COUNT(*) FROM dbo.DimCategories")[0][0] == 8      # no new row for SCD1


def test_06_scd2_keeps_history_with_durable_key(query):
    rows = query("SELECT City, IsCurrent, ValidTo, Customer_durable_sk FROM dbo.DimCustomers "
                 "WHERE CustomerID_nk = 'ALFKI' ORDER BY Customer_sk")
    assert len(rows) == 2
    old, new = rows
    assert old[1] == 0 and old[2] is not None and old[0] == "Berlin"
    assert new[1] == 1 and new[2] is None and new[0] == "Hamburg"
    assert old[3] == new[3]                                   # same durable key
    assert query("SELECT COUNT(*) FROM dbo.DimProducts WHERE ProductID_nk = 1")[0][0] == 2


def test_07_scd2_point_in_time_fact_lookup(query):
    rows = query("SELECT DISTINCT c.IsCurrent FROM dbo.FactOrders f JOIN dbo.DimCustomers c "
                 "ON c.Customer_sk = f.Customer_sk WHERE c.CustomerID_nk = 'ALFKI'")
    assert [r[0] for r in rows] == [False]


def test_08_scd3_current_and_prior(query):
    row = query("SELECT ContactName, ContactName_Prev1, ContactName_Prev1_ValidTo FROM dbo.DimSuppliers "
                "WHERE SupplierID_nk = 1")[0]
    assert row[0] == "New Contact"
    assert row[1] == "Charlotte Cooper"
    server_yesterday = query("SELECT CONVERT(CHAR(8), DATEADD(DAY, -1, SYSDATETIME()), 112)")[0][0]
    assert row[2] == server_yesterday


def test_09_scd4_history_tables(query):
    current = query("SELECT Region_sk, RegionDescription FROM dbo.DimRegion WHERE RegionID_nk = 1")[0]
    history = query("SELECT Region_sk, RegionDescription, ValidTo FROM dbo.DimRegion_History WHERE RegionID_nk = 1")
    assert current[1] == "Eastern Changed"
    assert len(history) == 1 and history[0][0] == current[0] and history[0][1] == "Eastern"
    assert history[0][2] is not None
    region1_territories = query("SELECT COUNT(*) FROM dbo.DimTerritories WHERE RegionID_nk = 1")[0][0]
    changed = query("SELECT COUNT(*) FROM dbo.DimTerritories WHERE TerritoryDescription = 'Territory Changed'")[0][0]
    archived = query("SELECT COUNT(*) FROM dbo.DimTerritories_History")[0][0]
    assert changed == 1
    assert region1_territories <= archived <= region1_territories + 1
    assert query("SELECT COUNT(*) FROM dbo.DimTerritories_History h JOIN dbo.DimTerritories t "
                 "ON t.Territory_sk = h.Territory_sk WHERE t.TerritoryDescription = 'Territory Changed' "
                 "AND h.TerritoryDescription <> 'Territory Changed'")[0][0] == 1


def test_10_fact_error_routing(query):
    rows = query("SELECT OrderID_nk, ProductID_nk, error_reason, SOR_SK, staging_raw_id_sk "
                 "FROM dbo.fact_error ORDER BY OrderID_nk")
    reasons = {(r[0], r[1]): r[2] for r in rows}
    assert len(rows) == 2
    assert "CustomerID not found" in reasons[(99001, 1)]
    unknown_product = [reason for (order, product), reason in reasons.items() if product == 999]
    assert unknown_product and "ProductID not found" in unknown_product[0]
    assert all(r[3] is not None and r[4] > 0 for r in rows)
    assert query("SELECT COUNT(*) FROM dbo.FactOrders WHERE OrderID_dd = 99001 OR ProductID_dd = 999")[0][0] == 0


def test_11_validation_quarantine_logged(query):
    rows = query("SELECT staging_table, natural_key, field_name, severity FROM audit.validation_errors")
    assert [tuple(r) for r in rows] == [("OrderDetails", "10249|1", "Quantity", "QUARANTINE")]
    quarantined = query("SELECT TOP 1 rows_quarantined FROM audit.task_logs WHERE task_name = 'validate_staging' "
                        "ORDER BY task_log_id DESC")[0][0]
    assert quarantined == 1


def test_12_delete_for_scd1_with_delete(db, query):
    assert query("SELECT COUNT(*) FROM dbo.DimShippers WHERE ShipperID_nk = 99")[0][0] == 1
    result = _run(db)                      # original source: shipper 99 is gone
    assert result["success"] is True
    assert query("SELECT COUNT(*) FROM dbo.DimShippers WHERE ShipperID_nk = 99")[0][0] == 0
    assert result["tasks"]["update_dim_shippers"]["rows_deleted"] == 1
    # the fixed source clears the error rows for the window
    assert query("SELECT COUNT(*) FROM dbo.fact_error")[0][0] == 0


def test_13_validation_halt_skips_downstream(db, query, halting_source):
    facts_before = query("SELECT COUNT(*) FROM dbo.FactOrders")[0][0]
    result = _run(db, raw=halting_source)
    assert result["success"] is False
    run_id = result["execution_id"]
    status = query("SELECT status, error_message FROM audit.pipeline_runs WHERE execution_id = ?", run_id)[0]
    assert status[0] == "FAILED" and "HALT" in status[1]
    logs = dict(query("SELECT task_name, status FROM audit.task_logs WHERE execution_id = ?", run_id))
    assert logs["validate_staging"] == "FAILED"
    assert logs["update_fact"] == "SKIPPED" and logs["update_dim_customers"] == "SKIPPED"
    assert query("SELECT COUNT(*) FROM audit.validation_errors WHERE severity = 'HALT'")[0][0] == 200
    assert query("SELECT COUNT(*) FROM dbo.FactOrders")[0][0] == facts_before


def test_14_invalid_window_rejected(db):
    result = _run(db, start="1998-01-01", end="1997-01-01")
    assert result["success"] is False
