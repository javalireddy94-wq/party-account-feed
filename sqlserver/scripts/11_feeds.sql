/*
  11  Outbound feed files

  feed.feed_party, feed.feed_account, feed.feed_party_account
      the feed layouts, in an Actimize-STYLE format (generic, illustrative column names;
      not a vendor specification)

  etl.usp_render_file
      turns any view or table into the lines of a delimited file (header, rows, optional
      TRAILER|<row count>) and stores them in etl.file_line. bcp then writes each file out
      (see run_pipeline.sh). The trailer lets the receiving system check that the whole
      file arrived.

  etl.usp_build_feed_files
      renders the three feed files (pipe-delimited .dat) and the DQ / reconciliation reports (.csv)
*/
USE PartyFeed;
GO

CREATE OR ALTER VIEW feed.feed_party AS
SELECT
    party_id                                                    AS party_key,
    source_system                                               AS source_system_cd,
    source_customer_id                                          AS source_party_id,
    legacy_customer_id,
    CASE party_type WHEN N'BUSINESS' THEN 'ORG' ELSE 'IND' END  AS party_type_cd,
    party_name,
    first_name,
    last_name,
    tax_id,
    CASE party_type WHEN N'BUSINESS' THEN 'EIN' ELSE 'SSN' END  AS tax_id_type_cd,
    address_line_1,
    city,
    state                                                       AS state_cd,
    postal_code,
    'US'                                                        AS country_cd,
    CASE party_status WHEN 'ACTIVE' THEN 'A' ELSE 'I' END       AS party_status_cd,
    CONVERT(char(10), last_modified_at, 23)                     AS last_update_dt
FROM mart.party;
GO

CREATE OR ALTER VIEW feed.feed_account AS
SELECT
    account_key,
    source_system                                               AS source_system_cd,
    account_number,
    product_id                                                  AS product_cd,
    sub_product_id                                              AS sub_product_cd,
    product_description                                         AS product_desc,
    CASE account_status WHEN N'ACTIVE' THEN 'A' ELSE 'C' END    AS account_status_cd,
    CONVERT(char(10), open_date, 23)                            AS open_dt,
    CONVERT(char(10), last_modified_at, 23)                     AS last_update_dt
FROM mart.account;
GO

CREATE OR ALTER VIEW feed.feed_party_account AS
SELECT
    party_id                                                    AS party_key,
    account_key,
    relationship_role                                           AS relationship_type_cd,
    is_primary_party                                            AS primary_party_flag,
    CONVERT(char(10), last_modified_at, 23)                     AS last_update_dt
FROM mart.party_account;
GO

CREATE OR ALTER PROCEDURE etl.usp_render_file
    @file_name        nvarchar(260),       -- path relative to the output folder
    @source           nvarchar(300),       -- view or table, two-part name
    @delimiter        nchar(1),
    @order_by         nvarchar(400),
    @upper_header     bit = 0,
    @with_trailer     bit = 0,
    @exclude_columns  nvarchar(400) = NULL -- comma separated helper columns to leave out
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @header nvarchar(max), @expr nvarchar(max), @sql nvarchar(max), @rows int;

    IF OBJECT_ID(@source) IS NULL
    BEGIN
        DECLARE @msg nvarchar(400) = N'usp_render_file: ' + @source + N' does not exist';
        THROW 50020, @msg, 1;
    END;

    SELECT @header = STRING_AGG(CAST(CASE WHEN @upper_header = 1 THEN UPPER(c.name) ELSE c.name END AS nvarchar(max)), @delimiter)
                     WITHIN GROUP (ORDER BY c.column_id),
           @expr   = STRING_AGG(CAST(N'etl.fn_file_field(CONVERT(nvarchar(max), ' + QUOTENAME(c.name) + N'), @d)' AS nvarchar(max)),
                                N' + @d + ') WITHIN GROUP (ORDER BY c.column_id)
    FROM sys.columns c
    WHERE c.object_id = OBJECT_ID(@source)
      AND c.name NOT IN (SELECT TRIM(value) FROM STRING_SPLIT(ISNULL(@exclude_columns, N''), N','));

    DELETE FROM etl.file_line WHERE file_name = @file_name;
    DELETE FROM etl.feed_file_control WHERE file_name = @file_name;

    INSERT etl.file_line (file_name, line_no, line_text) VALUES (@file_name, 0, @header);

    SET @sql = N'INSERT etl.file_line (file_name, line_no, line_text) '
             + N'SELECT @f, ROW_NUMBER() OVER (ORDER BY ' + @order_by + N'), ' + @expr + N' FROM ' + @source + N';'
             + N'SET @rows = @@ROWCOUNT;';
    EXEC sp_executesql @sql, N'@f nvarchar(260), @d nchar(1), @rows int OUTPUT', @f = @file_name, @d = @delimiter, @rows = @rows OUTPUT;

    IF @with_trailer = 1
        INSERT etl.file_line (file_name, line_no, line_text)
        VALUES (@file_name, @rows + 1, N'TRAILER' + @delimiter + CAST(@rows AS nvarchar(20)));

    INSERT etl.feed_file_control (file_name, source_view, row_count, created_at)
    VALUES (@file_name, @source, @rows, SYSDATETIME());
END;
GO

CREATE OR ALTER PROCEDURE etl.usp_build_feed_files
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @d char(8) = (SELECT CONVERT(char(8), as_of_date, 112) FROM etl.run_config);  -- business date in the file names

    DELETE FROM etl.file_line;
    DELETE FROM etl.feed_file_control;

    DECLARE @f nvarchar(260);
    SET @f = N'actimize/PARTY_' + @d + N'.dat';
    EXEC etl.usp_render_file @f, N'feed.feed_party', N'|', N'party_key, source_system_cd', 1, 1;
    SET @f = N'actimize/ACCOUNT_' + @d + N'.dat';
    EXEC etl.usp_render_file @f, N'feed.feed_account', N'|', N'account_key, source_system_cd', 1, 1;
    SET @f = N'actimize/PARTY_ACCOUNT_' + @d + N'.dat';
    EXEC etl.usp_render_file @f, N'feed.feed_party_account', N'|', N'party_key, account_key', 1, 1;

    SET @f = N'dq_exceptions_' + @d + N'.csv';
    EXEC etl.usp_render_file @f, N'dq.dq_exceptions', N',',
         N'severity, check_name, source_system, source_customer_id, account_number', 0, 0;
    SET @f = N'recon_control_totals_' + @d + N'.csv';
    EXEC etl.usp_render_file @f, N'recon.recon_control_totals', N',', N'sort_order', 0, 0, N'sort_order';
    SET @f = N'recon_exceptions_' + @d + N'.csv';
    EXEC etl.usp_render_file @f, N'recon.recon_exceptions', N',',
         N'CASE severity WHEN ''HIGH'' THEN 1 WHEN ''MEDIUM'' THEN 2 ELSE 3 END, check_name, legacy_id, customer_id, account_number', 0, 0;
END;
GO
