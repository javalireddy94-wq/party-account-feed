select
    _source_file, _file_date, _row_num, _loaded_at,
    {{ clean_text('REL_ID') }}                                           as relationship_id,
    {{ clean_text('CUSTOMER_ID') }}                                      as customer_id,
    {{ clean_text('ACCOUNT_NO') }}                                       as account_number,
    {{ clean_text('SRC_SYS_CD') }}                                       as account_source_system,
    {{ clean_text('PRODUCT_CD') }}                                       as product_id,
    {{ clean_text('SUB_PRODUCT_CD') }}                                   as sub_product_id,
    {{ clean_text('PRODUCT_DESC') }}                                     as product_description,
    {{ map_values('ACCOUNT_STATUS_CD', {'OPEN': 'ACTIVE', 'CLOSED': 'INACTIVE'}) }} as account_status,
    cast({{ parse_timestamp('ACCOUNT_OPEN_DT', '%Y-%m-%d %H:%M:%S') }} as date) as open_date,
    {{ map_values('REL_ROLE_CD', {'OWNER': 'PRIMARY', 'JOINT_OWNER': 'JOINT', 'POA': 'POWER_OF_ATTORNEY',
                                  'TRUSTEE': 'TRUSTEE', 'BENEFICIARY': 'BENEFICIARY'}) }} as relationship_role,
    cast({{ parse_timestamp('EFF_FROM_DT', '%Y-%m-%d %H:%M:%S') }} as date) as effective_from,
    cast({{ parse_timestamp('EFF_TO_DT', '%Y-%m-%d %H:%M:%S') }} as date)   as effective_to,
    {{ parse_timestamp('SRC_UPDT_TS', '%Y-%m-%d %H:%M:%S') }}            as modified_date
from {{ source('platform', 'cm_relationship') }}
