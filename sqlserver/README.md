# Party & Account Feed: SQL Server (T-SQL) version

This is the same pipeline as the dbt + DuckDB version in the rest of this repo, rebuilt in plain
SQL Server: tables, views, stored procedures, `BULK INSERT` and `bcp`. I built it this way because
it's how this kind of AML data work usually runs inside a bank: source files land on a shared
drive, SQL Server jobs load and transform them, and a delimited feed goes out to the
monitoring platform.

It covers the same ground as the dbt version:

- raw tables loaded as-is from the source files, with file name, file date, row number and load time
- one cleaned staging view per source, and generated staging views for product systems from mapping tables
- the legacy customer system to new Customer Master migration (EXISTING, MERGED, SPLIT and NEW crosswalk links)
- daily change (CDC) files kept as effective-dated history
- `ROW_NUMBER()` to pick the one winning row (current address, latest record version, primary party per account)
- PARTY, ACCOUNT, PARTY_ACCOUNT and PARTY_XREF
- data quality exceptions, the legacy vs Customer Master reconciliation, and 40 data tests
- pipe-delimited Actimize-style feed files with a `TRAILER|<row count>` record

> **All data is synthetic.** Every SSN and tax ID starts with `000`, which is never issued. System
> names, file layouts and the feed layout are generic and made up for this project.

**Check against the dbt version:** I ran both on the same source files. The PARTY (130 rows),
ACCOUNT (151) and PARTY_ACCOUNT (173) feed files match byte for byte, both after cutover and with
the legacy system switched on, and with the WEALTH source onboarded. The data quality and
reconciliation reports also have the same rows. The only difference is that the file names show `.txt`
instead of `.xlsx`.

---

## How it maps to a real bank setup

| Here (local) | In a bank |
|---|---|
| `sqlserver/landing/` mounted into the container as `/landing` | The inbound NAS share that source systems drop files on, for example `\\fileserver\aml\inbound` |
| `etl.source_file_registry` | The interface agreement with each source team: file name pattern, which table it loads |
| `etl.usp_load_landing_folder` (folder listing + `BULK INSERT`) | An SSIS package with a Foreach Loop over the share, or a SQL Agent job step |
| Header check in `etl.usp_load_file` | The file layout validation that stops a load when a source changes its columns without telling anyone |
| `etl.load_audit`, `etl.run_log` | Load control / batch audit tables that operations checks every morning |
| `raw` → `stg` → `intermediate` → `mart` schemas | Usually a staging database and a DataMart database owned by different teams |
| `etl.mapping_*` tables | Source-to-target mapping documents, approved by data governance before anything goes live |
| `etl.run_config.customer_source` | The cutover switch, flipped once on cutover weekend after the reconciliation sign-off |
| `etl.data_test` + `etl.usp_run_tests` | Pre-release data checks; a failure stops the feed before it reaches monitoring |
| `etl.usp_run_pipeline` | The one procedure a SQL Agent job (or Control-M / Autosys) runs every morning |
| `scripts/14_sql_agent_job.sql` | The scheduled SQL Agent job itself |
| `bcp ... queryout` into `sqlserver/output/` (`/output`) | The outbound feed written to the monitoring platform's inbound folder (for example Actimize's) |
| `etl.feed_file_control` + `TRAILER` record | The manifest / control totals the receiving system checks before it loads a file |

---

## Running it on a Mac (step by step)

You need **Docker Desktop**. No Homebrew, no Python and no SQL Server tools have to be installed on
the Mac, because SQL Server and its command line tools (`sqlcmd`, `bcp`) run inside the container.

### 1. Install Docker Desktop (one time)

1. Go to <https://www.docker.com/products/docker-desktop/> and download **Docker Desktop for Mac**.
   Pick **Apple Silicon** if your Mac has an M1/M2/M3/M4 chip, **Intel** otherwise
   ( > About This Mac shows which).
2. Open the downloaded `.dmg`, drag Docker into Applications, and start Docker from Applications.
   Accept the prompts. Wait until the whale icon in the menu bar stops animating.
3. **Apple Silicon only:** SQL Server is only built for Intel chips, so Docker runs it through Rosetta.
   In Docker Desktop open **Settings → General** and make sure
   **"Use Rosetta for x86_64/amd64 emulation on Apple Silicon"** is ticked (it is on by default
   in recent versions). Click *Apply & restart* if you changed it.

### 2. Get the code (one time)

Open **Terminal** (Applications → Utilities → Terminal) and paste:

```bash
cd ~/Documents
git clone https://github.com/javalireddy94-wq/party-account-feed.git
cd party-account-feed
```

If the Mac asks to install "command line developer tools" for `git`, click *Install* and run the
`git clone` line again when it finishes. (Or download the ZIP from the GitHub page, unzip it into
Documents, and `cd ~/Documents/party-account-feed`.)

Every command below is run from this `party-account-feed` folder.

### 3. Start SQL Server

```bash
docker compose -f sqlserver/docker-compose.yml up -d
```

The first time, this downloads the SQL Server image (about 1.5 GB), so it takes a few minutes.
`docker ps` should then show a container called `partyfeed-sql`.

### 4. Create the database (one time, or whenever you want a clean rebuild)

```bash
docker exec partyfeed-sql bash /work/setup_db.sh
```

It runs `scripts/00_*.sql` to `scripts/13_*.sql` in order and ends with
`Database PartyFeed is ready.`

### 5. Run the pipeline

```bash
docker exec partyfeed-sql bash /work/run_pipeline.sh            # after cutover: new Customer Master
docker exec partyfeed-sql bash /work/run_pipeline.sh legacy     # before cutover: legacy customer system
```

A run prints the load summary (one row per file), the feed row counts, the data quality summary,
the reconciliation control totals and the data test results (`38 PASS, 2 WARN, 0 FAIL`). The files
are written to your Mac in `sqlserver/output/customer_master/` (or `.../legacy/`):

```
sqlserver/output/customer_master/actimize/PARTY_20261216.dat           pipe-delimited, header + TRAILER|130
sqlserver/output/customer_master/actimize/ACCOUNT_20261216.dat
sqlserver/output/customer_master/actimize/PARTY_ACCOUNT_20261216.dat
sqlserver/output/customer_master/dq_exceptions_20261216.csv
sqlserver/output/customer_master/recon_control_totals_20261216.csv
sqlserver/output/customer_master/recon_exceptions_20261216.csv
```

To look at one: `open sqlserver/output/customer_master/actimize/PARTY_20261216.dat` (opens in TextEdit).

The two warnings are intentional, the same as in the dbt version: a card customer sent `N/A` as a
tax ID, and a loan uses a status code (`CHARGED_OFF`) that hasn't been mapped yet. Both show up in
`dq.dq_exceptions` without blocking the feed.

### 6. Query the tables

From Terminal:

```bash
docker exec partyfeed-sql bash /work/run_sql.sh "SELECT TOP 10 * FROM mart.party"
docker exec partyfeed-sql bash /work/run_sql.sh "SELECT * FROM recon.recon_exceptions WHERE severity = 'HIGH'"
```

Or with a GUI: install **VS Code** (<https://code.visualstudio.com>) and its **SQL Server (mssql)**
extension (Azure Data Studio has been retired), then connect with:

| Setting | Value |
|---|---|
| Server | `localhost,1433` |
| Authentication | SQL Login |
| User | `sa` |
| Password | `PartyFeed_Local_2026!` (local container only, set in `docker-compose.yml`) |
| Database | `PartyFeed` |
| Trust server certificate | Yes |

### 7. Stop it

```bash
docker compose -f sqlserver/docker-compose.yml down        # stop; the database is kept
docker compose -f sqlserver/docker-compose.yml down -v     # stop and delete the database too
```

---

## What each script does

| Script | What it creates |
|---|---|
| `00_create_database.sql` | Database `PartyFeed` and the schemas `etl`, `raw`, `stg`, `intermediate`, `mart`, `dq`, `recon`, `feed` |
| `01_control_tables.sql` | Cutover switch and business date (`etl.run_config`), file registry, load audit, run log, test results, feed file manifest |
| `02_raw_tables.sql` | One raw table per file layout. Column names are the source headers and every column is `nvarchar`, plus the four audit columns |
| `03_functions.sql` | Cleaning functions: trim/upper, digits-only tax ID padded to 9, 5-digit ZIP, tax ID masking, relationship priority |
| `04_proc_load_files.sql` | `etl.usp_load_landing_folder` and `etl.usp_load_file`: list the folder, check each header, `BULK INSERT`, keep the row number, audit |
| `05_platform_views.sql` | Legacy and Customer Master staging views, CDC history (SCD type 2), current address and relationships, and the cutover switch view |
| `06_mappings.sql` | Standard layout and mapping tables, with the CARDS and LOANS mappings |
| `07_proc_build_staging.sql` | `etl.usp_build_product_staging`: validates the approved mappings and generates `stg.stg_cards`, `stg.stg_loans` and the union view |
| `08_record_views.sql` | Latest version of every record (`ROW_NUMBER()`), party key and account key |
| `09_marts.sql` | PARTY, ACCOUNT, PARTY_ACCOUNT, PARTY_XREF tables (with primary and foreign keys) and `etl.usp_build_marts` |
| `10_controls.sql` | `dq.dq_exceptions`, `recon.recon_control_totals`, `recon.recon_exceptions` and `etl.usp_build_controls` |
| `11_feeds.sql` | Feed layouts and the procedures that render the files (header, rows, trailer) |
| `12_tests.sql` | 40 data tests stored as queries that return the bad rows, and `etl.usp_run_tests` |
| `13_proc_run_pipeline.sql` | `etl.usp_run_pipeline`: the whole run in one call |
| `14_sql_agent_job.sql` | Optional: a SQL Agent job that runs the pipeline daily at 06:00 |
| `onboarding/onboard_wealth.sql` | Onboarding a new source with mapping rows only, no new code |

---

## Key design decisions (T-SQL specifics)

The business rules are the same as the dbt version (see the main [README](../README.md)). These are the
points that are specific to SQL Server.

**Files are pipe-delimited text, not Excel.** `BULK INSERT` reads delimited text. Most source systems
send delimited files anyway. When a source only sends Excel, an SSIS package converts it. The
converted files are committed in `sqlserver/landing/`. If you regenerate the Excel files, rerun
`python3 sqlserver/tools/xlsx_to_pipe.py`.

**Load as-is, with the row number.** Each file goes into a work table with an `IDENTITY` column
through a view that leaves that column out, so the rows are numbered in file order. Then they're
copied into the raw table with `_source_file`, `_file_date`, `_row_num` and `_loaded_at`. Every
PARTY value traces back to a file and a line.

**UTF-8 on Linux.** SQL Server on Linux doesn't support `CODEPAGE = '65001'` on `BULK INSERT`. The
loader keeps the bytes untouched and re-reads them through a UTF-8 collation, so names like José or
Müller arrive intact. On Windows SQL Server, `CODEPAGE = '65001'` does this in one step.

**Layout check before loading.** The header line of each file is compared with the raw table's
columns. If a source renames or adds a column, the load stops with the expected and actual
headers in `etl.load_audit` instead of loading shifted data.

**Mappings are data, and the SQL is generated.** `etl.usp_build_product_staging` reads the mapping
tables, validates them (headers exist, required columns are mapped, codes have translations,
target values are allowed, dates have a style) and writes the staging view with dynamic SQL. A
mapping with `approved = 0` is ignored. To see the generated SQL:
`docker exec partyfeed-sql bash /work/run_sql.sh "EXEC etl.usp_build_product_staging @print_sql = 1"`

**Survivorship with `FIRST_VALUE ... IGNORE NULLS`.** For each PARTY attribute, the most recently
modified record that has a value wins. SQL Server 2022 supports `IGNORE NULLS`, so this is one
window function per attribute instead of a self-join per attribute.

**Tests are rows in a table.** Each test in `etl.data_test` is a query that returns the rows breaking
a rule. `etl.usp_run_tests` counts them. A failing ERROR test stops the run before any feed file is
written, and WARN tests are only reported.

**Feed files go through a table.** The rendered lines are stored in `etl.file_line` and `bcp` writes
them out, so what was sent stays queryable, and `etl.feed_file_control` holds the row count that
matches the trailer.

---

## Onboarding a new source (WEALTH)

`WEALTH_20261215.txt` is loaded into `raw.wealth` on every run, but it has no mapping, so it doesn't
reach PARTY (`NO MAPPING` in the load summary).

```bash
docker exec partyfeed-sql bash /work/run_sql.sh scripts/onboarding/onboard_wealth.sql
docker exec partyfeed-sql bash /work/run_pipeline.sh
```

The feed goes from 130 to 142 parties. To undo it, rebuild with `setup_db.sh`.

---

## Troubleshooting

| Problem | Fix |
|---|---|
| `Cannot connect to the Docker daemon` | Docker Desktop isn't running. Start it from Applications and wait for the whale icon to settle |
| `No such container: partyfeed-sql` | Step 3 wasn't run, or the container stopped. Run `docker compose -f sqlserver/docker-compose.yml up -d` |
| `setup_db.sh` says SQL Server did not start | `docker logs partyfeed-sql` shows why. On Apple Silicon, check the Rosetta setting in step 1 |
| `port is already allocated` | Something else uses port 1433. Change `"1433:1433"` to `"1434:1433"` in `docker-compose.yml` |
| `File layout changed` | A file's header doesn't match its raw table. `SELECT * FROM etl.load_audit WHERE load_status = 'FAILED'` shows both headers |
| `Data tests failed, no feed written` | `SELECT * FROM etl.test_result WHERE status = 'FAIL'` shows which rule broke and how many rows |
