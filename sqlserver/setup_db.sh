#!/bin/bash
# Create the PartyFeed database and every object in it, by running scripts/00_*.sql ... 13_*.sql in order.
# Runs INSIDE the container:
#   docker exec partyfeed-sql bash /work/setup_db.sh
# Safe to run again: it rebuilds everything from scratch (the source files are not touched).
set -euo pipefail

SQLCMD=(/opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -b)

echo "Waiting for SQL Server to accept connections..."
for i in $(seq 1 60); do
    if "${SQLCMD[@]}" -Q "SELECT 1" > /dev/null 2>&1; then break; fi
    if [ "$i" -eq 60 ]; then echo "SQL Server did not start. Check: docker logs partyfeed-sql"; exit 1; fi
    sleep 2
done

for f in /work/scripts/[0-1][0-9]_*.sql; do
    case "$(basename "$f")" in 14_*) continue ;; esac   # the SQL Agent job is optional
    echo "  running $(basename "$f")"
    "${SQLCMD[@]}" -i "$f" > /tmp/setup_out.txt 2>&1 || { cat /tmp/setup_out.txt; echo "Stopped: $(basename "$f") failed."; exit 1; }
done
echo "Database PartyFeed is ready. Next: docker exec partyfeed-sql bash /work/run_pipeline.sh"
