-- The crosswalk never lists the same legacy ID -> Customer ID pair twice.
select legacy_id, customer_id, count(*) as n
from {{ ref('stg_cm_xref') }}
group by legacy_id, customer_id
having count(*) > 1
