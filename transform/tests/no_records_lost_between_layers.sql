-- Reconciliation: every latest source record with an account is either in PARTY_ACCOUNT or
-- reported as MISSING_SOURCE_ID in dq_exceptions. Returns any record that fell through the cracks.
select r.source_system, r.source_customer_id, r.account_number
from {{ ref('int_records_resolved') }} r
left join {{ ref('party_account') }} pa
    on pa.party_id = r.party_id and pa.account_key = r.account_key
where pa.party_id is null and r.party_key_status = 'KEYED' and r.account_key is not null
