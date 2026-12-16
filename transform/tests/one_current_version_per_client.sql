-- CDC history: every Customer Master client has exactly one current version.
select customer_id
from {{ ref('int_cm_client_history') }}
group by customer_id
having count(*) filter (where is_current_version) <> 1
