"""
Suggest a mapping file for a NEW source file, so onboarding a source needs no code.

    python pipeline/suggest_mapping.py landing/WEALTH_20261215.xlsx
    python pipeline/suggest_mapping.py landing/WEALTH_20261215.xlsx --offline

What it does
  1. Reads the column headers, 5 sample rows and the distinct values of short code columns.
  2. Masks anything that looks like an SSN/tax ID or account number before it leaves your machine.
  3. Asks Claude to map each header to a standard column (pipeline/standard_columns.py),
     guess date formats and translate status/role codes, with a confidence and a reason.
     With --offline, or if no Claude credentials are set, a simple name-matching
     fallback does the same job more roughly, for free.
  4. Writes mappings/<source>.yml with approved: false.

A person must review the file and change approved to true. Until then the pipeline
loads the raw file but does not build a staging view for it (human in the loop).
"""
import argparse
import difflib
import json
import re
import sys
from datetime import datetime
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
from standard_columns import BY_NAME, CODE_COLUMNS, DATE_COLUMNS, NAMES, STANDARD_COLUMNS  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
MAPPINGS = ROOT / "mappings"
MODEL = "claude-opus-5-5"

DATE_FORMATS = ["%Y-%m-%d %H:%M:%S", "%Y-%m-%d", "%m/%d/%Y", "%m/%d/%Y %H:%M:%S", "%d-%b-%Y", "%Y%m%d", "%m-%d-%Y"]


# ---------------------------------------------------------------------------
# 1-2. Profile the file and mask sensitive values
# ---------------------------------------------------------------------------
def mask_value(v):
    """Mask SSN/TIN-like and long numeric values: keep only the last 4 digits."""
    if v is None:
        return None
    s = str(v)
    digits = re.sub(r"\D", "", s)
    if len(digits) >= 6 and len(digits) >= len(re.sub(r"\s", "", s)) * 0.6:
        keep = 4
        out, seen = [], 0
        total = len(digits)
        for ch in s:
            if ch.isdigit():
                seen += 1
                out.append(ch if seen > total - keep else "X")
            else:
                out.append(ch)
        return "".join(out)
    return s


def profile(path):
    df = pd.read_excel(path, sheet_name=0, dtype=str, keep_default_na=False, na_values=[""])
    df = df.astype(object).where(df.notna(), None)
    columns = []
    for h in df.columns:
        values = [v for v in df[h].tolist() if v is not None]
        distinct = sorted(set(values))
        columns.append({
            "header": str(h),
            "samples": [mask_value(v) for v in values[:5]],
            # short code-like columns: send every distinct value so codes can be translated
            "distinct_values": [mask_value(v) for v in distinct] if 0 < len(distinct) <= 12 else None,
            "_raw_samples": values[:20],
            "_distinct": distinct if len(distinct) <= 12 else None,
        })
    return df, columns


# ---------------------------------------------------------------------------
# 3a. Claude
# ---------------------------------------------------------------------------
def build_schema():
    std_enum = NAMES
    return {
        "type": "object",
        "properties": {
            "columns": {"type": "array", "items": {
                "type": "object",
                "properties": {
                    "standard_column": {"type": "string", "enum": std_enum},
                    "source_header": {"type": "string"},
                    "confidence": {"type": "string", "enum": ["high", "medium", "low"]},
                    "reason": {"type": "string"},
                },
                "required": ["standard_column", "source_header", "confidence", "reason"],
                "additionalProperties": False,
            }},
            "date_formats": {"type": "array", "items": {
                "type": "object",
                "properties": {
                    "standard_column": {"type": "string", "enum": DATE_COLUMNS},
                    "strptime_format": {"type": "string"},
                },
                "required": ["standard_column", "strptime_format"],
                "additionalProperties": False,
            }},
            "value_maps": {"type": "array", "items": {
                "type": "object",
                "properties": {
                    "standard_column": {"type": "string", "enum": CODE_COLUMNS},
                    "pairs": {"type": "array", "items": {
                        "type": "object",
                        "properties": {
                            "source_value": {"type": "string"},
                            "standard_value": {"type": "string"},
                        },
                        "required": ["source_value", "standard_value"],
                        "additionalProperties": False,
                    }},
                },
                "required": ["standard_column", "pairs"],
                "additionalProperties": False,
            }},
            "defaults": {"type": "array", "items": {
                "type": "object",
                "properties": {
                    "standard_column": {"type": "string", "enum": std_enum},
                    "value": {"type": "string"},
                    "reason": {"type": "string"},
                },
                "required": ["standard_column", "value", "reason"],
                "additionalProperties": False,
            }},
            "unmapped_headers": {"type": "array", "items": {"type": "string"}},
            "notes": {"type": "array", "items": {"type": "string"}},
        },
        "required": ["columns", "date_formats", "value_maps", "defaults", "unmapped_headers", "notes"],
        "additionalProperties": False,
    }


def suggest_with_claude(source_system, columns):
    import anthropic  # imported here so --offline works without the package

    catalog = [{k: c[k] for k in ("name", "kind", "required", "description", "allowed") if k in c}
               for c in STANDARD_COLUMNS]
    file_profile = [{k: c[k] for k in ("header", "samples", "distinct_values")} for c in columns]
    prompt = (
        "You are helping a bank data team onboard a new source system file into a customer (party) "
        "and account feed for AML monitoring.\n\n"
        "Map the source file's columns to our standard columns. Rules:\n"
        "- Map each standard column to at most one source header, and only to headers that exist in the file.\n"
        "- Leave out standard columns the file does not have. Never invent a header.\n"
        "- For every mapped column of kind 'date' or 'timestamp', give the Python strptime format that "
        "parses the sample values exactly as shown.\n"
        "- For every mapped column of kind 'code', translate every distinct source value to one of that "
        "column's allowed values. Use the source value exactly as written.\n"
        "- If the file has no column for a code column but the value is obvious for the whole file "
        "(for example every row is a person), you may add a default.\n"
        "- Confidence: high when name and samples both clearly fit; medium when only one does; low when it is a guess.\n"
        "- Values with X's were masked on purpose before sending; judge the format, not the digits.\n"
        "- List source headers you could not map in unmapped_headers, and anything a reviewer should check in notes.\n\n"
        "Source system: {}\n\nStandard columns:\n{}\n\nSource file profile:\n{}"
    ).format(source_system, json.dumps(catalog, indent=1), json.dumps(file_profile, indent=1))

    client = anthropic.Anthropic()
    response = client.beta.messages.create(
        model=MODEL,
        max_tokens=16000,
        betas=["server-side-fallback-2026-07-01"],
        fallbacks="default",  # if the model declines, the API retries on a fallback model
        output_config={"effort": "medium", "format": {"type": "json_schema", "schema": build_schema()}},
        messages=[{"role": "user", "content": prompt}],
    )
    if response.stop_reason == "refusal":
        raise RuntimeError("Claude declined this request")
    if response.stop_reason == "max_tokens":
        raise RuntimeError("Claude's answer was cut off (max_tokens)")
    text = next(b.text for b in response.content if b.type == "text")
    return json.loads(text), "Claude ({})".format(response.model)


# ---------------------------------------------------------------------------
# 3b. Offline fallback: synonyms + fuzzy matching + simple value rules
# ---------------------------------------------------------------------------
SYNONYMS = {
    "source_customer_id": ["cust id", "customer id", "new customer id", "customer number", "customer no", "party ref",
                           "party id", "cust no", "client id", "client no", "member id"],
    "legacy_customer_id": ["legacy id", "legacy customer id", "lgcy id", "old customer id", "prior customer id"],
    "party_type": ["cust type", "customer type", "party type", "entity type", "borrower type", "client type"],
    "full_name": ["name", "full name", "customer name", "cust full nm", "borrower name", "party name", "client name"],
    "first_name": ["first name", "first nm", "given name", "fname"],
    "last_name": ["last name", "last nm", "surname", "family name", "lname"],
    "address_line_1": ["address", "addr", "addr line 1", "street", "street address", "address line 1", "addr1"],
    "city": ["city", "town", "city town"],
    "state": ["state", "st", "state cd", "state province", "province"],
    "postal_code": ["zip", "zip code", "postal code", "zip5", "postcode"],
    "tax_id": ["ssn", "tin", "tax id", "ssn tin", "ein", "tax identification number", "taxpayer id"],
    "customer_status": ["cust status", "customer status", "active flag", "is active", "status", "client status"],
    "account_number": ["acct no", "account number", "account no", "card account", "loan id", "account id", "acct num"],
    "product_id": ["prod id", "product", "product code", "product id"],
    "sub_product_id": ["sub prod id", "sub product code", "subproduct", "sub product id"],
    "product_description": ["prod desc", "product desc", "product name", "product description"],
    "account_status": ["acct status", "account status", "loan status"],
    "relationship_role": ["ownership cd", "role", "borrower role", "relationship", "owner type"],
    "open_date": ["open dt", "open date", "origination date", "opened", "account open date"],
    "relationship_start_date": ["rel start date", "relationship start", "role start date", "eff from dt"],
    "modified_date": ["last mod dt", "last updated", "modified ts", "modified date", "update date", "last changed", "updated at"],
}

VALUE_RULES = {
    "customer_status": [("ACTIVE", ["A", "Y", "YES", "1", "TRUE", "ACTIVE", "OPEN"]),
                        ("INACTIVE", ["I", "N", "NO", "0", "FALSE", "INACTIVE", "CLOSED", "C"])],
    "account_status": [("ACTIVE", ["A", "OPEN", "ACTIVE", "CURRENT", "O", "DELINQUENT", "1"]),
                       ("INACTIVE", ["C", "CLOSED", "INACTIVE", "PAID_OFF", "PAID OFF", "0", "I"])],
    "party_type": [("INDIVIDUAL", ["I", "IND", "INDIVIDUAL", "PERSON", "P"]),
                   ("BUSINESS", ["B", "BUS", "BUSINESS", "ORG", "ORGANIZATION", "CORP", "E", "ENTITY"])],
    "relationship_role": [("PRIMARY", ["P", "PRIMARY", "OWNER", "BORROWER", "PRI"]),
                          ("JOINT", ["J", "JOINT", "JOINT OWNER", "CO-BORROWER", "CO BORROWER", "CO-OWNER"]),
                          ("AUTHORIZED_USER", ["AU", "AUTHORIZED USER", "AUTH USER"]),
                          ("GUARANTOR", ["G", "GUARANTOR"]),
                          ("TRUSTEE", ["T", "TRUSTEE"]),
                          ("POWER_OF_ATTORNEY", ["POA", "POWER OF ATTORNEY"]),
                          ("BENEFICIARY", ["B", "BENEFICIARY", "BENE"])],
}


def norm(h):
    return re.sub(r"[^a-z0-9]+", " ", h.lower()).strip()


def guess_date_format(values):
    for fmt in DATE_FORMATS:
        try:
            for v in values:
                datetime.strptime(v.strip(), fmt)
            return fmt
        except ValueError:
            continue
    return None


def suggest_offline(columns):
    candidates = []
    for col in columns:
        h = norm(col["header"])
        for std, words in SYNONYMS.items():
            best = max(difflib.SequenceMatcher(None, h, w).ratio() for w in words)
            exact = h in words
            score = 1.0 if exact else best
            if score >= 0.72:
                candidates.append((score, std, col))
    candidates.sort(key=lambda t: -t[0])

    used_std, used_hdr, out_cols = set(), set(), []
    for score, std, col in candidates:
        if std in used_std or col["header"] in used_hdr:
            continue
        used_std.add(std)
        used_hdr.add(col["header"])
        conf = "high" if score == 1.0 else ("medium" if score >= 0.85 else "low")
        out_cols.append({"standard_column": std, "source_header": col["header"], "confidence": conf,
                         "reason": "header name similarity {:.0%}".format(score)})

    by_header = {c["header"]: c for c in columns}
    date_formats, value_maps, notes = [], [], []
    for m in out_cols:
        col = by_header[m["source_header"]]
        std = m["standard_column"]
        if std in DATE_COLUMNS:
            fmt = guess_date_format(col["_raw_samples"])
            if fmt:
                date_formats.append({"standard_column": std, "strptime_format": fmt})
            else:
                notes.append("Could not guess a date format for {}".format(m["source_header"]))
        if std in CODE_COLUMNS and col["_distinct"]:
            pairs = []
            for v in col["_distinct"]:
                hit = next((target for target, words in VALUE_RULES[std] if v.strip().upper() in words), None)
                if hit:
                    pairs.append({"source_value": v, "standard_value": hit})
                else:
                    notes.append("No rule for {} value '{}' in {}".format(std, v, m["source_header"]))
            value_maps.append({"standard_column": std, "pairs": pairs})

    defaults = []
    if "party_type" not in used_std:
        defaults.append({"standard_column": "party_type", "value": "INDIVIDUAL",
                         "reason": "no customer type column found; assumed all individuals"})
    unmapped = [c["header"] for c in columns if c["header"] not in used_hdr]
    return {"columns": out_cols, "date_formats": date_formats, "value_maps": value_maps,
            "defaults": defaults, "unmapped_headers": unmapped, "notes": notes}, "offline name matching"


# ---------------------------------------------------------------------------
# 4. Check the suggestion and write the YAML
# ---------------------------------------------------------------------------
def clean_suggestion(s, headers):
    """Drop anything that points at a header the file does not have, or a value we do not allow."""
    warnings, seen = [], set()
    cols = []
    for c in s["columns"]:
        if c["source_header"] not in headers:
            warnings.append("dropped {} -> '{}' (header not in file)".format(c["standard_column"], c["source_header"]))
        elif c["standard_column"] in seen:
            warnings.append("dropped duplicate mapping for {}".format(c["standard_column"]))
        else:
            seen.add(c["standard_column"])
            cols.append(c)
    s["columns"] = cols
    s["date_formats"] = [d for d in s["date_formats"] if d["standard_column"] in seen]
    vms = []
    for vm in s["value_maps"]:
        allowed = BY_NAME[vm["standard_column"]]["allowed"]
        pairs = [p for p in vm["pairs"] if p["standard_value"] in allowed]
        if vm["standard_column"] in seen and pairs:
            vms.append({"standard_column": vm["standard_column"], "pairs": pairs})
    s["value_maps"] = vms
    s["defaults"] = [d for d in s["defaults"] if d["standard_column"] not in seen]
    s["notes"] = list(s.get("notes", [])) + warnings
    return s


def y(v):
    """Quote a string for YAML (JSON strings are valid YAML and keep Y/N as text)."""
    return json.dumps(str(v))


def to_yaml(source_system, file_name, s, engine):
    order = {n: i for i, n in enumerate(NAMES)}
    lines = [
        "# DRAFT mapping for {} suggested by {} from {} on {}.".format(
            source_system, engine, file_name, datetime.now().strftime("%Y-%m-%d %H:%M")),
        "# Review every line, fix anything wrong, then set approved: true and rerun the pipeline.",
        "",
        "source_system: {}".format(source_system),
        "approved: false",
        "approved_by: \"\"",
        "",
        "columns:   # standard column: source header      (confidence, reason)",
    ]
    for c in sorted(s["columns"], key=lambda c: order[c["standard_column"]]):
        lines.append("  {}: {}    # {}: {}".format(c["standard_column"], y(c["source_header"]),
                                                    c["confidence"].upper(), c["reason"].replace("\n", " ")))
    if s["defaults"]:
        lines += ["", "defaults:"]
        for d in s["defaults"]:
            lines.append("  {}: {}    # {}".format(d["standard_column"], d["value"], d["reason"]))
    if s["date_formats"]:
        lines += ["", "date_formats:"]
        for d in s["date_formats"]:
            lines.append("  {}: {}".format(d["standard_column"], y(d["strptime_format"])))
    if s["value_maps"]:
        lines += ["", "value_maps:"]
        for vm in s["value_maps"]:
            pairs = ", ".join("{}: {}".format(y(p["source_value"].upper()), y(p["standard_value"])) for p in vm["pairs"])
            lines.append("  {}: {{{}}}".format(vm["standard_column"], pairs))
    if s["unmapped_headers"]:
        lines += ["", "# Source headers not mapped (not needed for the party feed, or unclear):"]
        lines += ["#   - {}".format(h) for h in s["unmapped_headers"]]
    if s["notes"]:
        lines += ["", "# Reviewer notes:"]
        lines += ["#   - {}".format(n.replace("\n", " ")) for n in s["notes"]]
    return "\n".join(lines) + "\n"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("file", help="the new source Excel file, e.g. landing/WEALTH_20261215.xlsx")
    ap.add_argument("--source", help="source system name (default: taken from the file name)")
    ap.add_argument("--offline", action="store_true", help="do not call Claude; use name matching only")
    ap.add_argument("--force", action="store_true", help="overwrite an existing mapping file")
    args = ap.parse_args()

    path = Path(args.file)
    source_system = (args.source or re.sub(r"_\d{8}$", "", path.stem)).upper()
    out = MAPPINGS / (source_system.lower() + ".yml")
    if out.exists() and not args.force:
        sys.exit("{} already exists. Use --force to overwrite it.".format(out.relative_to(ROOT)))

    _, columns = profile(path)
    headers = {c["header"] for c in columns}

    suggestion, engine = None, None
    if not args.offline:
        try:
            suggestion, engine = suggest_with_claude(source_system, columns)
        except ImportError:
            print("The anthropic package is not installed; using offline matching.")
        except Exception as e:  # no credentials, no network, etc.
            if "authentication" in str(e).lower():
                print("Claude is not set up on this computer (run `ant auth login` or set ANTHROPIC_API_KEY); "
                      "using offline matching.")
            else:
                print("Claude was not available ({}: {}); using offline matching.".format(type(e).__name__, e))
    if suggestion is None:
        suggestion, engine = suggest_offline(columns)

    suggestion = clean_suggestion(suggestion, headers)
    MAPPINGS.mkdir(exist_ok=True)
    out.write_text(to_yaml(source_system, path.name, suggestion, engine))

    print("\nSuggested by {}. Wrote {}\n".format(engine, out.relative_to(ROOT)))
    print(out.read_text())
    print("Next: review the file, set approved: true, then run  python run_pipeline.py")


if __name__ == "__main__":
    main()
