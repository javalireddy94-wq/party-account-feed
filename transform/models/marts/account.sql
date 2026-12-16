-- ACCOUNT: one row per account, with the newest product and status values.
-- account_key = source system + account number, because two systems can reuse a number.
-- Only accounts with at least one resolved owner are included; the rest are in dq_exceptions.

with recs as (
    select * from {{ ref('int_records_resolved') }}
    where party_id is not null and account_key is not null
)

select
    account_key,
    any_value(coalesce(account_source_system, source_system))                                  as source_system,
    any_value(account_number)                                                                  as account_number,
    max_by(product_id, modified_date) filter (where product_id is not null)                    as product_id,
    max_by(sub_product_id, modified_date) filter (where sub_product_id is not null)            as sub_product_id,
    max_by(product_description, modified_date) filter (where product_description is not null) as product_description,
    max_by(account_status, modified_date) filter (where account_status is not null)            as account_status,
    min(open_date)                                                                             as open_date,
    count(distinct party_id)                                                                   as owner_count,
    max(modified_date)                                                                         as last_modified_at
from recs
group by account_key
