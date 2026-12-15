# DS 206 — Group Project #2: Dimensional Data Store & ETL Pipeline (Group 2)

Containerized SQL Server Dimensional Data Store (`ORDER_DDS`), Pydantic post-staging validation, idempotent T-SQL ETL pipeline (`SCD1`–`SCD4`, `FactOrders`, `fact_error`), audit logging, `pytest` test suite, and Power BI analytics dashboard (`group2_dashboard.pbix`).

## Group 2 Dimensional Schema Specification
* **DimCategories:** SCD1
* **DimCustomers:** SCD2
* **DimEmployees:** SCD1 with delete
* **DimProducts:** SCD2
* **DimRegion:** SCD4
* **DimShippers:** SCD1 with delete
* **DimSuppliers:** SCD3 with delete (one attribute, current and prior)
* **DimTerritories:** SCD4
* **FactOrders:** SNAPSHOT
* **Metadata & Error Tables:** `Dim_SOR`, `fact_error`, `audit.pipeline_runs`, `audit.task_logs`

## Contribution Workflow
* Every Group 2 member works on a dedicated feature branch and merges into `main` via Pull Request (minimum 1 PR per member).

## Setup & Execution

    # 1. Start Dockerized SQL Server (reads the password from sql_server_config.cfg)
    ./docker/start.sh
    #    other compose commands go through the same script, e.g.
    #    ./docker/start.sh logs -f db-init
    #    ./docker/start.sh down

    # 2. Install Python environment
    python -m venv .venv
    source .venv/bin/activate
    pip install -r requirements.txt

    # 3. Execute ETL pipeline
    python main.py --start_date=1996-07-04 --end_date=1998-05-06

    # 4. Run tests
    pytest -v
