-- Exactly one party per account is flagged as the primary party. Returns accounts that break it.
select account_key, count(*) filter (where is_primary_party = 'Y') as primaries
from {{ ref('party_account') }}
group by account_key
having count(*) filter (where is_primary_party = 'Y') <> 1
