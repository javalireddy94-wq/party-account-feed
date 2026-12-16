"""
Step 2: turn each APPROVED mapping file into a dbt staging view.

  mappings/cards.yml  ->  transform/models/staging/generated/stg_cards.sql

Each generated view renames the source columns to the standard names and applies
the same cleaning rules (macros/cleaning.sql) to every source. It also writes:

  transform/models/staging/generated/_sources.yml       the raw tables dbt reads
  transform/models/intermediate/int_source_records.sql  UNION ALL of every stg_ view plus the
                                                        customer platform (int_customer_platform)

Adding a new source therefore needs no SQL: drop the Excel file in landing/,
write (or draft with suggest_mapping.py) mappings/<source>.yml, set approved: true, rerun.

Mappings with approved: false are skipped and listed so nobody forgets them.
"""
import json
import sys
from pathlib import Path

import duckdb
import yaml

sys.path.insert(0, str(Path(__file__).resolve().parent))
from standard_columns import BY_NAME, CODE_COLUMNS, DATE_COLUMNS, NAMES, REQUIRED  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
MAPPINGS = ROOT / "mappings"
DB_PATH = ROOT / "party_feed.duckdb"
GEN_DIR = ROOT / "transform" / "models" / "staging" / "generated"
UNION_MODEL = ROOT / "transform" / "models" / "intermediate" / "int_source_records.sql"

AUDIT_COLS = ["_source_file", "_file_date", "_row_num", "_loaded_at"]


class MappingError(Exception):
    pass


def raw_columns(source_key):
    """Column headers of raw.<source_key>, or None if the DB or table is missing."""
    if not DB_PATH.exists():
        return None
    con = duckdb.connect(str(DB_PATH), read_only=True)
    try:
        rows = con.execute(
            "select column_name from information_schema.columns "
            "where table_schema = 'raw' and table_name = ? order by ordinal_position",
            [source_key],
        ).fetchall()
    finally:
        con.close()
    return [r[0] for r in rows] or None


def validate(source_key, cfg):
    problems = []
    cols = cfg.get("columns") or {}
    defaults = cfg.get("defaults") or {}
    if not cfg.get("source_system"):
        problems.append("source_system is missing")

    for std in cols:
        if std not in BY_NAME:
            problems.append("'{}' is not a standard column. Allowed: {}".format(std, ", ".join(NAMES)))
    for std in REQUIRED:
        if std not in cols:
            problems.append("required column '{}' is not mapped".format(std))
    if not any(c in cols for c in ("full_name", "last_name")):
        problems.append("map either full_name or first_name/last_name")

    headers = raw_columns(source_key)
    if headers is not None:
        for std, header in cols.items():
            if header not in headers:
                problems.append("'{}' is mapped to header '{}', which is not in raw.{}".format(std, header, source_key))

    for std in DATE_COLUMNS:
        if std in cols and std not in (cfg.get("date_formats") or {}):
            problems.append("'{}' needs a date_formats entry, e.g. \"%m/%d/%Y\"".format(std))

    for std, vmap in (cfg.get("value_maps") or {}).items():
        if std not in CODE_COLUMNS:
            problems.append("value_maps.{}: only code columns take a value map ({})".format(std, ", ".join(CODE_COLUMNS)))
            continue
        allowed = BY_NAME[std]["allowed"]
        for k, v in (vmap or {}).items():
            if isinstance(k, bool) or isinstance(v, bool):
                problems.append("value_maps.{}: put quotes around codes like \"Y\"/\"N\" (YAML read one as true/false)".format(std))
            elif v not in allowed:
                problems.append("value_maps.{}: '{}' is not allowed. Use one of {}".format(std, v, allowed))
    for std in CODE_COLUMNS:
        if std in cols and std not in (cfg.get("value_maps") or {}):
            problems.append("'{}' is mapped but has no value_maps entry".format(std))
    for std, v in defaults.items():
        if std not in BY_NAME:
            problems.append("defaults.{} is not a standard column".format(std))
        elif std in cols:
            problems.append("defaults.{}: column is already mapped, remove one".format(std))
        elif BY_NAME[std]["kind"] == "code" and v not in BY_NAME[std]["allowed"]:
            problems.append("defaults.{}: '{}' is not allowed".format(std, v))
    if problems:
        raise MappingError("\n".join("    - " + p for p in problems))


def q(header):
    """Quote a source header so spaces and slashes are safe in SQL."""
    return '"' + header.replace('"', '""') + '"'


def sql_literal(value):
    return "'" + str(value).replace("'", "''") + "'"


def column_expr(std, cfg):
    cols = cfg.get("columns") or {}
    defaults = cfg.get("defaults") or {}
    kind = BY_NAME[std]["kind"]

    if std not in cols:
        if std in defaults:
            return sql_literal(defaults[std])
        if std == "full_name" and "last_name" in cols:
            first = "coalesce({{ clean_text('%s') }} || ' ', '')" % q(cols["first_name"]) if "first_name" in cols else "''"
            return "nullif(trim(%s || coalesce({{ clean_text('%s') }}, '')), '')" % (first, q(cols["last_name"]))
        cast = {"date": "date", "timestamp": "timestamp"}.get(kind, "varchar")
        return "cast(null as {})".format(cast)

    col = q(cols[std])
    if kind in ("id", "text"):
        return "{{ clean_text('%s') }}" % col
    if kind == "tax_id":
        return "{{ clean_tax_id('%s') }}" % col
    if kind == "zip":
        return "{{ clean_zip('%s') }}" % col
    if kind == "timestamp":
        return "{{ parse_timestamp('%s', '%s') }}" % (col, cfg["date_formats"][std])
    if kind == "date":
        return "cast({{ parse_timestamp('%s', '%s') }} as date)" % (col, cfg["date_formats"][std])
    if kind == "code":
        vmap = {str(k): str(v) for k, v in cfg["value_maps"][std].items()}
        return "{{ map_values('%s', %s) }}" % (col, json.dumps(vmap))
    raise ValueError(kind)


def build_model(source_key, cfg, mapping_file):
    cols = cfg.get("columns") or {}
    lines = [
        "-- GENERATED by pipeline/build_staging.py from mappings/{}. Do not edit by hand:".format(mapping_file),
        "-- change the mapping file and rerun the pipeline instead.",
        "",
        "with src as (",
        "    select * from {{ source('raw', '%s') }}" % source_key,
        ")",
        "",
        "select",
        "    {} as source_system,".format(sql_literal(cfg["source_system"])),
    ]
    for c in AUDIT_COLS:
        lines.append("    {},".format(c))
    for std in NAMES:
        lines.append("    {} as {},".format(column_expr(std, cfg), std))
    # Keep the untouched source value next to every translated or parsed column,
    # so dq_exceptions can show what did not translate.
    raw_keep = [s for s in NAMES if s in cols and BY_NAME[s]["kind"] in ("code", "date", "timestamp", "tax_id")]
    for std in raw_keep:
        lines.append("    {} as {}_raw,".format(q(cols[std]), std))
    lines[-1] = lines[-1].rstrip(",")
    lines += ["from src", ""]
    return "\n".join(lines)


def main():
    GEN_DIR.mkdir(parents=True, exist_ok=True)
    for old in GEN_DIR.glob("*"):
        old.unlink()

    built, skipped, failed = [], [], []
    for path in sorted(MAPPINGS.glob("*.yml")):
        source_key = path.stem
        with open(path) as f:
            cfg = yaml.safe_load(f) or {}
        if cfg.get("approved") is not True:
            skipped.append(path.name)
            continue
        try:
            validate(source_key, cfg)
        except MappingError as e:
            failed.append((path.name, str(e)))
            continue
        (GEN_DIR / "stg_{}.sql".format(source_key)).write_text(build_model(source_key, cfg, path.name))
        built.append((source_key, cfg))

    if failed:
        for name, msg in failed:
            print("MAPPING ERROR in mappings/{}:\n{}".format(name, msg))
        sys.exit(1)

    # Sources file: only the raw tables that have an approved mapping
    sources = {"version": 2, "sources": [{
        "name": "raw",
        "schema": "raw",
        "description": "Excel files from landing/, loaded as-is by pipeline/load_raw.py",
        "tables": [{"name": k, "description": "Raw {} file(s), every value as text".format(c["source_system"])}
                   for k, c in built],
    }]}
    header = "# GENERATED by pipeline/build_staging.py. Do not edit by hand.\n"
    (GEN_DIR / "_sources.yml").write_text(header + yaml.safe_dump(sources, sort_keys=False))

    # One union of every source, in the standard layout
    raw_cols = sorted({"{}_raw".format(s) for _, c in built for s in (c.get("columns") or {})
                       if BY_NAME[s]["kind"] in ("code", "date", "timestamp", "tax_id")})
    all_cols = ["source_system"] + AUDIT_COLS + NAMES + raw_cols
    parts = []
    for k, c in built:
        have = {"{}_raw".format(s) for s in (c.get("columns") or {})
                if BY_NAME[s]["kind"] in ("code", "date", "timestamp", "tax_id")}
        select_cols = [col if (col not in raw_cols or col in have) else "cast(null as varchar) as " + col
                       for col in all_cols]
        parts.append("select\n    " + ",\n    ".join(select_cols) + "\nfrom {{ ref('stg_%s') }}" % k)
    # The customer platform (legacy system or new Customer Master, chosen by the cutover switch)
    # is built by its own dbt models because its feeds need joins. It already has the standard layout.
    platform_cols = [col if col not in raw_cols else "cast(null as varchar) as " + col for col in all_cols]
    parts.append("select\n    " + ",\n    ".join(platform_cols) + "\nfrom {{ ref('int_customer_platform') }}")
    union_sql = ("-- GENERATED by pipeline/build_staging.py: the customer platform plus every approved\n"
                 "-- product-system mapping, in one standard layout.\n\n"
                 + "\n\nunion all\n\n".join(parts) + "\n")
    UNION_MODEL.write_text(union_sql)

    print("Built staging views: " + ", ".join("stg_" + k for k, _ in built))
    if skipped:
        print("Skipped (approved is not true): " + ", ".join(skipped))


if __name__ == "__main__":
    main()
