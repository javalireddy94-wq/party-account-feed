-- Legacy customer system vs Customer Master: everything that has to be explained or fixed
-- before the cutover is approved. Built from both systems, whichever one the cutover switch uses.
--
-- HIGH    must be fixed before cutover (a customer or account would be lost or linked wrongly)
-- MEDIUM  a real difference to confirm with the Customer Master team
-- LOW     expected and explained (merges, splits, newer data in the Customer Master)

with legacy as (
    select * from {{ ref('stg_legacy_customer') }}
),

legacy_rel as (
    select * from {{ ref('stg_legacy_account_rel') }}
),

xref as (
    select * from {{ ref('stg_cm_xref') }}
),

cm_all as (
    -- every client ever seen, with its first and current version
    select customer_id,
           min(change_ts)                                   as first_seen,
           bool_or(is_current_version and is_deleted)       as is_deleted,
           arg_min(record_origin, version_no)               as first_origin,
           max(version_no)                                  as versions
    from {{ ref('int_cm_client_history') }}
    group by customer_id
),

cm as (
    select c.*, a.address_line_1, a.city, a.effective_from as address_from, h.versions
    from {{ ref('int_cm_client_current') }} c
    left join {{ ref('int_cm_address_current') }} a using (customer_id)
    left join cm_all h using (customer_id)
),

cm_rel as (
    select * from {{ ref('int_cm_relationship_current') }}
),

checks as (

    -- 1. Legacy customers that never made it into the crosswalk
    select 'LEGACY_NOT_MIGRATED' as check_name, 'HIGH' as severity, l.legacy_id, null as customer_id,
           null as account_number, 'Legacy customer ' || l.full_name || ' has no crosswalk entry' as detail
    from legacy l
    where not exists (select 1 from xref x where x.legacy_id = l.legacy_id)

    -- 2. Crosswalk rows pointing at a Customer ID the Customer Master does not have
    union all
    select 'XREF_TARGET_MISSING', 'HIGH', x.legacy_id, x.customer_id, null,
           'Crosswalk points to ' || x.customer_id || ', which is not in the Customer Master'
    from xref x
    left join cm_all h using (customer_id)
    where h.customer_id is null

    -- 3. Customers from the full load that have no crosswalk row (customers created later by CDC are fine)
    union all
    select 'CUSTOMER_NOT_LINKED', 'HIGH', null, c.customer_id, null,
           'Customer ' || c.full_name || ' came in the full load but has no crosswalk entry'
    from cm c
    join cm_all h using (customer_id)
    where h.first_origin = 'FULL'
      and not exists (select 1 from xref x where x.customer_id = c.customer_id)

    -- 4. Attribute differences for customers linked one-to-one or merged
    union all
    select 'TAX_ID_MISMATCH', 'HIGH', l.legacy_id, c.customer_id, null,
           'Tax ID ' || {{ mask_tax_id('l.tax_id') }} || ' in legacy, ' || {{ mask_tax_id('c.tax_id') }} || ' in Customer Master'
    from xref x join legacy l using (legacy_id) join cm c on c.customer_id = x.customer_id
    where x.link_type in ('EXISTING', 'MERGED') and l.tax_id is distinct from c.tax_id

    union all
    select 'NAME_MISMATCH',
           case when x.link_type = 'MERGED' or c.versions > 1 then 'LOW' else 'MEDIUM' end,
           l.legacy_id, c.customer_id, null,
           'Name "' || l.full_name || '" in legacy, "' || c.full_name || '" in Customer Master'
           || case when x.link_type = 'MERGED' then ' (duplicate legacy record, merged)'
                   when c.versions > 1 then ' (changed by CDC after the full load)' else '' end
    from xref x join legacy l using (legacy_id) join cm c on c.customer_id = x.customer_id
    where x.link_type in ('EXISTING', 'MERGED') and l.full_name is distinct from c.full_name

    union all
    select 'ADDRESS_MISMATCH',
           case when c.address_from > cast(l.modified_date as date) or x.link_type = 'MERGED' then 'LOW' else 'MEDIUM' end,
           l.legacy_id, c.customer_id, null,
           'Address "' || coalesce(l.address_line_1, '') || '" in legacy, "' || coalesce(c.address_line_1, '') || '" in Customer Master'
           || case when c.address_from > cast(l.modified_date as date)
                   then ' (Customer Master address is newer, effective ' || strftime(c.address_from, '%Y-%m-%d') || ')'
                   when x.link_type = 'MERGED' then ' (duplicate legacy record, merged)' else '' end
    from xref x join legacy l using (legacy_id) join cm c on c.customer_id = x.customer_id
    where x.link_type in ('EXISTING', 'MERGED') and l.address_line_1 is distinct from c.address_line_1

    union all
    select 'STATUS_MISMATCH', case when c.versions > 1 then 'LOW' else 'MEDIUM' end,
           l.legacy_id, c.customer_id, null,
           'Status ' || coalesce(l.customer_status, '?') || ' (legacy code ' || coalesce(l.customer_status_raw, '?')
           || ') vs ' || coalesce(c.customer_status, '?') || ' in Customer Master'
           || case when c.versions > 1 then ' (changed by CDC after the full load)' else '' end
    from xref x join legacy l using (legacy_id) join cm c on c.customer_id = x.customer_id
    where x.link_type in ('EXISTING', 'MERGED') and l.customer_status is distinct from c.customer_status

    -- 5. Accounts in the legacy system that have no relationship in the Customer Master
    union all
    select 'ACCOUNT_NOT_MIGRATED', 'HIGH', r.legacy_id, null, r.account_number,
           'Account ' || r.account_number || ' (' || r.product_description || ') has no Customer Master relationship'
    from legacy_rel r
    where not exists (select 1 from {{ ref('stg_cm_relationship') }} n where n.account_number = r.account_number)

    -- 6. Account linked to a customer that does not come from any of its legacy owners
    union all
    select 'ACCOUNT_OWNER_MISMATCH', 'HIGH', null, n.customer_id, n.account_number,
           'Account ' || n.account_number || ' is linked to ' || n.customer_id || ' as ' || n.relationship_role
           || ', but its legacy owners map to ' || coalesce(m.mapped, 'nobody')
    from cm_rel n
    join (select distinct account_number from legacy_rel) la using (account_number)
    left join (
        select r.account_number, string_agg(distinct x.customer_id, ', ') as mapped,
               list(distinct x.customer_id) as mapped_list
        from legacy_rel r join xref x using (legacy_id)
        group by r.account_number
    ) m using (account_number)
    where m.mapped_list is null or not list_contains(m.mapped_list, n.customer_id)

    -- 7. Expected changes, listed so a reviewer can sign them off
    union all
    select 'MERGE', 'LOW', string_agg(legacy_id, ', ' order by legacy_id), customer_id, null,
           'Legacy records ' || string_agg(legacy_id, ', ' order by legacy_id) || ' merged into ' || customer_id
    from xref where link_type = 'MERGED' group by customer_id

    union all
    select 'SPLIT', 'LOW', legacy_id, string_agg(customer_id, ', ' order by customer_id), null,
           'Legacy record ' || legacy_id || ' split into ' || string_agg(customer_id, ', ' order by customer_id)
    from xref where link_type = 'SPLIT' group by legacy_id

    union all
    select 'NEW_IN_CUSTOMER_MASTER', 'LOW', null, h.customer_id, null,
           'Created in the Customer Master ' || case when h.first_origin = 'CDC' then 'after the full load (CDC)'
                                                    else 'with no legacy record (crosswalk NEW)' end
           || case when h.is_deleted then ', later deleted' else '' end
    from cm_all h
    where h.first_origin = 'CDC'
       or exists (select 1 from xref x where x.customer_id = h.customer_id and x.link_type = 'NEW')
)

select * from checks
