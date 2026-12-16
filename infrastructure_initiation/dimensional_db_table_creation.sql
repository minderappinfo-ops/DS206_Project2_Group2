-- Static DDL: Audit tables, Dim_SOR, Sequences, DimDate, Dimensions (SCD1-SCD4), FactOrders, fact_error

USE ORDER_DDS;
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF SCHEMA_ID(N'audit') IS NULL
BEGIN
    EXEC(N'CREATE SCHEMA audit;');
END;
GO

DROP TABLE IF EXISTS dbo.fact_error;
DROP TABLE IF EXISTS dbo.FactOrders;
DROP TABLE IF EXISTS dbo.DimDate;
DROP TABLE IF EXISTS dbo.DimTerritories_History;
DROP TABLE IF EXISTS dbo.DimTerritories;
DROP TABLE IF EXISTS dbo.DimRegion_History;
DROP TABLE IF EXISTS dbo.DimRegion;
DROP TABLE IF EXISTS dbo.DimSuppliers;
DROP TABLE IF EXISTS dbo.DimShippers;
DROP TABLE IF EXISTS dbo.DimProducts;
DROP TABLE IF EXISTS dbo.DimEmployees;
DROP TABLE IF EXISTS dbo.DimCustomers;
DROP TABLE IF EXISTS dbo.DimCategories;
DROP TABLE IF EXISTS dbo.Dim_SOR;
DROP TABLE IF EXISTS audit.validation_errors;
DROP TABLE IF EXISTS audit.task_logs;
DROP TABLE IF EXISTS audit.pipeline_runs;
GO

DROP SEQUENCE IF EXISTS dbo.Customer_DURABLE_SK_Seq;
DROP SEQUENCE IF EXISTS dbo.Product_DURABLE_SK_Seq;
GO

CREATE SEQUENCE dbo.Customer_DURABLE_SK_Seq
    AS INT
    START WITH 1
    INCREMENT BY 1;
GO

CREATE SEQUENCE dbo.Product_DURABLE_SK_Seq
    AS INT
    START WITH 1
    INCREMENT BY 1;
GO

CREATE TABLE audit.pipeline_runs (
    execution_id     UNIQUEIDENTIFIER NOT NULL PRIMARY KEY,
    start_date_param DATE             NULL,
    end_date_param   DATE             NULL,
    started_at       DATETIME2(0)     NOT NULL DEFAULT SYSDATETIME(),
    ended_at         DATETIME2(0)     NULL,
    status           VARCHAR(20)      NOT NULL CHECK (status IN ('RUNNING', 'SUCCESS', 'FAILED')),
    error_message    NVARCHAR(4000)   NULL
);
GO

CREATE TABLE audit.task_logs (
    task_log_id      INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    execution_id     UNIQUEIDENTIFIER  NOT NULL REFERENCES audit.pipeline_runs(execution_id),
    task_name        NVARCHAR(150)     NOT NULL,
    source_table     NVARCHAR(150)     NULL,
    target_table     NVARCHAR(150)     NULL,
    started_at       DATETIME2(0)      NOT NULL DEFAULT SYSDATETIME(),
    ended_at         DATETIME2(0)      NULL,
    rows_read        INT               NOT NULL DEFAULT 0,
    rows_inserted    INT               NOT NULL DEFAULT 0,
    rows_updated     INT               NOT NULL DEFAULT 0,
    rows_deleted     INT               NOT NULL DEFAULT 0,
    rows_quarantined INT               NOT NULL DEFAULT 0,
    status           VARCHAR(20)       NOT NULL CHECK (status IN ('RUNNING', 'SUCCESS', 'FAILED', 'SKIPPED'))
);
GO

-- Pydantic validation failures
CREATE TABLE audit.validation_errors (
    validation_error_id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    execution_id        UNIQUEIDENTIFIER  NOT NULL REFERENCES audit.pipeline_runs(execution_id),
    staging_table       NVARCHAR(100)     NOT NULL,
    staging_raw_id_sk   INT               NULL,
    natural_key         NVARCHAR(100)     NULL,
    field_name          NVARCHAR(150)     NOT NULL,
    error_message       NVARCHAR(1000)    NOT NULL,
    severity            VARCHAR(20)       NOT NULL CHECK (severity IN ('QUARANTINE', 'HALT')),
    raw_record          NVARCHAR(MAX)     NULL,
    logged_at           DATETIME2(0)      NOT NULL DEFAULT SYSDATETIME()
);
GO

CREATE TABLE dbo.Dim_SOR (
    SOR_SK                 INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    staging_raw_table_name NVARCHAR(100)     NOT NULL UNIQUE,
    source_system          NVARCHAR(100)     NOT NULL DEFAULT N'raw_data_source.xlsx',
    created_at             DATETIME2(0)      NOT NULL DEFAULT SYSDATETIME()
);
GO

INSERT INTO dbo.Dim_SOR (staging_raw_table_name)
VALUES
    (N'Categories'),
    (N'Customers'),
    (N'Employees'),
    (N'OrderDetails'),
    (N'Orders'),
    (N'Products'),
    (N'Region'),
    (N'Shippers'),
    (N'Suppliers'),
    (N'Territories');
GO

CREATE TABLE dbo.DimDate (
    date_sk          INT          NOT NULL PRIMARY KEY,   -- YYYYMMDD
    full_date        DATE         NOT NULL UNIQUE,
    calendar_year    SMALLINT     NOT NULL,
    calendar_quarter TINYINT      NOT NULL,
    quarter_name     CHAR(2)      NOT NULL,
    month_num        TINYINT      NOT NULL,
    month_name       VARCHAR(15)  NOT NULL,
    year_month       CHAR(7)      NOT NULL,               -- YYYY-MM
    day_of_month     TINYINT      NOT NULL,
    iso_weekday_num  TINYINT      NOT NULL,               -- 1=Mon .. 7=Sun
    weekday_name     VARCHAR(15)  NOT NULL,
    is_weekend       BIT          NOT NULL
);
GO

DECLARE @StartDate DATE = '1995-01-01';
DECLARE @EndDate   DATE = '2030-12-31';

WITH DateSeries AS (
    SELECT @StartDate AS d
    UNION ALL
    SELECT DATEADD(DAY, 1, d) FROM DateSeries WHERE d < @EndDate
)
INSERT INTO dbo.DimDate (
    date_sk, full_date, calendar_year, calendar_quarter, quarter_name, month_num, month_name,
    year_month, day_of_month, iso_weekday_num, weekday_name, is_weekend
)
SELECT
    YEAR(d) * 10000 + MONTH(d) * 100 + DAY(d),
    d,
    YEAR(d),
    DATEPART(QUARTER, d),
    CONCAT('Q', DATEPART(QUARTER, d)),
    MONTH(d),
    DATENAME(MONTH, d),
    CONVERT(CHAR(7), d, 126),
    DAY(d),
    ((DATEPART(WEEKDAY, d) + @@DATEFIRST - 2) % 7) + 1,
    DATENAME(WEEKDAY, d),
    CASE WHEN ((DATEPART(WEEKDAY, d) + @@DATEFIRST - 2) % 7) + 1 IN (6, 7) THEN 1 ELSE 0 END
FROM DateSeries
OPTION (MAXRECURSION 0);
GO

-- DimCategories: SCD1
CREATE TABLE dbo.DimCategories (
    Category_sk       INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    CategoryID_nk     INT               NOT NULL UNIQUE,
    SOR_SK            INT               NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK),
    staging_raw_id_sk INT               NOT NULL,
    CategoryName      NVARCHAR(50)      NOT NULL,
    Description       NVARCHAR(255)     NULL,
    etl_updated_at    DATETIME2(0)      NOT NULL DEFAULT SYSDATETIME()
);
GO

-- DimCustomers: SCD2 (with Durable SK + filtered unique active index)
CREATE TABLE dbo.DimCustomers (
    Customer_sk         INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    CustomerID_nk       NCHAR(5)          NOT NULL,
    Customer_durable_sk INT               NOT NULL,
    SOR_SK              INT               NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK),
    staging_raw_id_sk   INT               NOT NULL,
    CompanyName         NVARCHAR(100)     NOT NULL,
    ContactName         NVARCHAR(100)     NULL,
    ContactTitle        NVARCHAR(100)     NULL,
    Address             NVARCHAR(150)     NULL,
    City                NVARCHAR(50)      NULL,
    Region              NVARCHAR(50)      NULL,
    PostalCode          NVARCHAR(25)      NULL,
    Country             NVARCHAR(50)      NULL,
    Phone               NVARCHAR(40)      NULL,
    Fax                 NVARCHAR(40)      NULL,
    ValidFrom           DATETIME2(0)      NOT NULL,
    ValidTo             DATETIME2(0)      NULL,
    IsCurrent           BIT               NOT NULL DEFAULT 1
);
GO

CREATE UNIQUE NONCLUSTERED INDEX UX_DimCustomers_Active
    ON dbo.DimCustomers (CustomerID_nk)
    WHERE IsCurrent = 1;
GO

-- DimEmployees: SCD1 with delete (self-referencing Manager_sk -> Employee_sk)
CREATE TABLE dbo.DimEmployees (
    Employee_sk       INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    EmployeeID_nk     INT               NOT NULL UNIQUE,
    SOR_SK            INT               NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK),
    staging_raw_id_sk INT               NOT NULL,
    LastName          NVARCHAR(50)      NOT NULL,
    FirstName         NVARCHAR(50)      NOT NULL,
    FullName          NVARCHAR(101)     NOT NULL,
    Title             NVARCHAR(100)     NULL,
    TitleOfCourtesy   NVARCHAR(25)      NULL,
    BirthDate         DATE              NULL,
    HireDate          DATE              NULL,
    Address           NVARCHAR(150)     NULL,
    City              NVARCHAR(50)      NULL,
    Region            NVARCHAR(50)      NULL,
    PostalCode        NVARCHAR(25)      NULL,
    Country           NVARCHAR(50)      NULL,
    HomePhone         NVARCHAR(40)      NULL,
    Extension         NVARCHAR(10)      NULL,
    Notes             NVARCHAR(1000)    NULL,
    ReportsTo_nk      INT               NULL,
    Manager_sk        INT               NULL REFERENCES dbo.DimEmployees(Employee_sk),
    PhotoPath         NVARCHAR(255)     NULL,
    etl_updated_at    DATETIME2(0)      NOT NULL DEFAULT SYSDATETIME()
);
GO

-- DimProducts: SCD2 (flattened with CategoryName & SupplierCompanyName per Table 2 FKs)
CREATE TABLE dbo.DimProducts (
    Product_sk          INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    ProductID_nk        INT               NOT NULL,
    Product_durable_sk  INT               NOT NULL,
    SOR_SK              INT               NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK),
    staging_raw_id_sk   INT               NOT NULL,
    ProductName         NVARCHAR(100)     NOT NULL,
    SupplierID_nk       INT               NOT NULL,
    CategoryID_nk       INT               NOT NULL,
    CategoryName        NVARCHAR(50)      NULL,
    SupplierCompanyName NVARCHAR(100)     NULL,
    QuantityPerUnit     NVARCHAR(50)      NULL,
    UnitPrice           DECIMAL(10,2)     NULL,
    UnitsInStock        INT               NULL,
    UnitsOnOrder        INT               NULL,
    ReorderLevel        INT               NULL,
    Discontinued        BIT               NOT NULL DEFAULT 0,
    ValidFrom           DATETIME2(0)      NOT NULL,
    ValidTo             DATETIME2(0)      NULL,
    IsCurrent           BIT               NOT NULL DEFAULT 1
);
GO

CREATE UNIQUE NONCLUSTERED INDEX UX_DimProducts_Active
    ON dbo.DimProducts (ProductID_nk)
    WHERE IsCurrent = 1;
GO

-- DimShippers: SCD1 with delete
CREATE TABLE dbo.DimShippers (
    Shipper_sk        INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    ShipperID_nk      INT               NOT NULL UNIQUE,
    SOR_SK            INT               NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK),
    staging_raw_id_sk INT               NOT NULL,
    CompanyName       NVARCHAR(100)     NOT NULL,
    Phone             NVARCHAR(40)      NULL,
    etl_updated_at    DATETIME2(0)      NOT NULL DEFAULT SYSDATETIME()
);
GO

-- DimSuppliers: SCD3 with delete (one tracked attribute: ContactName current & prior + CHAR(8) ValidTo)
CREATE TABLE dbo.DimSuppliers (
    Supplier_sk               INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    SupplierID_nk             INT               NOT NULL UNIQUE,
    SOR_SK                    INT               NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK),
    staging_raw_id_sk         INT               NOT NULL,
    CompanyName               NVARCHAR(100)     NOT NULL,
    ContactName               NVARCHAR(100)     NULL,
    ContactName_Prev1         NVARCHAR(100)     NULL,
    ContactName_Prev1_ValidTo CHAR(8)           NULL,
    ContactTitle              NVARCHAR(100)     NULL,
    Address                   NVARCHAR(150)     NULL,
    City                      NVARCHAR(50)      NULL,
    Region                    NVARCHAR(50)      NULL,
    PostalCode                NVARCHAR(25)      NULL,
    Country                   NVARCHAR(50)      NULL,
    Phone                     NVARCHAR(40)      NULL,
    Fax                       NVARCHAR(40)      NULL,
    HomePage                  NVARCHAR(255)     NULL,
    etl_updated_at            DATETIME2(0)      NOT NULL DEFAULT SYSDATETIME()
);
GO

-- DimRegion: SCD4 (Current table + History table per Lecture 11)
CREATE TABLE dbo.DimRegion (
    Region_sk         INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    RegionID_nk       INT               NOT NULL UNIQUE,
    SOR_SK            INT               NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK),
    staging_raw_id_sk INT               NOT NULL,
    RegionDescription NVARCHAR(50)      NOT NULL,
    RegionCategory    NVARCHAR(30)      NULL,
    RegionImportance  NVARCHAR(30)      NULL,
    ValidFrom         DATETIME2(0)      NOT NULL DEFAULT SYSDATETIME()
);
GO

CREATE TABLE dbo.DimRegion_History (
    HistoryID         INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    Region_sk         INT               NOT NULL,  -- key of the row in DimRegion (current table)
    RegionID_nk       INT               NOT NULL,
    SOR_SK            INT               NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK),
    staging_raw_id_sk INT               NOT NULL,
    RegionDescription NVARCHAR(50)      NOT NULL,
    RegionCategory    NVARCHAR(30)      NULL,
    RegionImportance  NVARCHAR(30)      NULL,
    ValidFrom         DATETIME2(0)      NULL,
    ValidTo           DATETIME2(0)      NOT NULL
);
GO

-- DimTerritories: SCD4 (Current table + History table; flattened with RegionDescription per Table 2 FK)
CREATE TABLE dbo.DimTerritories (
    Territory_sk         INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    TerritoryID_nk       INT               NOT NULL UNIQUE,
    SOR_SK               INT               NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK),
    staging_raw_id_sk    INT               NOT NULL,
    TerritoryDescription NVARCHAR(50)      NOT NULL,
    TerritoryCode        NVARCHAR(10)      NULL,
    RegionID_nk          INT               NOT NULL,
    RegionDescription    NVARCHAR(50)      NULL,
    ValidFrom            DATETIME2(0)      NOT NULL DEFAULT SYSDATETIME()
);
GO

CREATE TABLE dbo.DimTerritories_History (
    HistoryID            INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    Territory_sk         INT               NOT NULL,  -- key of the row in DimTerritories (current table)
    TerritoryID_nk       INT               NOT NULL,
    SOR_SK               INT               NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK),
    staging_raw_id_sk    INT               NOT NULL,
    TerritoryDescription NVARCHAR(50)      NOT NULL,
    TerritoryCode        NVARCHAR(10)      NULL,
    RegionID_nk          INT               NOT NULL,
    RegionDescription    NVARCHAR(50)      NULL,
    ValidFrom            DATETIME2(0)      NULL,
    ValidTo              DATETIME2(0)      NOT NULL
);
GO

CREATE TABLE dbo.FactOrders (
    FactOrders_sk            BIGINT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    OrderID_dd               INT                  NOT NULL,
    ProductID_dd             INT                  NOT NULL,
    Customer_sk              INT                  NOT NULL REFERENCES dbo.DimCustomers(Customer_sk) ON DELETE NO ACTION,
    Employee_sk              INT                  NOT NULL REFERENCES dbo.DimEmployees(Employee_sk) ON DELETE NO ACTION,
    Product_sk               INT                  NOT NULL REFERENCES dbo.DimProducts(Product_sk) ON DELETE NO ACTION,
    Shipper_sk               INT                  NOT NULL REFERENCES dbo.DimShippers(Shipper_sk) ON DELETE NO ACTION,
    Territory_sk             INT                  NOT NULL REFERENCES dbo.DimTerritories(Territory_sk) ON DELETE NO ACTION,
    Region_sk                INT                  NOT NULL REFERENCES dbo.DimRegion(Region_sk) ON DELETE NO ACTION,
    Category_sk              INT                  NOT NULL REFERENCES dbo.DimCategories(Category_sk) ON DELETE NO ACTION,
    Supplier_sk              INT                  NOT NULL REFERENCES dbo.DimSuppliers(Supplier_sk) ON DELETE NO ACTION,
    SOR_SK                   INT                  NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK) ON DELETE NO ACTION,
    staging_raw_id_sk        INT                  NOT NULL,
    orders_staging_raw_id_sk INT                  NOT NULL,
    OrderDate                DATE                 NOT NULL,
    RequiredDate             DATE                 NULL,
    ShippedDate              DATE                 NULL,
    order_date_sk            INT                  NOT NULL REFERENCES dbo.DimDate(date_sk) ON DELETE NO ACTION,
    required_date_sk         INT                  NULL     REFERENCES dbo.DimDate(date_sk),
    shipped_date_sk          INT                  NULL     REFERENCES dbo.DimDate(date_sk),
    UnitPrice                DECIMAL(10,2)        NOT NULL,
    Quantity                 INT                  NOT NULL,
    Discount                 DECIMAL(5,4)         NOT NULL DEFAULT 0,
    GrossAmount              AS CAST(Quantity * UnitPrice AS DECIMAL(14,2)) PERSISTED,
    NetSalesAmount           AS CAST(Quantity * UnitPrice * (1.0 - Discount) AS DECIMAL(14,2)) PERSISTED,
    Freight                  DECIMAL(10,2)        NULL,
    ShipName                 NVARCHAR(100)        NULL,
    ShipAddress              NVARCHAR(150)        NULL,
    ShipCity                 NVARCHAR(50)         NULL,
    ShipRegion               NVARCHAR(50)         NULL,
    ShipPostalCode           NVARCHAR(25)         NULL,
    ShipCountry              NVARCHAR(50)         NULL,
    snapshot_loaded_at       DATETIME2(0)         NOT NULL DEFAULT SYSDATETIME(),
    CONSTRAINT UQ_FactOrders_Grain UNIQUE (OrderID_dd, ProductID_dd)
);
GO

CREATE TABLE dbo.fact_error (
    fact_error_sk     INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    SOR_SK            INT               NOT NULL REFERENCES dbo.Dim_SOR(SOR_SK) ON DELETE NO ACTION,
    staging_raw_id_sk INT               NOT NULL,
    execution_id      UNIQUEIDENTIFIER  NULL,
    source_table      NVARCHAR(100)     NOT NULL,
    OrderID_nk        INT               NULL,
    ProductID_nk      INT               NULL,
    CustomerID_nk     NVARCHAR(20)      NULL,
    EmployeeID_nk     INT               NULL,
    ShipVia_nk        INT               NULL,
    TerritoryID_nk    INT               NULL,
    OrderDate_raw     NVARCHAR(50)      NULL,
    UnitPrice_raw     NVARCHAR(50)      NULL,
    Quantity_raw      NVARCHAR(50)      NULL,
    Discount_raw      NVARCHAR(50)      NULL,
    error_reason      NVARCHAR(500)     NOT NULL,
    logged_at         DATETIME2(0)      NOT NULL DEFAULT SYSDATETIME()
);
GO
