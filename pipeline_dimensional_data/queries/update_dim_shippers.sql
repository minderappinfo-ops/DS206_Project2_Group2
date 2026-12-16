-- DimShippers: SCD1 with delete
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    DECLARE @now    DATETIME2(0) = SYSDATETIME();
    DECLARE @sor_sk INT = (SELECT SOR_SK FROM [{database_name}].[{schema_name}].[Dim_SOR] WHERE staging_raw_table_name = N'Shippers');
    IF @sor_sk IS NULL THROW 50001, 'Dim_SOR has no row for staging table Shippers.', 1;

    DECLARE @rows_read INT = (SELECT COUNT(*) FROM [{database_name}].[{staging_schema}].[Shippers]);
    DECLARE @changes TABLE (merge_action NVARCHAR(10) NOT NULL);
    DECLARE @deleted INT = 0;

    DROP TABLE IF EXISTS #src;
    SELECT staging_raw_id_sk, ShipperID, CompanyName, Phone
    INTO #src
    FROM (
        SELECT *, ROW_NUMBER() OVER (PARTITION BY ShipperID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Shippers]
    ) s
    WHERE rn = 1;

    MERGE [{database_name}].[{schema_name}].[{table_name}] WITH (UPDLOCK, HOLDLOCK) AS DST
    USING #src AS SRC
        ON DST.ShipperID_nk = SRC.ShipperID
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (ShipperID_nk, SOR_SK, staging_raw_id_sk, CompanyName, Phone, etl_updated_at)
        VALUES (SRC.ShipperID, @sor_sk, SRC.staging_raw_id_sk, SRC.CompanyName, SRC.Phone, @now)
    WHEN MATCHED AND (
           ISNULL(DST.CompanyName, N'') <> ISNULL(SRC.CompanyName, N'')
        OR ISNULL(DST.Phone,       N'') <> ISNULL(SRC.Phone,       N'')
    ) THEN
        UPDATE SET
            DST.CompanyName       = SRC.CompanyName,
            DST.Phone             = SRC.Phone,
            DST.SOR_SK            = @sor_sk,
            DST.staging_raw_id_sk = SRC.staging_raw_id_sk,
            DST.etl_updated_at    = @now
    OUTPUT $action INTO @changes (merge_action);

    DELETE d
    FROM [{database_name}].[{schema_name}].[{table_name}] AS d
    WHERE NOT EXISTS (SELECT 1 FROM #src AS s WHERE s.ShipperID = d.ShipperID_nk)
      AND NOT EXISTS (SELECT 1 FROM [{database_name}].[{schema_name}].[{fact_table}] AS f WHERE f.Shipper_sk = d.Shipper_sk);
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
