-- PARTY_XREF: parties in DIFFERENT records that carry the SAME tax ID.
-- Usually the same person known to several systems (a deposit customer who also has a card),
-- sometimes a data error. They are NOT merged; this list is for an analyst to review,
-- and is the same idea as "one SSN on several party records" in sanctions screening.
-- The tax ID is masked; shared_tax_id_group is a hash so groups can be joined without the SSN.

with p as (
    select party_id, source_system, source_customer_id, legacy_customer_id, party_name, tax_id
    from {{ ref('party') }}
    where tax_id is not null
),

grouped as (
    select
        *,
        count(*) over (partition by tax_id)                       as parties_with_tax_id,
        count(distinct source_system) over (partition by tax_id)  as source_systems_with_tax_id,
        count(distinct party_name) over (partition by tax_id)     as distinct_names,
        count(*) over (partition by tax_id, source_system)        as parties_in_same_source
    from p
)

select
    'TAX-' || upper(left(md5(tax_id), 10))                         as shared_tax_id_group,
    {{ mask_tax_id('tax_id') }}                                    as tax_id_masked,
    party_id,
    source_system,
    source_customer_id,
    legacy_customer_id,
    party_name,
    parties_with_tax_id,
    source_systems_with_tax_id,
    case
        when distinct_names > 1 then 'DIFFERENT_NAMES'
        when parties_in_same_source > 1 then 'SAME_SOURCE_DUPLICATE'
        else 'SAME_PERSON_LIKELY'
    end                                                            as review_hint
from grouped
where parties_with_tax_id > 1
