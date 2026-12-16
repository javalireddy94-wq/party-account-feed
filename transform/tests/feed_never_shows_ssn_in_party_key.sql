-- Party keys must never contain a raw tax ID. Returns any key that does.
select p.party_key
from {{ ref('feed_actimize_party') }} p
where p.tax_id is not null and position(p.tax_id in p.party_key) > 0
