/*
  04  Load the landing folder into the raw tables, as-is

  etl.usp_load_file            one file  -> its raw table
  etl.usp_load_landing_folder  every *.txt file in the landing folder (full reload)

  The landing folder is mounted into the container at /landing. In a bank this is the NAS
  share (for example \\fileserver\aml\inbound) that source systems drop their files on, and
  the load is an SSIS package with a Foreach Loop over the folder, or a SQL Agent job step.

  File names must look like SOURCE_YYYYMMDD.txt. The prefix (lower case) is looked up in
  etl.source_file_registry to find the raw table. Unknown files are logged and skipped.
*/
USE PartyFeed;
GO

CREATE OR ALTER PROCEDURE etl.usp_load_file
    @folder     nvarchar(260),
    @file_name  nvarchar(260),
    @loaded_at  datetime2(0)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @path nvarchar(520) = @folder + @file_name;
    DECLARE @source_key varchar(50), @file_date char(8), @raw_table sysname, @source_type varchar(20);
    DECLARE @sql nvarchar(max), @columns nvarchar(max), @expected_header nvarchar(max), @actual_header nvarchar(max);
    DECLARE @rows int, @col_count int, @mapping_status varchar(40);

    -- 1. File name: SOURCE_YYYYMMDD.txt
    IF @file_name NOT LIKE N'%[_][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9].txt'
    BEGIN
        INSERT etl.load_audit (loaded_at, file_name, load_status, message)
        VALUES (@loaded_at, @file_name, 'SKIPPED', N'Name must look like SOURCE_YYYYMMDD.txt');
        RETURN;
    END;
    SET @source_key = LOWER(LEFT(@file_name, LEN(@file_name) - 13));
    SET @file_date  = SUBSTRING(@file_name, LEN(@file_name) - 11, 8);

    -- 2. Is this a source we have an agreement for?
    SELECT @raw_table = raw_table, @source_type = source_type
    FROM etl.source_file_registry WHERE source_key = @source_key;
    IF @raw_table IS NULL
    BEGIN
        INSERT etl.load_audit (loaded_at, file_name, source_key, file_date, load_status, message)
        VALUES (@loaded_at, @file_name, @source_key, @file_date, 'SKIPPED', N'Source not in etl.source_file_registry');
        RETURN;
    END;

    -- Source columns of the raw table, in order (the audit columns start with _)
    -- The files are UTF-8. SQL Server on Linux has no CODEPAGE option for BULK INSERT, so the bytes
    -- are first loaded untouched (code page 437 maps every byte 1:1), then re-read as UTF-8 through a
    -- UTF-8 collation. That keeps accented names (José, Müller) exactly as the source sent them.
    -- (On Windows SQL Server, CODEPAGE = '65001' on the BULK INSERT does this in one step.)
    DECLARE @bytes_columns nvarchar(max), @utf8_columns nvarchar(max), @as_bytes nvarchar(max);
    SELECT @columns         = STRING_AGG(CAST(QUOTENAME(name) AS nvarchar(max)), N', ') WITHIN GROUP (ORDER BY column_id),
           @bytes_columns   = STRING_AGG(CAST(QUOTENAME(name) + N' varchar(1600) COLLATE SQL_Latin1_General_CP437_BIN NULL' AS nvarchar(max)), N', ')
                              WITHIN GROUP (ORDER BY column_id),
           @utf8_columns    = STRING_AGG(CAST(QUOTENAME(name) + N' varchar(1600) COLLATE Latin1_General_100_CI_AS_SC_UTF8 NULL' AS nvarchar(max)), N', ')
                              WITHIN GROUP (ORDER BY column_id),
           @as_bytes        = STRING_AGG(CAST(N'CAST(' + QUOTENAME(name) + N' AS varbinary(1600))' AS nvarchar(max)), N', ')
                              WITHIN GROUP (ORDER BY column_id),
           @expected_header = STRING_AGG(CAST(name AS nvarchar(max)), N'|') WITHIN GROUP (ORDER BY column_id),
           @col_count       = COUNT(*)
    FROM sys.columns
    WHERE object_id = OBJECT_ID(N'raw.' + QUOTENAME(@raw_table)) AND name NOT LIKE N'[_]%';

    -- 3. Layout check: the header line must match the raw table's columns
    CREATE TABLE #header (line varchar(max) COLLATE SQL_Latin1_General_CP437_BIN);
    DECLARE @header_utf8 TABLE (line varchar(max) COLLATE Latin1_General_100_CI_AS_SC_UTF8);
    SET @sql = N'BULK INSERT #header FROM ' + QUOTENAME(@path, '''')
             + N' WITH (LASTROW = 1, ROWTERMINATOR = ''0x0a'', FIELDTERMINATOR = ''0x07'');';
    EXEC (@sql);
    INSERT @header_utf8 SELECT CAST(line AS varbinary(max)) FROM #header;
    SELECT @actual_header = REPLACE(REPLACE(CAST(line AS nvarchar(max)), NCHAR(13), N''), NCHAR(65279), N'') FROM @header_utf8;
    IF @actual_header IS NULL OR @actual_header <> @expected_header COLLATE Latin1_General_BIN2
    BEGIN
        INSERT etl.load_audit (loaded_at, file_name, source_key, file_date, raw_table, load_status, message)
        VALUES (@loaded_at, @file_name, @source_key, @file_date, @raw_table, 'FAILED',
                LEFT(N'Header does not match raw.' + @raw_table + N'. Expected: ' + @expected_header + N' | Got: ' + ISNULL(@actual_header, N'(empty file)'), 1000));
        DECLARE @msg nvarchar(2048) = N'File layout changed: ' + @file_name + N'. See etl.load_audit.';
        THROW 50001, @msg, 1;
    END;

    -- 4. Bulk load into a work table. The IDENTITY column numbers the rows in file order;
    --    BULK INSERT goes through a view that leaves the IDENTITY column out.
    DECLARE @work sysname = N'work_' + @source_key;
    SET @sql = N'DROP VIEW IF EXISTS raw.' + QUOTENAME(@work + N'_v') + N';'
             + N'DROP TABLE IF EXISTS raw.' + QUOTENAME(@work) + N';'
             + N'DROP TABLE IF EXISTS raw.' + QUOTENAME(@work + N'_utf8') + N';'
             + N'CREATE TABLE raw.' + QUOTENAME(@work) + N' (_row_num int IDENTITY(1, 1) NOT NULL, ' + @bytes_columns + N');'
             + N'CREATE TABLE raw.' + QUOTENAME(@work + N'_utf8') + N' (_row_num int NOT NULL, ' + @utf8_columns + N');';
    EXEC (@sql);
    SET @sql = N'CREATE VIEW raw.' + QUOTENAME(@work + N'_v') + N' AS SELECT ' + @columns + N' FROM raw.' + QUOTENAME(@work) + N';';
    EXEC (@sql);
    SET @sql = N'BULK INSERT raw.' + QUOTENAME(@work + N'_v') + N' FROM ' + QUOTENAME(@path, '''')
             + N' WITH (FIRSTROW = 2, FIELDTERMINATOR = ''|'', ROWTERMINATOR = ''0x0a'', TABLOCK);';
    EXEC (@sql);

    -- 5. Re-read the bytes as UTF-8, then copy into the raw table with the audit columns
    SET @sql = N'INSERT raw.' + QUOTENAME(@work + N'_utf8') + N' SELECT _row_num, ' + @as_bytes + N' FROM raw.' + QUOTENAME(@work) + N';'
             + N'INSERT raw.' + QUOTENAME(@raw_table) + N' (' + @columns + N', _source_file, _file_date, _row_num, _loaded_at) '
             + N'SELECT ' + @columns + N', @file_name, @file_date, _row_num, @loaded_at FROM raw.' + QUOTENAME(@work + N'_utf8') + N';'
             + N'SET @rows = @@ROWCOUNT;'
             + N'DROP VIEW raw.' + QUOTENAME(@work + N'_v') + N'; DROP TABLE raw.' + QUOTENAME(@work) + N';'
             + N'DROP TABLE raw.' + QUOTENAME(@work + N'_utf8') + N';';
    EXEC sp_executesql @sql,
         N'@file_name nvarchar(260), @file_date char(8), @loaded_at datetime2(0), @rows int OUTPUT',
         @file_name = @file_name, @file_date = @file_date, @loaded_at = @loaded_at, @rows = @rows OUTPUT;

    -- 6. Audit row
    SET @mapping_status =
        CASE WHEN @source_type = 'PLATFORM' THEN 'PLATFORM FEED (views)'
             WHEN NOT EXISTS (SELECT 1 FROM etl.mapping_source WHERE source_key = @source_key) THEN 'NO MAPPING'
             WHEN EXISTS (SELECT 1 FROM etl.mapping_source WHERE source_key = @source_key AND approved = 1) THEN 'APPROVED'
             ELSE 'DRAFT (not approved)' END;
    INSERT etl.load_audit (loaded_at, file_name, source_key, file_date, raw_table, row_count, column_count, mapping_status, load_status)
    VALUES (@loaded_at, @file_name, @source_key, @file_date, @raw_table, @rows, @col_count, @mapping_status, 'LOADED');
END;
GO

CREATE OR ALTER PROCEDURE etl.usp_load_landing_folder
    @folder nvarchar(260)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @loaded_at datetime2(0) = SYSDATETIME();
    DECLARE @sql nvarchar(max), @file nvarchar(260);

    IF RIGHT(@folder, 1) <> N'/' SET @folder += N'/';

    -- Full reload every run, so running it twice gives the same result
    SELECT @sql = STRING_AGG(CAST(N'TRUNCATE TABLE raw.' + QUOTENAME(raw_table) AS nvarchar(max)), N'; ')
    FROM etl.source_file_registry;
    EXEC (@sql);

    -- List the folder (xp_dirtree: depth 1, include files)
    CREATE TABLE #dir (subdirectory nvarchar(512), depth int, is_file int);
    INSERT #dir EXEC master.sys.xp_dirtree @folder, 1, 1;
    IF NOT EXISTS (SELECT 1 FROM #dir WHERE is_file = 1 AND subdirectory LIKE N'%.txt')
        THROW 50002, N'No .txt files found in the landing folder. Is it mounted at /landing?', 1;

    DECLARE files CURSOR LOCAL FAST_FORWARD FOR
        SELECT subdirectory FROM #dir WHERE is_file = 1 AND subdirectory LIKE N'%.txt' ORDER BY subdirectory;
    OPEN files;
    FETCH NEXT FROM files INTO @file;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC etl.usp_load_file @folder = @folder, @file_name = @file, @loaded_at = @loaded_at;
        FETCH NEXT FROM files INTO @file;
    END;
    CLOSE files;
    DEALLOCATE files;
END;
GO
