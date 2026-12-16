-- PARTY_ACCOUNT: who is related to which account, and how (PRIMARY, JOINT, TRUSTEE, ...).
-- A joint account has one row per person.
-- is_primary_party marks ONE party per account, picked with ROW_NUMBER():
--   1. relationship priority (primary owner first, beneficiary last; see macros/relationships.sql)
--   2. the longest-standing relationship (earliest start date)
--   3. party_id as the final tie-breaker, so the pick never changes between runs

with recs as (
    select * from {{ ref('int_records_resolved') }}
    where party_id is not null and account_key is not null
),

links as (
    select
        party_id,
        account_key,
        max_by(relationship_role, modified_date) filter (where relationship_role is not null) as relationship_role,
        min(coalesce(relationship_start_date, open_date))                                     as relationship_start_date,
        any_value(source_system)                                                              as source_system,
        max(modified_date)                                                                    as last_modified_at
    from recs
    group by party_id, account_key
)

select
    party_id || '|' || account_key                                                          as party_account_key,
    party_id,
    account_key,
    relationship_role,
    relationship_start_date,
    case when row_number() over (
            partition by account_key
            order by {{ relationship_priority('relationship_role') }},
                     relationship_start_date nulls last,
                     party_id
         ) = 1 then 'Y' else 'N' end                                                        as is_primary_party,
    source_system,
    last_modified_at
from links
