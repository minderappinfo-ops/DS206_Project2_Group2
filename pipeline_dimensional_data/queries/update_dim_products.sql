-- DimProducts: SCD2
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    DECLARE @now         DATETIME2(0) = SYSDATETIME();
    DECLARE @first_valid DATETIME2(0) = '1900-01-01';
    DECLARE @sor_sk INT = (SELECT SOR_SK FROM [{database_name}].[{schema_name}].[Dim_SOR] WHERE staging_raw_table_name = N'Products');
    IF @sor_sk IS NULL THROW 50001, 'Dim_SOR has no row for staging table Products.', 1;

    DECLARE @rows_read INT = (SELECT COUNT(*) FROM [{database_name}].[{staging_schema}].[Products]);
    DECLARE @expired INT = 0, @new_versions INT = 0, @new_products INT = 0;

    DROP TABLE IF EXISTS #src;
    SELECT p.staging_raw_id_sk, p.ProductID, p.ProductName, p.SupplierID, p.CategoryID,
           c.CategoryName, s.CompanyName AS SupplierCompanyName, p.QuantityPerUnit, p.UnitPrice,
           p.UnitsInStock, p.UnitsOnOrder, p.ReorderLevel, p.Discontinued
    INTO #src
    FROM (
        SELECT *, ROW_NUMBER() OVER (PARTITION BY ProductID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Products]
    ) p
    LEFT JOIN (
        SELECT CategoryID, CategoryName,
               ROW_NUMBER() OVER (PARTITION BY CategoryID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Categories]
    ) c ON c.CategoryID = p.CategoryID AND c.rn = 1
    LEFT JOIN (
        SELECT SupplierID, CompanyName,
               ROW_NUMBER() OVER (PARTITION BY SupplierID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Suppliers]
    ) s ON s.SupplierID = p.SupplierID AND s.rn = 1
    WHERE p.rn = 1;

    UPDATE DST
    SET DST.ValidTo   = @now,
        DST.IsCurrent = 0
    FROM [{database_name}].[{schema_name}].[{table_name}] AS DST WITH (UPDLOCK, HOLDLOCK)
    JOIN #src AS SRC
        ON SRC.ProductID = DST.ProductID_nk
    WHERE DST.IsCurrent = 1
      AND (   ISNULL(DST.ProductName,         N'') <> ISNULL(SRC.ProductName,         N'')
           OR ISNULL(DST.SupplierID_nk,         -1) <> ISNULL(SRC.SupplierID,            -1)
           OR ISNULL(DST.CategoryID_nk,         -1) <> ISNULL(SRC.CategoryID,            -1)
           OR ISNULL(DST.CategoryName,        N'') <> ISNULL(SRC.CategoryName,        N'')
           OR ISNULL(DST.SupplierCompanyName, N'') <> ISNULL(SRC.SupplierCompanyName, N'')
           OR ISNULL(DST.QuantityPerUnit,     N'') <> ISNULL(SRC.QuantityPerUnit,     N'')
           OR ISNULL(DST.UnitPrice,             -1) <> ISNULL(SRC.UnitPrice,             -1)
           OR ISNULL(DST.UnitsInStock,          -1) <> ISNULL(SRC.UnitsInStock,          -1)
           OR ISNULL(DST.UnitsOnOrder,          -1) <> ISNULL(SRC.UnitsOnOrder,          -1)
           OR ISNULL(DST.ReorderLevel,          -1) <> ISNULL(SRC.ReorderLevel,          -1)
           OR DST.Discontinued <> SRC.Discontinued);
    SET @expired = @@ROWCOUNT;

    INSERT INTO [{database_name}].[{schema_name}].[{table_name}] (
        ProductID_nk, Product_durable_sk, SOR_SK, staging_raw_id_sk, ProductName, SupplierID_nk, CategoryID_nk,
        CategoryName, SupplierCompanyName, QuantityPerUnit, UnitPrice, UnitsInStock, UnitsOnOrder, ReorderLevel,
        Discontinued, ValidFrom, ValidTo, IsCurrent)
    SELECT SRC.ProductID, prev.Product_durable_sk, @sor_sk, SRC.staging_raw_id_sk, SRC.ProductName, SRC.SupplierID,
           SRC.CategoryID, SRC.CategoryName, SRC.SupplierCompanyName, SRC.QuantityPerUnit, SRC.UnitPrice,
           SRC.UnitsInStock, SRC.UnitsOnOrder, SRC.ReorderLevel, SRC.Discontinued, @now, NULL, 1
    FROM #src AS SRC
    CROSS APPLY (
        SELECT TOP (1) d.Product_durable_sk
        FROM [{database_name}].[{schema_name}].[{table_name}] AS d
        WHERE d.ProductID_nk = SRC.ProductID
        ORDER BY d.Product_sk DESC
    ) AS prev
    WHERE NOT EXISTS (
        SELECT 1 FROM [{database_name}].[{schema_name}].[{table_name}] AS cur
        WHERE cur.ProductID_nk = SRC.ProductID AND cur.IsCurrent = 1);
    SET @new_versions = @@ROWCOUNT;

    INSERT INTO [{database_name}].[{schema_name}].[{table_name}] (
        ProductID_nk, Product_durable_sk, SOR_SK, staging_raw_id_sk, ProductName, SupplierID_nk, CategoryID_nk,
        CategoryName, SupplierCompanyName, QuantityPerUnit, UnitPrice, UnitsInStock, UnitsOnOrder, ReorderLevel,
        Discontinued, ValidFrom, ValidTo, IsCurrent)
    SELECT SRC.ProductID, NEXT VALUE FOR [{database_name}].[{schema_name}].[Product_DURABLE_SK_Seq], @sor_sk,
           SRC.staging_raw_id_sk, SRC.ProductName, SRC.SupplierID, SRC.CategoryID, SRC.CategoryName,
           SRC.SupplierCompanyName, SRC.QuantityPerUnit, SRC.UnitPrice, SRC.UnitsInStock, SRC.UnitsOnOrder,
           SRC.ReorderLevel, SRC.Discontinued, @first_valid, NULL, 1
    FROM #src AS SRC
    WHERE NOT EXISTS (
        SELECT 1 FROM [{database_name}].[{schema_name}].[{table_name}] AS d
        WHERE d.ProductID_nk = SRC.ProductID);
    SET @new_products = @@ROWCOUNT;

    DROP TABLE IF EXISTS #src;

    SELECT @rows_read                    AS rows_read,
           @new_versions + @new_products AS rows_inserted,
           @expired                      AS rows_updated,
           0                             AS rows_deleted;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;
