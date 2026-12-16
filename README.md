# DS 206 — Group Project #2: Dimensional Data Store & ETL Pipeline (Group 2)

A reproducible, containerized SQL Server **Dimensional Data Store (`ORDER_DDS`)** for the
Northwind-style order data in `data/raw_data_source.xlsx`. The project includes:

- a **Python ETL pipeline** (`python main.py --start_date … --end_date …`),
- **Pydantic** post-staging data-quality validation (quarantine / halt),
- parametrized **T-SQL MERGE** scripts for **SCD1–SCD4** dimensions, a snapshot fact table and `fact_error`,
- **audit tables** with a per-run `execution_id`, a structured log file,
- a **pytest** suite (unit, validation, orchestration and Docker integration tests),
- a **Power BI** dashboard guide (`dashboard/`).

## Team Members

- [Sargis Shahinyan](https://github.com/minderappinfo-ops)
- [Arshak Baghdasaryan](https://github.com/arshaluysbaghdasaryang)
- [Vardan Grigoryan](https://github.com/vardangrigoryan1)
- [Milena Mkrtumyan](https://github.com/MilenaMkrtumyan)
- [Mkrtich Grigoryan](https://github.com/MkrtichGrig)

**Instructor:** [Arman Asryan](https://github.com/Arman-Asryan)

---

## 1. Architecture

```
 data/raw_data_source.xlsx
          │  ingest_staging  (truncate + reload, 1 transaction)
          ▼
 ORDER_DDS.dbo staging raw tables  (Categories … OrderDetails, staging_raw_id_sk IDENTITY)
          │  validate_staging (Pydantic) ── invalid rows ──► audit.validation_errors
          ▼                                                 (QUARANTINE or HALT)
 update_dim_*.sql  (8 dimensions, SCD1–SCD4, Dim_SOR + staging_raw_id_sk + _nk on every row)
          │
          ├─► update_fact.sql        ──► dbo.FactOrders  (SNAPSHOT, MERGE, start/end window)
          └─► update_fact_error.sql  ──► dbo.fact_error  (rows with missing/invalid natural keys)

 every run:  audit.pipeline_runs (1 row)  +  audit.task_logs (1 row per task)
             logs/logs_dimensional_data_pipeline.txt  (every line carries the execution_id)
```

### Group 2 dimensional model (Table 3 of the assignment)

| Table | Type | How it is implemented (`pipeline_dimensional_data/queries/`) |
|---|---|---|
| `DimCategories` | SCD1 | `MERGE … WITH (UPDLOCK, HOLDLOCK)`, `ISNULL` change detection, overwrite in place |
| `DimCustomers` | SCD2 | expire the current row (`ValidTo`, `IsCurrent = 0`), then insert the new version; `Customer_durable_sk` from `SEQUENCE dbo.Customer_DURABLE_SK_Seq` |
| `DimEmployees` | SCD1 with delete | MERGE + self-referencing `Manager_sk` resolved on surrogate keys; rows missing from the source are deleted |
| `DimProducts` | SCD2 | same as customers, flattened with `CategoryName` and `SupplierCompanyName`; `Product_DURABLE_SK_Seq` |
| `DimRegion` | SCD4 | MERGE into the current table, `OUTPUT DELETED.*, $action` → old versions archived into `DimRegion_History` |
| `DimShippers` | SCD1 with delete | MERGE + delete of rows that left the source |
| `DimSuppliers` | SCD3 with delete | `ContactName` (current) + `ContactName_Prev1` + `ContactName_Prev1_ValidTo` (`CHAR(8)` YYYYMMDD = yesterday) |
| `DimTerritories` | SCD4 | like `DimRegion`, history in `DimTerritories_History`, flattened `RegionDescription` |
| `DimDate` | static | smart key `date_sk INT` = YYYYMMDD, 1995-01-01 … 2030-12-31, created and filled by the DDL |
| `FactOrders` | SNAPSHOT | grain = one order line (`OrderID_dd`, `ProductID_dd`), `MERGE` with `start_date`/`end_date` window, `NetSalesAmount = Quantity × UnitPrice × (1 − Discount)` |
| `fact_error` | error table | order lines that could not enter `FactOrders`, with `error_reason` |
| `Dim_SOR` | metadata | one row per staging raw table; every dimension/fact row stores its `SOR_SK` + `staging_raw_id_sk` |

Design decisions (course conventions):

- **Surrogate keys** are `IDENTITY`; natural keys end in `_nk`, degenerate dimensions in `_dd`.
- **SCD2 lookups are point-in-time.** A fact row joins the version valid on its `OrderDate`
  (`OrderDate >= ValidFrom AND (ValidTo IS NULL OR OrderDate < ValidTo)`). The first version of
  each customer/product starts at `1900-01-01`, so historical orders always find it.
- **Deletes never break referential integrity.** FKs are `ON DELETE NO ACTION`, so the
  "with delete" dimensions only delete members that `FactOrders` no longer references.
- **The fact is a snapshot of the window.** Lines inside `[start_date, end_date]` are inserted or
  updated; lines that disappeared from the source in that window are deleted
  (`WHEN NOT MATCHED BY SOURCE AND OrderDate BETWEEN @start_date AND @end_date THEN DELETE`).
  Rows outside the window are never touched.
- **Every script is idempotent.** Running the same window twice changes 0 rows (this is covered by tests).

---

## 2. Repository layout

```
├── README.md
├── main.py                      # CLI entry point
├── utils.py                     # flow-agnostic helpers: config, SQL loading/rendering, UUID, connections
├── logger.py                    # structured logger (execution_id on every line)
├── sql_server_config.cfg.example# connection template (committed, no secret)
├── sql_server_config.cfg        # real config with the password — git-ignored, created by docker/start.sh
├── requirements.txt             # pinned: pydantic, pyodbc, pytest, pytest-mock, pandas, openpyxl
├── pytest.ini
├── data/raw_data_source.xlsx    # source workbook (10 sheets)
├── docker/
│   ├── docker-compose.yml       # SQL Server 2019 + one-shot db-init container
│   ├── init_db.sh               # runs the 3 DDL scripts with sqlcmd on startup
│   ├── start.sh                 # macOS/Linux launcher: creates the config + password, runs compose
│   └── start.ps1                # Windows PowerShell launcher (same behaviour)
├── infrastructure_initiation/
│   ├── dimensional_db_creation.sql        # CREATE DATABASE ORDER_DDS
│   ├── staging_raw_table_creation.sql     # 10 staging raw tables with staging_raw_id_sk
│   └── dimensional_db_table_creation.sql  # audit schema, Dim_SOR, sequences, DimDate, dims, fact, fact_error
├── pipeline_dimensional_data/
│   ├── config.py                # table names, task order, validation threshold
│   ├── validators.py            # Pydantic staging models
│   ├── tasks.py                 # atomic tasks + audit logging
│   ├── flow.py                  # DimensionalDataFlow orchestration class
│   └── queries/                 # update_dim_{table}.sql (8), update_fact.sql, update_fact_error.sql
├── logs/logs_dimensional_data_pipeline.txt
├── dashboard/                   # Power BI guide, DAX measures, group2_dashboard.pbix
└── tests/                       # conftest + 5 test modules
```

---

## 3. Setup

### 3.1 Prerequisites

| Tool | Notes |
|---|---|
| Docker | Docker Desktop, or Colima on macOS (`brew install colima docker docker-compose`) |
| Python 3.10+ | |
| Microsoft ODBC Driver 18 for SQL Server | needed by `pyodbc` (see below) |

ODBC driver installation:

```bash
# macOS (Homebrew)
brew tap microsoft/mssql-release https://github.com/Microsoft/homebrew-mssql-release
HOMEBREW_ACCEPT_EULA=Y brew install unixodbc msodbcsql18
```

- **Windows:** install "ODBC Driver 18 for SQL Server" from Microsoft.
- **Ubuntu:** follow Microsoft's `msodbcsql18` apt instructions.

### 3.2 Configuration and security (no password in Git)

The connection settings live in `sql_server_config.cfg` (INI format, section `[sql_server]`):

```ini
[sql_server]
driver = ODBC Driver 18 for SQL Server
server = localhost,1433
database = ORDER_DDS
username = sa
password = <generated, never committed>
trust_server_certificate = yes
encrypt = yes
```

How the password is protected:

- `sql_server_config.cfg` is listed in `.gitignore`. Only `sql_server_config.cfg.example` (with `password = CHANGE_ME`) is committed.
- On the first run, `docker/start.sh` (or `docker\start.ps1`) copies the template and generates a
  **random strong SA password**. It writes the password into the file with `chmod 600` and never prints it.
- Docker and Python read the **same file**. `start.sh` hands the password to Docker through the
  environment variable `MSSQL_SA_PASSWORD` (the config file is not mounted into containers).
  `utils.load_db_config()` reads it for the pipeline.
- Environment variables override the file, e.g. for CI:

  | Variable | Overrides |
  |---|---|
  | `MSSQL_SA_PASSWORD` | `password` |
  | `MSSQL_USER` | `username` |
  | `MSSQL_HOST` | host part of `server` |
  | `MSSQL_PORT` | port part of `server` (and the host port published by Docker) |
  | `MSSQL_DATABASE` | `database` |
  | `ODBC_DRIVER` | `driver` |
  | `SQL_SERVER_CONFIG` | path of the config file |

- `utils.load_db_config()` refuses to run with a missing file, an empty file, a missing key or the `CHANGE_ME` placeholder.
- The pipeline never builds SQL from user input. Identifiers (database/schema/table) are whitelisted with
  `^[A-Za-z_][A-Za-z0-9_]*$`, and values (`start_date`, `end_date`, `execution_id`) are bound as `?` parameters.

> Port 1433 already in use (e.g. another SQL Server container)? Set `server = localhost,14333`
> in `sql_server_config.cfg`. `start.sh` then publishes the container on 14333 and Python connects there.

### 3.3 Start SQL Server and create ORDER_DDS (Docker)

From the repository root of a fresh clone or the downloaded zip:

```bash
chmod +x docker/start.sh       # only needed if the zip lost the executable bit
./docker/start.sh              # = docker compose up -d
./docker/start.sh logs -f db-init
```

On Windows (PowerShell):

```powershell
powershell -ExecutionPolicy Bypass -File docker\start.ps1
```

`db-init` waits until SQL Server is healthy, then runs the three DDL scripts in order:

1. `dimensional_db_creation.sql`
2. `staging_raw_table_creation.sql`
3. `dimensional_db_table_creation.sql`

It ends with `ORDER_DDS initialization completed successfully.` The DDL is rerunnable:
`DROP … IF EXISTS` runs facts first, then dimensions.

Useful commands:

```bash
./docker/start.sh ps
./docker/start.sh down        # stop, keep data
./docker/start.sh down -v     # stop and delete the database volume (full reset)
```

### 3.4 Python environment

```bash
python3 -m venv .venv
source .venv/bin/activate          # Windows: .venv\Scripts\activate
pip install -r requirements.txt
```

---

## 4. Running the pipeline (CLI)

```bash
python main.py --start_date=1996-07-01 --end_date=1998-05-31
```

| Argument | Required | Meaning |
|---|---|---|
| `--start_date` | yes | first `OrderDate` (YYYY-MM-DD) loaded into `FactOrders` / `fact_error` |
| `--end_date` | yes | last `OrderDate` of the window (must be ≥ start_date) |
| `--config` | no | path to another config file |
| `--raw_data` | no | path to another source workbook |

The source data covers orders from **1996-07-04 to 1998-05-06**. Other examples:

```bash
python main.py --start_date=1997-01-01 --end_date=1997-12-31   # one year
python main.py --start_date=1996-07-01 --end_date=1998-05-31   # run again: idempotent, 0 changes
```

Output: a per-task summary and the run's `execution_id`. Exit code 0 means success, 1 means failure.

### Task order and dependency gating

`DimensionalDataFlow.exec(start_date, end_date)` (in `pipeline_dimensional_data/flow.py`):

1. generates `execution_id` in `__init__` (`utils.generate_execution_id()`, UUID4);
2. registers the run in `audit.pipeline_runs` (`RUNNING`);
3. runs the tasks in this order. A task runs **only if every prerequisite returned `{'success': True}`**;
   otherwise it is logged as `SKIPPED`.

| # | Task | Prerequisites |
|---|---|---|
| 1 | `ingest_staging` | — |
| 2 | `validate_staging` | ingest_staging |
| 3 | `update_dim_categories` | validate_staging |
| 4 | `update_dim_suppliers` | validate_staging |
| 5 | `update_dim_region` | validate_staging |
| 6 | `update_dim_territories` | validate_staging, update_dim_region |
| 7 | `update_dim_shippers` | validate_staging |
| 8 | `update_dim_employees` | validate_staging |
| 9 | `update_dim_customers` | validate_staging |
| 10 | `update_dim_products` | validate_staging, update_dim_categories, update_dim_suppliers |
| 11 | `update_fact` | all 8 dimensions |
| 12 | `update_fact_error` | all 8 dimensions |

4. sets the run to `SUCCESS` or `FAILED` (with the first error message).

**Atomicity:** each task runs in its own transaction on a connection with `autocommit=False`.
It commits on success and rolls back on any error (`pyodbc.Error`, missing file, …).
The SQL scripts also use `SET XACT_ABORT ON`.

Audit rows are written through a **separate autocommit connection**, so a rolled-back task still leaves its `FAILED` log row.

---

## 5. Data quality rules (Pydantic, `pipeline_dimensional_data/validators.py`)

Validation runs **right after staging ingestion and before any dimension/fact task**.
Models use `strict=True`, so wrong data types are rejected and never silently coerced.

| Staging table | Rules |
|---|---|
| all | primary key present, integer and > 0 (Table 1 PKs); required names not blank; text length within column size |
| Customers | `CustomerID` matches `^[A-Z0-9]{5}$`; `CompanyName` required |
| Employees | `BirthDate` < `HireDate`; dates between 1900-01-01 and today; `ReportsTo` ≠ own `EmployeeID` |
| Products | `SupplierID`, `CategoryID` > 0; `UnitPrice` > 0; `UnitsInStock`, `UnitsOnOrder`, `ReorderLevel` ≥ 0; `Discontinued` boolean |
| Orders | dates between 1900-01-01 and today; `RequiredDate` and `ShippedDate` not before `OrderDate`; `Freight` ≥ 0 |
| OrderDetails | `UnitPrice` > 0; `Quantity` > 0 (integer); `Discount` in [0, 1] |

Severity:

- **QUARANTINE:** if a table's invalid share is ≤ `VALIDATION_HALT_THRESHOLD` (5 %, in `config.py`),
  each failure goes into `audit.validation_errors` with:
  - row identifiers (`staging_raw_id_sk`, `natural_key`),
  - the `field_name`, the Pydantic `error_message`,
  - the raw record as JSON.

  The invalid rows are removed from staging and the batch continues.
- **HALT:** above the threshold the batch is treated as corrupt. Errors are logged with severity
  `HALT`, the task returns `{'success': False}`, and all downstream tasks are `SKIPPED`.

The counts are recorded in `audit.task_logs.rows_read` / `rows_quarantined` of the `validate_staging` task.

**Missing natural keys are handled by `fact_error`, not by validation.** Examples:

- an order with an unknown customer,
- a line with an unknown product,
- a `NULL` `OrderDate`.

`update_fact_error.sql` writes these lines to `dbo.fact_error` with a readable `error_reason`
(e.g. `CustomerID not found in DimCustomers: ZZZZZ`), plus `SOR_SK` and `staging_raw_id_sk`.

---

## 6. Audit schema

| Table | Columns |
|---|---|
| `audit.pipeline_runs` | `execution_id` UNIQUEIDENTIFIER PK, `start_date_param`, `end_date_param`, `started_at`, `ended_at`, `status` (`RUNNING`/`SUCCESS`/`FAILED`), `error_message` |
| `audit.task_logs` | `task_log_id` IDENTITY PK, `execution_id` FK → pipeline_runs, `task_name`, `source_table`, `target_table`, `started_at`, `ended_at`, `rows_read`, `rows_inserted`, `rows_updated`, `rows_deleted`, `rows_quarantined`, `status` (`RUNNING`/`SUCCESS`/`FAILED`/`SKIPPED`) |
| `audit.validation_errors` | `validation_error_id`, `execution_id` FK, `staging_table`, `staging_raw_id_sk`, `natural_key`, `field_name`, `error_message`, `severity` (`QUARANTINE`/`HALT`), `raw_record` (JSON), `logged_at` |

Useful audit queries:

```sql
-- latest runs
SELECT TOP 10 execution_id, start_date_param, end_date_param, started_at, ended_at, status, error_message
FROM ORDER_DDS.audit.pipeline_runs ORDER BY started_at DESC;

-- task telemetry of the latest run
SELECT t.task_name, t.status, t.rows_read, t.rows_inserted, t.rows_updated, t.rows_deleted,
       t.rows_quarantined, DATEDIFF(SECOND, t.started_at, t.ended_at) AS seconds
FROM ORDER_DDS.audit.task_logs t
WHERE t.execution_id = (SELECT TOP 1 execution_id FROM ORDER_DDS.audit.pipeline_runs ORDER BY started_at DESC)
ORDER BY t.task_log_id;

-- failed or skipped tasks
SELECT r.started_at, t.task_name, t.status, r.error_message
FROM ORDER_DDS.audit.task_logs t JOIN ORDER_DDS.audit.pipeline_runs r ON r.execution_id = t.execution_id
WHERE t.status IN ('FAILED', 'SKIPPED') ORDER BY r.started_at DESC;

-- data-quality failures per table / field
SELECT staging_table, field_name, severity, COUNT(*) AS errors
FROM ORDER_DDS.audit.validation_errors GROUP BY staging_table, field_name, severity;

-- rejected fact rows
SELECT OrderID_nk, ProductID_nk, error_reason, logged_at FROM ORDER_DDS.dbo.fact_error;

-- SCD2 history of one customer
SELECT CustomerID_nk, Customer_durable_sk, City, ValidFrom, ValidTo, IsCurrent
FROM ORDER_DDS.dbo.DimCustomers WHERE CustomerID_nk = 'ALFKI' ORDER BY Customer_sk;
```

Log file: `logs/logs_dimensional_data_pipeline.txt`. Each line has this format:

```
2026-12-16 15:02:11 | INFO     | 3f6c1d2e-…-uuid | dimensional_data_pipeline.flow | Task update_fact succeeded: read=2155 inserted=2155 …
```

---

## 7. Tests

```bash
pytest                       # everything (integration tests need the Docker SQL Server)
pytest -m "not integration"  # unit tests only, no database needed
pytest -v tests/test_integration.py
```

| Module | What it checks |
|---|---|
| `test_utils.py` | config parsing: `FileNotFoundError`, empty config, missing section/key, placeholder password, env overrides; SQL loading; identifier whitelisting / injection; null parameters; `pyodbc.Error` from `connect` (mocked) |
| `test_validators.py` | every Pydantic model accepts valid records and rejects wrong types, missing keys and out-of-range values (prices, quantities, discount [0, 1], date order, future dates) |
| `test_tasks.py` | mocked pyodbc: success → commit; `pyodbc.Error` → rollback + `{'success': False}`; missing SQL file; null window dates; quarantine vs halt; audit statements |
| `test_flow.py` | `DimensionalDataFlow.exec()` gating: failed upstream → downstream `SKIPPED`; independent branches still run; invalid dates / missing config; connections closed; `execution_id` on every log line; CLI parsing |
| `test_integration.py` | builds a separate `ORDER_DDS_TEST` from the DDL scripts on the Docker SQL Server, then verifies on seeded data: initial load, audit rows, **idempotent re-run**, SCD1 overwrite, SCD2 versions + durable key + point-in-time fact lookup, SCD3 prior value + `ValidTo`, SCD4 history tables, SCD1-with-delete, `fact_error` routing, quarantine, HALT with skipped tasks |

The integration tests skip themselves when SQL Server is not reachable. Unit tests mock pyodbc and the file system.

---

## 8. Power BI dashboard (extra credit)

See [`dashboard/README.md`](dashboard/README.md) for connection steps, model relationships, the
DAX measures (≥ 8 date-intelligence, ≥ 5 `CALCULATE` + `FILTER`), the page layout, tooltip,
drill-through and Reset-slicers buttons.

In Power BI Desktop, connect to `localhost,1433` → `ORDER_DDS` (Import mode). Power BI keeps the
SQL credentials in the local data-source settings, not in the `.pbix`.

---

## 9. Troubleshooting

| Symptom | Fix |
|---|---|
| `Database config not found` | run `./docker/start.sh` once (creates `sql_server_config.cfg`) |
| `password … is still the template placeholder` | run `./docker/start.sh`, or set `MSSQL_SA_PASSWORD` |
| `Login failed for user 'sa'` after a new password was generated | the volume still has the old password: `./docker/start.sh down -v` then `./docker/start.sh` |
| `port is already allocated` | another SQL Server uses 1433: set `server = localhost,14333` in the config |
| `Can't open lib 'ODBC Driver 18 for SQL Server'` / `libodbc.2.dylib` missing | install the ODBC driver (§3.1) |
| `docker compose` not found (Colima) | `brew install docker-compose`; `start.sh` falls back to `docker-compose` |
| Apple Silicon | the image runs as `linux/amd64` (emulated); the first start takes ~1 min |
