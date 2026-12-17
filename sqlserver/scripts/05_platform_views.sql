/*
  05  Customer platform: legacy system and the new Customer Master

  stg views clean one raw table each (rename, trim, upper-case, parse dates, translate codes).
  intermediate views apply the business rules:

    int_cm_client_history        every version of every client (full load + daily changes), SCD type 2
    int_cm_client_current        current, not deleted clients
    int_cm_address_current       one address per client, picked with ROW_NUMBER()
    int_cm_relationship_current  relationships effective on the as-of date
    int_cm_records               Customer Master in the standard layout
    int_legacy_records           legacy system in the standard layout
    int_customer_platform        THE CUTOVER SWITCH: one of the two, from etl.run_config

  Date styles used with TRY_CONVERT:  120 = yyyy-mm-dd hh:mi:ss   101 = mm/dd/yyyy
  TRY_CONVERT returns NULL for a bad value instead of failing the whole load.
*/
USE PartyFeed;
GO

------------------------------------------------------------------------------------------------
-- Legacy customer system
------------------------------------------------------------------------------------------------
CREATE OR ALTER VIEW stg.stg_legacy_customer AS
SELECT
    _source_file, _file_date, _row_num, _loaded_at,
    etl.fn_clean_text(LGCY_ID)                                   AS legacy_id,
    etl.fn_clean_text(CUST_NM)                                   AS full_name,
    CASE UPPER(TRIM(CUST_TYP_CD)) WHEN N'I' THEN N'INDIVIDUAL' WHEN N'B' THEN N'BUSINESS' END AS party_type,
    etl.fn_clean_text(ADDR_LN_1)                                 AS address_line_1,
    etl.fn_clean_text(CITY_NM)                                   AS city,
    etl.fn_clean_text(ST_CD)                                     AS state,
    etl.fn_clean_zip(ZIP_CD)                                     AS postal_code,
    etl.fn_clean_tax_id(TAX_ID_NBR)                              AS tax_id,
    -- D (dormant) only exists in the legacy system; the new platform treats it as inactive
    CASE UPPER(TRIM(CUST_STAT_CD)) WHEN N'A' THEN N'ACTIVE' WHEN N'I' THEN N'INACTIVE' WHEN N'D' THEN N'INACTIVE' END AS customer_status,
    CUST_STAT_CD                                                 AS customer_status_raw,
    TRY_CONVERT(datetime2(0), TRIM(LST_UPDT_DT), 101)            AS modified_date
FROM raw.legacy_customer;
GO

CREATE OR ALTER VIEW stg.stg_legacy_account_rel AS
SELECT
    _source_file, _file_date, _row_num, _loaded_at,
    etl.fn_clean_text(LGCY_ID)                                   AS legacy_id,
    etl.fn_clean_text(ACCT_NBR)                                  AS account_number,
    etl.fn_clean_text(PROD_CD)                                   AS product_id,
    etl.fn_clean_text(SUB_PROD_CD)                               AS sub_product_id,
    etl.fn_clean_text(PROD_DESC)                                 AS product_description,
    CASE UPPER(TRIM(ACCT_STAT_CD)) WHEN N'A' THEN N'ACTIVE' WHEN N'C' THEN N'INACTIVE' END AS account_status,
    CASE UPPER(TRIM(REL_CD))
        WHEN N'O' THEN N'PRIMARY' WHEN N'J' THEN N'JOINT' WHEN N'P' THEN N'POWER_OF_ATTORNEY'
        WHEN N'T' THEN N'TRUSTEE' WHEN N'B' THEN N'BENEFICIARY' END AS relationship_role,
    TRY_CONVERT(date, TRIM(ACCT_OPEN_DT), 101)                   AS open_date,
    TRY_CONVERT(datetime2(0), TRIM(LST_UPDT_DT), 101)            AS modified_date
FROM raw.legacy_account_rel;
GO

------------------------------------------------------------------------------------------------
-- Customer Master
------------------------------------------------------------------------------------------------
-- The full load and every daily change, in one list of record versions.
-- The full load counts as an insert (I) at the time the record was last updated at the source.
CREATE OR ALTER VIEW stg.stg_cm_client AS
WITH all_versions AS (
    SELECT 'FULL' AS record_origin, N'I' AS op_cd, SRC_UPDT_TS AS change_ts_raw,
           _source_file, _file_date, _row_num, _loaded_at,
           CUSTOMER_ID, PARTY_TYPE_CD, FIRST_NM, MIDDLE_NM, LAST_NM, ORG_NM, TAX_ID, TAX_ID_TYPE_CD, CLIENT_STATUS_CD
    FROM raw.cm_client
    UNION ALL
    SELECT 'CDC', OP_CD, CHANGE_TS,
           _source_file, _file_date, _row_num, _loaded_at,
           CUSTOMER_ID, PARTY_TYPE_CD, FIRST_NM, MIDDLE_NM, LAST_NM, ORG_NM, TAX_ID, TAX_ID_TYPE_CD, CLIENT_STATUS_CD
    FROM raw.cm_client_cdc
)
SELECT
    _source_file, _file_date, _row_num, _loaded_at,
    record_origin,
    UPPER(op_cd)                                                 AS op_cd,
    TRY_CONVERT(datetime2(0), TRIM(change_ts_raw), 120)          AS change_ts,
    etl.fn_clean_text(CUSTOMER_ID)                               AS customer_id,
    CASE UPPER(TRIM(PARTY_TYPE_CD)) WHEN N'P' THEN N'INDIVIDUAL' WHEN N'O' THEN N'BUSINESS' END AS party_type,
    etl.fn_clean_text(FIRST_NM)                                  AS first_name,
    etl.fn_clean_text(MIDDLE_NM)                                 AS middle_name,
    etl.fn_clean_text(LAST_NM)                                   AS last_name,
    COALESCE(etl.fn_clean_text(ORG_NM),
             NULLIF(CONCAT_WS(N' ', etl.fn_clean_text(FIRST_NM), etl.fn_clean_text(MIDDLE_NM), etl.fn_clean_text(LAST_NM)), N'')
    )                                                            AS full_name,
    etl.fn_clean_tax_id(TAX_ID)                                  AS tax_id,
    etl.fn_clean_text(TAX_ID_TYPE_CD)                            AS tax_id_type,
    CASE UPPER(TRIM(CLIENT_STATUS_CD)) WHEN N'ACTIVE' THEN N'ACTIVE' WHEN N'INACTIVE' THEN N'INACTIVE' END AS customer_status
FROM all_versions;
GO

CREATE OR ALTER VIEW stg.stg_cm_address AS
SELECT
    _source_file, _file_date, _row_num, _loaded_at,
    etl.fn_clean_text(ADDRESS_ID)                                AS address_id,
    etl.fn_clean_text(CUSTOMER_ID)                               AS customer_id,
    etl.fn_clean_text(ADDR_TYPE_CD)                              AS address_type,
    etl.fn_clean_text(ADDR_LINE_1)                               AS address_line_1,
    etl.fn_clean_text(CITY)                                      AS city,
    etl.fn_clean_text(STATE_CD)                                  AS state,
    etl.fn_clean_zip(POSTAL_CD)                                  AS postal_code,
    TRY_CONVERT(date, TRY_CONVERT(datetime2(0), TRIM(EFF_FROM_DT), 120)) AS effective_from,
    TRY_CONVERT(date, TRY_CONVERT(datetime2(0), TRIM(EFF_TO_DT), 120))   AS effective_to
FROM raw.cm_address;
GO

CREATE OR ALTER VIEW stg.stg_cm_relationship AS
SELECT
    _source_file, _file_date, _row_num, _loaded_at,
    etl.fn_clean_text(REL_ID)                                    AS relationship_id,
    etl.fn_clean_text(CUSTOMER_ID)                               AS customer_id,
    etl.fn_clean_text(ACCOUNT_NO)                                AS account_number,
    etl.fn_clean_text(SRC_SYS_CD)                                AS account_source_system,
    etl.fn_clean_text(PRODUCT_CD)                                AS product_id,
    etl.fn_clean_text(SUB_PRODUCT_CD)                            AS sub_product_id,
    etl.fn_clean_text(PRODUCT_DESC)                              AS product_description,
    CASE UPPER(TRIM(ACCOUNT_STATUS_CD)) WHEN N'OPEN' THEN N'ACTIVE' WHEN N'CLOSED' THEN N'INACTIVE' END AS account_status,
    TRY_CONVERT(date, TRY_CONVERT(datetime2(0), TRIM(ACCOUNT_OPEN_DT), 120)) AS open_date,
    CASE UPPER(TRIM(REL_ROLE_CD))
        WHEN N'OWNER' THEN N'PRIMARY' WHEN N'JOINT_OWNER' THEN N'JOINT' WHEN N'POA' THEN N'POWER_OF_ATTORNEY'
        WHEN N'TRUSTEE' THEN N'TRUSTEE' WHEN N'BENEFICIARY' THEN N'BENEFICIARY' END AS relationship_role,
    TRY_CONVERT(date, TRY_CONVERT(datetime2(0), TRIM(EFF_FROM_DT), 120)) AS effective_from,
    TRY_CONVERT(date, TRY_CONVERT(datetime2(0), TRIM(EFF_TO_DT), 120))   AS effective_to,
    TRY_CONVERT(datetime2(0), TRIM(SRC_UPDT_TS), 120)            AS modified_date
FROM raw.cm_relationship;
GO

-- Crosswalk from the legacy customer ID to the new Customer ID.
--   EXISTING  one legacy ID -> one Customer ID
--   MERGED    several legacy IDs (duplicates of one person) -> one Customer ID
--   SPLIT     one legacy ID (that covered several people) -> several Customer IDs
--   NEW       no legacy ID: the customer was created in the Customer Master
CREATE OR ALTER VIEW stg.stg_cm_xref AS
SELECT
    _source_file, _file_date, _row_num, _loaded_at,
    etl.fn_clean_text(LEGACY_ID)                                 AS legacy_id,
    etl.fn_clean_text(CUSTOMER_ID)                               AS customer_id,
    etl.fn_clean_text(LINK_TYPE_CD)                              AS link_type,
    TRY_CONVERT(date, TRY_CONVERT(datetime2(0), TRIM(LINK_EFF_DT), 120)) AS link_effective_date
FROM raw.cm_xref;
GO

------------------------------------------------------------------------------------------------
-- Intermediate: business rules
------------------------------------------------------------------------------------------------

-- Every version of every client, with effective dating (SCD type 2).
-- Versions are ordered by change time; valid_to is the start of the next version.
-- The current version is the last one; if its operation is D the client was deleted.
CREATE OR ALTER VIEW intermediate.int_cm_client_history AS
WITH ordered AS (
    SELECT *,
           ROW_NUMBER() OVER (
               PARTITION BY customer_id
               ORDER BY CASE WHEN change_ts IS NULL THEN 1 ELSE 0 END, change_ts,
                        CASE op_cd WHEN N'I' THEN 1 WHEN N'U' THEN 2 ELSE 3 END,
                        _file_date
           ) AS version_no
    FROM stg.stg_cm_client
)
SELECT *,
       change_ts                                                              AS valid_from,
       LEAD(change_ts) OVER (PARTITION BY customer_id ORDER BY version_no)    AS valid_to,
       CASE WHEN version_no = MAX(version_no) OVER (PARTITION BY customer_id) THEN 1 ELSE 0 END AS is_current_version,
       CASE WHEN op_cd = N'D' THEN 1 ELSE 0 END                               AS is_deleted
FROM ordered;
GO

-- Current, not deleted clients.
CREATE OR ALTER VIEW intermediate.int_cm_client_current AS
SELECT _source_file, _file_date, _row_num, _loaded_at, record_origin, op_cd, change_ts, customer_id, party_type,
       first_name, middle_name, last_name, full_name, tax_id, tax_id_type, customer_status, version_no, valid_from, valid_to
FROM intermediate.int_cm_client_history
WHERE is_current_version = 1 AND is_deleted = 0;
GO

-- One address per client, picked with ROW_NUMBER():
--   1. only addresses effective on the as-of date
--   2. residential before mailing before anything else
--   3. the most recent effective_from
--   4. address_id as the final tie-breaker, so the result never changes between runs
CREATE OR ALTER VIEW intermediate.int_cm_address_current AS
WITH effective AS (
    SELECT a.*
    FROM stg.stg_cm_address a
    CROSS JOIN etl.run_config cfg
    WHERE a.effective_from <= cfg.as_of_date
      AND (a.effective_to IS NULL OR a.effective_to >= cfg.as_of_date)
),
ranked AS (
    SELECT *,
           ROW_NUMBER() OVER (
               PARTITION BY customer_id
               ORDER BY CASE address_type WHEN N'RES' THEN 1 WHEN N'MAIL' THEN 2 ELSE 3 END,
                        effective_from DESC,
                        address_id DESC
           ) AS address_rank
    FROM effective
)
SELECT _source_file, _file_date, _row_num, _loaded_at, address_id, customer_id, address_type,
       address_line_1, city, state, postal_code, effective_from, effective_to
FROM ranked
WHERE address_rank = 1;
GO

-- Customer-to-account relationships that are effective on the as-of date.
CREATE OR ALTER VIEW intermediate.int_cm_relationship_current AS
SELECT r.*
FROM stg.stg_cm_relationship r
CROSS JOIN etl.run_config cfg
WHERE (r.effective_from IS NULL OR r.effective_from <= cfg.as_of_date)
  AND (r.effective_to   IS NULL OR r.effective_to   >= cfg.as_of_date);
GO

-- Customer Master in the standard layout: one row per client per current account relationship
-- (clients with no account still get one row, with no account).
CREATE OR ALTER VIEW intermediate.int_cm_records AS
WITH xref AS (
    SELECT customer_id, STRING_AGG(legacy_id, N',') WITHIN GROUP (ORDER BY legacy_id) AS legacy_ids
    FROM stg.stg_cm_xref
    WHERE legacy_id IS NOT NULL
    GROUP BY customer_id
)
SELECT
    CAST(N'CUSTOMER_MASTER' AS nvarchar(50))           AS source_system,
    c._source_file, c._file_date, c._row_num, c._loaded_at,
    c.customer_id                                      AS source_customer_id,
    CAST(x.legacy_ids AS nvarchar(400))                AS legacy_customer_id,
    c.party_type,
    c.full_name,
    c.first_name,
    c.last_name,
    a.address_line_1,
    a.city,
    a.state,
    a.postal_code,
    c.tax_id,
    c.customer_status,
    r.account_number,
    r.account_source_system,
    r.product_id,
    r.sub_product_id,
    r.product_description,
    r.account_status,
    r.relationship_role,
    r.open_date,
    r.effective_from                                   AS relationship_start_date,
    GREATEST(c.change_ts, COALESCE(r.modified_date, c.change_ts)) AS modified_date
FROM intermediate.int_cm_client_current c
LEFT JOIN intermediate.int_cm_address_current a      ON a.customer_id = c.customer_id
LEFT JOIN intermediate.int_cm_relationship_current r ON r.customer_id = c.customer_id
LEFT JOIN xref x                                     ON x.customer_id = c.customer_id;
GO

-- Legacy customer system in the standard layout: one row per legacy customer per account.
CREATE OR ALTER VIEW intermediate.int_legacy_records AS
SELECT
    CAST(N'LEGACY_CUSTOMER' AS nvarchar(50))           AS source_system,
    c._source_file, c._file_date, c._row_num, c._loaded_at,
    c.legacy_id                                        AS source_customer_id,
    c.legacy_id                                        AS legacy_customer_id,
    c.party_type,
    c.full_name,
    CAST(NULL AS nvarchar(400))                        AS first_name,
    CAST(NULL AS nvarchar(400))                        AS last_name,
    c.address_line_1,
    c.city,
    c.state,
    c.postal_code,
    c.tax_id,
    c.customer_status,
    r.account_number,
    CAST(N'DEPOSITS' AS nvarchar(400))                 AS account_source_system,
    r.product_id,
    r.sub_product_id,
    r.product_description,
    r.account_status,
    r.relationship_role,
    r.open_date,
    r.open_date                                        AS relationship_start_date,
    GREATEST(c.modified_date, COALESCE(r.modified_date, c.modified_date)) AS modified_date
FROM stg.stg_legacy_customer c
LEFT JOIN stg.stg_legacy_account_rel r ON r.legacy_id = c.legacy_id;
GO

-- CUTOVER SWITCH. PARTY, ACCOUNT and PARTY_ACCOUNT are built from whichever customer system
-- etl.run_config points to; their structure does not change.
--   UPDATE etl.run_config SET customer_source = 'legacy'            before cutover
--   UPDATE etl.run_config SET customer_source = 'customer_master'   after cutover
-- (etl.usp_run_pipeline sets it for you.)
CREATE OR ALTER VIEW intermediate.int_customer_platform AS
SELECT r.*
FROM intermediate.int_legacy_records r
WHERE (SELECT customer_source FROM etl.run_config) = 'legacy'
UNION ALL
SELECT r.*
FROM intermediate.int_cm_records r
WHERE (SELECT customer_source FROM etl.run_config) = 'customer_master';
GO
