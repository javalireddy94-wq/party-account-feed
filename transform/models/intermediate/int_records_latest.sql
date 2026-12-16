-- Product systems can send a full snapshot every day, so the same customer-account row can
-- arrive many times. Keep only the newest version of each source record.

with ranked as (
    select
        *,
        row_number() over (
            partition by source_system, source_customer_id, account_number
            order by modified_date desc nulls last, _file_date desc, cast(_row_num as integer) desc
        ) as version_rank,
        count(*) over (partition by source_system, source_customer_id, account_number) as versions_received
    from {{ ref('int_source_records') }}
)

select * exclude (version_rank)
from ranked
where version_rank = 1
