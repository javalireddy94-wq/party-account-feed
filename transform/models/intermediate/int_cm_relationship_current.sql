-- Customer-to-account relationships that are effective on the as-of date.
select *
from {{ ref('stg_cm_relationship') }}
where (effective_from is null or effective_from <= cast('{{ var("as_of_date") }}' as date))
  and (effective_to is null or effective_to >= cast('{{ var("as_of_date") }}' as date))
