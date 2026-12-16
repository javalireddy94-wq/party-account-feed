"""
Step 4: write the Actimize-style feed files and a data quality report to output/.

  output/<customer source>/actimize/PARTY_<date>.dat           pipe-delimited, header + trailer row
  output/<customer source>/actimize/ACCOUNT_<date>.dat
  output/<customer source>/actimize/PARTY_ACCOUNT_<date>.dat
  output/<customer source>/dq_exceptions_<date>.csv            data quality issues to review
  output/<customer source>/recon_control_totals_<date>.csv     legacy vs Customer Master sign-off numbers
  output/<customer source>/recon_exceptions_<date>.csv         legacy vs Customer Master differences

The trailer row (TRAILER|<row count>) lets the receiving system check that the
whole file arrived, a common control on bank file feeds.

The layout is generic and illustrative, not a vendor specification.
"""
import csv
import sys
from datetime import date
from pathlib import Path

import duckdb

ROOT = Path(__file__).resolve().parents[1]
DB_PATH = ROOT / "party_feed.duckdb"
OUT = ROOT / "output"

FEEDS = {
    "PARTY": "feeds.feed_actimize_party",
    "ACCOUNT": "feeds.feed_actimize_account",
    "PARTY_ACCOUNT": "feeds.feed_actimize_party_account",
}


def write_dat(con, view, path):
    cur = con.execute("select * from {} order by 1, 2".format(view))
    header = [d[0].upper() for d in cur.description]
    rows = cur.fetchall()
    with open(path, "w", newline="") as f:
        w = csv.writer(f, delimiter="|", lineterminator="\n")
        w.writerow(header)
        for r in rows:
            w.writerow(["" if v is None else v for v in r])
        w.writerow(["TRAILER", len(rows)])
    return len(rows)


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "customer_master"
    run_date = date.today().strftime("%Y%m%d")
    out = OUT / mode
    (out / "actimize").mkdir(parents=True, exist_ok=True)
    con = duckdb.connect(str(DB_PATH), read_only=True)
    try:
        print("Feed files:")
        for name, view in FEEDS.items():
            path = out / "actimize" / "{}_{}.dat".format(name, run_date)
            n = write_dat(con, view, path)
            print("  {:<60} {:>5} rows".format(str(path.relative_to(ROOT)), n))

        dq_path = out / "dq_exceptions_{}.csv".format(run_date)
        con.execute("copy (select * from quality.dq_exceptions order by severity, check_name) to '{}' (header)".format(dq_path))
        print("\nData quality exceptions ({}):".format(dq_path.relative_to(ROOT)))
        for check, sev, n in con.execute(
                "select check_name, severity, count(*) from quality.dq_exceptions group by 1, 2 "
                "order by case severity when 'HIGH' then 1 when 'MEDIUM' then 2 else 3 end, 1").fetchall():
            print("  {:<6} {:<24} {:>3}".format(sev, check, n))

        for name in ("recon_control_totals", "recon_exceptions"):
            path = out / "{}_{}.csv".format(name, run_date)
            con.execute("copy (select * from reconciliation.{}) to '{}' (header)".format(name, path))
        print("\nLegacy vs Customer Master control totals ({}):".format(
            (out / "recon_control_totals_{}.csv".format(run_date)).relative_to(ROOT)))
        for metric, lv, nv, diff, _ in con.execute("select * from reconciliation.recon_control_totals").fetchall():
            print("  {:<70} {:>6} {:>6} {:>+5}".format(metric, lv, nv, diff))
        print("\nLegacy vs Customer Master exceptions:")
        for sev, n in con.execute(
                "select severity, count(*) from reconciliation.recon_exceptions group by 1 "
                "order by case severity when 'HIGH' then 1 when 'MEDIUM' then 2 else 3 end").fetchall():
            print("  {:<6} {:>3}".format(sev, n))
    finally:
        con.close()


if __name__ == "__main__":
    main()
