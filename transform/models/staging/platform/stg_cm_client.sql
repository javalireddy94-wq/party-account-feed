-- Customer Master clients: the full load and every CDC change, in one list of record versions.
-- The full load counts as an insert (I) at the time the record was last updated at the source.

with full_load as (
    select 'FULL' as record_origin, 'I' as op_cd, SRC_UPDT_TS as change_ts_raw, *
    from {{ source('platform', 'cm_client') }}
),

cdc as (
    select 'CDC' as record_origin, OP_CD as op_cd, CHANGE_TS as change_ts_raw, * exclude (OP_CD, CHANGE_TS)
    from {{ source('platform', 'cm_client_cdc') }}
),

all_versions as (
    select * from full_load
    union all by name
    select * from cdc
)

select
    _source_file, _file_date, _row_num, _loaded_at,
    record_origin,
    upper(op_cd)                                                         as op_cd,
    {{ parse_timestamp('change_ts_raw', '%Y-%m-%d %H:%M:%S') }}          as change_ts,
    {{ clean_text('CUSTOMER_ID') }}                                      as customer_id,
    {{ map_values('PARTY_TYPE_CD', {'P': 'INDIVIDUAL', 'O': 'BUSINESS'}) }} as party_type,
    {{ clean_text('FIRST_NM') }}                                         as first_name,
    {{ clean_text('MIDDLE_NM') }}                                        as middle_name,
    {{ clean_text('LAST_NM') }}                                          as last_name,
    coalesce({{ clean_text('ORG_NM') }},
             nullif(concat_ws(' ', {{ clean_text('FIRST_NM') }}, {{ clean_text('MIDDLE_NM') }}, {{ clean_text('LAST_NM') }}), '')
    )                                                                    as full_name,
    {{ clean_tax_id('TAX_ID') }}                                         as tax_id,
    {{ clean_text('TAX_ID_TYPE_CD') }}                                   as tax_id_type,
    {{ map_values('CLIENT_STATUS_CD', {'ACTIVE': 'ACTIVE', 'INACTIVE': 'INACTIVE'}) }} as customer_status
from all_versions
