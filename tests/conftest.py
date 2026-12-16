from __future__ import annotations

import sys
from datetime import datetime
from decimal import Decimal
from pathlib import Path
from unittest.mock import MagicMock

import pytest

PROJECT_ROOT = Path(__file__).resolve().parents[1]
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

import logger as pipeline_logger  # noqa: E402

try:  # the real driver class when the ODBC driver is installed
    import pyodbc  # noqa: E402

    PyodbcError = pyodbc.Error
except ImportError:  # pragma: no cover - lets unit tests run on machines without unixODBC
    class PyodbcError(Exception):
        pass


@pytest.fixture(autouse=True)
def isolated_log_file(tmp_path, monkeypatch):
    log_file = tmp_path / "test_pipeline_log.txt"
    monkeypatch.setattr(pipeline_logger, "LOG_FILE", log_file)
    return log_file


@pytest.fixture
def pyodbc_error():
    return PyodbcError


@pytest.fixture
def valid_config_text():
    return (
        "[sql_server]\n"
        "driver = ODBC Driver 18 for SQL Server\n"
        "server = localhost,1433\n"
        "database = ORDER_DDS\n"
        "username = sa\n"
        "password = Test#Passw0rd\n"
        "trust_server_certificate = yes\n"
    )


@pytest.fixture
def config_file(tmp_path, valid_config_text):
    path = tmp_path / "sql_server_config.cfg"
    path.write_text(valid_config_text, encoding="utf-8")
    return path


@pytest.fixture(autouse=True)
def clean_db_env(monkeypatch):
    for name in ("MSSQL_SA_PASSWORD", "MSSQL_HOST", "MSSQL_PORT", "MSSQL_DATABASE", "MSSQL_USER",
                 "ODBC_DRIVER", "SQL_SERVER_CONFIG"):
        monkeypatch.delenv(name, raising=False)


@pytest.fixture
def mock_cursor():
    cursor = MagicMock(name="cursor")
    cursor.description = [("rows_read",), ("rows_inserted",), ("rows_updated",), ("rows_deleted",)]
    cursor.fetchall.return_value = [(10, 3, 2, 1)]
    cursor.nextset.return_value = False
    return cursor


@pytest.fixture
def mock_conn(mock_cursor):
    conn = MagicMock(name="connection")
    conn.cursor.return_value = mock_cursor
    return conn


@pytest.fixture
def valid_order_detail():
    return {"staging_raw_id_sk": 1, "OrderID": 10248, "ProductID": 11, "UnitPrice": Decimal("14.00"),
            "Quantity": 12, "Discount": Decimal("0.00")}


@pytest.fixture
def valid_order():
    return {"staging_raw_id_sk": 1, "OrderID": 10248, "CustomerID": "VINET", "EmployeeID": 5,
            "OrderDate": datetime(1996, 7, 4), "RequiredDate": datetime(1996, 8, 1),
            "ShippedDate": datetime(1996, 7, 16), "ShipVia": 3, "Freight": Decimal("32.38"),
            "ShipName": "Vins et alcools Chevalier", "ShipCountry": "France", "TerritoryID": 1}


@pytest.fixture
def valid_product():
    return {"staging_raw_id_sk": 1, "ProductID": 1, "ProductName": "Chai", "SupplierID": 1, "CategoryID": 1,
            "QuantityPerUnit": "10 boxes x 20 bags", "UnitPrice": Decimal("18.00"), "UnitsInStock": 39,
            "UnitsOnOrder": 0, "ReorderLevel": 10, "Discontinued": False}


@pytest.fixture
def valid_employee():
    return {"staging_raw_id_sk": 1, "EmployeeID": 2, "LastName": "Fuller", "FirstName": "Andrew",
            "BirthDate": datetime(1952, 2, 19), "HireDate": datetime(1992, 8, 14), "ReportsTo": None}
