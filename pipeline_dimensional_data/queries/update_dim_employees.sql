-- DimEmployees: SCD1 with delete
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    DECLARE @now    DATETIME2(0) = SYSDATETIME();
    DECLARE @sor_sk INT = (SELECT SOR_SK FROM [{database_name}].[{schema_name}].[Dim_SOR] WHERE staging_raw_table_name = N'Employees');
    IF @sor_sk IS NULL THROW 50001, 'Dim_SOR has no row for staging table Employees.', 1;

    DECLARE @rows_read INT = (SELECT COUNT(*) FROM [{database_name}].[{staging_schema}].[Employees]);
    DECLARE @changes TABLE (merge_action NVARCHAR(10) NOT NULL);
    DECLARE @manager_updates INT = 0, @deleted INT = 0;

    DROP TABLE IF EXISTS #src;
    SELECT staging_raw_id_sk, EmployeeID, LastName, FirstName,
           CONCAT(LTRIM(RTRIM(FirstName)), N' ', LTRIM(RTRIM(LastName))) AS FullName,
           Title, TitleOfCourtesy, CAST(BirthDate AS DATE) AS BirthDate, CAST(HireDate AS DATE) AS HireDate,
           Address, City, Region, PostalCode, Country, HomePhone, Extension, Notes, ReportsTo, PhotoPath
    INTO #src
    FROM (
        SELECT *, ROW_NUMBER() OVER (PARTITION BY EmployeeID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Employees]
    ) s
    WHERE rn = 1;

    MERGE [{database_name}].[{schema_name}].[{table_name}] WITH (UPDLOCK, HOLDLOCK) AS DST
    USING #src AS SRC
        ON DST.EmployeeID_nk = SRC.EmployeeID
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (EmployeeID_nk, SOR_SK, staging_raw_id_sk, LastName, FirstName, FullName, Title, TitleOfCourtesy,
                BirthDate, HireDate, Address, City, Region, PostalCode, Country, HomePhone, Extension, Notes,
                ReportsTo_nk, Manager_sk, PhotoPath, etl_updated_at)
        VALUES (SRC.EmployeeID, @sor_sk, SRC.staging_raw_id_sk, SRC.LastName, SRC.FirstName, SRC.FullName, SRC.Title,
                SRC.TitleOfCourtesy, SRC.BirthDate, SRC.HireDate, SRC.Address, SRC.City, SRC.Region, SRC.PostalCode,
                SRC.Country, SRC.HomePhone, SRC.Extension, SRC.Notes, SRC.ReportsTo, NULL, SRC.PhotoPath, @now)
    WHEN MATCHED AND (
           ISNULL(DST.LastName,        N'') <> ISNULL(SRC.LastName,        N'')
        OR ISNULL(DST.FirstName,       N'') <> ISNULL(SRC.FirstName,       N'')
        OR ISNULL(DST.Title,           N'') <> ISNULL(SRC.Title,           N'')
        OR ISNULL(DST.TitleOfCourtesy, N'') <> ISNULL(SRC.TitleOfCourtesy, N'')
        OR ISNULL(DST.BirthDate, '19000101') <> ISNULL(SRC.BirthDate, '19000101')
        OR ISNULL(DST.HireDate,  '19000101') <> ISNULL(SRC.HireDate,  '19000101')
        OR ISNULL(DST.Address,         N'') <> ISNULL(SRC.Address,         N'')
        OR ISNULL(DST.City,            N'') <> ISNULL(SRC.City,            N'')
        OR ISNULL(DST.Region,          N'') <> ISNULL(SRC.Region,          N'')
        OR ISNULL(DST.PostalCode,      N'') <> ISNULL(SRC.PostalCode,      N'')
        OR ISNULL(DST.Country,         N'') <> ISNULL(SRC.Country,         N'')
        OR ISNULL(DST.HomePhone,       N'') <> ISNULL(SRC.HomePhone,       N'')
        OR ISNULL(DST.Extension,       N'') <> ISNULL(SRC.Extension,       N'')
        OR ISNULL(DST.Notes,           N'') <> ISNULL(SRC.Notes,           N'')
        OR ISNULL(DST.ReportsTo_nk,      -1) <> ISNULL(SRC.ReportsTo,        -1)
        OR ISNULL(DST.PhotoPath,       N'') <> ISNULL(SRC.PhotoPath,       N'')
    ) THEN
        UPDATE SET
            DST.SOR_SK = @sor_sk, DST.staging_raw_id_sk = SRC.staging_raw_id_sk,
            DST.LastName = SRC.LastName, DST.FirstName = SRC.FirstName, DST.FullName = SRC.FullName,
            DST.Title = SRC.Title, DST.TitleOfCourtesy = SRC.TitleOfCourtesy, DST.BirthDate = SRC.BirthDate,
            DST.HireDate = SRC.HireDate, DST.Address = SRC.Address, DST.City = SRC.City, DST.Region = SRC.Region,
            DST.PostalCode = SRC.PostalCode, DST.Country = SRC.Country, DST.HomePhone = SRC.HomePhone,
            DST.Extension = SRC.Extension, DST.Notes = SRC.Notes, DST.ReportsTo_nk = SRC.ReportsTo,
            DST.PhotoPath = SRC.PhotoPath, DST.etl_updated_at = @now
    OUTPUT $action INTO @changes (merge_action);

    UPDATE e
    SET e.Manager_sk = m.Employee_sk
    FROM [{database_name}].[{schema_name}].[{table_name}] AS e
    LEFT JOIN [{database_name}].[{schema_name}].[{table_name}] AS m
        ON m.EmployeeID_nk = e.ReportsTo_nk
    WHERE ISNULL(e.Manager_sk, -1) <> ISNULL(m.Employee_sk, -1);
    SET @manager_updates = @@ROWCOUNT;

    DROP TABLE IF EXISTS #to_delete;
    SELECT d.Employee_sk
    INTO #to_delete
    FROM [{database_name}].[{schema_name}].[{table_name}] AS d
    WHERE NOT EXISTS (SELECT 1 FROM #src AS s WHERE s.EmployeeID = d.EmployeeID_nk)
      AND NOT EXISTS (SELECT 1 FROM [{database_name}].[{schema_name}].[{fact_table}] AS f WHERE f.Employee_sk = d.Employee_sk);

    UPDATE e SET e.Manager_sk = NULL
    FROM [{database_name}].[{schema_name}].[{table_name}] AS e
    JOIN #to_delete AS x ON x.Employee_sk = e.Manager_sk;

    DELETE d
    FROM [{database_name}].[{schema_name}].[{table_name}] AS d
    JOIN #to_delete AS x ON x.Employee_sk = d.Employee_sk;
    SET @deleted = @@ROWCOUNT;

    DROP TABLE IF EXISTS #src;
    DROP TABLE IF EXISTS #to_delete;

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
