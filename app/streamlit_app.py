"""
Small viewer for the pipeline results.  Run:  streamlit run app/streamlit_app.py
(run python run_pipeline.py first)
"""
from pathlib import Path

import duckdb
import streamlit as st

ROOT = Path(__file__).resolve().parents[1]
DB_PATH = ROOT / "party_feed.duckdb"

st.set_page_config(page_title="Party & Account Feed", layout="wide")
st.title("Multi-source Party & Account Feed")
st.caption("Synthetic data only. Every SSN / tax ID starts with 000.")

if not DB_PATH.exists():
    st.error("No database yet. Run: python run_pipeline.py")
    st.stop()


@st.cache_resource
def connect():
    return duckdb.connect(str(DB_PATH), read_only=True)


con = connect()


def q(sql, params=None):
    return con.execute(sql, params or []).df()


c1, c2, c3, c4 = st.columns(4)
c1.metric("Source files loaded", int(q("select count(*) n from raw.load_audit")["n"][0]))
c2.metric("Parties", int(q("select count(*) n from marts.party")["n"][0]))
c3.metric("Accounts", int(q("select count(*) n from marts.account")["n"][0]))
c4.metric("DQ exceptions", int(q("select count(*) n from quality.dq_exceptions where severity <> 'LOW'")["n"][0]))

platform = q("select any_value(source_system) s from marts.party where source_system in ('CUSTOMER_MASTER', 'LEGACY_CUSTOMER')")["s"][0]
st.info("Customer platform feeding PARTY right now: **{}** (switch with `python run_pipeline.py --customer-source legacy`)".format(platform))

tab_load, tab_party, tab_lookup, tab_mig, tab_cdc, tab_xref, tab_dq = st.tabs(
    ["1. Load audit", "2. Party / Account", "3. Party lookup", "4. Migration recon", "5. CDC history",
     "6. Same tax ID (xref)", "7. Data quality"])

with tab_load:
    st.subheader("What landed and whether it has an approved mapping")
    st.dataframe(q("select * from raw.load_audit order by file_name"), use_container_width=True)
    st.subheader("Records per source after keeping the newest version")
    st.dataframe(q("""
        select source_system, count(*) as records, sum(versions_received - 1) as older_versions_dropped,
               count(*) filter (where party_key_status = 'KEYED') as keyed,
               count(*) filter (where legacy_customer_id is not null) as with_legacy_id,
               count(*) filter (where party_key_status = 'MISSING_SOURCE_ID') as missing_source_id
        from intermediate.int_records_resolved group by 1 order by 1"""), use_container_width=True)

with tab_party:
    st.subheader("PARTY")
    st.dataframe(q("select * exclude (tax_id), 'XXX-XX-' || right(tax_id, 4) as tax_id_masked from marts.party order by party_id"),
                 use_container_width=True)
    st.subheader("ACCOUNT")
    st.dataframe(q("select * from marts.account order by account_key"), use_container_width=True)
    st.subheader("Parties per source system")
    st.bar_chart(q("select source_system, count(*) as parties from marts.party group by 1 order by 2 desc"),
                 x="source_system", y="parties")

with tab_lookup:
    parties = q("select party_id || '  ' || party_name as label, party_id from marts.party order by party_name")
    choice = st.selectbox("Pick a party", parties["label"])
    pid = parties.loc[parties["label"] == choice, "party_id"].iloc[0]
    st.dataframe(q("select * exclude (tax_id) from marts.party where party_id = ?", [pid]), use_container_width=True)
    st.markdown("**Accounts (PARTY_ACCOUNT joined to ACCOUNT)**")
    st.dataframe(q("""select pa.relationship_role, pa.is_primary_party, a.* from marts.party_account pa
                      join marts.account a using (account_key) where pa.party_id = ? order by a.source_system""", [pid]),
                 use_container_width=True)
    st.markdown("**Same tax ID in other records (PARTY_XREF)**")
    st.dataframe(q("""select x2.* from marts.party_xref x1 join marts.party_xref x2 using (shared_tax_id_group)
                      where x1.party_id = ? and x2.party_id <> x1.party_id""", [pid]), use_container_width=True)
    st.markdown("**Every source record behind this party (lineage)**")
    st.dataframe(q("""select source_system, _source_file, source_customer_id, legacy_customer_id, account_number,
                             full_name, address_line_1, city, modified_date
                      from intermediate.int_records_resolved where party_id = ? order by modified_date desc""", [pid]),
                 use_container_width=True)

with tab_mig:
    st.subheader("Control totals: legacy customer system vs Customer Master")
    st.dataframe(q("select * from reconciliation.recon_control_totals"), use_container_width=True)
    sev = st.multiselect("Severity", ["HIGH", "MEDIUM", "LOW"], default=["HIGH", "MEDIUM"])
    st.subheader("Differences to fix or sign off before cutover")
    if sev:
        st.dataframe(q("""select * from reconciliation.recon_exceptions where severity in (select unnest(?))
                          order by case severity when 'HIGH' then 1 when 'MEDIUM' then 2 else 3 end, check_name""",
                       [sev]), use_container_width=True)
    st.subheader("Crosswalk (legacy ID to Customer ID)")
    st.dataframe(q("""select link_type, legacy_id, customer_id, link_effective_date from staging.stg_cm_xref
                      order by case link_type when 'SPLIT' then 1 when 'MERGED' then 2 when 'NEW' then 3 else 4 end,
                               customer_id"""), use_container_width=True)

with tab_cdc:
    st.subheader("Customer Master record versions (full load + CDC)")
    st.caption("Each change creates a new version; valid_to is when the next version started. D = deleted.")
    st.dataframe(q("""select customer_id, version_no, op_cd, record_origin, valid_from, valid_to,
                             full_name, customer_status, is_current_version, _source_file
                      from intermediate.int_cm_client_history
                      where customer_id in (select customer_id from intermediate.int_cm_client_history
                                            where record_origin = 'CDC')
                      order by customer_id, version_no"""), use_container_width=True)

with tab_xref:
    st.subheader("Parties that share a tax ID across records or systems")
    st.caption("Not merged. SAME_PERSON_LIKELY = same name in different systems; "
               "SAME_SOURCE_DUPLICATE = two keys in one system (often a migration issue); "
               "DIFFERENT_NAMES = check for a data error.")
    st.dataframe(q("""select * from marts.party_xref
                      order by case review_hint when 'DIFFERENT_NAMES' then 1 when 'SAME_SOURCE_DUPLICATE' then 2 else 3 end,
                               shared_tax_id_group, source_system"""), use_container_width=True)

with tab_dq:
    st.subheader("Exceptions for a data steward to review")
    st.dataframe(q("""select * from quality.dq_exceptions
                      order by case severity when 'HIGH' then 1 when 'MEDIUM' then 2 else 3 end, check_name"""),
                 use_container_width=True)
