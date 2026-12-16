-- Crosswalk from the legacy customer ID to the new Customer ID.
--   EXISTING  one legacy ID -> one Customer ID
--   MERGED    several legacy IDs (duplicates of one person) -> one Customer ID
--   SPLIT     one legacy ID (that covered several people) -> several Customer IDs
--   NEW       no legacy ID: the customer was created in the Customer Master
select
    _source_file, _file_date, _row_num, _loaded_at,
    {{ clean_text('LEGACY_ID') }}                                        as legacy_id,
    {{ clean_text('CUSTOMER_ID') }}                                      as customer_id,
    {{ clean_text('LINK_TYPE_CD') }}                                     as link_type,
    cast({{ parse_timestamp('LINK_EFF_DT', '%Y-%m-%d %H:%M:%S') }} as date) as link_effective_date
from {{ source('platform', 'cm_xref') }}
