/*
  14  (Optional) Schedule the pipeline as a SQL Agent job, every day at 06:00

  This is how the same procedure usually runs in a bank: a SQL Agent job (or an enterprise
  scheduler such as Control-M or Autosys) starts it once the morning source files are on the
  NAS share. Writing the feed files out (bcp, see run_pipeline.sh) would be a second job step
  or an SSIS package that sends them to the monitoring platform's inbound folder.

  SQL Agent is enabled in docker-compose.yml (MSSQL_AGENT_ENABLED=true). Run this script once
  if you want to see the job; it is not needed for anything else.
*/
USE msdb;
GO

IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = N'PartyFeed - daily build')
    EXEC msdb.dbo.sp_delete_job @job_name = N'PartyFeed - daily build';
GO

EXEC msdb.dbo.sp_add_job
     @job_name = N'PartyFeed - daily build',
     @description = N'Load the landing folder, build PARTY / ACCOUNT / PARTY_ACCOUNT, run the controls and tests, render the feed.';

EXEC msdb.dbo.sp_add_jobstep
     @job_name = N'PartyFeed - daily build',
     @step_name = N'Run pipeline',
     @subsystem = N'TSQL',
     @database_name = N'PartyFeed',
     @command = N'DECLARE @d date = CAST(DATEADD(day, -1, GETDATE()) AS date);  -- business date = yesterday
EXEC etl.usp_run_pipeline @customer_source = ''customer_master'', @as_of_date = @d;';

EXEC msdb.dbo.sp_add_jobschedule
     @job_name = N'PartyFeed - daily build',
     @name = N'Daily 06:00',
     @freq_type = 4,            -- daily
     @freq_interval = 1,
     @active_start_time = 060000;

EXEC msdb.dbo.sp_add_jobserver @job_name = N'PartyFeed - daily build';
GO

SELECT name, enabled, date_created FROM msdb.dbo.sysjobs WHERE name = N'PartyFeed - daily build';
GO
