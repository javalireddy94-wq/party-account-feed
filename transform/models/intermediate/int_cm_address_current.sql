-- One address per customer, picked with ROW_NUMBER():
--   1. only addresses effective on the as-of date
--   2. residential before mailing before anything else
--   3. the most recent effective_from
--   4. address_id as the final tie-breaker, so the result never changes between runs

with effective as (
    select *
    from {{ ref('stg_cm_address') }}
    where effective_from <= cast('{{ var("as_of_date") }}' as date)
      and (effective_to is null or effective_to >= cast('{{ var("as_of_date") }}' as date))
),

ranked as (
    select
        *,
        row_number() over (
            partition by customer_id
            order by case address_type when 'RES' then 1 when 'MAIL' then 2 else 3 end,
                     effective_from desc,
                     address_id desc
        ) as address_rank
    from effective
)

select * exclude (address_rank)
from ranked
where address_rank = 1
