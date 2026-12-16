-- Legacy customer system in the standard layout: one row per legacy customer per account.
select
    'LEGACY_CUSTOMER'                                   as source_system,
    c._source_file, c._file_date, c._row_num, c._loaded_at,
    c.legacy_id                                         as source_customer_id,
    c.legacy_id                                         as legacy_customer_id,
    c.party_type,
    c.full_name,
    cast(null as varchar)                               as first_name,
    cast(null as varchar)                               as last_name,
    c.address_line_1,
    c.city,
    c.state,
    c.postal_code,
    c.tax_id,
    c.customer_status,
    r.account_number,
    'DEPOSITS'                                          as account_source_system,
    r.product_id,
    r.sub_product_id,
    r.product_description,
    r.account_status,
    r.relationship_role,
    r.open_date,
    r.open_date                                         as relationship_start_date,
    greatest(c.modified_date, coalesce(r.modified_date, c.modified_date)) as modified_date
from {{ ref('stg_legacy_customer') }} c
left join {{ ref('stg_legacy_account_rel') }} r on r.legacy_id = c.legacy_id
