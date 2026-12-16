-- Data quality exceptions: every record or party a data steward should look at.
-- Tax IDs are masked (XXX-XX-1234) because people read this table.

with recs as (
    select * from {{ ref('int_records_resolved') }}
),

unmapped as (
    {%- set code_cols = ['party_type', 'customer_status', 'account_status', 'relationship_role'] %}
    {%- for c in code_cols %}
    select source_system, _source_file, source_customer_id, account_number, party_id,
           'UNMAPPED_VALUE' as check_name, 'MEDIUM' as severity,
           '{{ c }}: source value "' || {{ c }}_raw || '" is not in the value map' as detail
    from recs
    where {{ c }}_raw is not null and {{ c }} is null
    {% if not loop.last %}union all{% endif %}
    {%- endfor %}
),

checks as (
    select source_system, _source_file, source_customer_id, account_number, party_id,
           'MISSING_SOURCE_ID' as check_name, 'HIGH' as severity,
           'No source customer ID: the record cannot get a party key, account left out of the feed' as detail
    from recs where party_key_status = 'MISSING_SOURCE_ID'

    union all
    select source_system, _source_file, source_customer_id, account_number, party_id,
           'MISSING_TAX_ID', 'MEDIUM',
           'Tax ID is blank or not a number (source value: ' || coalesce('"' || tax_id_raw || '"', 'blank') || ')'
    from recs where tax_id is null and party_key_status = 'KEYED'

    union all
    select source_system, _source_file, source_customer_id, account_number, party_id,
           'INVALID_TAX_ID', 'MEDIUM', 'Tax ID has ' || length(tax_id) || ' digits, expected 9'
    from recs where length(tax_id) <> 9

    union all
    select source_system, _source_file, source_customer_id, account_number, party_id,
           'BAD_MODIFIED_DATE', 'MEDIUM', 'Could not read modified date "' || modified_date_raw || '"'
    from recs where modified_date is null

    union all
    select * from unmapped
),

tax_id_conflicts as (
    -- One party key, different tax IDs on its records: the source system has a data error
    select party_id, any_value(source_system) as source_system, any_value(source_customer_id) as source_customer_id,
           string_agg(distinct {{ mask_tax_id('tax_id') }}, ', ') as tax_ids
    from recs
    where party_id is not null and tax_id is not null
    group by party_id
    having count(distinct tax_id) > 1
)

select * from checks
union all
select source_system, null, source_customer_id, null, party_id, 'TAX_ID_CONFLICT', 'HIGH',
       'Records of this party carry different tax IDs: ' || tax_ids
from tax_id_conflicts
