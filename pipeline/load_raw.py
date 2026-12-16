"""
Step 1: load every Excel file in landing/ into DuckDB AS-IS.

  landing/CARDS_20261215.xlsx  ->  raw.cards
  landing/CORE_BANKING_2026121{4,5}.xlsx  ->  raw.core_banking (both days stacked)

Nothing is renamed or cleaned here. Every value is stored as text exactly as it
came out of Excel, plus four audit columns:
  _source_file   which file the row came from
  _file_date     the date in the file name
  _row_num       row number inside the file
  _loaded_at     when this load ran

A full reload every run, so running it twice gives the same result.
It also writes raw.load_audit: one row per file, with row counts and whether
the source has an approved mapping yet.
"""
import re
import sys
from datetime import datetime
from pathlib import Path

import duckdb
import pandas as pd
import yaml

ROOT = Path(__file__).resolve().parents[1]
LANDING = ROOT / "landing"
MAPPINGS = ROOT / "mappings"
DB_PATH = ROOT / "party_feed.duckdb"

FILE_NAME = re.compile(r"^(?P<source>[A-Za-z0-9_]+?)_(?P<date>\d{8})$")


PLATFORM_PREFIXES = ("legacy_", "cm_")


def mapping_status(source_key):
    if source_key.startswith(PLATFORM_PREFIXES):
        return "PLATFORM FEED (dbt models)"
    path = MAPPINGS / (source_key + ".yml")
    if not path.exists():
        return "NO MAPPING"
    with open(path) as f:
        cfg = yaml.safe_load(f) or {}
    return "APPROVED" if cfg.get("approved") is True else "DRAFT (not approved)"


def read_file(path):
    # dtype=str keeps every value as text, which is what "load as-is" means
    # keep_default_na=False: text like "N/A" or "NULL" stays as text instead of becoming blank
    df = pd.read_excel(path, sheet_name=0, dtype=str, keep_default_na=False, na_values=[""])
    df = df.astype(object).where(df.notna(), None)
    return df


def main():
    files = sorted(LANDING.glob("*.xlsx"))
    if not files:
        sys.exit("No .xlsx files in landing/. Run: python data/generate_sources.py")

    loaded_at = datetime.now().replace(microsecond=0)
    by_source = {}
    audit = []
    for path in files:
        m = FILE_NAME.match(path.stem)
        if not m:
            print("SKIP  {}  (name must look like SOURCE_YYYYMMDD.xlsx)".format(path.name))
            continue
        source_key = m.group("source").lower()
        df = read_file(path)
        df["_source_file"] = path.name
        df["_file_date"] = m.group("date")
        df["_row_num"] = [str(i) for i in range(1, len(df) + 1)]
        df["_loaded_at"] = loaded_at
        by_source.setdefault(source_key, []).append(df)
        audit.append({
            "source_key": source_key,
            "file_name": path.name,
            "file_date": m.group("date"),
            "row_count": len(df),
            "column_count": len(df.columns) - 4,
            "mapping_status": mapping_status(source_key),
            "loaded_at": loaded_at,
        })

    con = duckdb.connect(str(DB_PATH))
    try:
        con.execute("create schema if not exists raw")
        for source_key, frames in by_source.items():
            combined = pd.concat(frames, ignore_index=True, sort=False)  # stacks days, union by column name
            con.register("incoming", combined)
            con.execute('create or replace table raw."{}" as select * from incoming'.format(source_key))
            con.unregister("incoming")
        audit_df = pd.DataFrame(audit)
        con.register("audit_df", audit_df)
        con.execute("create or replace table raw.load_audit as select * from audit_df")
    finally:
        con.close()

    print("\nLoaded into {} (schema raw):".format(DB_PATH.name))
    print("  {:<34} {:<22} {:>5} {:>5}  {}".format("file", "raw table", "rows", "cols", "mapping"))
    for a in audit:
        print("  {:<34} raw.{:<18} {:>5} {:>5}  {}".format(
            a["file_name"], a["source_key"], a["row_count"], a["column_count"], a["mapping_status"]))


if __name__ == "__main__":
    main()
