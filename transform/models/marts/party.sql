-- PARTY: one row per customer per source system (party key = source system + source customer ID).
-- A customer usually arrives on several rows (one per account, and one per daily file).
-- Survivorship rule: for each attribute, the most recently modified record with a value wins.

with recs as (
    select * from {{ ref('int_records_resolved') }}
    where party_id is not null
),

accounts as (
    select account_key, account_status from {{ ref('account') }}
)

select
    r.party_id,
    any_value(r.source_system)                                                              as source_system,
    any_value(r.source_customer_id)                                                         as source_customer_id,
    max_by(r.legacy_customer_id, r.modified_date) filter (where r.legacy_customer_id is not null) as legacy_customer_id,
    max_by(r.party_type, r.modified_date) filter (where r.party_type is not null)           as party_type,
    max_by(r.full_name, r.modified_date) filter (where r.full_name is not null)             as party_name,
    max_by(r.first_name, r.modified_date) filter (where r.first_name is not null)           as first_name,
    max_by(r.last_name, r.modified_date) filter (where r.last_name is not null)             as last_name,
    max_by(r.tax_id, r.modified_date) filter (where r.tax_id is not null)                   as tax_id,
    max_by(r.address_line_1, r.modified_date) filter (where r.address_line_1 is not null)   as address_line_1,
    max_by(r.city, r.modified_date) filter (where r.city is not null)                       as city,
    max_by(r.state, r.modified_date) filter (where r.state is not null)                     as state,
    max_by(r.postal_code, r.modified_date) filter (where r.postal_code is not null)         as postal_code,
    max_by(r.customer_status, r.modified_date) filter (where r.customer_status is not null) as customer_status,
    case when bool_or(a.account_status = 'ACTIVE') then 'ACTIVE' else 'INACTIVE' end        as party_status,
    count(distinct r.account_key)                                                           as account_count,
    max(r.modified_date)                                                                    as last_modified_at
from recs r
left join accounts a on r.account_key = a.account_key
group by r.party_id
