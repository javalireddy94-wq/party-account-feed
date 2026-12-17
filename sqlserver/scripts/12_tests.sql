/*
  12  Data tests

  Every test is a query that returns the rows that BREAK a rule. Zero rows = PASS.
  severity ERROR stops the pipeline before any feed file is written; WARN is reported only.
  (dbt version: the schema.yml tests and transform/tests/)

  Some rules are also enforced by the primary and foreign keys on the mart tables; the tests
  are kept anyway so every rule shows up in etl.test_result with its count.
*/
USE PartyFeed;
GO

DROP TABLE IF EXISTS etl.data_test;
CREATE TABLE etl.data_test (
    test_name  varchar(200)  NOT NULL CONSTRAINT pk_data_test PRIMARY KEY,
    severity   varchar(10)   NOT NULL CHECK (severity IN ('ERROR', 'WARN')),
    test_sql   nvarchar(max) NOT NULL
);
GO

DECLARE @roles nvarchar(200) = N'''PRIMARY'', ''JOINT'', ''TRUSTEE'', ''GUARANTOR'', ''POWER_OF_ATTORNEY'', ''AUTHORIZED_USER'', ''BENEFICIARY''';

INSERT etl.data_test (test_name, severity, test_sql) VALUES
-- union of all sources
('accepted_values_int_source_records_party_type',        'ERROR', N'SELECT party_type FROM intermediate.int_source_records WHERE party_type NOT IN (''INDIVIDUAL'', ''BUSINESS'')'),
('accepted_values_int_source_records_customer_status',   'ERROR', N'SELECT customer_status FROM intermediate.int_source_records WHERE customer_status NOT IN (''ACTIVE'', ''INACTIVE'')'),
('accepted_values_int_source_records_account_status',    'ERROR', N'SELECT account_status FROM intermediate.int_source_records WHERE account_status NOT IN (''ACTIVE'', ''INACTIVE'')'),
('accepted_values_int_source_records_relationship_role', 'ERROR', N'SELECT relationship_role FROM intermediate.int_source_records WHERE relationship_role NOT IN (' + @roles + N')'),
('not_null_int_source_records_source_system',            'ERROR', N'SELECT 1 AS x FROM intermediate.int_source_records WHERE source_system IS NULL'),
('accepted_values_int_records_resolved_party_key_status','ERROR', N'SELECT party_key_status FROM intermediate.int_records_resolved WHERE party_key_status NOT IN (''KEYED'', ''MISSING_SOURCE_ID'')'),
-- PARTY
('unique_party_party_id',                  'ERROR', N'SELECT party_id FROM mart.party GROUP BY party_id HAVING COUNT(*) > 1'),
('not_null_party_party_id',                'ERROR', N'SELECT 1 AS x FROM mart.party WHERE party_id IS NULL'),
('not_null_party_source_customer_id',      'ERROR', N'SELECT 1 AS x FROM mart.party WHERE source_customer_id IS NULL'),
('not_null_party_party_type',              'ERROR', N'SELECT 1 AS x FROM mart.party WHERE party_type IS NULL'),
('accepted_values_party_party_type',       'ERROR', N'SELECT party_type FROM mart.party WHERE party_type NOT IN (''INDIVIDUAL'', ''BUSINESS'')'),
('not_null_party_party_name',              'ERROR', N'SELECT 1 AS x FROM mart.party WHERE party_name IS NULL'),
('not_null_party_tax_id',                  'WARN',  N'SELECT party_id FROM mart.party WHERE tax_id IS NULL'),
('accepted_values_party_party_status',     'ERROR', N'SELECT party_status FROM mart.party WHERE party_status NOT IN (''ACTIVE'', ''INACTIVE'')'),
-- ACCOUNT
('unique_account_account_key',             'ERROR', N'SELECT account_key FROM mart.account GROUP BY account_key HAVING COUNT(*) > 1'),
('not_null_account_account_key',           'ERROR', N'SELECT 1 AS x FROM mart.account WHERE account_key IS NULL'),
('not_null_account_account_status',        'WARN',  N'SELECT account_key FROM mart.account WHERE account_status IS NULL'),
('accepted_values_account_account_status', 'ERROR', N'SELECT account_status FROM mart.account WHERE account_status NOT IN (''ACTIVE'', ''INACTIVE'')'),
-- PARTY_ACCOUNT
('unique_party_account_party_account_key',   'ERROR', N'SELECT party_account_key FROM mart.party_account GROUP BY party_account_key HAVING COUNT(*) > 1'),
('not_null_party_account_party_account_key', 'ERROR', N'SELECT 1 AS x FROM mart.party_account WHERE party_account_key IS NULL'),
('not_null_party_account_party_id',          'ERROR', N'SELECT 1 AS x FROM mart.party_account WHERE party_id IS NULL'),
('relationships_party_account_party_id',     'ERROR', N'SELECT pa.party_id FROM mart.party_account pa LEFT JOIN mart.party p ON p.party_id = pa.party_id WHERE p.party_id IS NULL'),
('not_null_party_account_account_key',       'ERROR', N'SELECT 1 AS x FROM mart.party_account WHERE account_key IS NULL'),
('relationships_party_account_account_key',  'ERROR', N'SELECT pa.account_key FROM mart.party_account pa LEFT JOIN mart.account a ON a.account_key = pa.account_key WHERE a.account_key IS NULL'),
('not_null_party_account_relationship_role', 'ERROR', N'SELECT 1 AS x FROM mart.party_account WHERE relationship_role IS NULL'),
('accepted_values_party_account_relationship_role', 'ERROR', N'SELECT relationship_role FROM mart.party_account WHERE relationship_role NOT IN (' + @roles + N')'),
('accepted_values_party_account_is_primary_party',  'ERROR', N'SELECT is_primary_party FROM mart.party_account WHERE is_primary_party NOT IN (''Y'', ''N'')'),
-- PARTY_XREF
('unique_party_xref_party_id',             'ERROR', N'SELECT party_id FROM mart.party_xref GROUP BY party_id HAVING COUNT(*) > 1'),
('relationships_party_xref_party_id',      'ERROR', N'SELECT x.party_id FROM mart.party_xref x LEFT JOIN mart.party p ON p.party_id = x.party_id WHERE p.party_id IS NULL'),
('accepted_values_party_xref_review_hint', 'ERROR', N'SELECT review_hint FROM mart.party_xref WHERE review_hint NOT IN (''SAME_PERSON_LIKELY'', ''DIFFERENT_NAMES'', ''SAME_SOURCE_DUPLICATE'')'),
-- controls
('not_null_dq_exceptions_check_name',        'ERROR', N'SELECT 1 AS x FROM dq.dq_exceptions WHERE check_name IS NULL'),
('accepted_values_dq_exceptions_severity',   'ERROR', N'SELECT severity FROM dq.dq_exceptions WHERE severity NOT IN (''HIGH'', ''MEDIUM'', ''LOW'')'),
('not_null_recon_exceptions_check_name',     'ERROR', N'SELECT 1 AS x FROM recon.recon_exceptions WHERE check_name IS NULL'),
('accepted_values_recon_exceptions_severity','ERROR', N'SELECT severity FROM recon.recon_exceptions WHERE severity NOT IN (''HIGH'', ''MEDIUM'', ''LOW'')'),
-- business rules
('crosswalk_has_no_duplicate_links', 'ERROR',
 N'SELECT legacy_id, customer_id FROM stg.stg_cm_xref GROUP BY legacy_id, customer_id HAVING COUNT(*) > 1'),
('every_account_has_a_primary_or_joint_owner', 'ERROR',
 N'SELECT a.account_key FROM mart.account a
   LEFT JOIN mart.party_account pa ON pa.account_key = a.account_key
        AND pa.relationship_role IN (''PRIMARY'', ''JOINT'', ''TRUSTEE'', ''GUARANTOR'')
   GROUP BY a.account_key HAVING COUNT(pa.party_id) = 0'),
('feed_never_shows_ssn_in_party_key', 'ERROR',
 N'SELECT party_key FROM feed.feed_party WHERE tax_id IS NOT NULL AND CHARINDEX(tax_id, party_key) > 0'),
('no_records_lost_between_layers', 'ERROR',
 N'SELECT r.source_system, r.source_customer_id, r.account_number FROM intermediate.int_records_resolved r
   LEFT JOIN mart.party_account pa ON pa.party_id = r.party_id AND pa.account_key = r.account_key
   WHERE pa.party_id IS NULL AND r.party_key_status = ''KEYED'' AND r.account_key IS NOT NULL'),
('one_current_version_per_client', 'ERROR',
 N'SELECT customer_id FROM intermediate.int_cm_client_history GROUP BY customer_id
   HAVING SUM(CASE WHEN is_current_version = 1 THEN 1 ELSE 0 END) <> 1'),
('one_primary_party_per_account', 'ERROR',
 N'SELECT account_key FROM mart.party_account GROUP BY account_key
   HAVING SUM(CASE WHEN is_primary_party = ''Y'' THEN 1 ELSE 0 END) <> 1');
GO

CREATE OR ALTER PROCEDURE etl.usp_run_tests
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @name varchar(200), @severity varchar(10), @test_sql nvarchar(max), @sql nvarchar(max), @n int;
    DECLARE @now datetime2(0) = SYSDATETIME();

    TRUNCATE TABLE etl.test_result;

    DECLARE tests CURSOR LOCAL FAST_FORWARD FOR SELECT test_name, severity, test_sql FROM etl.data_test ORDER BY test_name;
    OPEN tests;
    FETCH NEXT FROM tests INTO @name, @severity, @test_sql;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'SELECT @n = COUNT(*) FROM (' + @test_sql + N') failing_rows;';
        EXEC sp_executesql @sql, N'@n int OUTPUT', @n = @n OUTPUT;
        INSERT etl.test_result (test_name, severity, failures, status, tested_at)
        VALUES (@name, @severity, @n,
                CASE WHEN @n = 0 THEN 'PASS' WHEN @severity = 'WARN' THEN 'WARN' ELSE 'FAIL' END, @now);
        FETCH NEXT FROM tests INTO @name, @severity, @test_sql;
    END;
    CLOSE tests;
    DEALLOCATE tests;

    -- Summary like dbt's "PASS=38 WARN=2 ERROR=0"
    SELECT SUM(CASE WHEN status = 'PASS' THEN 1 ELSE 0 END) AS pass,
           SUM(CASE WHEN status = 'WARN' THEN 1 ELSE 0 END) AS warn,
           SUM(CASE WHEN status = 'FAIL' THEN 1 ELSE 0 END) AS fail,
           COUNT(*)                                         AS total
    FROM etl.test_result;

    IF EXISTS (SELECT 1 FROM etl.test_result WHERE status = 'FAIL')
    BEGIN
        DECLARE @msg nvarchar(2048);
        SELECT @msg = LEFT(N'Data tests failed, no feed written: '
                      + STRING_AGG(CAST(test_name + N' (' + CAST(failures AS nvarchar(10)) + N')' AS nvarchar(max)), N', '), 2048)
        FROM etl.test_result WHERE status = 'FAIL';
        THROW 50030, @msg, 1;
    END;
END;
GO
