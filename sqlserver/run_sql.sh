#!/bin/bash
# Run one .sql file, or one query, against PartyFeed. Runs INSIDE the container:
#   docker exec partyfeed-sql bash /work/run_sql.sh scripts/onboarding/onboard_wealth.sql
#   docker exec partyfeed-sql bash /work/run_sql.sh "SELECT TOP 5 * FROM mart.party"
set -euo pipefail
SQLCMD=(/opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -d PartyFeed -b -W -s " ")
if [ -f "/work/$1" ]; then
    "${SQLCMD[@]}" -i "/work/$1"
else
    "${SQLCMD[@]}" -Q "$1"
fi
