"""
Convert the Excel files in landing/ into pipe-delimited text files in sqlserver/landing/.

SQL Server's BULK INSERT reads delimited text, not .xlsx. In a bank the source systems
usually send delimited text to the shared drop folder anyway; when a source only sends
Excel, an SSIS package (Excel Source -> Flat File Destination) does this same conversion.

Every value is kept exactly as text, the same way pipeline/load_raw.py reads it:
  - no type guessing (dtype=str)
  - "N/A" or "NULL" stay as text
  - empty cells stay empty

The converted files are already committed, so you only need this if you regenerate
the Excel files.  Run from the repo folder:
    python3 sqlserver/tools/xlsx_to_pipe.py
"""
import sys
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "landing"
DST = ROOT / "sqlserver" / "landing"


def main():
    DST.mkdir(parents=True, exist_ok=True)
    for path in sorted(SRC.glob("*.xlsx")):
        df = pd.read_excel(path, sheet_name=0, dtype=str, keep_default_na=False, na_values=[""])
        df = df.astype(object).where(df.notna(), None)
        lines = ["|".join(df.columns)]
        for row in df.itertuples(index=False):
            values = ["" if v is None else str(v) for v in row]
            for v in values:
                if "|" in v or "\n" in v or "\r" in v:
                    sys.exit("{}: value {!r} contains a pipe or a line break".format(path.name, v))
            lines.append("|".join(values))
        out = DST / (path.stem + ".txt")
        out.write_text("\n".join(lines) + "\n", encoding="utf-8")
        print("{:<36} -> sqlserver/landing/{:<34} {:>4} rows".format(path.name, out.name, len(df)))


if __name__ == "__main__":
    main()
