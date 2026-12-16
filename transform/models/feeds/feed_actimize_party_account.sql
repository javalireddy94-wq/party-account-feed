-- Party-to-account relationship feed in an Actimize-STYLE layout (generic, illustrative).
select
    party_id                                as party_key,
    account_key,
    relationship_role                       as relationship_type_cd,
    is_primary_party                        as primary_party_flag,
    strftime(last_modified_at, '%Y-%m-%d')  as last_update_dt
from {{ ref('party_account') }}
