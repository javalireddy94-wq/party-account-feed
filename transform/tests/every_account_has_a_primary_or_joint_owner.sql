-- Every account in the feed needs at least one owner (PRIMARY, JOINT, TRUSTEE or GUARANTOR),
-- not only an authorized user. Returns the accounts that break the rule.
select a.account_key
from {{ ref('account') }} a
left join {{ ref('party_account') }} pa
    on pa.account_key = a.account_key
   and pa.relationship_role in ('PRIMARY', 'JOINT', 'TRUSTEE', 'GUARANTOR')
group by a.account_key
having count(pa.party_id) = 0
