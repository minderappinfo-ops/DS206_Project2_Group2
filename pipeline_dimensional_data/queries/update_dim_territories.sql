-- DimTerritories: SCD4
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    DECLARE @now    DATETIME2(0) = SYSDATETIME();
    DECLARE @sor_sk INT = (SELECT SOR_SK FROM [{database_name}].[{schema_name}].[Dim_SOR] WHERE staging_raw_table_name = N'Territories');
    IF @sor_sk IS NULL THROW 50001, 'Dim_SOR has no row for staging table Territories.', 1;

    DECLARE @rows_read INT = (SELECT COUNT(*) FROM [{database_name}].[{staging_schema}].[Territories]);
    DECLARE @archived INT = 0;
    DECLARE @changes TABLE (
        Territory_sk         INT           NULL,
        TerritoryID_nk       INT           NULL,
        SOR_SK               INT           NULL,
        staging_raw_id_sk    INT           NULL,
        TerritoryDescription NVARCHAR(50)  NULL,
        TerritoryCode        NVARCHAR(10)  NULL,
        RegionID_nk          INT           NULL,
        RegionDescription    NVARCHAR(50)  NULL,
        ValidFrom            DATETIME2(0)  NULL,
        merge_action         NVARCHAR(10)  NOT NULL
    );

    WITH reg AS (
        SELECT RegionID, RegionDescription,
               ROW_NUMBER() OVER (PARTITION BY RegionID ORDER BY staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Region]
    ),
    src AS (
        SELECT t.staging_raw_id_sk, t.TerritoryID, t.TerritoryDescription, t.TerritoryCode, t.RegionID,
               r.RegionDescription,
               ROW_NUMBER() OVER (PARTITION BY t.TerritoryID ORDER BY t.staging_raw_id_sk DESC) AS rn
        FROM [{database_name}].[{staging_schema}].[Territories] AS t
        LEFT JOIN reg AS r ON r.RegionID = t.RegionID AND r.rn = 1
    )
    MERGE [{database_name}].[{schema_name}].[{table_name}] WITH (UPDLOCK, HOLDLOCK) AS DST
    USING (SELECT * FROM src WHERE rn = 1) AS SRC
        ON DST.TerritoryID_nk = SRC.TerritoryID
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (TerritoryID_nk, SOR_SK, staging_raw_id_sk, TerritoryDescription, TerritoryCode, RegionID_nk,
                RegionDescription, ValidFrom)
        VALUES (SRC.TerritoryID, @sor_sk, SRC.staging_raw_id_sk, SRC.TerritoryDescription, SRC.TerritoryCode,
                SRC.RegionID, SRC.RegionDescription, @now)
    WHEN MATCHED AND (
           ISNULL(DST.TerritoryDescription, N'') <> ISNULL(SRC.TerritoryDescription, N'')
        OR ISNULL(DST.TerritoryCode,        N'') <> ISNULL(SRC.TerritoryCode,        N'')
        OR ISNULL(DST.RegionID_nk,            -1) <> ISNULL(SRC.RegionID,              -1)
        OR ISNULL(DST.RegionDescription,    N'') <> ISNULL(SRC.RegionDescription,    N'')
    ) THEN
        UPDATE SET
            DST.TerritoryDescription = SRC.TerritoryDescription,
            DST.TerritoryCode        = SRC.TerritoryCode,
            DST.RegionID_nk          = SRC.RegionID,
            DST.RegionDescription    = SRC.RegionDescription,
            DST.SOR_SK               = @sor_sk,
            DST.staging_raw_id_sk    = SRC.staging_raw_id_sk,
            DST.ValidFrom            = @now
    OUTPUT DELETED.Territory_sk, DELETED.TerritoryID_nk, DELETED.SOR_SK, DELETED.staging_raw_id_sk,
           DELETED.TerritoryDescription, DELETED.TerritoryCode, DELETED.RegionID_nk, DELETED.RegionDescription,
           DELETED.ValidFrom, $action
    INTO @changes (Territory_sk, TerritoryID_nk, SOR_SK, staging_raw_id_sk, TerritoryDescription, TerritoryCode,
                   RegionID_nk, RegionDescription, ValidFrom, merge_action);

    INSERT INTO [{database_name}].[{schema_name}].[{history_table}] (
        Territory_sk, TerritoryID_nk, SOR_SK, staging_raw_id_sk, TerritoryDescription, TerritoryCode, RegionID_nk,
        RegionDescription, ValidFrom, ValidTo)
    SELECT Territory_sk, TerritoryID_nk, SOR_SK, staging_raw_id_sk, TerritoryDescription, TerritoryCode, RegionID_nk,
           RegionDescription, ValidFrom, @now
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
