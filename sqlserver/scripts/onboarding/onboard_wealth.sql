/*
  Onboarding a new source: WEALTH

  WEALTH_20261215.txt is already loaded into raw.wealth every run, but it has no mapping, so
  it never reaches PARTY. Onboarding it takes no new SQL code, only mapping rows:

    1. look at the file:   SELECT TOP (5) * FROM raw.wealth;
                           SELECT DISTINCT [Client Status], [Portfolio Status], [Ownership Type] FROM raw.wealth;
    2. insert the mapping with approved = 0 (a draft: it is ignored by the pipeline)
    3. a reviewer checks it and sets approved = 1
    4. rerun the pipeline: stg.stg_wealth is generated and WEALTH parties show up in the feed

  This script does steps 2 and 3 in one go. Run it, then run the pipeline again:
    docker exec partyfeed-sql bash /work/run_sql.sh scripts/onboarding/onboard_wealth.sql
    docker exec partyfeed-sql bash /work/run_pipeline.sh
  To undo it, run scripts/06_mappings.sql again.
*/
USE PartyFeed;
GO

DELETE FROM etl.mapping_value  WHERE source_system = 'WEALTH';
DELETE FROM etl.mapping_column WHERE source_system = 'WEALTH';
DELETE FROM etl.mapping_source WHERE source_system = 'WEALTH';

-- Step 2: draft
INSERT etl.mapping_source (source_system, source_key, approved, notes)
VALUES ('WEALTH', 'wealth', 0, N'No customer type column; wealth clients here are people');

INSERT etl.mapping_column (source_system, column_name, source_header, default_value, date_style) VALUES
('WEALTH', 'source_customer_id',  'ClientID',            NULL, NULL),
('WEALTH', 'party_type',          NULL,                  N'INDIVIDUAL', NULL),
('WEALTH', 'full_name',           'Client Name',         NULL, NULL),
('WEALTH', 'address_line_1',      'Residential Address', NULL, NULL),
('WEALTH', 'city',                'City/Town',           NULL, NULL),
('WEALTH', 'state',               'State/Province',      NULL, NULL),
('WEALTH', 'postal_code',         'ZIP',                 NULL, NULL),
('WEALTH', 'tax_id',              'SSN/EIN',             NULL, NULL),
('WEALTH', 'customer_status',     'Client Status',       NULL, NULL),
('WEALTH', 'account_number',      'Portfolio No',        NULL, NULL),
('WEALTH', 'product_id',          'Prod Cd',             NULL, NULL),
('WEALTH', 'sub_product_id',      'Sub Prod Cd',         NULL, NULL),
('WEALTH', 'product_description', 'Product Desc',        NULL, NULL),
('WEALTH', 'account_status',      'Portfolio Status',    NULL, NULL),
('WEALTH', 'relationship_role',   'Ownership Type',      NULL, NULL),
('WEALTH', 'modified_date',       'Last Maint Date',     NULL, 120);

INSERT etl.mapping_value (source_system, column_name, source_value, standard_value) VALUES
('WEALTH', 'customer_status',   N'ACTIVE',      N'ACTIVE'),
('WEALTH', 'customer_status',   N'INACTIVE',    N'INACTIVE'),
('WEALTH', 'account_status',    N'OPEN',        N'ACTIVE'),
('WEALTH', 'account_status',    N'CLOSED',      N'INACTIVE'),
('WEALTH', 'relationship_role', N'OWNER',       N'PRIMARY'),
('WEALTH', 'relationship_role', N'JOINT OWNER', N'JOINT');

-- Step 3: approval, after review
UPDATE etl.mapping_source
SET approved = 1, approved_by = N'Data Governance (demo)', approved_at = SYSDATETIME()
WHERE source_system = 'WEALTH';
GO

SELECT * FROM etl.mapping_source;
GO
