-- Customer Master in the standard layout: one row per customer per current account relationship
-- (customers with no account still get one row, with no account).

with xref as (
    select customer_id, string_agg(legacy_id, ',' order by legacy_id) as legacy_ids
    from {{ ref('stg_cm_xref') }}
    where legacy_id is not null
    group by customer_id
)

select
    'CUSTOMER_MASTER'                                   as source_system,
    c._source_file, c._file_date, c._row_num, c._loaded_at,
    c.customer_id                                       as source_customer_id,
    x.legacy_ids                                        as legacy_customer_id,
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
    r.effective_from                                    as relationship_start_date,
    greatest(c.change_ts, coalesce(r.modified_date, c.change_ts)) as modified_date
from {{ ref('int_cm_client_current') }} c
left join {{ ref('int_cm_address_current') }} a on a.customer_id = c.customer_id
left join {{ ref('int_cm_relationship_current') }} r on r.customer_id = c.customer_id
left join xref x on x.customer_id = c.customer_id
