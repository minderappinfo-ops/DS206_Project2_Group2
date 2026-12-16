-- DimRegion: SCD4
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    DECLARE @now    DATETIME2(0) = SYSDATETIME();
    DECLARE @sor_sk INT = (SELECT SOR_SK FROM [{database_name}].[{schema_name}].[Dim_SOR] WHERE staging_raw_table_name = N'Region');
    IF @sor_sk IS NULL THROW 50001, 'Dim_SOR has no row for staging table Region.', 1;

    DECLARE @rows_read INT = (SELECT COUNT(*) FROM [{database_name}].[{staging_schema}].[Region]);
    DECLARE @archived INT = 0;
    DECLARE @changes TABLE (
        Region_sk         INT           NULL,
        RegionID_nk       INT           NULL,
        SOR_SK            INT           NULL,
        staging_raw_id_sk INT           NULL,
        RegionDescription NVARCHAR(50)  NULL,
        RegionCategory    NVARCHAR(30)  NULL,
        RegionImportance  NVARCHAR(30)  NULL,
        ValidFrom         DATETIME2(0)  NULL,
        merge_action      NVARCHAR(10)  NOT NULL
    );

    WITH src AS (
        SELECT staging_raw_id_sk, RegionID, RegionDescription, RegionCategory, RegionImportance,
               ROW_NUMBER() OVER (PARTITION BY RegionID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Region]
    )
    MERGE [{database_name}].[{schema_name}].[{table_name}] WITH (UPDLOCK, HOLDLOCK) AS DST
    USING (SELECT * FROM src WHERE rn = 1) AS SRC
        ON DST.RegionID_nk = SRC.RegionID
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (RegionID_nk, SOR_SK, staging_raw_id_sk, RegionDescription, RegionCategory, RegionImportance, ValidFrom)
        VALUES (SRC.RegionID, @sor_sk, SRC.staging_raw_id_sk, SRC.RegionDescription, SRC.RegionCategory,
                SRC.RegionImportance, @now)
    WHEN MATCHED AND (
           ISNULL(DST.RegionDescription, N'') <> ISNULL(SRC.RegionDescription, N'')
        OR ISNULL(DST.RegionCategory,    N'') <> ISNULL(SRC.RegionCategory,    N'')
        OR ISNULL(DST.RegionImportance,  N'') <> ISNULL(SRC.RegionImportance,  N'')
    ) THEN
        UPDATE SET
            DST.RegionDescription = SRC.RegionDescription,
            DST.RegionCategory    = SRC.RegionCategory,
            DST.RegionImportance  = SRC.RegionImportance,
            DST.SOR_SK            = @sor_sk,
            DST.staging_raw_id_sk = SRC.staging_raw_id_sk,
            DST.ValidFrom         = @now
    OUTPUT DELETED.Region_sk, DELETED.RegionID_nk, DELETED.SOR_SK, DELETED.staging_raw_id_sk,
           DELETED.RegionDescription, DELETED.RegionCategory, DELETED.RegionImportance, DELETED.ValidFrom, $action
    INTO @changes (Region_sk, RegionID_nk, SOR_SK, staging_raw_id_sk, RegionDescription, RegionCategory,
                   RegionImportance, ValidFrom, merge_action);

    INSERT INTO [{database_name}].[{schema_name}].[{history_table}] (
        Region_sk, RegionID_nk, SOR_SK, staging_raw_id_sk, RegionDescription, RegionCategory, RegionImportance,
        ValidFrom, ValidTo)
    SELECT Region_sk, RegionID_nk, SOR_SK, staging_raw_id_sk, RegionDescription, RegionCategory, RegionImportance,
           ValidFrom, @now
    FROM @changes
    WHERE merge_action = 'UPDATE';
    SET @archived = @@ROWCOUNT;

    SELECT @rows_read                                                     AS rows_read,
           ISNULL(SUM(CASE WHEN merge_action = 'INSERT' THEN 1 END), 0)
             + @archived                                                  AS rows_inserted,
           ISNULL(SUM(CASE WHEN merge_action = 'UPDATE' THEN 1 END), 0)   AS rows_updated,
           0                                                              AS rows_deleted
    FROM @changes;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;
