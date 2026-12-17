/*
  00  Database and schemas

  One database, one schema per layer, the same layers as the dbt version:

    etl           control tables, configuration, mappings, stored procedures, run log
    raw           files loaded as-is (every value is text)
    stg           one cleaned view per source file layout
    intermediate  CDC history, current address / relationships, cutover switch, union of all sources
    mart          PARTY, ACCOUNT, PARTY_ACCOUNT, PARTY_XREF (tables)
    dq            data quality exceptions
    recon         legacy vs Customer Master reconciliation
    feed          outbound feed layouts

  In a bank these would usually be split across a staging database and a DataMart database
  owned by different teams. One database keeps the local setup simple.
*/
IF DB_ID(N'PartyFeed') IS NULL
    CREATE DATABASE PartyFeed;
GO

USE PartyFeed;
GO

IF SCHEMA_ID(N'etl')          IS NULL EXEC (N'CREATE SCHEMA etl');
IF SCHEMA_ID(N'raw')          IS NULL EXEC (N'CREATE SCHEMA raw');
IF SCHEMA_ID(N'stg')          IS NULL EXEC (N'CREATE SCHEMA stg');
IF SCHEMA_ID(N'intermediate') IS NULL EXEC (N'CREATE SCHEMA intermediate');
IF SCHEMA_ID(N'mart')         IS NULL EXEC (N'CREATE SCHEMA mart');
IF SCHEMA_ID(N'dq')           IS NULL EXEC (N'CREATE SCHEMA dq');
IF SCHEMA_ID(N'recon')        IS NULL EXEC (N'CREATE SCHEMA recon');
IF SCHEMA_ID(N'feed')         IS NULL EXEC (N'CREATE SCHEMA feed');
GO
