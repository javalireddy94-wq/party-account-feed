select
    _source_file, _file_date, _row_num, _loaded_at,
    {{ clean_text('ADDRESS_ID') }}                                       as address_id,
    {{ clean_text('CUSTOMER_ID') }}                                      as customer_id,
    {{ clean_text('ADDR_TYPE_CD') }}                                     as address_type,
    {{ clean_text('ADDR_LINE_1') }}                                      as address_line_1,
    {{ clean_text('CITY') }}                                             as city,
    {{ clean_text('STATE_CD') }}                                         as state,
    {{ clean_zip('POSTAL_CD') }}                                         as postal_code,
    cast({{ parse_timestamp('EFF_FROM_DT', '%Y-%m-%d %H:%M:%S') }} as date) as effective_from,
    cast({{ parse_timestamp('EFF_TO_DT', '%Y-%m-%d %H:%M:%S') }} as date)   as effective_to
from {{ source('platform', 'cm_address') }}
