from __future__ import annotations

from pathlib import Path

PACKAGE_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = PACKAGE_DIR.parent
QUERIES_DIR = PACKAGE_DIR / "queries"
RAW_DATA_PATH = PROJECT_ROOT / "data" / "raw_data_source.xlsx"

DIM_SCHEMA = "dbo"
STAGING_SCHEMA = "dbo"
AUDIT_SCHEMA = "audit"
FACT_TABLE = "FactOrders"
FACT_ERROR_TABLE = "fact_error"

VALIDATION_HALT_THRESHOLD = 0.05

# Excel sheet -> staging table, in load order (parents before children).
STAGING_TABLES = [
    "Categories", "Customers", "Employees", "Region", "Shippers",
    "Suppliers", "Territories", "Products", "Orders", "OrderDetails",
]

DIMENSION_TASKS = [
    {"task": "update_dim_categories",  "sql": "update_dim_categories.sql",  "table": "DimCategories",
     "source": "Categories",  "scd": "SCD1"},
    {"task": "update_dim_suppliers",   "sql": "update_dim_suppliers.sql",   "table": "DimSuppliers",
     "source": "Suppliers",   "scd": "SCD3 with delete", "needs_fact_table": True},
    {"task": "update_dim_region",      "sql": "update_dim_region.sql",      "table": "DimRegion",
     "source": "Region",      "scd": "SCD4", "history_table": "DimRegion_History"},
    {"task": "update_dim_territories", "sql": "update_dim_territories.sql", "table": "DimTerritories",
     "source": "Territories", "scd": "SCD4", "history_table": "DimTerritories_History"},
    {"task": "update_dim_shippers",    "sql": "update_dim_shippers.sql",    "table": "DimShippers",
     "source": "Shippers",    "scd": "SCD1 with delete", "needs_fact_table": True},
    {"task": "update_dim_employees",   "sql": "update_dim_employees.sql",   "table": "DimEmployees",
     "source": "Employees",   "scd": "SCD1 with delete", "needs_fact_table": True},
    {"task": "update_dim_customers",   "sql": "update_dim_customers.sql",   "table": "DimCustomers",
     "source": "Customers",   "scd": "SCD2"},
    {"task": "update_dim_products",    "sql": "update_dim_products.sql",    "table": "DimProducts",
     "source": "Products",    "scd": "SCD2"},
]

FACT_TASK = {"task": "update_fact", "sql": "update_fact.sql", "table": FACT_TABLE,
             "source": "Orders, OrderDetails"}
FACT_ERROR_TASK = {"task": "update_fact_error", "sql": "update_fact_error.sql", "table": FACT_ERROR_TABLE,
                   "source": "Orders, OrderDetails"}
