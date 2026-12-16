-- Account feed in an Actimize-STYLE layout (generic, illustrative).
select
    account_key,
    source_system                                           as source_system_cd,
    account_number,
    product_id                                              as product_cd,
    sub_product_id                                          as sub_product_cd,
    product_description                                     as product_desc,
    case account_status when 'ACTIVE' then 'A' else 'C' end as account_status_cd,
    strftime(open_date, '%Y-%m-%d')                         as open_dt,
    strftime(last_modified_at, '%Y-%m-%d')                  as last_update_dt
from {{ ref('account') }}
