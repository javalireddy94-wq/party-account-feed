"""
Run the whole pipeline, start to finish:

  1. pipeline/load_raw.py       landing/*.xlsx      -> raw.<source> tables (as-is)
  2. pipeline/build_staging.py  mappings/*.yml      -> dbt staging views (generated)
  3. dbt build                  staging -> PARTY, ACCOUNT, PARTY_ACCOUNT, dq_exceptions + tests
  4. pipeline/export_feed.py    feed views          -> output/actimize/*.dat

Run from the repo folder:
  python run_pipeline.py                            customer platform = new Customer Master (after cutover)
  python run_pipeline.py --customer-source legacy   customer platform = legacy system (before cutover)
"""
import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def run(title, cmd):
    print("\n=== {} ===".format(title))
    result = subprocess.run(cmd, cwd=str(ROOT))
    if result.returncode != 0:
        sys.exit("\nStopped: '{}' failed. Fix the error above and run again.".format(title))


def dbt_cmd():
    exe = Path(sys.executable).parent / ("dbt.exe" if sys.platform == "win32" else "dbt")
    return str(exe) if exe.exists() else "dbt"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--customer-source", choices=["customer_master", "legacy"], default="customer_master",
                    help="which customer system feeds PARTY / ACCOUNT / PARTY_ACCOUNT (cutover switch)")
    args = ap.parse_args()
    print("Customer platform: " + args.customer_source)

    if not any((ROOT / "landing").glob("*.xlsx")):
        run("0. Generate fake source files", [sys.executable, "data/generate_sources.py"])
    run("1. Load Excel files as-is", [sys.executable, "pipeline/load_raw.py"])
    run("2. Build staging views from mappings", [sys.executable, "pipeline/build_staging.py"])
    run("3. dbt build (models + tests)", [dbt_cmd(), "build", "--project-dir", "transform", "--profiles-dir", "transform",
                                          "--vars", "{customer_source: " + args.customer_source + "}"])
    run("4. Export Actimize-style feed", [sys.executable, "pipeline/export_feed.py", args.customer_source])
    print("\nDone. Explore the results with:  streamlit run app/streamlit_app.py   (optional)")


if __name__ == "__main__":
    main()
