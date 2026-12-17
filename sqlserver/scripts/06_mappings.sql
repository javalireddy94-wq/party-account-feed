/*
  06  Mappings for the product systems (config, not code)

  Every product system names things differently. Instead of writing new SQL for each one,
  a source is described with rows in three tables, and etl.usp_build_product_staging
  generates its staging view from them:

    etl.standard_column   the standard layout every source is mapped to (and how each column is cleaned)
    etl.mapping_source    one row per product system, with the approval flag
    etl.mapping_column    their header -> standard column (or a default value), plus the date style
    etl.mapping_value     code translations, for example Y -> ACTIVE

  A mapping with approved = 0 is never used. (dbt version: one YAML file per source in mappings/)
*/
USE PartyFeed;
GO

DROP TABLE IF EXISTS etl.mapping_value;
DROP TABLE IF EXISTS etl.mapping_column;
DROP TABLE IF EXISTS etl.mapping_source;
DROP TABLE IF EXISTS etl.standard_column;
GO

CREATE TABLE etl.standard_column (
    column_name    sysname       NOT NULL CONSTRAINT pk_standard_column PRIMARY KEY,
    sort_order     int           NOT NULL,
    kind           varchar(20)   NOT NULL CHECK (kind IN ('id', 'text', 'tax_id', 'zip', 'code', 'date', 'timestamp')),
    is_required    bit           NOT NULL,
    allowed_values nvarchar(400) NULL,      -- comma separated, for kind = code
    description    nvarchar(400) NOT NULL
);

-- kind tells the generator how to clean the column:
--   id, text   trim + upper           tax_id  digits only, padded to 9     zip  first 5 digits, padded
--   code       translated with etl.mapping_value (anything not mapped becomes NULL and is reported)
--   date       parsed with the mapping's date_style, kept as date
--   timestamp  parsed with the mapping's date_style, kept as datetime2
INSERT etl.standard_column (column_name, sort_order, kind, is_required, allowed_values, description) VALUES
('source_customer_id',      1,  'id',        1, NULL, N'The customer ID this source sends. Becomes the party key together with the source system name.'),
('legacy_customer_id',      2,  'id',        0, NULL, N'Customer ID in the legacy customer system, when the source still carries it. Cross-reference only.'),
('party_type',              3,  'code',      0, N'INDIVIDUAL,BUSINESS', N'Person or business.'),
('full_name',               4,  'text',      0, NULL, N'Whole name in one column. Built from first + last name when the source splits it.'),
('first_name',              5,  'text',      0, NULL, N'Given name.'),
('last_name',               6,  'text',      0, NULL, N'Family name.'),
('address_line_1',          7,  'text',      0, NULL, N'Street address.'),
('city',                    8,  'text',      0, NULL, N'City or town.'),
('state',                   9,  'text',      0, NULL, N'State code.'),
('postal_code',             10, 'zip',       0, NULL, N'ZIP or postal code.'),
('tax_id',                  11, 'tax_id',    0, NULL, N'SSN, ITIN or EIN.'),
('customer_status',         12, 'code',      0, N'ACTIVE,INACTIVE', N'Customer active or inactive in this source.'),
('account_number',          13, 'id',        1, NULL, N'Account, card, loan or portfolio number.'),
('account_source_system',   14, 'id',        0, NULL, N'System that holds the account, when it is not the system that sent the customer.'),
('product_id',              15, 'id',        0, NULL, N'Product code.'),
('sub_product_id',          16, 'id',        0, NULL, N'Sub product code.'),
('product_description',     17, 'text',      0, NULL, N'Product name.'),
('account_status',          18, 'code',      0, N'ACTIVE,INACTIVE', N'Account open/active or closed/inactive.'),
('relationship_role',       19, 'code',      0, N'PRIMARY,JOINT,TRUSTEE,GUARANTOR,POWER_OF_ATTORNEY,AUTHORIZED_USER,BENEFICIARY', N'How the customer relates to the account.'),
('open_date',               20, 'date',      0, NULL, N'Date the account was opened.'),
('relationship_start_date', 21, 'date',      0, NULL, N'Date this customer''s relationship to the account started.'),
('modified_date',           22, 'timestamp', 1, NULL, N'When the source last changed this record. Used to pick the newest version.');

CREATE TABLE etl.mapping_source (
    source_system  varchar(50)   NOT NULL CONSTRAINT pk_mapping_source PRIMARY KEY,  -- CARDS, LOANS ...
    source_key     varchar(50)   NOT NULL,                                            -- file prefix / raw table
    approved       bit           NOT NULL,
    approved_by    nvarchar(100) NULL,
    approved_at    datetime2(0)  NULL,
    notes          nvarchar(400) NULL
);

CREATE TABLE etl.mapping_column (
    source_system  varchar(50)   NOT NULL,
    column_name    sysname       NOT NULL,     -- standard column
    source_header  sysname       NULL,         -- header in their file
    default_value  nvarchar(100) NULL,         -- used when the source has no such column
    date_style     int           NULL,         -- CONVERT style: 120 = yyyy-mm-dd hh:mi:ss, 101 = mm/dd/yyyy, 112 = yyyymmdd
    CONSTRAINT pk_mapping_column PRIMARY KEY (source_system, column_name),
    CONSTRAINT fk_mapping_column_source FOREIGN KEY (source_system) REFERENCES etl.mapping_source (source_system),
    CONSTRAINT fk_mapping_column_standard FOREIGN KEY (column_name) REFERENCES etl.standard_column (column_name),
    CONSTRAINT ck_mapping_column_one CHECK (source_header IS NOT NULL OR default_value IS NOT NULL)
);

CREATE TABLE etl.mapping_value (
    source_system  varchar(50)   NOT NULL,
    column_name    sysname       NOT NULL,
    source_value   nvarchar(100) NOT NULL,     -- compared after trim + upper
    standard_value nvarchar(100) NOT NULL,
    CONSTRAINT pk_mapping_value PRIMARY KEY (source_system, column_name, source_value),
    CONSTRAINT fk_mapping_value_column FOREIGN KEY (source_system, column_name) REFERENCES etl.mapping_column (source_system, column_name)
);
GO

------------------------------------------------------------------------------------------------
-- CARDS: sends only its own Customer Number; no customer type column (every row is INDIVIDUAL);
-- the name is split into First Name / Last Name, so full_name is built from them.
------------------------------------------------------------------------------------------------
INSERT etl.mapping_source (source_system, source_key, approved, approved_by, approved_at)
VALUES ('CARDS', 'cards', 1, N'Data Governance (demo)', '2026-12-01');

INSERT etl.mapping_column (source_system, column_name, source_header, default_value, date_style) VALUES
('CARDS', 'source_customer_id',  'Customer Number',  NULL, NULL),
('CARDS', 'party_type',          NULL,               N'INDIVIDUAL', NULL),
('CARDS', 'first_name',          'First Name',       NULL, NULL),
('CARDS', 'last_name',           'Last Name',        NULL, NULL),
('CARDS', 'address_line_1',      'Street Address',   NULL, NULL),
('CARDS', 'city',                'City',             NULL, NULL),
('CARDS', 'state',               'State',            NULL, NULL),
('CARDS', 'postal_code',         'Postal Code',      NULL, NULL),
('CARDS', 'tax_id',              'Tax ID',           NULL, NULL),
('CARDS', 'customer_status',     'Active Flag',      NULL, NULL),
('CARDS', 'account_number',      'Card Account',     NULL, NULL),
('CARDS', 'product_id',          'Product Code',     NULL, NULL),
('CARDS', 'sub_product_id',      'Sub Product Code', NULL, NULL),
('CARDS', 'product_description', 'Product Name',     NULL, NULL),
('CARDS', 'account_status',      'Account Status',   NULL, NULL),
('CARDS', 'relationship_role',   'Role',             NULL, NULL),
('CARDS', 'modified_date',       'Last Updated',     NULL, 120);

INSERT etl.mapping_value (source_system, column_name, source_value, standard_value) VALUES
('CARDS', 'customer_status',   N'Y',               N'ACTIVE'),
('CARDS', 'customer_status',   N'N',               N'INACTIVE'),
('CARDS', 'account_status',    N'OPEN',            N'ACTIVE'),
('CARDS', 'account_status',    N'CLOSED',          N'INACTIVE'),
('CARDS', 'relationship_role', N'PRIMARY',         N'PRIMARY'),
('CARDS', 'relationship_role', N'AUTHORIZED USER', N'AUTHORIZED_USER');

------------------------------------------------------------------------------------------------
-- LOANS: mortgage, auto, HELOC, commercial real estate. Sends its own party_ref as the customer ID.
------------------------------------------------------------------------------------------------
INSERT etl.mapping_source (source_system, source_key, approved, approved_by, approved_at)
VALUES ('LOANS', 'loans', 1, N'Data Governance (demo)', '2026-12-01');

INSERT etl.mapping_column (source_system, column_name, source_header, default_value, date_style) VALUES
('LOANS', 'source_customer_id',  'party_ref',        NULL, NULL),
('LOANS', 'party_type',          'borrower_type',    NULL, NULL),
('LOANS', 'full_name',           'borrower_name',    NULL, NULL),
('LOANS', 'address_line_1',      'addr1',            NULL, NULL),
('LOANS', 'city',                'town',             NULL, NULL),
('LOANS', 'state',               'state_cd',         NULL, NULL),
('LOANS', 'postal_code',         'zip5',             NULL, NULL),
('LOANS', 'tax_id',              'tin',              NULL, NULL),
('LOANS', 'customer_status',     'is_active',        NULL, NULL),
('LOANS', 'account_number',      'loan_id',          NULL, NULL),
('LOANS', 'product_id',          'product',          NULL, NULL),
('LOANS', 'sub_product_id',      'subproduct',       NULL, NULL),
('LOANS', 'product_description', 'product_desc',     NULL, NULL),
('LOANS', 'account_status',      'loan_status',      NULL, NULL),
('LOANS', 'relationship_role',   'borrower_role',    NULL, NULL),
('LOANS', 'open_date',           'origination_date', NULL, 120),
('LOANS', 'modified_date',       'modified_ts',      NULL, 120);

INSERT etl.mapping_value (source_system, column_name, source_value, standard_value) VALUES
('LOANS', 'party_type',        N'INDIVIDUAL',  N'INDIVIDUAL'),
('LOANS', 'party_type',        N'BUSINESS',    N'BUSINESS'),
('LOANS', 'customer_status',   N'1',           N'ACTIVE'),
('LOANS', 'customer_status',   N'0',           N'INACTIVE'),
('LOANS', 'account_status',    N'CURRENT',     N'ACTIVE'),
('LOANS', 'account_status',    N'DELINQUENT',  N'ACTIVE'),
('LOANS', 'account_status',    N'PAID_OFF',    N'INACTIVE'),
-- CHARGED_OFF is deliberately not mapped yet: it shows up in dq.dq_exceptions as UNMAPPED_VALUE
('LOANS', 'relationship_role', N'BORROWER',    N'PRIMARY'),
('LOANS', 'relationship_role', N'CO-BORROWER', N'JOINT'),
('LOANS', 'relationship_role', N'GUARANTOR',   N'GUARANTOR');

-- WEALTH is loaded into raw.wealth but has no mapping yet, so it does not reach PARTY.
-- See onboarding/onboard_wealth.sql.
GO
