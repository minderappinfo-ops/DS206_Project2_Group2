-- fact_error: rows with missing or invalid natural keys
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    DECLARE @start_date   DATE             = ?;
    DECLARE @end_date     DATE             = ?;
    DECLARE @execution_id UNIQUEIDENTIFIER = ?;
    DECLARE @now          DATETIME2(0)     = SYSDATETIME();

    IF @start_date IS NULL OR @end_date IS NULL OR @start_date > @end_date
        THROW 50011, 'update_fact_error.sql: start_date and end_date are required and start_date must be <= end_date.', 1;

    DECLARE @sor_sk INT = (SELECT SOR_SK FROM [{database_name}].[{schema_name}].[Dim_SOR] WHERE staging_raw_table_name = N'OrderDetails');
    IF @sor_sk IS NULL THROW 50001, 'Dim_SOR has no row for staging table OrderDetails.', 1;

    DECLARE @changes TABLE (merge_action NVARCHAR(10) NOT NULL);

    DROP TABLE IF EXISTS #orders;
    SELECT *
    INTO #orders
    FROM (
        SELECT *, ROW_NUMBER() OVER (PARTITION BY OrderID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Orders]
    ) o
    WHERE rn = 1;

    DROP TABLE IF EXISTS #checked;
    SELECT
        od.staging_raw_id_sk, od.OrderID, od.ProductID, o.CustomerID, o.EmployeeID, o.ShipVia, o.TerritoryID,
        CONVERT(NVARCHAR(50), o.OrderDate, 126)  AS OrderDate_raw,
        CONVERT(NVARCHAR(50), od.UnitPrice)      AS UnitPrice_raw,
        CONVERT(NVARCHAR(50), od.Quantity)       AS Quantity_raw,
        CONVERT(NVARCHAR(50), od.Discount)       AS Discount_raw,
        CONCAT_WS(N'; ',
            CASE WHEN o.OrderID IS NULL THEN N'OrderID not found in staging Orders' END,
            CASE WHEN o.OrderID IS NOT NULL AND o.OrderDate IS NULL THEN N'OrderDate is NULL' END,
            CASE WHEN o.OrderDate IS NOT NULL AND dd.date_sk IS NULL THEN N'OrderDate outside DimDate range' END,
            CASE WHEN o.OrderID IS NOT NULL AND c.Customer_sk IS NULL
                 THEN CONCAT(N'CustomerID not found in DimCustomers: ', ISNULL(o.CustomerID, N'NULL')) END,
            CASE WHEN o.OrderID IS NOT NULL AND e.Employee_sk IS NULL
                 THEN CONCAT(N'EmployeeID not found in DimEmployees: ', ISNULL(CONVERT(NVARCHAR(20), o.EmployeeID), N'NULL')) END,
            CASE WHEN p.Product_sk IS NULL
                 THEN CONCAT(N'ProductID not found in DimProducts: ', od.ProductID) END,
            CASE WHEN o.OrderID IS NOT NULL AND s.Shipper_sk IS NULL
                 THEN CONCAT(N'ShipVia not found in DimShippers: ', ISNULL(CONVERT(NVARCHAR(20), o.ShipVia), N'NULL')) END,
            CASE WHEN o.OrderID IS NOT NULL AND t.Territory_sk IS NULL
                 THEN CONCAT(N'TerritoryID not found in DimTerritories: ', ISNULL(CONVERT(NVARCHAR(20), o.TerritoryID), N'NULL')) END,
            CASE WHEN t.Territory_sk IS NOT NULL AND r.Region_sk IS NULL THEN N'Territory region not found in DimRegion' END,
            CASE WHEN p.Product_sk IS NOT NULL AND cat.Category_sk IS NULL THEN N'Product category not found in DimCategories' END,
            CASE WHEN p.Product_sk IS NOT NULL AND sup.Supplier_sk IS NULL THEN N'Product supplier not found in DimSuppliers' END,
            CASE WHEN NOT (od.UnitPrice > 0) THEN N'UnitPrice must be > 0' END,
            CASE WHEN NOT (od.Quantity > 0) THEN N'Quantity must be > 0' END,
            CASE WHEN NOT (od.Discount BETWEEN 0 AND 1) THEN N'Discount must be between 0 and 1' END
        ) AS error_reason
    INTO #checked
    FROM (
        SELECT *, ROW_NUMBER() OVER (PARTITION BY OrderID, ProductID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[OrderDetails]
    ) od
    LEFT JOIN #orders AS o
        ON o.OrderID = od.OrderID
    LEFT JOIN [{database_name}].[{schema_name}].[DimDate] AS dd
        ON dd.full_date = CAST(o.OrderDate AS DATE)
    LEFT JOIN [{database_name}].[{schema_name}].[DimCustomers] AS c
        ON c.CustomerID_nk = o.CustomerID
       AND o.OrderDate >= c.ValidFrom AND (c.ValidTo IS NULL OR o.OrderDate < c.ValidTo)
    LEFT JOIN [{database_name}].[{schema_name}].[DimEmployees] AS e
        ON e.EmployeeID_nk = o.EmployeeID
    LEFT JOIN [{database_name}].[{schema_name}].[DimProducts] AS p
        ON p.ProductID_nk = od.ProductID
       AND p.ValidFrom <= ISNULL(o.OrderDate, SYSDATETIME()) AND (p.ValidTo IS NULL OR ISNULL(o.OrderDate, SYSDATETIME()) < p.ValidTo)
    LEFT JOIN [{database_name}].[{schema_name}].[DimShippers] AS s
        ON s.ShipperID_nk = o.ShipVia
    LEFT JOIN [{database_name}].[{schema_name}].[DimTerritories] AS t
        ON t.TerritoryID_nk = o.TerritoryID
    LEFT JOIN [{database_name}].[{schema_name}].[DimRegion] AS r
        ON r.RegionID_nk = t.RegionID_nk
    LEFT JOIN [{database_name}].[{schema_name}].[DimCategories] AS cat
        ON cat.CategoryID_nk = p.CategoryID_nk
    LEFT JOIN [{database_name}].[{schema_name}].[DimSuppliers] AS sup
        ON sup.SupplierID_nk = p.SupplierID_nk
    WHERE od.rn = 1
      AND (   o.OrderID IS NULL
           OR o.OrderDate IS NULL
           OR CAST(o.OrderDate AS DATE) BETWEEN @start_date AND @end_date);

    DECLARE @rows_read INT = (SELECT COUNT(*) FROM #checked);

    DROP TABLE IF EXISTS #errors;
    SELECT * INTO #errors FROM #checked WHERE error_reason <> N'';

    WITH tgt AS (
        SELECT *
        FROM [{database_name}].[{schema_name}].[{table_name}]
        WHERE source_table = N'OrderDetails'
    )
    MERGE tgt WITH (UPDLOCK, HOLDLOCK) AS DST
    USING #errors AS SRC
        ON  DST.OrderID_nk   = SRC.OrderID
        AND DST.ProductID_nk = SRC.ProductID
    WHEN MATCHED AND (
           DST.error_reason <> SRC.error_reason
        OR DST.staging_raw_id_sk <> SRC.staging_raw_id_sk
        OR ISNULL(DST.OrderDate_raw, N'') <> ISNULL(SRC.OrderDate_raw, N'')
    ) THEN
        UPDATE SET
            DST.error_reason = SRC.error_reason, DST.staging_raw_id_sk = SRC.staging_raw_id_sk,
            DST.SOR_SK = @sor_sk, DST.execution_id = @execution_id, DST.CustomerID_nk = SRC.CustomerID,
            DST.EmployeeID_nk = SRC.EmployeeID, DST.ShipVia_nk = SRC.ShipVia, DST.TerritoryID_nk = SRC.TerritoryID,
            DST.OrderDate_raw = SRC.OrderDate_raw, DST.UnitPrice_raw = SRC.UnitPrice_raw,
            DST.Quantity_raw = SRC.Quantity_raw, DST.Discount_raw = SRC.Discount_raw, DST.logged_at = @now
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (SOR_SK, staging_raw_id_sk, execution_id, source_table, OrderID_nk, ProductID_nk, CustomerID_nk,
                EmployeeID_nk, ShipVia_nk, TerritoryID_nk, OrderDate_raw, UnitPrice_raw, Quantity_raw, Discount_raw,
                error_reason, logged_at)
        VALUES (@sor_sk, SRC.staging_raw_id_sk, @execution_id, N'OrderDetails', SRC.OrderID, SRC.ProductID,
                SRC.CustomerID, SRC.EmployeeID, SRC.ShipVia, SRC.TerritoryID, SRC.OrderDate_raw, SRC.UnitPrice_raw,
                SRC.Quantity_raw, SRC.Discount_raw, SRC.error_reason, @now)
    WHEN NOT MATCHED BY SOURCE AND (
           DST.OrderDate_raw IS NULL
        OR TRY_CONVERT(DATE, LEFT(DST.OrderDate_raw, 10)) BETWEEN @start_date AND @end_date
    ) THEN
        DELETE
    OUTPUT $action INTO @changes (merge_action);

    DROP TABLE IF EXISTS #orders;
    DROP TABLE IF EXISTS #checked;
    DROP TABLE IF EXISTS #errors;

    SELECT @rows_read                                                     AS rows_read,
           ISNULL(SUM(CASE WHEN merge_action = 'INSERT' THEN 1 END), 0)   AS rows_inserted,
           ISNULL(SUM(CASE WHEN merge_action = 'UPDATE' THEN 1 END), 0)   AS rows_updated,
           ISNULL(SUM(CASE WHEN merge_action = 'DELETE' THEN 1 END), 0)   AS rows_deleted
    FROM @changes;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;
