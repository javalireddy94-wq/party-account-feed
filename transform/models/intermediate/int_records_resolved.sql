-- Give every source record its PARTY key and ACCOUNT key.
--
-- Party key = source system + the customer ID that source sends:
--   CUSTOMER_MASTER -> the new Customer ID, e.g. CUSTOMER_MASTER-CUST5000012
--                      (the legacy ID travels along as legacy_customer_id, for cross-reference only)
--   LEGACY_CUSTOMER -> the legacy ID, when the cutover switch points at the legacy system
--   CARDS, LOANS, WEALTH -> their own source customer ID, e.g. CARDS-C7000003
--
-- Account key = the system that holds the account + account number, e.g. DEPOSITS-1234567890.
-- Deposit accounts keep the same key whichever customer system is active, so the two can be compared.
--
-- The source system prefix keeps keys unique even if two systems reuse the same number.
-- Records are NOT merged across sources. People who appear in several systems with the
-- same tax ID are listed in party_xref instead, for an analyst to review.
-- A record with no source customer ID cannot be keyed: it is kept out of PARTY and
-- reported in dq_exceptions as MISSING_SOURCE_ID.

select
    *,
    case when source_customer_id is not null
         then source_system || '-' || source_customer_id end         as party_id,
    case when source_customer_id is not null
         then 'KEYED' else 'MISSING_SOURCE_ID' end                     as party_key_status,
    case when account_number is not null
         then coalesce(account_source_system, source_system) || '-' || account_number end as account_key
from {{ ref('int_records_latest') }}
