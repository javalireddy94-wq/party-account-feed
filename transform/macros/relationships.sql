{# Order of importance of relationship roles, used to pick the primary party of an account. #}
{% macro relationship_priority(col) -%}
    case {{ col }}
        when 'PRIMARY' then 1
        when 'JOINT' then 2
        when 'TRUSTEE' then 3
        when 'GUARANTOR' then 4
        when 'POWER_OF_ATTORNEY' then 5
        when 'AUTHORIZED_USER' then 6
        when 'BENEFICIARY' then 7
        else 9
    end
{%- endmacro %}
