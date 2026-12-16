-- DimCategories: SCD1
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    DECLARE @now    DATETIME2(0) = SYSDATETIME();
    DECLARE @sor_sk INT = (SELECT SOR_SK FROM [{database_name}].[{schema_name}].[Dim_SOR] WHERE staging_raw_table_name = N'Categories');
    IF @sor_sk IS NULL THROW 50001, 'Dim_SOR has no row for staging table Categories.', 1;

    DECLARE @rows_read INT = (SELECT COUNT(*) FROM [{database_name}].[{staging_schema}].[Categories]);
    DECLARE @changes TABLE (merge_action NVARCHAR(10) NOT NULL);

    WITH src AS (
        SELECT staging_raw_id_sk, CategoryID, CategoryName, Description,
               ROW_NUMBER() OVER (PARTITION BY CategoryID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Categories]
    )
    MERGE [{database_name}].[{schema_name}].[{table_name}] WITH (UPDLOCK, HOLDLOCK) AS DST
    USING (SELECT * FROM src WHERE rn = 1) AS SRC
        ON DST.CategoryID_nk = SRC.CategoryID
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (CategoryID_nk, SOR_SK, staging_raw_id_sk, CategoryName, Description, etl_updated_at)
        VALUES (SRC.CategoryID, @sor_sk, SRC.staging_raw_id_sk, SRC.CategoryName, SRC.Description, @now)
    WHEN MATCHED AND (
           ISNULL(DST.CategoryName, N'') <> ISNULL(SRC.CategoryName, N'')
        OR ISNULL(DST.Description,  N'') <> ISNULL(SRC.Description,  N'')
    ) THEN
        UPDATE SET
            DST.CategoryName      = SRC.CategoryName,
            DST.Description       = SRC.Description,
            DST.SOR_SK            = @sor_sk,
            DST.staging_raw_id_sk = SRC.staging_raw_id_sk,
            DST.etl_updated_at    = @now
    OUTPUT $action INTO @changes (merge_action);

    SELECT
        @rows_read                                                     AS rows_read,
        ISNULL(SUM(CASE WHEN merge_action = 'INSERT' THEN 1 END), 0)   AS rows_inserted,
        ISNULL(SUM(CASE WHEN merge_action = 'UPDATE' THEN 1 END), 0)   AS rows_updated,
        0                                                              AS rows_deleted
    FROM @changes;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;
