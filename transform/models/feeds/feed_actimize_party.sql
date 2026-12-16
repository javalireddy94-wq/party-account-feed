-- Party feed in an Actimize-STYLE layout (generic, illustrative column names; not a vendor spec).
select
    party_id                                              as party_key,
    source_system                                         as source_system_cd,
    source_customer_id                                    as source_party_id,
    legacy_customer_id,
    case party_type when 'BUSINESS' then 'ORG' else 'IND' end as party_type_cd,
    party_name,
    first_name,
    last_name,
    tax_id,
    case party_type when 'BUSINESS' then 'EIN' else 'SSN' end as tax_id_type_cd,
    address_line_1,
    city,
    state                                                 as state_cd,
    postal_code,
    'US'                                                  as country_cd,
    case party_status when 'ACTIVE' then 'A' else 'I' end as party_status_cd,
    strftime(last_modified_at, '%Y-%m-%d')                as last_update_dt
from {{ ref('party') }}
