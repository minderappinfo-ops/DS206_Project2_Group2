-- DimSuppliers: SCD3 with delete
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    DECLARE @now       DATETIME2(0) = SYSDATETIME();
    DECLARE @yesterday CHAR(8)      = CONVERT(CHAR(8), DATEADD(DAY, -1, @now), 112);
    DECLARE @sor_sk INT = (SELECT SOR_SK FROM [{database_name}].[{schema_name}].[Dim_SOR] WHERE staging_raw_table_name = N'Suppliers');
    IF @sor_sk IS NULL THROW 50001, 'Dim_SOR has no row for staging table Suppliers.', 1;

    DECLARE @rows_read INT = (SELECT COUNT(*) FROM [{database_name}].[{staging_schema}].[Suppliers]);
    DECLARE @changes TABLE (merge_action NVARCHAR(10) NOT NULL);
    DECLARE @deleted INT = 0;

    DROP TABLE IF EXISTS #src;
    SELECT staging_raw_id_sk, SupplierID, CompanyName, ContactName, ContactTitle, Address, City, Region,
           PostalCode, Country, Phone, Fax, HomePage
    INTO #src
    FROM (
        SELECT *, ROW_NUMBER() OVER (PARTITION BY SupplierID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Suppliers]
    ) s
    WHERE rn = 1;

    MERGE [{database_name}].[{schema_name}].[{table_name}] WITH (UPDLOCK, HOLDLOCK) AS DST
    USING #src AS SRC
        ON DST.SupplierID_nk = SRC.SupplierID
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (SupplierID_nk, SOR_SK, staging_raw_id_sk, CompanyName, ContactName, ContactName_Prev1,
                ContactName_Prev1_ValidTo, ContactTitle, Address, City, Region, PostalCode, Country, Phone, Fax,
                HomePage, etl_updated_at)
        VALUES (SRC.SupplierID, @sor_sk, SRC.staging_raw_id_sk, SRC.CompanyName, SRC.ContactName, NULL, NULL,
                SRC.ContactTitle, SRC.Address, SRC.City, SRC.Region, SRC.PostalCode, SRC.Country, SRC.Phone,
                SRC.Fax, SRC.HomePage, @now)
    WHEN MATCHED AND (
           ISNULL(DST.ContactName,  N'') <> ISNULL(SRC.ContactName,  N'')
        OR ISNULL(DST.CompanyName,  N'') <> ISNULL(SRC.CompanyName,  N'')
        OR ISNULL(DST.ContactTitle, N'') <> ISNULL(SRC.ContactTitle, N'')
        OR ISNULL(DST.Address,      N'') <> ISNULL(SRC.Address,      N'')
        OR ISNULL(DST.City,         N'') <> ISNULL(SRC.City,         N'')
        OR ISNULL(DST.Region,       N'') <> ISNULL(SRC.Region,       N'')
        OR ISNULL(DST.PostalCode,   N'') <> ISNULL(SRC.PostalCode,   N'')
        OR ISNULL(DST.Country,      N'') <> ISNULL(SRC.Country,      N'')
        OR ISNULL(DST.Phone,        N'') <> ISNULL(SRC.Phone,        N'')
        OR ISNULL(DST.Fax,          N'') <> ISNULL(SRC.Fax,          N'')
        OR ISNULL(DST.HomePage,     N'') <> ISNULL(SRC.HomePage,     N'')
    ) THEN
        UPDATE SET
            -- SCD3: current -> prior when ContactName changed
            DST.ContactName_Prev1 = CASE WHEN ISNULL(DST.ContactName, N'') <> ISNULL(SRC.ContactName, N'')
                                         THEN DST.ContactName ELSE DST.ContactName_Prev1 END,
            DST.ContactName_Prev1_ValidTo = CASE WHEN ISNULL(DST.ContactName, N'') <> ISNULL(SRC.ContactName, N'')
                                         THEN @yesterday ELSE DST.ContactName_Prev1_ValidTo END,
            DST.ContactName       = SRC.ContactName,
            -- SCD1 overwrite for the other attributes
            DST.CompanyName       = SRC.CompanyName,
            DST.ContactTitle      = SRC.ContactTitle,
            DST.Address           = SRC.Address,
            DST.City              = SRC.City,
            DST.Region            = SRC.Region,
            DST.PostalCode        = SRC.PostalCode,
            DST.Country           = SRC.Country,
            DST.Phone             = SRC.Phone,
            DST.Fax               = SRC.Fax,
            DST.HomePage          = SRC.HomePage,
            DST.SOR_SK            = @sor_sk,
            DST.staging_raw_id_sk = SRC.staging_raw_id_sk,
            DST.etl_updated_at    = @now
    OUTPUT $action INTO @changes (merge_action);

    DELETE d
    FROM [{database_name}].[{schema_name}].[{table_name}] AS d
    WHERE NOT EXISTS (SELECT 1 FROM #src AS s WHERE s.SupplierID = d.SupplierID_nk)
      AND NOT EXISTS (SELECT 1 FROM [{database_name}].[{schema_name}].[{fact_table}] AS f WHERE f.Supplier_sk = d.Supplier_sk);
    SET @deleted = @@ROWCOUNT;

    DROP TABLE IF EXISTS #src;

    SELECT @rows_read                                                     AS rows_read,
           ISNULL(SUM(CASE WHEN merge_action = 'INSERT' THEN 1 END), 0)   AS rows_inserted,
           ISNULL(SUM(CASE WHEN merge_action = 'UPDATE' THEN 1 END), 0)   AS rows_updated,
           @deleted                                                       AS rows_deleted
    FROM @changes;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;
