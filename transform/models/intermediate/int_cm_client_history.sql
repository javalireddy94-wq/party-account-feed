-- Every version of every Customer Master client, with effective dating (SCD type 2).
-- Versions are ordered by change time. valid_to is the start of the next version.
-- The current version is the last one; if its operation is D the client was deleted.

with ordered as (
    select
        *,
        row_number() over (
            partition by customer_id
            order by change_ts, case op_cd when 'I' then 1 when 'U' then 2 else 3 end, _file_date
        ) as version_no
    from {{ ref('stg_cm_client') }}
)

select
    *,
    change_ts                                                                    as valid_from,
    lead(change_ts) over (partition by customer_id order by version_no)          as valid_to,
    version_no = max(version_no) over (partition by customer_id)                 as is_current_version,
    op_cd = 'D'                                                                  as is_deleted
from ordered
