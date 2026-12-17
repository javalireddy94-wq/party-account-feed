/*
  01  Control tables

  run_config            the cutover switch and the business date (one row)
  source_file_registry  which file prefixes we accept and which raw table each one loads into
                        (in a bank: the interface agreement with each source team)
  load_audit            one row per file per run: row counts, status
  run_log               one row per pipeline step
  test_result           result of every data test in the last run
  feed_file_control     one row per outbound file: name and row count (the manifest)
  file_line             the outbound files, line by line, ready for bcp to write out
*/
USE PartyFeed;
GO

DROP TABLE IF EXISTS etl.run_config;
CREATE TABLE etl.run_config (
    config_id        tinyint       NOT NULL CONSTRAINT pk_run_config PRIMARY KEY CONSTRAINT ck_run_config_one_row CHECK (config_id = 1),
    customer_source  varchar(20)   NOT NULL CONSTRAINT ck_run_config_source CHECK (customer_source IN ('customer_master', 'legacy')),
    as_of_date       date          NOT NULL,
    landing_folder   nvarchar(260) NOT NULL,
    updated_at       datetime2(0)  NOT NULL CONSTRAINT df_run_config_updated DEFAULT SYSDATETIME()
);
INSERT etl.run_config (config_id, customer_source, as_of_date, landing_folder)
VALUES (1, 'customer_master', '2026-12-16', N'/landing/');
GO

DROP TABLE IF EXISTS etl.source_file_registry;
CREATE TABLE etl.source_file_registry (
    source_key   varchar(50)   NOT NULL CONSTRAINT pk_source_file_registry PRIMARY KEY,  -- file name prefix, lower case
    raw_table    sysname       NOT NULL,                                                  -- table in schema raw
    source_type  varchar(20)   NOT NULL CHECK (source_type IN ('PLATFORM', 'PRODUCT')),
    description  nvarchar(200) NULL
);
INSERT etl.source_file_registry (source_key, raw_table, source_type, description) VALUES
('legacy_customer',    'legacy_customer',    'PLATFORM', N'Legacy customer system: final full extract, one row per legacy customer'),
('legacy_account_rel', 'legacy_account_rel', 'PLATFORM', N'Legacy customer system: customer-to-account relationships'),
('cm_client',          'cm_client',          'PLATFORM', N'Customer Master: full load of clients'),
('cm_client_cdc',      'cm_client_cdc',      'PLATFORM', N'Customer Master: daily change files (OP_CD I/U/D, after-images)'),
('cm_address',         'cm_address',         'PLATFORM', N'Customer Master: addresses by type with effective dates'),
('cm_relationship',    'cm_relationship',    'PLATFORM', N'Customer Master: customer-to-account roles with effective dates'),
('cm_xref',            'cm_xref',            'PLATFORM', N'Customer Master: crosswalk legacy ID -> Customer ID'),
('cards',              'cards',              'PRODUCT',  N'Cards system'),
('loans',              'loans',              'PRODUCT',  N'Loans system'),
('wealth',             'wealth',             'PRODUCT',  N'Wealth system (new source, being onboarded)');
GO

DROP TABLE IF EXISTS etl.load_audit;
CREATE TABLE etl.load_audit (
    load_id         int IDENTITY(1,1) NOT NULL CONSTRAINT pk_load_audit PRIMARY KEY,
    loaded_at       datetime2(0)  NOT NULL,
    file_name       nvarchar(260) NOT NULL,
    source_key      varchar(50)   NULL,
    file_date       char(8)       NULL,
    raw_table       sysname       NULL,
    row_count       int           NULL,
    column_count    int           NULL,
    mapping_status  varchar(40)   NULL,
    load_status     varchar(20)   NOT NULL,   -- LOADED, SKIPPED, FAILED
    message         nvarchar(1000) NULL
);
GO

DROP TABLE IF EXISTS etl.run_log;
CREATE TABLE etl.run_log (
    log_id        int IDENTITY(1,1) NOT NULL CONSTRAINT pk_run_log PRIMARY KEY,
    run_id        uniqueidentifier NOT NULL,
    step_name     varchar(100)  NOT NULL,
    status        varchar(20)   NOT NULL,   -- STARTED, OK, FAILED
    rows_affected int           NULL,
    message       nvarchar(2000) NULL,
    logged_at     datetime2(3)  NOT NULL CONSTRAINT df_run_log_at DEFAULT SYSDATETIME()
);
GO

DROP TABLE IF EXISTS etl.test_result;
CREATE TABLE etl.test_result (
    test_name   varchar(200) NOT NULL CONSTRAINT pk_test_result PRIMARY KEY,
    severity    varchar(10)  NOT NULL,
    failures    int          NOT NULL,
    status      varchar(10)  NOT NULL,   -- PASS, WARN, FAIL
    tested_at   datetime2(0) NOT NULL
);
GO

DROP TABLE IF EXISTS etl.feed_file_control;
CREATE TABLE etl.feed_file_control (
    file_name    nvarchar(260) NOT NULL CONSTRAINT pk_feed_file_control PRIMARY KEY,
    source_view  sysname       NOT NULL,
    row_count    int           NOT NULL,   -- data rows, not counting header and trailer
    created_at   datetime2(0)  NOT NULL
);

DROP TABLE IF EXISTS etl.file_line;
CREATE TABLE etl.file_line (
    file_name  nvarchar(260) NOT NULL,
    line_no    int           NOT NULL,
    line_text  nvarchar(max) NOT NULL,
    CONSTRAINT pk_file_line PRIMARY KEY (file_name, line_no)
);
GO
