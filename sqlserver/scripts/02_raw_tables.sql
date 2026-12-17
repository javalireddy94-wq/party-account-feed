/*
  02  Raw tables: one per source file layout

  Column names are exactly the headers the source sends (including spaces), and every column
  is nvarchar: nothing is converted on the way in, so the raw layer always shows exactly what
  a source sent. Four audit columns are added to every table:

    _source_file   the file the row came from
    _file_date     the date in the file name (YYYYMMDD)
    _row_num       the row number inside the file
    _loaded_at     when the load ran

  The column order must match the file. etl.usp_load_file compares the file's header line
  with these columns and stops if a source changed its layout without telling us.
*/
USE PartyFeed;
GO

DROP TABLE IF EXISTS raw.legacy_customer;
CREATE TABLE raw.legacy_customer (
    LGCY_ID nvarchar(400), CUST_NM nvarchar(400), CUST_TYP_CD nvarchar(400), ADDR_LN_1 nvarchar(400),
    CITY_NM nvarchar(400), ST_CD nvarchar(400), ZIP_CD nvarchar(400), TAX_ID_NBR nvarchar(400),
    CUST_STAT_CD nvarchar(400), LST_UPDT_DT nvarchar(400),
    _source_file nvarchar(260) NOT NULL, _file_date char(8) NOT NULL, _row_num int NOT NULL, _loaded_at datetime2(0) NOT NULL
);

DROP TABLE IF EXISTS raw.legacy_account_rel;
CREATE TABLE raw.legacy_account_rel (
    LGCY_ID nvarchar(400), ACCT_NBR nvarchar(400), PROD_CD nvarchar(400), SUB_PROD_CD nvarchar(400),
    PROD_DESC nvarchar(400), ACCT_STAT_CD nvarchar(400), REL_CD nvarchar(400), ACCT_OPEN_DT nvarchar(400),
    LST_UPDT_DT nvarchar(400),
    _source_file nvarchar(260) NOT NULL, _file_date char(8) NOT NULL, _row_num int NOT NULL, _loaded_at datetime2(0) NOT NULL
);

DROP TABLE IF EXISTS raw.cm_client;
CREATE TABLE raw.cm_client (
    CUSTOMER_ID nvarchar(400), PARTY_TYPE_CD nvarchar(400), FIRST_NM nvarchar(400), MIDDLE_NM nvarchar(400),
    LAST_NM nvarchar(400), ORG_NM nvarchar(400), TAX_ID nvarchar(400), TAX_ID_TYPE_CD nvarchar(400),
    CLIENT_STATUS_CD nvarchar(400), SRC_UPDT_TS nvarchar(400),
    _source_file nvarchar(260) NOT NULL, _file_date char(8) NOT NULL, _row_num int NOT NULL, _loaded_at datetime2(0) NOT NULL
);

-- Daily change files: same columns as the full load, plus the operation and the change time in front
DROP TABLE IF EXISTS raw.cm_client_cdc;
CREATE TABLE raw.cm_client_cdc (
    OP_CD nvarchar(400), CHANGE_TS nvarchar(400),
    CUSTOMER_ID nvarchar(400), PARTY_TYPE_CD nvarchar(400), FIRST_NM nvarchar(400), MIDDLE_NM nvarchar(400),
    LAST_NM nvarchar(400), ORG_NM nvarchar(400), TAX_ID nvarchar(400), TAX_ID_TYPE_CD nvarchar(400),
    CLIENT_STATUS_CD nvarchar(400), SRC_UPDT_TS nvarchar(400),
    _source_file nvarchar(260) NOT NULL, _file_date char(8) NOT NULL, _row_num int NOT NULL, _loaded_at datetime2(0) NOT NULL
);

DROP TABLE IF EXISTS raw.cm_address;
CREATE TABLE raw.cm_address (
    ADDRESS_ID nvarchar(400), CUSTOMER_ID nvarchar(400), ADDR_TYPE_CD nvarchar(400), ADDR_LINE_1 nvarchar(400),
    CITY nvarchar(400), STATE_CD nvarchar(400), POSTAL_CD nvarchar(400), EFF_FROM_DT nvarchar(400), EFF_TO_DT nvarchar(400),
    _source_file nvarchar(260) NOT NULL, _file_date char(8) NOT NULL, _row_num int NOT NULL, _loaded_at datetime2(0) NOT NULL
);

DROP TABLE IF EXISTS raw.cm_relationship;
CREATE TABLE raw.cm_relationship (
    REL_ID nvarchar(400), CUSTOMER_ID nvarchar(400), ACCOUNT_NO nvarchar(400), SRC_SYS_CD nvarchar(400),
    PRODUCT_CD nvarchar(400), SUB_PRODUCT_CD nvarchar(400), PRODUCT_DESC nvarchar(400), ACCOUNT_STATUS_CD nvarchar(400),
    ACCOUNT_OPEN_DT nvarchar(400), REL_ROLE_CD nvarchar(400), EFF_FROM_DT nvarchar(400), EFF_TO_DT nvarchar(400),
    SRC_UPDT_TS nvarchar(400),
    _source_file nvarchar(260) NOT NULL, _file_date char(8) NOT NULL, _row_num int NOT NULL, _loaded_at datetime2(0) NOT NULL
);

DROP TABLE IF EXISTS raw.cm_xref;
CREATE TABLE raw.cm_xref (
    LEGACY_ID nvarchar(400), CUSTOMER_ID nvarchar(400), LINK_TYPE_CD nvarchar(400), LINK_EFF_DT nvarchar(400),
    _source_file nvarchar(260) NOT NULL, _file_date char(8) NOT NULL, _row_num int NOT NULL, _loaded_at datetime2(0) NOT NULL
);

DROP TABLE IF EXISTS raw.cards;
CREATE TABLE raw.cards (
    [Customer Number] nvarchar(400), [First Name] nvarchar(400), [Last Name] nvarchar(400), [Street Address] nvarchar(400),
    [City] nvarchar(400), [State] nvarchar(400), [Postal Code] nvarchar(400), [Tax ID] nvarchar(400),
    [Active Flag] nvarchar(400), [Card Account] nvarchar(400), [Product Code] nvarchar(400), [Sub Product Code] nvarchar(400),
    [Product Name] nvarchar(400), [Account Status] nvarchar(400), [Role] nvarchar(400), [Last Updated] nvarchar(400),
    _source_file nvarchar(260) NOT NULL, _file_date char(8) NOT NULL, _row_num int NOT NULL, _loaded_at datetime2(0) NOT NULL
);

DROP TABLE IF EXISTS raw.loans;
CREATE TABLE raw.loans (
    loan_id nvarchar(400), party_ref nvarchar(400), borrower_name nvarchar(400), borrower_type nvarchar(400),
    addr1 nvarchar(400), town nvarchar(400), state_cd nvarchar(400), zip5 nvarchar(400), tin nvarchar(400),
    tin_type nvarchar(400), is_active nvarchar(400), product nvarchar(400), subproduct nvarchar(400),
    product_desc nvarchar(400), loan_status nvarchar(400), borrower_role nvarchar(400),
    origination_date nvarchar(400), modified_ts nvarchar(400),
    _source_file nvarchar(260) NOT NULL, _file_date char(8) NOT NULL, _row_num int NOT NULL, _loaded_at datetime2(0) NOT NULL
);

DROP TABLE IF EXISTS raw.wealth;
CREATE TABLE raw.wealth (
    [ClientID] nvarchar(400), [Client Name] nvarchar(400), [Residential Address] nvarchar(400), [City/Town] nvarchar(400),
    [State/Province] nvarchar(400), [ZIP] nvarchar(400), [SSN/EIN] nvarchar(400), [Client Status] nvarchar(400),
    [Portfolio No] nvarchar(400), [Prod Cd] nvarchar(400), [Sub Prod Cd] nvarchar(400), [Product Desc] nvarchar(400),
    [Portfolio Status] nvarchar(400), [Ownership Type] nvarchar(400), [Last Maint Date] nvarchar(400),
    _source_file nvarchar(260) NOT NULL, _file_date char(8) NOT NULL, _row_num int NOT NULL, _loaded_at datetime2(0) NOT NULL
);
GO
