-- Current, not deleted Customer Master clients.
select * exclude (is_current_version, is_deleted)
from {{ ref('int_cm_client_history') }}
where is_current_version and not is_deleted
