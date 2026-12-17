/*
  03  Cleaning functions

  The same cleaning rules for every source, so PARTY and ACCOUNT get consistent values.
  (dbt version: transform/macros/cleaning.sql)
*/
USE PartyFeed;
GO

-- Trim, upper-case, and turn empty strings into NULL.
CREATE OR ALTER FUNCTION etl.fn_clean_text (@value nvarchar(400))
RETURNS nvarchar(400)
AS
BEGIN
    RETURN NULLIF(UPPER(TRIM(@value)), N'');
END;
GO

-- Keep digits only. SQL Server 2022 has no regular expressions, so this walks the string.
CREATE OR ALTER FUNCTION etl.fn_digits_only (@value nvarchar(400))
RETURNS nvarchar(400)
AS
BEGIN
    IF @value IS NULL RETURN NULL;
    DECLARE @pos int = PATINDEX(N'%[^0-9]%', @value);
    WHILE @pos > 0
    BEGIN
        SET @value = STUFF(@value, @pos, 1, N'');
        SET @pos = PATINDEX(N'%[^0-9]%', @value);
    END;
    RETURN @value;
END;
GO

-- Tax ID: digits only, padded to 9. Excel turns 000123456 into 123456; this puts the zeros back.
-- "N/A" or blank becomes NULL (and shows up in dq.dq_exceptions as MISSING_TAX_ID).
CREATE OR ALTER FUNCTION etl.fn_clean_tax_id (@value nvarchar(400))
RETURNS nvarchar(400)
AS
BEGIN
    DECLARE @d nvarchar(400) = etl.fn_digits_only(@value);
    IF @d IS NULL OR @d = N'' RETURN NULL;
    RETURN CASE WHEN LEN(@d) >= 9 THEN LEFT(@d, 9) ELSE RIGHT(REPLICATE(N'0', 9) + @d, 9) END;
END;
GO

-- ZIP: first 5 digits, padded. Fixes 7030 -> 07030, 7030.0 -> 07030 and 07030-1234 -> 07030.
CREATE OR ALTER FUNCTION etl.fn_clean_zip (@value nvarchar(400))
RETURNS nvarchar(400)
AS
BEGIN
    IF @value IS NULL RETURN NULL;
    -- drop a trailing ".0", ".00" ... that Excel adds to numbers
    DECLARE @dot int = LEN(@value) - CHARINDEX(N'.', REVERSE(@value)) + 1;
    IF CHARINDEX(N'.', @value) > 0 AND @dot < LEN(@value)
       AND SUBSTRING(@value, @dot + 1, 400) NOT LIKE N'%[^0]%'
        SET @value = LEFT(@value, @dot - 1);
    DECLARE @d nvarchar(400) = etl.fn_digits_only(@value);
    IF @d = N'' RETURN NULL;
    RETURN RIGHT(REPLICATE(N'0', 5) + LEFT(@d, 5), 5);
END;
GO

-- Mask a 9 digit tax ID for anything a person reads: XXX-XX-1234
CREATE OR ALTER FUNCTION etl.fn_mask_tax_id (@tax_id nvarchar(400))
RETURNS nvarchar(20)
AS
BEGIN
    RETURN CASE WHEN @tax_id IS NULL THEN NULL ELSE N'XXX-XX-' + RIGHT(@tax_id, 4) END;
END;
GO

-- Order of importance of relationship roles, used to pick the primary party of an account.
CREATE OR ALTER FUNCTION etl.fn_relationship_priority (@role nvarchar(400))
RETURNS int
AS
BEGIN
    RETURN CASE @role
        WHEN N'PRIMARY'           THEN 1
        WHEN N'JOINT'             THEN 2
        WHEN N'TRUSTEE'           THEN 3
        WHEN N'GUARANTOR'         THEN 4
        WHEN N'POWER_OF_ATTORNEY' THEN 5
        WHEN N'AUTHORIZED_USER'   THEN 6
        WHEN N'BENEFICIARY'       THEN 7
        ELSE 9 END;
END;
GO

-- One field of an outbound file: NULL becomes empty, and a value that contains the delimiter,
-- a double quote or a line break is wrapped in double quotes (standard CSV quoting).
CREATE OR ALTER FUNCTION etl.fn_file_field (@value nvarchar(max), @delimiter nchar(1))
RETURNS nvarchar(max)
AS
BEGIN
    IF @value IS NULL RETURN N'';
    IF CHARINDEX(@delimiter, @value) > 0 OR CHARINDEX(N'"', @value) > 0
       OR CHARINDEX(NCHAR(10), @value) > 0 OR CHARINDEX(NCHAR(13), @value) > 0
        RETURN N'"' + REPLACE(@value, N'"', N'""') + N'"';
    RETURN @value;
END;
GO
