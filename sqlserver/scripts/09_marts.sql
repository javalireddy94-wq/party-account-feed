/*
  09  DataMart: PARTY, ACCOUNT, PARTY_ACCOUNT, PARTY_XREF

  Real tables with primary and foreign keys, rebuilt by etl.usp_build_marts on every run.
  The structure is the same whichever customer system the cutover switch points to.

  Survivorship rule: a customer usually arrives on several rows (one per account, one per daily
  file). For each attribute, the most recently modified record that has a value wins.
  In T-SQL that is FIRST_VALUE(x) IGNORE NULLS OVER (... ORDER BY modified_date DESC)
  (IGNORE NULLS is new in SQL Server 2022).
*/
USE PartyFeed;
GO

DROP TABLE IF EXISTS mart.party_xref;
DROP TABLE IF EXISTS mart.party_account;
DROP TABLE IF EXISTS mart.account;
DROP TABLE IF EXISTS mart.party;
GO

CREATE TABLE mart.party (
    party_id            nvarchar(200) NOT NULL CONSTRAINT pk_party PRIMARY KEY,
    source_system       nvarchar(50)  NOT NULL,
    source_customer_id  nvarchar(400) NOT NULL,
    legacy_customer_id  nvarchar(400) NULL,
    party_type          nvarchar(400) NULL,
    party_name          nvarchar(400) NULL,
    first_name          nvarchar(400) NULL,
    last_name           nvarchar(400) NULL,
    tax_id              nvarchar(400) NULL,
    address_line_1      nvarchar(400) NULL,
    city                nvarchar(400) NULL,
    state               nvarchar(400) NULL,
    postal_code         nvarchar(400) NULL,
    customer_status     nvarchar(400) NULL,
    party_status        varchar(10)   NOT NULL,
    account_count       int           NOT NULL,
    last_modified_at    datetime2(0)  NULL
);

CREATE TABLE mart.account (
    account_key          nvarchar(200) NOT NULL CONSTRAINT pk_account PRIMARY KEY,
    source_system        nvarchar(400) NOT NULL,
    account_number       nvarchar(400) NOT NULL,
    product_id           nvarchar(400) NULL,
    sub_product_id       nvarchar(400) NULL,
    product_description  nvarchar(400) NULL,
    account_status       nvarchar(400) NULL,
    open_date            date          NULL,
    owner_count          int           NOT NULL,
    last_modified_at     datetime2(0)  NULL
);

CREATE TABLE mart.party_account (
    party_account_key        nvarchar(450) NOT NULL CONSTRAINT pk_party_account PRIMARY KEY,
    party_id                 nvarchar(200) NOT NULL CONSTRAINT fk_party_account_party REFERENCES mart.party (party_id),
    account_key              nvarchar(200) NOT NULL CONSTRAINT fk_party_account_account REFERENCES mart.account (account_key),
    relationship_role        nvarchar(400) NULL,
    relationship_start_date  date          NULL,
    is_primary_party         char(1)       NOT NULL,
    source_system            nvarchar(50)  NOT NULL,
    last_modified_at         datetime2(0)  NULL
);

CREATE TABLE mart.party_xref (
    shared_tax_id_group         varchar(20)   NOT NULL,
    tax_id_masked               nvarchar(20)  NOT NULL,
    party_id                    nvarchar(200) NOT NULL CONSTRAINT pk_party_xref PRIMARY KEY
                                              CONSTRAINT fk_party_xref_party REFERENCES mart.party (party_id),
    source_system               nvarchar(50)  NOT NULL,
    source_customer_id          nvarchar(400) NOT NULL,
    legacy_customer_id          nvarchar(400) NULL,
    party_name                  nvarchar(400) NULL,
    parties_with_tax_id         int           NOT NULL,
    source_systems_with_tax_id  int           NOT NULL,
    review_hint                 varchar(30)   NOT NULL
);
GO

CREATE OR ALTER PROCEDURE etl.usp_build_marts
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- Work from a snapshot of the resolved records (the view chain is evaluated once)
    DROP TABLE IF EXISTS #recs;
    SELECT * INTO #recs
    FROM intermediate.int_records_resolved
    WHERE party_id IS NOT NULL;

    BEGIN TRANSACTION;

    DELETE FROM mart.party_xref;
    DELETE FROM mart.party_account;
    DELETE FROM mart.account;
    DELETE FROM mart.party;

    --------------------------------------------------------------------------------------------
    -- ACCOUNT: one row per account, newest product and status values.
    -- Only accounts with at least one resolved owner; the rest are in dq.dq_exceptions.
    --------------------------------------------------------------------------------------------
    WITH survivors AS (
        SELECT DISTINCT
            account_key,
            FIRST_VALUE(product_id)          IGNORE NULLS OVER w AS product_id,
            FIRST_VALUE(sub_product_id)      IGNORE NULLS OVER w AS sub_product_id,
            FIRST_VALUE(product_description) IGNORE NULLS OVER w AS product_description,
            FIRST_VALUE(account_status)      IGNORE NULLS OVER w AS account_status
        FROM #recs
        WHERE account_key IS NOT NULL
        WINDOW w AS (PARTITION BY account_key
                     ORDER BY modified_date DESC, _file_date DESC, _row_num DESC, party_id
                     ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING)
    ),
    totals AS (
        SELECT account_key,
               MAX(COALESCE(account_source_system, source_system)) AS source_system,
               MAX(account_number)                                 AS account_number,
               MIN(open_date)                                      AS open_date,
               COUNT(DISTINCT party_id)                            AS owner_count,
               MAX(modified_date)                                  AS last_modified_at
        FROM #recs
        WHERE account_key IS NOT NULL
        GROUP BY account_key
    )
    INSERT mart.account (account_key, source_system, account_number, product_id, sub_product_id,
                         product_description, account_status, open_date, owner_count, last_modified_at)
    SELECT t.account_key, t.source_system, t.account_number, s.product_id, s.sub_product_id,
           s.product_description, s.account_status, t.open_date, t.owner_count, t.last_modified_at
    FROM totals t
    JOIN survivors s ON s.account_key = t.account_key;

    --------------------------------------------------------------------------------------------
    -- PARTY: one row per customer per source system.
    -- party_status is ACTIVE when the party has at least one active account.
    --------------------------------------------------------------------------------------------
    WITH survivors AS (
        SELECT DISTINCT
            party_id,
            FIRST_VALUE(legacy_customer_id) IGNORE NULLS OVER w AS legacy_customer_id,
            FIRST_VALUE(party_type)         IGNORE NULLS OVER w AS party_type,
            FIRST_VALUE(full_name)          IGNORE NULLS OVER w AS party_name,
            FIRST_VALUE(first_name)         IGNORE NULLS OVER w AS first_name,
            FIRST_VALUE(last_name)          IGNORE NULLS OVER w AS last_name,
            FIRST_VALUE(tax_id)             IGNORE NULLS OVER w AS tax_id,
            FIRST_VALUE(address_line_1)     IGNORE NULLS OVER w AS address_line_1,
            FIRST_VALUE(city)               IGNORE NULLS OVER w AS city,
            FIRST_VALUE(state)              IGNORE NULLS OVER w AS state,
            FIRST_VALUE(postal_code)        IGNORE NULLS OVER w AS postal_code,
            FIRST_VALUE(customer_status)    IGNORE NULLS OVER w AS customer_status
        FROM #recs
        WINDOW w AS (PARTITION BY party_id
                     ORDER BY modified_date DESC, _file_date DESC, _row_num DESC, account_key
                     ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING)
    ),
    totals AS (
        SELECT r.party_id,
               MAX(r.source_system)                                            AS source_system,
               MAX(r.source_customer_id)                                       AS source_customer_id,
               CASE WHEN MAX(CASE WHEN a.account_status = N'ACTIVE' THEN 1 ELSE 0 END) = 1
                    THEN 'ACTIVE' ELSE 'INACTIVE' END                          AS party_status,
               COUNT(DISTINCT r.account_key)                                   AS account_count,
               MAX(r.modified_date)                                            AS last_modified_at
        FROM #recs r
        LEFT JOIN mart.account a ON a.account_key = r.account_key
        GROUP BY r.party_id
    )
    INSERT mart.party (party_id, source_system, source_customer_id, legacy_customer_id, party_type, party_name,
                       first_name, last_name, tax_id, address_line_1, city, state, postal_code, customer_status,
                       party_status, account_count, last_modified_at)
    SELECT t.party_id, t.source_system, t.source_customer_id, s.legacy_customer_id, s.party_type, s.party_name,
           s.first_name, s.last_name, s.tax_id, s.address_line_1, s.city, s.state, s.postal_code, s.customer_status,
           t.party_status, t.account_count, t.last_modified_at
    FROM totals t
    JOIN survivors s ON s.party_id = t.party_id;

    --------------------------------------------------------------------------------------------
    -- PARTY_ACCOUNT: who is related to which account, and how. A joint account has one row per person.
    -- is_primary_party marks ONE party per account, picked with ROW_NUMBER():
    --   1. relationship priority (primary owner first, beneficiary last)
    --   2. the longest-standing relationship (earliest start date, blanks last)
    --   3. party_id as the final tie-breaker, so the pick never changes between runs
    --------------------------------------------------------------------------------------------
    WITH roles AS (
        SELECT DISTINCT party_id, account_key,
               FIRST_VALUE(relationship_role) IGNORE NULLS OVER (
                   PARTITION BY party_id, account_key
                   ORDER BY modified_date DESC, _file_date DESC, _row_num DESC
                   ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING) AS relationship_role
        FROM #recs
        WHERE account_key IS NOT NULL
    ),
    links AS (
        SELECT r.party_id, r.account_key, ro.relationship_role,
               MIN(COALESCE(r.relationship_start_date, r.open_date)) AS relationship_start_date,
               MAX(r.source_system)                                  AS source_system,
               MAX(r.modified_date)                                  AS last_modified_at
        FROM #recs r
        JOIN roles ro ON ro.party_id = r.party_id AND ro.account_key = r.account_key
        WHERE r.account_key IS NOT NULL
        GROUP BY r.party_id, r.account_key, ro.relationship_role
    )
    INSERT mart.party_account (party_account_key, party_id, account_key, relationship_role,
                               relationship_start_date, is_primary_party, source_system, last_modified_at)
    SELECT party_id + N'|' + account_key,
           party_id,
           account_key,
           relationship_role,
           relationship_start_date,
           CASE WHEN ROW_NUMBER() OVER (
                    PARTITION BY account_key
                    ORDER BY etl.fn_relationship_priority(relationship_role),
                             CASE WHEN relationship_start_date IS NULL THEN 1 ELSE 0 END,
                             relationship_start_date,
                             party_id
                ) = 1 THEN 'Y' ELSE 'N' END,
           source_system,
           last_modified_at
    FROM links;

    --------------------------------------------------------------------------------------------
    -- PARTY_XREF: parties in DIFFERENT records that carry the SAME tax ID.
    -- Usually the same person known to several systems, sometimes a data error. They are NOT
    -- merged; this list is for an analyst to review. The tax ID is masked, and
    -- shared_tax_id_group is a hash so groups can be joined without the SSN.
    --------------------------------------------------------------------------------------------
    WITH p AS (
        SELECT party_id, source_system, source_customer_id, legacy_customer_id, party_name, tax_id
        FROM mart.party
        WHERE tax_id IS NOT NULL
    ),
    by_tax AS (
        SELECT tax_id,
               COUNT(*)                      AS parties_with_tax_id,
               COUNT(DISTINCT source_system) AS source_systems_with_tax_id,
               COUNT(DISTINCT party_name)    AS distinct_names
        FROM p GROUP BY tax_id
    ),
    by_tax_source AS (
        SELECT tax_id, source_system, COUNT(*) AS parties_in_same_source
        FROM p GROUP BY tax_id, source_system
    )
    INSERT mart.party_xref (shared_tax_id_group, tax_id_masked, party_id, source_system, source_customer_id,
                            legacy_customer_id, party_name, parties_with_tax_id, source_systems_with_tax_id, review_hint)
    SELECT 'TAX-' + LEFT(CONVERT(varchar(32), HASHBYTES('MD5', CAST(p.tax_id AS varchar(400))), 2), 10),
           etl.fn_mask_tax_id(p.tax_id),
           p.party_id, p.source_system, p.source_customer_id, p.legacy_customer_id, p.party_name,
           t.parties_with_tax_id, t.source_systems_with_tax_id,
           CASE WHEN t.distinct_names > 1          THEN 'DIFFERENT_NAMES'
                WHEN s.parties_in_same_source > 1 THEN 'SAME_SOURCE_DUPLICATE'
                ELSE 'SAME_PERSON_LIKELY' END
    FROM p
    JOIN by_tax t        ON t.tax_id = p.tax_id
    JOIN by_tax_source s ON s.tax_id = p.tax_id AND s.source_system = p.source_system
    WHERE t.parties_with_tax_id > 1;

    COMMIT;
END;
GO
