/*
  13  The whole pipeline in one call

    EXEC etl.usp_run_pipeline;                                   -- after cutover (Customer Master)
    EXEC etl.usp_run_pipeline @customer_source = 'legacy';       -- before cutover (legacy system)

  Steps (each one logged in etl.run_log):
    1. set the cutover switch and business date in etl.run_config
    2. load every file in the landing folder into raw.*, as-is
    3. generate the product-system staging views from the approved mappings
    4. build PARTY, ACCOUNT, PARTY_ACCOUNT, PARTY_XREF
    5. build the DQ exceptions and the migration reconciliation
    6. run the data tests (an ERROR stops here, before any feed is written)
    7. render the feed files and reports into etl.file_line (run_pipeline.sh writes them out with bcp)

  In a bank this is what a SQL Agent job (or an SSIS package called by one, or a Control-M /
  Autosys job) runs every morning once the source files have arrived.
*/
USE PartyFeed;
GO

CREATE OR ALTER PROCEDURE etl.usp_run_pipeline
    @customer_source varchar(20) = 'customer_master',
    @as_of_date      date        = '2026-12-16',
    @landing_folder  nvarchar(260) = N'/landing/'
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @run_id uniqueidentifier = NEWID(), @step varchar(100), @rows int;

    IF @customer_source NOT IN ('customer_master', 'legacy')
        THROW 50040, N'@customer_source must be ''customer_master'' or ''legacy''', 1;

    BEGIN TRY
        SET @step = '1. Set cutover switch';
        INSERT etl.run_log (run_id, step_name, status, message)
        VALUES (@run_id, @step, 'OK', CONCAT(N'customer_source=', @customer_source, N', as_of_date=', @as_of_date));
        UPDATE etl.run_config
        SET customer_source = @customer_source, as_of_date = @as_of_date, landing_folder = @landing_folder, updated_at = SYSDATETIME();

        SET @step = '2. Load landing folder as-is';
        EXEC etl.usp_load_landing_folder @folder = @landing_folder;
        SELECT @rows = SUM(row_count) FROM etl.load_audit
        WHERE loaded_at = (SELECT MAX(loaded_at) FROM etl.load_audit) AND load_status = 'LOADED';
        INSERT etl.run_log (run_id, step_name, status, rows_affected) VALUES (@run_id, @step, 'OK', @rows);

        SET @step = '3. Build staging views from mappings';
        EXEC etl.usp_build_product_staging;
        INSERT etl.run_log (run_id, step_name, status) VALUES (@run_id, @step, 'OK');

        SET @step = '4. Build DataMart';
        EXEC etl.usp_build_marts;
        INSERT etl.run_log (run_id, step_name, status, rows_affected)
        VALUES (@run_id, @step, 'OK', (SELECT COUNT(*) FROM mart.party));

        SET @step = '5. Build DQ and reconciliation';
        EXEC etl.usp_build_controls;
        INSERT etl.run_log (run_id, step_name, status, rows_affected)
        VALUES (@run_id, @step, 'OK', (SELECT COUNT(*) FROM recon.recon_exceptions));

        SET @step = '6. Data tests';
        EXEC etl.usp_run_tests;
        INSERT etl.run_log (run_id, step_name, status, message)
        VALUES (@run_id, @step, 'OK', (SELECT CONCAT(N'WARN=', COUNT(*)) FROM etl.test_result WHERE status = 'WARN'));

        SET @step = '7. Render feed files';
        EXEC etl.usp_build_feed_files;
        INSERT etl.run_log (run_id, step_name, status, rows_affected)
        VALUES (@run_id, @step, 'OK', (SELECT COUNT(*) FROM etl.feed_file_control));
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        INSERT etl.run_log (run_id, step_name, status, message) VALUES (@run_id, @step, 'FAILED', ERROR_MESSAGE());
        THROW;
    END CATCH;

    ------------------------------------------------------------------------------------------
    -- Run summary (what run_pipeline.sh prints)
    ------------------------------------------------------------------------------------------
    PRINT N'Customer platform: ' + @customer_source + N'   as-of date: ' + CONVERT(nvarchar(10), @as_of_date, 23);

    SELECT file_name, raw_table, row_count AS rows, column_count AS cols, mapping_status, load_status
    FROM etl.load_audit WHERE loaded_at = (SELECT MAX(loaded_at) FROM etl.load_audit)
    ORDER BY file_name;

    SELECT file_name, row_count AS rows FROM etl.feed_file_control WHERE file_name LIKE N'actimize/%' ORDER BY file_name;

    SELECT severity, check_name, COUNT(*) AS found FROM dq.dq_exceptions
    GROUP BY severity, check_name
    ORDER BY CASE severity WHEN 'HIGH' THEN 1 WHEN 'MEDIUM' THEN 2 ELSE 3 END, check_name;

    SELECT metric, legacy_value AS legacy, new_value AS customer_master, difference FROM recon.recon_control_totals ORDER BY sort_order;

    SELECT severity, COUNT(*) AS found FROM recon.recon_exceptions
    GROUP BY severity ORDER BY CASE severity WHEN 'HIGH' THEN 1 WHEN 'MEDIUM' THEN 2 ELSE 3 END;

    SELECT test_name, severity, failures FROM etl.test_result WHERE status <> 'PASS' ORDER BY test_name;
END;
GO
