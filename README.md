# Party & Account Feed: multi-source consolidation and a customer system migration

I built this to model a pattern I work with in AML data: customer and account data arrives from
many source systems, every system names things differently, and all of it has to land in one
party/account model that feeds the monitoring and screening platform. On top of that, the main
customer system is being replaced, and the cutover can't change the downstream data model or
break monitoring.

The project covers both problems end to end with synthetic data:

1. **Multi-source onboarding.** Product systems (cards, loans, wealth) drop Excel files with their own
   column names. Each file is loaded as-is, standardized through a small YAML mapping file instead of
   new SQL, and consolidated into PARTY, ACCOUNT and PARTY_ACCOUNT.
2. **Customer system migration.** A legacy customer system is being replaced by a new Customer
   Master. A cutover switch builds the same PARTY/ACCOUNT/PARTY_ACCOUNT tables from either system,
   a crosswalk handles existing, merged, split and new customers, CDC files keep the new system in
   sync, and a reconciliation report shows what has to be fixed before sign-off.

> **SQL Server version:** the same pipeline is also built in plain T-SQL (tables, views, stored
> procedures, `BULK INSERT`, `bcp`, an optional SQL Agent job) in [`sqlserver/`](sqlserver/README.md),
> with Docker run steps for a Mac. Its feed files match this version byte for byte.

> **All data is synthetic** (Python + Faker). Every SSN and tax ID starts with `000`, which is never
> issued. System names, file layouts and the feed layout are generic and made up for this project.

## Architecture

```mermaid
flowchart LR
    subgraph landing["landing/ (shared drop folder)"]
      L1["LEGACY_CUSTOMER<br/>LEGACY_ACCOUNT_REL"]
      L2["CM_CLIENT + CDC<br/>CM_ADDRESS<br/>CM_RELATIONSHIP<br/>CM_XREF"]
      L3["CARDS, LOANS,<br/>WEALTH"]
    end
    landing -->|load_raw.py<br/>as-is| R["raw.* tables"]
    R --> P1["legacy models"]
    R --> P2["Customer Master models<br/>CDC history, current address,<br/>current relationships"]
    M["mappings/*.yml"] -->|build_staging.py| S["stg_cards, stg_loans ..."]
    R --> S
    P1 & P2 --> SW{"cutover switch"}
    SW --> U["int_source_records"]
    S --> U
    U --> PARTY & ACCOUNT & PA["PARTY_ACCOUNT"]
    PARTY --> X["PARTY_XREF"]
    P1 & P2 --> REC["recon_control_totals<br/>recon_exceptions"]
    PARTY & ACCOUNT & PA --> F["feed files (.dat)"]
```

| Layer | Where | What it does |
|---|---|---|
| Landing | `landing/` | Source files as the systems send them |
| Raw | `pipeline/load_raw.py` | Loads every file unchanged, all values as text, plus file name, file date, row number and load time |
| Product-system staging | `mappings/*.yml` + `pipeline/build_staging.py` | Generates one dbt view per approved mapping; same cleaning rules for every source |
| Customer platform | `staging/platform`, `intermediate/int_cm_*`, `int_legacy_records` | Legacy and Customer Master feeds, CDC history, current address and relationships, cutover switch |
| DataMart | `marts/` | PARTY, ACCOUNT, PARTY_ACCOUNT, PARTY_XREF |
| Controls | `quality/`, `reconciliation/` | Data quality issues and legacy-vs-new reconciliation |
| Feed | `pipeline/export_feed.py` | Pipe-delimited PARTY, ACCOUNT, PARTY_ACCOUNT files with a `TRAILER|<row count>` record |
| Onboarding helper | `pipeline/suggest_mapping.py` | Drafts a mapping file for a new source using an LLM, for a person to review and approve |

## Running it

Python 3.9 or newer.

```bash
git clone https://github.com/javalireddy94-wq/party-account-feed.git
cd party-account-feed
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

python run_pipeline.py                              # after cutover: new Customer Master
python run_pipeline.py --customer-source legacy     # before cutover: legacy customer system

streamlit run app/streamlit_app.py                  # viewer
```

A run prints the load summary, the dbt results (28 models, 40 tests: `PASS=66 WARN=2`), the feed
row counts, the data quality summary and the reconciliation totals. Outputs go to
`output/<customer source>/`.

The two warnings are intentional: a card customer sent `N/A` as a tax ID, and a loan uses a status
code (`CHARGED_OFF`) that hasn't been mapped yet. Both show up in `dq_exceptions` without blocking the feed.

## Key design decisions

**Party key = source system + the ID that source sends.** The Customer Master sends the new
`CUSTOMER_ID` (`CUSTOMER_MASTER-CUST5000012`); cards, loans and wealth send their own IDs
(`CARDS-C7000003`). The legacy ID stays on PARTY as `legacy_customer_id` for traceability, never as
the key. I don't merge people across systems on a guess. Parties that share a tax ID are listed in
PARTY_XREF with a review hint instead.

**The DataMart structure doesn't change at cutover.** `int_customer_platform` is the only place
that knows which customer system is active. PARTY, ACCOUNT, PARTY_ACCOUNT and the feed have the same
columns either way. Deposit accounts are keyed by the system that holds them (`DEPOSITS-<number>`),
so their keys don't move when the customer system changes.

**Crosswalk with four link types.**

| Link type | Meaning | In the data |
|---|---|---|
| EXISTING | one legacy ID → one Customer ID | most customers |
| MERGED | several legacy IDs for the same person → one Customer ID | 3 people had duplicate legacy records |
| SPLIT | one legacy record that covered two people → two Customer IDs | 2 joint customers |
| NEW | no legacy record | 3 customers created in the new system |

**CDC with effective dating.** The Customer Master sends a full load, then daily change files with
`OP_CD` I/U/D and an after-image of the record. `int_cm_client_history` keeps every version with
`valid_from`/`valid_to` (SCD type 2). The current version wins, and a D removes the customer.

**`ROW_NUMBER()` for the "one winning row" problems:**
- current address: effective on the as-of date, residential before mailing, latest effective date, address ID tie-break
- primary party per account: relationship priority (owner → joint → trustee → guarantor → POA →
  authorized user → beneficiary), longest-standing relationship, party ID tie-break
- latest record version for snapshot files: modified date, then file date, then row number

**Config-driven mappings for flat sources.** Adding a product system means writing one YAML file
(`their header → standard column`, date formats, code translations) and setting `approved: true`.
The mapping is validated before any SQL is generated. Wrong headers, missing required columns,
unquoted `Y`/`N` codes and unknown target values all stop the run with a clear message.

## Migration reconciliation results

Control totals from `reconciliation.recon_control_totals`:

| Metric | Legacy | Customer Master | Diff |
|---|---|---|---|
| Customers | 55 | 56 | +1 |
| Distinct tax IDs (people and businesses screened) | 52 | 56 | +4 |
| Tax IDs on more than one customer record | 3 | 0 | -3 |
| Deposit accounts | 84 | 83 | -1 |
| Customer-to-account links | 96 | 95 | -1 |

What the reconciliation catches (`reconciliation.recon_exceptions`):

| Severity | Check | Found |
|---|---|---|
| HIGH | Legacy customer not migrated (no crosswalk entry) | 2 |
| HIGH | Crosswalk points to a Customer ID that doesn't exist | 1 |
| HIGH | Customer in the full load with no crosswalk entry | 1 |
| HIGH | Tax ID differs between systems | 1 |
| HIGH | Legacy account with no relationship in the new system | 4 |
| HIGH | Account linked to a customer that doesn't come from its legacy owners | 2 |
| MEDIUM | Name, address or status differs with no explanation | 4 |
| LOW | Expected and explained: merges, splits, new customers, newer address or a CDC change | 24 |

Every HIGH item is a customer or account that would be lost, duplicated or linked to the wrong person
after cutover. That leads to missed monitoring or extra screening alerts. Those have to be zero
before the switch is approved.

## Data quality controls

- Approval gate: a mapping with `approved: false` is never used.
- 40 dbt tests: unique and not-null keys, allowed values, relationships between PARTY, ACCOUNT and
  PARTY_ACCOUNT, exactly one primary party per account, exactly one current version per customer,
  no duplicate crosswalk links, no record lost between layers, no SSN inside a party key.
- Tax IDs are masked (`XXX-XX-1234`) in exception reports, PARTY_XREF and the viewer.
- Lineage: every record keeps its source file and row number, so any PARTY value traces back to an Excel row.
- Feed files end with a `TRAILER|<row count>` control record.

## Onboarding a new source (WEALTH)

`landing/WEALTH_20261215.xlsx` is loaded into `raw.wealth` but has no mapping yet, so it doesn't reach PARTY.

```bash
python pipeline/suggest_mapping.py landing/WEALTH_20261215.xlsx            # LLM-assisted draft
python pipeline/suggest_mapping.py landing/WEALTH_20261215.xlsx --offline  # name matching only
```

The script profiles the file (headers, a few sample rows, distinct values of code columns), masks
anything that looks like an SSN or account number, and asks the model (Anthropic API,
`claude-opus-5-5`) to map each header to a standard column with a confidence and a reason. It also
proposes date formats and code translations. The output is `mappings/wealth.yml` with
`approved: false`. The offline mode uses synonym and fuzzy matching. On this file it finds 12 of 15
columns and misses the account number, account status and modified date, which the validation then flags.

Review the draft (or compare with `docs/wealth_mapping_reviewed.yml`), set `approved: true`, and rerun.
API access: `ant auth login` or `export ANTHROPIC_API_KEY=...`.

## Project layout

```
landing/                       fake source files
data/generate_sources.py       generates them (including the planted problems)
mappings/                      one YAML mapping per product system
pipeline/
  load_raw.py                  files -> raw tables, as-is
  build_staging.py             mappings -> generated dbt staging views + union
  export_feed.py               feed files, DQ and reconciliation CSVs
  suggest_mapping.py           draft mapping for a new source
  standard_columns.py          the standard layout
transform/                     dbt project
  models/staging/platform/     legacy and Customer Master feeds
  models/intermediate/         CDC history, current address/relationships, cutover switch, union
  models/marts/                PARTY, ACCOUNT, PARTY_ACCOUNT, PARTY_XREF
  models/reconciliation/       legacy vs Customer Master
  models/quality/              dq_exceptions
  models/feeds/                feed layouts
app/streamlit_app.py           viewer
docs/HOW_IT_WORKS.md           step-by-step walkthrough
run_pipeline.py                runs everything
```

See [docs/HOW_IT_WORKS.md](docs/HOW_IT_WORKS.md) for a step-by-step walkthrough of each layer.
