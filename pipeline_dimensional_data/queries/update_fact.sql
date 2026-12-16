-- FactOrders: SNAPSHOT (MERGE, @start_date .. @end_date)
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    DECLARE @start_date   DATE             = ?;
    DECLARE @end_date     DATE             = ?;
    DECLARE @execution_id UNIQUEIDENTIFIER = ?;
    DECLARE @now          DATETIME2(0)     = SYSDATETIME();

    IF @start_date IS NULL OR @end_date IS NULL OR @start_date > @end_date
        THROW 50010, 'update_fact.sql: start_date and end_date are required and start_date must be <= end_date.', 1;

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
    WHERE rn = 1
      AND CAST(OrderDate AS DATE) BETWEEN @start_date AND @end_date;

    DROP TABLE IF EXISTS #lines;
    SELECT od.*
    INTO #lines
    FROM (
        SELECT *, ROW_NUMBER() OVER (PARTITION BY OrderID, ProductID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[OrderDetails]
    ) od
    JOIN #orders AS o ON o.OrderID = od.OrderID
    WHERE od.rn = 1;

    DECLARE @rows_read INT = (SELECT COUNT(*) FROM #lines);

    DROP TABLE IF EXISTS #fact_src;
    SELECT
        od.OrderID                                           AS OrderID_dd,
        od.ProductID                                         AS ProductID_dd,
        c.Customer_sk, e.Employee_sk, p.Product_sk, s.Shipper_sk, t.Territory_sk, r.Region_sk,
        cat.Category_sk, sup.Supplier_sk,
        @sor_sk                                              AS SOR_SK,
        od.staging_raw_id_sk                                 AS staging_raw_id_sk,
        o.staging_raw_id_sk                                  AS orders_staging_raw_id_sk,
        CAST(o.OrderDate    AS DATE)                         AS OrderDate,
        CAST(o.RequiredDate AS DATE)                         AS RequiredDate,
        CAST(o.ShippedDate  AS DATE)                         AS ShippedDate,
        dd_order.date_sk                                     AS order_date_sk,
        dd_req.date_sk                                       AS required_date_sk,
        dd_ship.date_sk                                      AS shipped_date_sk,
        od.UnitPrice, od.Quantity, od.Discount,
        o.Freight, o.ShipName, o.ShipAddress, o.ShipCity, o.ShipRegion, o.ShipPostalCode, o.ShipCountry
    INTO #fact_src
    FROM #lines AS od
    JOIN #orders AS o
        ON o.OrderID = od.OrderID
    JOIN [{database_name}].[{schema_name}].[DimCustomers] AS c
        ON c.CustomerID_nk = o.CustomerID
       AND o.OrderDate >= c.ValidFrom AND (c.ValidTo IS NULL OR o.OrderDate < c.ValidTo)
    JOIN [{database_name}].[{schema_name}].[DimEmployees] AS e
        ON e.EmployeeID_nk = o.EmployeeID
    JOIN [{database_name}].[{schema_name}].[DimProducts] AS p
        ON p.ProductID_nk = od.ProductID
       AND o.OrderDate >= p.ValidFrom AND (p.ValidTo IS NULL OR o.OrderDate < p.ValidTo)
    JOIN [{database_name}].[{schema_name}].[DimShippers] AS s
        ON s.ShipperID_nk = o.ShipVia
    JOIN [{database_name}].[{schema_name}].[DimTerritories] AS t
        ON t.TerritoryID_nk = o.TerritoryID
    JOIN [{database_name}].[{schema_name}].[DimRegion] AS r
        ON r.RegionID_nk = t.RegionID_nk
    JOIN [{database_name}].[{schema_name}].[DimCategories] AS cat
        ON cat.CategoryID_nk = p.CategoryID_nk
    JOIN [{database_name}].[{schema_name}].[DimSuppliers] AS sup
        ON sup.SupplierID_nk = p.SupplierID_nk
    JOIN [{database_name}].[{schema_name}].[DimDate] AS dd_order
        ON dd_order.full_date = CAST(o.OrderDate AS DATE)
    LEFT JOIN [{database_name}].[{schema_name}].[DimDate] AS dd_req
        ON dd_req.full_date = CAST(o.RequiredDate AS DATE)
    LEFT JOIN [{database_name}].[{schema_name}].[DimDate] AS dd_ship
        ON dd_ship.full_date = CAST(o.ShippedDate AS DATE)
    WHERE od.UnitPrice > 0
      AND od.Quantity > 0
      AND od.Discount BETWEEN 0 AND 1;

    MERGE [{database_name}].[{schema_name}].[{table_name}] WITH (UPDLOCK, HOLDLOCK) AS DST
    USING #fact_src AS SRC
        ON  DST.OrderID_dd   = SRC.OrderID_dd
        AND DST.ProductID_dd = SRC.ProductID_dd
    WHEN MATCHED AND (
           DST.Customer_sk <> SRC.Customer_sk OR DST.Employee_sk <> SRC.Employee_sk
        OR DST.Product_sk  <> SRC.Product_sk  OR DST.Shipper_sk  <> SRC.Shipper_sk
        OR DST.Territory_sk <> SRC.Territory_sk OR DST.Region_sk <> SRC.Region_sk
        OR DST.Category_sk <> SRC.Category_sk OR DST.Supplier_sk <> SRC.Supplier_sk
        OR DST.staging_raw_id_sk <> SRC.staging_raw_id_sk
        OR DST.orders_staging_raw_id_sk <> SRC.orders_staging_raw_id_sk
        OR DST.OrderDate <> SRC.OrderDate
        OR ISNULL(DST.RequiredDate, '19000101') <> ISNULL(SRC.RequiredDate, '19000101')
        OR ISNULL(DST.ShippedDate,  '19000101') <> ISNULL(SRC.ShippedDate,  '19000101')
        OR DST.UnitPrice <> SRC.UnitPrice OR DST.Quantity <> SRC.Quantity OR DST.Discount <> SRC.Discount
        OR ISNULL(DST.Freight, -1) <> ISNULL(SRC.Freight, -1)
        OR ISNULL(DST.ShipName,       N'') <> ISNULL(SRC.ShipName,       N'')
        OR ISNULL(DST.ShipAddress,    N'') <> ISNULL(SRC.ShipAddress,    N'')
        OR ISNULL(DST.ShipCity,       N'') <> ISNULL(SRC.ShipCity,       N'')
        OR ISNULL(DST.ShipRegion,     N'') <> ISNULL(SRC.ShipRegion,     N'')
        OR ISNULL(DST.ShipPostalCode, N'') <> ISNULL(SRC.ShipPostalCode, N'')
        OR ISNULL(DST.ShipCountry,    N'') <> ISNULL(SRC.ShipCountry,    N'')
    ) THEN
        UPDATE SET
            DST.Customer_sk = SRC.Customer_sk, DST.Employee_sk = SRC.Employee_sk, DST.Product_sk = SRC.Product_sk,
            DST.Shipper_sk = SRC.Shipper_sk, DST.Territory_sk = SRC.Territory_sk, DST.Region_sk = SRC.Region_sk,
            DST.Category_sk = SRC.Category_sk, DST.Supplier_sk = SRC.Supplier_sk, DST.SOR_SK = SRC.SOR_SK,
            DST.staging_raw_id_sk = SRC.staging_raw_id_sk, DST.orders_staging_raw_id_sk = SRC.orders_staging_raw_id_sk,
            DST.OrderDate = SRC.OrderDate, DST.RequiredDate = SRC.RequiredDate, DST.ShippedDate = SRC.ShippedDate,
            DST.order_date_sk = SRC.order_date_sk, DST.required_date_sk = SRC.required_date_sk,
            DST.shipped_date_sk = SRC.shipped_date_sk, DST.UnitPrice = SRC.UnitPrice, DST.Quantity = SRC.Quantity,
            DST.Discount = SRC.Discount, DST.Freight = SRC.Freight, DST.ShipName = SRC.ShipName,
            DST.ShipAddress = SRC.ShipAddress, DST.ShipCity = SRC.ShipCity, DST.ShipRegion = SRC.ShipRegion,
            DST.ShipPostalCode = SRC.ShipPostalCode, DST.ShipCountry = SRC.ShipCountry,
            DST.snapshot_loaded_at = @now
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (OrderID_dd, ProductID_dd, Customer_sk, Employee_sk, Product_sk, Shipper_sk, Territory_sk, Region_sk,
                Category_sk, Supplier_sk, SOR_SK, staging_raw_id_sk, orders_staging_raw_id_sk, OrderDate, RequiredDate,
                ShippedDate, order_date_sk, required_date_sk, shipped_date_sk, UnitPrice, Quantity, Discount, Freight,
                ShipName, ShipAddress, ShipCity, ShipRegion, ShipPostalCode, ShipCountry, snapshot_loaded_at)
        VALUES (SRC.OrderID_dd, SRC.ProductID_dd, SRC.Customer_sk, SRC.Employee_sk, SRC.Product_sk, SRC.Shipper_sk,
                SRC.Territory_sk, SRC.Region_sk, SRC.Category_sk, SRC.Supplier_sk, SRC.SOR_SK, SRC.staging_raw_id_sk,
                SRC.orders_staging_raw_id_sk, SRC.OrderDate, SRC.RequiredDate, SRC.ShippedDate, SRC.order_date_sk,
                SRC.required_date_sk, SRC.shipped_date_sk, SRC.UnitPrice, SRC.Quantity, SRC.Discount, SRC.Freight,
                SRC.ShipName, SRC.ShipAddress, SRC.ShipCity, SRC.ShipRegion, SRC.ShipPostalCode, SRC.ShipCountry, @now)
    WHEN NOT MATCHED BY SOURCE AND DST.OrderDate BETWEEN @start_date AND @end_date THEN
        DELETE
    OUTPUT $action INTO @changes (merge_action);

    DROP TABLE IF EXISTS #orders;
    DROP TABLE IF EXISTS #lines;
    DROP TABLE IF EXISTS #fact_src;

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
