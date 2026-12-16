-- Cutover switch. The DataMart tables (PARTY, ACCOUNT, PARTY_ACCOUNT) are built from whichever
-- customer system this points to; their structure does not change.
--   dbt build --vars '{customer_source: legacy}'            before cutover
--   dbt build                                               after cutover (customer_master)

{% if var('customer_source') == 'legacy' %}
select * from {{ ref('int_legacy_records') }}
{% elif var('customer_source') == 'customer_master' %}
select * from {{ ref('int_cm_records') }}
{% else %}
{{ exceptions.raise_compiler_error("customer_source must be 'customer_master' or 'legacy', got: " ~ var('customer_source')) }}
{% endif %}
