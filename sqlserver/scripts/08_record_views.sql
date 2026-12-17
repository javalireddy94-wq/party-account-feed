/*
  08  Latest version of every record, and its PARTY and ACCOUNT keys
*/
USE PartyFeed;
GO

-- Product systems can send a full snapshot every day, so the same customer-account row can arrive
-- many times. Keep only the newest version of each source record, picked with ROW_NUMBER():
--   modified date (newest first, blanks last), then file date, then row number in the file.
CREATE OR ALTER VIEW intermediate.int_records_latest AS
WITH ranked AS (
    SELECT *,
           ROW_NUMBER() OVER (
               PARTITION BY source_system, source_customer_id, account_number
               ORDER BY CASE WHEN modified_date IS NULL THEN 1 ELSE 0 END, modified_date DESC,
                        _file_date DESC, _row_num DESC
           ) AS version_rank,
           COUNT(*) OVER (PARTITION BY source_system, source_customer_id, account_number) AS versions_received
    FROM intermediate.int_source_records
)
SELECT *
FROM ranked
WHERE version_rank = 1;
GO

-- Give every record its PARTY key and ACCOUNT key.
--
-- Party key = source system + the customer ID that source sends:
--   CUSTOMER_MASTER-CUST5000012   (the legacy ID travels along as legacy_customer_id, cross-reference only)
--   LEGACY_CUSTOMER-L100001       (when the cutover switch points at the legacy system)
--   CARDS-C7000003, LOANS-LP30001 (product systems)
-- Account key = the system that holds the account + account number, e.g. DEPOSITS-1044369957.
-- Deposit accounts keep the same key whichever customer system is active.
--
-- Records are NOT merged across sources. People in several systems with the same tax ID are
-- listed in mart.party_xref instead. A record with no customer ID cannot be keyed: it is kept out
-- of PARTY and reported in dq.dq_exceptions as MISSING_SOURCE_ID.
CREATE OR ALTER VIEW intermediate.int_records_resolved AS
SELECT *,
       CASE WHEN source_customer_id IS NOT NULL
            THEN CAST(source_system + N'-' + source_customer_id AS nvarchar(460)) END         AS party_id,
       CASE WHEN source_customer_id IS NOT NULL THEN 'KEYED' ELSE 'MISSING_SOURCE_ID' END    AS party_key_status,
       CASE WHEN account_number IS NOT NULL
            THEN CAST(COALESCE(account_source_system, source_system) + N'-' + account_number AS nvarchar(860)) END AS account_key
FROM intermediate.int_records_latest;
GO
