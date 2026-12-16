# How it works

A walkthrough of each step: what it does, what to look at afterwards, and how the same step
usually looks in a production AML data environment. Run the steps one at a time the first time.

```bash
cd party-account-feed
source .venv/bin/activate
```

---

## Step 0. Source files land in the drop folder

```bash
python data/generate_sources.py
```

Creates the fake files in `landing/`. There are two kinds of sources.

**The customer platform** owns customers and deposit accounts, and is mid-migration:

| File | System | Contents |
|---|---|---|
| `LEGACY_CUSTOMER_20261213` | legacy | one flat row per customer, key `LGCY_ID`, cryptic headers, `mm/dd/yyyy` dates |
| `LEGACY_ACCOUNT_REL_20261213` | legacy | customer-to-account relationships with product and role codes |
| `CM_CLIENT_20261214` | Customer Master | full load of clients, key `CUSTOMER_ID` |
| `CM_CLIENT_CDC_20261215`, `_20261216` | Customer Master | daily changes: `OP_CD` I/U/D, `CHANGE_TS`, after-image |
| `CM_ADDRESS_20261214` | Customer Master | addresses by type (RES, MAIL) with effective dates |
| `CM_RELATIONSHIP_20261214` | Customer Master | customer-to-account roles with effective dates |
| `CM_XREF_20261214` | Customer Master | crosswalk legacy ID → Customer ID with a link type |

**Product systems** each send one flat file with their own names for the same things:

| Meaning | Cards | Loans | Wealth (new) |
|---|---|---|---|
| Customer ID | `Customer Number` | `party_ref` | `ClientID` |
| Tax ID | `Tax ID` (a number, leading zeros lost) | `tin` (`000 12 3456`) | `SSN/EIN` |
| Active flag | `Active Flag` (`Y`/`N`) | `is_active` (`1`/`0`) | `Client Status` |
| Product / sub product | `Product Code` / `Sub Product Code` | `product` / `subproduct` | `Prod Cd` / `Sub Prod Cd` |
| Modified date | `Last Updated` | `modified_ts` | `Last Maint Date` |

Problems are planted on purpose so every control has something to find (see the README).

**In production:** systems export on a schedule to a shared drop folder, with the date in the file
name. File name pattern, delivery time, full vs delta, and the contact for late or bad files are
agreed in an interface agreement with each source team.

---

## Step 1. Load every file as-is

```bash
python pipeline/load_raw.py
```

Every file goes unchanged into `raw.<source>` (all values as text), with `_source_file`,
`_file_date`, `_row_num` and `_loaded_at` added. Files of the same feed stack into one table
(both CDC days land in `raw.cm_client_cdc`). `raw.load_audit` gets one row per file with row
counts and whether the source has an approved mapping.

Nothing is fixed on the way in, so the raw layer always shows exactly what a source sent.

**In production:** a scheduler job picks up each file and bulk-loads it into staging tables
(usually all `VARCHAR`), records row counts against a control total, and archives the file so it
can't be loaded twice.

---

## Step 2. Standardize the product systems with mapping files

```bash
python pipeline/build_staging.py
```

Each file in `mappings/` maps the source's headers to the standard columns in
`pipeline/standard_columns.py`, plus date formats and code translations:

```yaml
columns:
  source_customer_id: Customer Number   # standard column: header in the file
  tax_id: Tax ID
value_maps:
  customer_status: {"Y": "ACTIVE", "N": "INACTIVE"}
date_formats:
  modified_date: "%Y-%m-%d %H:%M:%S"
```

For every mapping with `approved: true` the script validates it against the raw table and writes a
dbt view (`transform/models/staging/generated/stg_cards.sql`). Every source gets the same cleaning
rules from `transform/macros/cleaning.sql`:

- trim and upper-case text, empty strings become NULL
- tax ID: digits only, padded back to 9 (Excel turns `000018451` into `18451`)
- ZIP: first 5 digits, padded (`5219` becomes `05219`)
- dates parsed with the format from the mapping
- codes translated with the value map. Anything not in the map becomes NULL and is reported.

It also generates `int_source_records`, which unions the product systems with the customer platform.

**In production:** this is the per-source standardization view layer. Keeping the mappings as
metadata (files in git, or a mapping control table) instead of hand-written views turns a new
source into a configuration change that can be reviewed and approved.

---

## Step 3. Customer platform: legacy vs Customer Master

The customer platform feeds need joins, so they have their own dbt models instead of a mapping file.

**Legacy** (`stg_legacy_customer`, `stg_legacy_account_rel` → `int_legacy_records`): one customer
file joined to one relationship file. The legacy status code `D` (dormant) doesn't exist in the
new system and is translated to INACTIVE.

**Customer Master:**

1. `stg_cm_client` puts the full load and both CDC files into one list of record versions. The full
   load counts as an insert.
2. `int_cm_client_history` orders the versions per customer and adds `valid_from` / `valid_to`
   (SCD type 2). The last version is current. If it's a `D`, the customer was deleted.
   In the data: one customer changes name twice, one is deactivated, one business is renamed, and
   one customer is inserted and deleted the next day.
3. `int_cm_address_current` picks one address per customer with `ROW_NUMBER()`: effective today,
   residential before mailing, latest effective date, address ID as the tie-breaker. Five customers
   moved on Dec 1, so their old residential address has an end date and the new one wins.
4. `int_cm_relationship_current` keeps relationships effective today. A joint owner removed on
   Nov 30 drops out.
5. `int_cm_records` joins client + address + relationships and attaches the legacy ID(s) from the
   crosswalk.

**Cutover switch** (`int_customer_platform`): picks one of the two, controlled by the dbt variable
`customer_source`:

```bash
python run_pipeline.py                              # customer_master
python run_pipeline.py --customer-source legacy     # legacy
```

Everything downstream is identical in structure either way.

**In production:** the new platform publishes entity feeds (client, address, relationship) and
changes through CDC. The DataMart team maps them into the existing customer tables so downstream
monitoring and screening don't have to change. Running both sides in parallel and switching with
a single control is what makes the cutover reversible.

---

## Step 4. Build PARTY, ACCOUNT, PARTY_ACCOUNT (dbt)

```bash
dbt build --project-dir transform --profiles-dir transform
```

1. `int_records_latest` keeps the newest version of each source record (modified date, then file
   date, then row number).
2. `int_records_resolved` assigns keys:
   - **party key** = source system + the customer ID that source sends
     (`CUSTOMER_MASTER-CUST5000012`, `CARDS-C7000003`). No ID means no key: the record is left out
     and reported as `MISSING_SOURCE_ID`.
   - **account key** = the system holding the account + account number (`DEPOSITS-1234567890`,
     `CARDS-4510...`). Deposit keys stay the same across the cutover.
3. `party`: one row per party key. For each attribute the most recently modified value wins.
   ACTIVE if any of the party's accounts is active.
4. `account`: one row per account.
5. `party_account`: one row per party per account with the role, and `is_primary_party = 'Y'` on
   exactly one party per account, picked with `ROW_NUMBER()` by relationship priority, then the
   longest-standing relationship, then party ID.
6. `party_xref`: parties that share a tax ID. Usually the same person in two systems (a deposit
   customer who also has a card). They are listed, not merged, with a review hint.
7. `dq_exceptions`: missing IDs, missing or conflicting tax IDs, unmapped codes, unreadable dates.
8. `feeds/*`: the three tables in the outbound feed layout.
9. 40 tests run alongside. A failing test stops the run. Two are set to warn because they describe
   source data issues that shouldn't block the feed.

**In production:** this is the consolidation into the DataMart's party, account and relationship
tables. Survivorship rules and relationship priorities should be documented and approved, because
they change what the monitoring platform sees.

---

## Step 5. Reconcile legacy vs Customer Master

Built from both systems on every run, whichever one the switch points to.

`recon_control_totals` puts the sign-off numbers side by side: customers, active customers,
distinct tax IDs, tax IDs on more than one record, deposit accounts, links, and crosswalk links by type.

`recon_exceptions` lists every difference with a severity:

| Check | What it means |
|---|---|
| `LEGACY_NOT_MIGRATED` (HIGH) | legacy customer with no crosswalk entry: would disappear |
| `XREF_TARGET_MISSING` (HIGH) | crosswalk points to a Customer ID that doesn't exist |
| `CUSTOMER_NOT_LINKED` (HIGH) | customer from the full load with no crosswalk entry |
| `TAX_ID_MISMATCH` (HIGH) | same customer, different tax ID: screening would use the wrong one |
| `ACCOUNT_NOT_MIGRATED` (HIGH) | legacy account with no relationship in the new system: would drop out of monitoring |
| `ACCOUNT_OWNER_MISMATCH` (HIGH) | account linked to a customer that none of its legacy owners map to |
| `NAME_` / `ADDRESS_` / `STATUS_MISMATCH` | MEDIUM if unexplained, LOW if explained (newer address, CDC change, merged duplicate) |
| `MERGE`, `SPLIT`, `NEW_IN_CUSTOMER_MASTER` (LOW) | expected changes, listed so they can be signed off |

The viewer's Migration recon tab shows both, plus the crosswalk.

**How merges and splits flow through:**
- **Merge:** two legacy records for the same person (same SSN) become one Customer ID. Their accounts
  all move to the surviving customer, and the duplicate screening record goes away (tax IDs on more
  than one record: 3 → 0).
- **Split:** one legacy record that covered two people becomes two Customer IDs. Each account has to
  go to the right person, which `ACCOUNT_OWNER_MISMATCH` checks. The second person gets screened in
  their own right (distinct tax IDs go up).

**In production:** this is the parallel-run reconciliation done before approving a source switch.
Counts are compared first, then record-level differences, then the relationships. The switch
happens only after the HIGH items are fixed at the source.

---

## Step 6. Write the feed

```bash
python pipeline/export_feed.py customer_master
```

Writes to `output/<customer source>/`:
- `actimize/PARTY_<date>.dat`, `ACCOUNT_<date>.dat`, `PARTY_ACCOUNT_<date>.dat`: pipe-delimited,
  header row, `TRAILER|<row count>` at the end
- `dq_exceptions_<date>.csv`, `recon_control_totals_<date>.csv`, `recon_exceptions_<date>.csv`

The feed layout is generic, not a vendor specification.

`python run_pipeline.py` runs steps 1 to 6 and stops at the first error.

---

## Step 7. Onboard a new product system

```bash
python pipeline/suggest_mapping.py landing/WEALTH_20261215.xlsx
```

The script profiles the new file, masks anything that looks like an SSN or account number, and
sends the headers, a few sample rows and the code values to an LLM (Anthropic API). The model
returns a structured mapping (each standard column with a header, a confidence and a reason),
date formats and code translations. Anything that points at a header the file doesn't have is
dropped. The result is written to `mappings/wealth.yml` with `approved: false`.

Review it, fix it, set `approved: true`, rerun. `--offline` skips the API and uses synonym and
fuzzy matching. It's weaker (12 of 15 columns on the wealth file), and the validation catches the
missing required columns.

The point is to speed up the first draft of the source-to-target mapping, not to skip the review.
Only headers and masked samples leave the machine, and the approval stays with a person.

---

## Glossary

| Term | Here |
|---|---|
| Raw / staging | `raw.<source>`, the file loaded as-is |
| Source-to-target mapping | `mappings/<source>.yml` for product systems; `staging/platform` models for the customer platform |
| Party key | source system + the customer ID that source sends |
| Legacy ID | the legacy system's customer ID, kept as `legacy_customer_id` |
| Crosswalk | `CM_XREF`: legacy ID → Customer ID with EXISTING / MERGED / SPLIT / NEW |
| CDC | change files with insert / update / delete after-images |
| SCD type 2 | `int_cm_client_history`: every version with valid_from / valid_to |
| Survivorship | newest non-blank value wins per attribute in `party` |
| Primary party | `is_primary_party` picked by relationship priority with `ROW_NUMBER()` |
| Cutover switch | dbt var `customer_source` |
| Parallel-run reconciliation | `recon_control_totals`, `recon_exceptions` |

## Ideas to extend it

- Apply CDC to addresses and relationships too, not only clients.
- Add date of birth and use name + date of birth as a second signal in PARTY_XREF.
- Keep history on PARTY itself (SCD type 2) so a past feed can be rebuilt for any date.
- Schedule the run and alert when HIGH reconciliation items appear.
