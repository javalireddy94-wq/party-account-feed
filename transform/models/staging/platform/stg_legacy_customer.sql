-- Legacy customer system, one row per legacy customer.
select
    _source_file, _file_date, _row_num, _loaded_at,
    {{ clean_text('LGCY_ID') }}                                          as legacy_id,
    {{ clean_text('CUST_NM') }}                                          as full_name,
    {{ map_values('CUST_TYP_CD', {'I': 'INDIVIDUAL', 'B': 'BUSINESS'}) }} as party_type,
    {{ clean_text('ADDR_LN_1') }}                                        as address_line_1,
    {{ clean_text('CITY_NM') }}                                          as city,
    {{ clean_text('ST_CD') }}                                            as state,
    {{ clean_zip('ZIP_CD') }}                                            as postal_code,
    {{ clean_tax_id('TAX_ID_NBR') }}                                     as tax_id,
    -- D (dormant) only exists in the legacy system; the new platform treats it as inactive
    {{ map_values('CUST_STAT_CD', {'A': 'ACTIVE', 'I': 'INACTIVE', 'D': 'INACTIVE'}) }} as customer_status,
    CUST_STAT_CD                                                         as customer_status_raw,
    {{ parse_timestamp('LST_UPDT_DT', '%m/%d/%Y') }}                     as modified_date
from {{ source('platform', 'legacy_customer') }}
