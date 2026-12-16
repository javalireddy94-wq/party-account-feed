-- Legacy customer system, one row per legacy customer per account.
select
    _source_file, _file_date, _row_num, _loaded_at,
    {{ clean_text('LGCY_ID') }}                                          as legacy_id,
    {{ clean_text('ACCT_NBR') }}                                         as account_number,
    {{ clean_text('PROD_CD') }}                                          as product_id,
    {{ clean_text('SUB_PROD_CD') }}                                      as sub_product_id,
    {{ clean_text('PROD_DESC') }}                                        as product_description,
    {{ map_values('ACCT_STAT_CD', {'A': 'ACTIVE', 'C': 'INACTIVE'}) }}   as account_status,
    {{ map_values('REL_CD', {'O': 'PRIMARY', 'J': 'JOINT', 'P': 'POWER_OF_ATTORNEY',
                             'T': 'TRUSTEE', 'B': 'BENEFICIARY'}) }}     as relationship_role,
    cast({{ parse_timestamp('ACCT_OPEN_DT', '%m/%d/%Y') }} as date)      as open_date,
    {{ parse_timestamp('LST_UPDT_DT', '%m/%d/%Y') }}                     as modified_date
from {{ source('platform', 'legacy_account_rel') }}
