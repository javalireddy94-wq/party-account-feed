#!/bin/bash
# Run the whole pipeline and write the feed files. Runs INSIDE the container:
#   docker exec partyfeed-sql bash /work/run_pipeline.sh                  after cutover (Customer Master)
#   docker exec partyfeed-sql bash /work/run_pipeline.sh legacy           before cutover (legacy system)
#
#   1. EXEC etl.usp_run_pipeline   load files, build the DataMart, controls, tests, render the files
#   2. bcp                         write every rendered file to /output/<customer source>/
set -euo pipefail

SOURCE="${1:-customer_master}"
AS_OF="${2:-2026-12-16}"
SQLCMD=(/opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -d PartyFeed -b)
BCP=/opt/mssql-tools18/bin/bcp

echo "=== Pipeline: customer platform = $SOURCE, as-of date = $AS_OF ==="
# (the "Null value is eliminated by an aggregate" notices are normal SQL Server chatter, so they are hidden)
"${SQLCMD[@]}" -W -s " " -Q "EXEC etl.usp_run_pipeline @customer_source = '$SOURCE', @as_of_date = '$AS_OF';" \
    | grep -v "Null value is eliminated"

echo
echo "=== Writing files to sqlserver/output/$SOURCE/ ==="
OUT="/output/$SOURCE"
FILES=$("${SQLCMD[@]}" -h -1 -W -Q "SET NOCOUNT ON; SELECT file_name FROM etl.feed_file_control ORDER BY file_name;")
for f in $FILES; do
    mkdir -p "$OUT/$(dirname "$f")"
    "$BCP" "SELECT line_text FROM PartyFeed.etl.file_line WHERE file_name = N'$f' ORDER BY line_no" \
        queryout "$OUT/$f" -c -C 65001 -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -u > /dev/null
    echo "  $OUT/$f  ($(wc -l < "$OUT/$f") lines)"
done
echo
echo "Done."
