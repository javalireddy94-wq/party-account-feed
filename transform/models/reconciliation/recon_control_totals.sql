-- Control totals: legacy customer system vs Customer Master, side by side.
-- These are the numbers to sign off before the cutover.

with
legacy_cust as (select * from {{ ref('stg_legacy_customer') }}),
legacy_rel  as (select * from {{ ref('stg_legacy_account_rel') }}),
cm_cust     as (select * from {{ ref('int_cm_client_current') }}),
cm_rel      as (select * from {{ ref('int_cm_relationship_current') }}),
xref        as (select * from {{ ref('stg_cm_xref') }}),

dup_tax as (
    select 'legacy' as side, count(*) as n from (
        select tax_id from legacy_cust where tax_id is not null group by tax_id having count(*) > 1)
    union all
    select 'new', count(*) from (
        select tax_id from cm_cust where tax_id is not null group by tax_id having count(*) > 1)
),

totals as (
    select 1 as sort_order, 'Customers' as metric,
           (select count(*) from legacy_cust) as legacy_value,
           (select count(*) from cm_cust) as new_value,
           'Current, not deleted' as note
    union all
    select 2, 'Active customers',
           (select count(*) from legacy_cust where customer_status = 'ACTIVE'),
           (select count(*) from cm_cust where customer_status = 'ACTIVE'), ''
    union all
    select 3, 'Distinct tax IDs (people and businesses screened)',
           (select count(distinct tax_id) from legacy_cust),
           (select count(distinct tax_id) from cm_cust), ''
    union all
    select 4, 'Tax IDs on more than one customer record (screened more than once)',
           (select n from dup_tax where side = 'legacy'),
           (select n from dup_tax where side = 'new'),
           'Duplicates in legacy are fixed by MERGED crosswalk links'
    union all
    select 5, 'Deposit accounts',
           (select count(distinct account_number) from legacy_rel),
           (select count(distinct account_number) from cm_rel), ''
    union all
    select 6, 'Active deposit accounts',
           (select count(distinct account_number) from legacy_rel where account_status = 'ACTIVE'),
           (select count(distinct account_number) from cm_rel where account_status = 'ACTIVE'), ''
    union all
    select 7, 'Customer-to-account links',
           (select count(*) from legacy_rel),
           (select count(*) from cm_rel), 'Current relationships only'
    union all
    select 10 + row_number() over (order by link_type), 'Crosswalk links: ' || link_type,
           count(distinct legacy_id), count(distinct customer_id),
           'legacy IDs / Customer IDs in this kind of link'
    from xref group by link_type
)

select metric, legacy_value, new_value, new_value - legacy_value as difference, note
from totals
order by sort_order
