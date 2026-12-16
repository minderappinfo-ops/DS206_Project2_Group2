-- DimCustomers: SCD2
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    DECLARE @now         DATETIME2(0) = SYSDATETIME();
    DECLARE @first_valid DATETIME2(0) = '1900-01-01';
    DECLARE @sor_sk INT = (SELECT SOR_SK FROM [{database_name}].[{schema_name}].[Dim_SOR] WHERE staging_raw_table_name = N'Customers');
    IF @sor_sk IS NULL THROW 50001, 'Dim_SOR has no row for staging table Customers.', 1;

    DECLARE @rows_read INT = (SELECT COUNT(*) FROM [{database_name}].[{staging_schema}].[Customers]);
    DECLARE @expired INT = 0, @new_versions INT = 0, @new_customers INT = 0;

    DROP TABLE IF EXISTS #src;
    SELECT staging_raw_id_sk, CustomerID, CompanyName, ContactName, ContactTitle, Address, City,
           Region, PostalCode, Country, Phone, Fax
    INTO #src
    FROM (
        SELECT *, ROW_NUMBER() OVER (PARTITION BY CustomerID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Customers]
    ) s
    WHERE rn = 1;

    UPDATE DST
    SET DST.ValidTo   = @now,
        DST.IsCurrent = 0
    FROM [{database_name}].[{schema_name}].[{table_name}] AS DST WITH (UPDLOCK, HOLDLOCK)
    JOIN #src AS SRC
        ON SRC.CustomerID = DST.CustomerID_nk
    WHERE DST.IsCurrent = 1
      AND (   ISNULL(DST.CompanyName,  N'') <> ISNULL(SRC.CompanyName,  N'')
           OR ISNULL(DST.ContactName,  N'') <> ISNULL(SRC.ContactName,  N'')
           OR ISNULL(DST.ContactTitle, N'') <> ISNULL(SRC.ContactTitle, N'')
           OR ISNULL(DST.Address,      N'') <> ISNULL(SRC.Address,      N'')
           OR ISNULL(DST.City,         N'') <> ISNULL(SRC.City,         N'')
           OR ISNULL(DST.Region,       N'') <> ISNULL(SRC.Region,       N'')
           OR ISNULL(DST.PostalCode,   N'') <> ISNULL(SRC.PostalCode,   N'')
           OR ISNULL(DST.Country,      N'') <> ISNULL(SRC.Country,      N'')
           OR ISNULL(DST.Phone,        N'') <> ISNULL(SRC.Phone,        N'')
           OR ISNULL(DST.Fax,          N'') <> ISNULL(SRC.Fax,          N''));
    SET @expired = @@ROWCOUNT;

    INSERT INTO [{database_name}].[{schema_name}].[{table_name}] (
        CustomerID_nk, Customer_durable_sk, SOR_SK, staging_raw_id_sk, CompanyName, ContactName, ContactTitle,
        Address, City, Region, PostalCode, Country, Phone, Fax, ValidFrom, ValidTo, IsCurrent)
    SELECT SRC.CustomerID, prev.Customer_durable_sk, @sor_sk, SRC.staging_raw_id_sk, SRC.CompanyName, SRC.ContactName,
           SRC.ContactTitle, SRC.Address, SRC.City, SRC.Region, SRC.PostalCode, SRC.Country, SRC.Phone, SRC.Fax,
           @now, NULL, 1
    FROM #src AS SRC
    CROSS APPLY (
        SELECT TOP (1) d.Customer_durable_sk
        FROM [{database_name}].[{schema_name}].[{table_name}] AS d
        WHERE d.CustomerID_nk = SRC.CustomerID
        ORDER BY d.Customer_sk DESC
    ) AS prev
    WHERE NOT EXISTS (
        SELECT 1 FROM [{database_name}].[{schema_name}].[{table_name}] AS cur
        WHERE cur.CustomerID_nk = SRC.CustomerID AND cur.IsCurrent = 1);
    SET @new_versions = @@ROWCOUNT;

    INSERT INTO [{database_name}].[{schema_name}].[{table_name}] (
        CustomerID_nk, Customer_durable_sk, SOR_SK, staging_raw_id_sk, CompanyName, ContactName, ContactTitle,
        Address, City, Region, PostalCode, Country, Phone, Fax, ValidFrom, ValidTo, IsCurrent)
    SELECT SRC.CustomerID, NEXT VALUE FOR [{database_name}].[{schema_name}].[Customer_DURABLE_SK_Seq], @sor_sk,
           SRC.staging_raw_id_sk, SRC.CompanyName, SRC.ContactName, SRC.ContactTitle, SRC.Address, SRC.City,
           SRC.Region, SRC.PostalCode, SRC.Country, SRC.Phone, SRC.Fax, @first_valid, NULL, 1
    FROM #src AS SRC
    WHERE NOT EXISTS (
        SELECT 1 FROM [{database_name}].[{schema_name}].[{table_name}] AS d
        WHERE d.CustomerID_nk = SRC.CustomerID);
    SET @new_customers = @@ROWCOUNT;

    DROP TABLE IF EXISTS #src;

    SELECT @rows_read                     AS rows_read,
           @new_versions + @new_customers AS rows_inserted,
           @expired                       AS rows_updated,
           0                              AS rows_deleted;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;
