{#
  Small cleaning helpers used by the generated staging views.
  Every source goes through the same rules, so PARTY and ACCOUNT get consistent values.
#}

{# Trim, upper-case, and turn empty strings into NULL. #}
{% macro clean_text(col) -%}
    nullif(upper(trim({{ col }})), '')
{%- endmacro %}

{# Keep digits only and pad to 9. Excel turns 000123456 into 123456, this puts the zeros back. #}
{% macro clean_tax_id(col) -%}
    case
        when regexp_replace(coalesce({{ col }}, ''), '[^0-9]', '', 'g') = '' then null
        else lpad(regexp_replace({{ col }}, '[^0-9]', '', 'g'), 9, '0')
    end
{%- endmacro %}

{# First 5 digits of a ZIP, padded. Fixes 7030 -> 07030 and 07030-1234 -> 07030. #}
{% macro clean_zip(col) -%}
    case
        when regexp_replace(regexp_replace(coalesce({{ col }}, ''), '\.0+$', ''), '[^0-9]', '', 'g') = '' then null
        else lpad(left(regexp_replace(regexp_replace({{ col }}, '\.0+$', ''), '[^0-9]', '', 'g'), 5), 5, '0')
    end
{%- endmacro %}

{# Parse text into a timestamp using the format from the mapping file. Bad values become NULL. #}
{% macro parse_timestamp(col, fmt) -%}
    try_strptime(trim({{ col }}), '{{ fmt }}')
{%- endmacro %}

{# Translate source codes to standard values. Anything not in the map becomes NULL
   (and is reported in dq_exceptions as UNMAPPED_VALUE). #}
{% macro map_values(col, value_map) -%}
    case upper(trim({{ col }}))
    {%- for src_value, std_value in value_map.items() %}
        when '{{ src_value | upper }}' then '{{ std_value }}'
    {%- endfor %}
        else null
    end
{%- endmacro %}

{# Mask a 9 digit tax ID for anything a person reads: XXX-XX-1234 #}
{% macro mask_tax_id(col) -%}
    case when {{ col }} is null then null else 'XXX-XX-' || right({{ col }}, 4) end
{%- endmacro %}
