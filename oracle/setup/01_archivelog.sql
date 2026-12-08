-- Writes archived redo logs to a plain directory on the data volume.
--
-- Run as SYSDBA in the CDB root. No restart is needed: the Free lite image already runs in
-- ARCHIVELOG mode, and changing the archive destination takes effect immediately.
-- Before running, create the archive directory on the volume:
--   docker exec oracle mkdir -p /opt/oracle/oradata/arch
--
-- Archive logs go to a plain directory rather than the fast recovery area because the Free
-- image has no RMAN. Files in the recovery area are counted against a size limit using
-- Oracle's own records, and only RMAN can update those records after a file is deleted.
-- A plain directory has no such limit, so old files can be removed safely by hand
-- (see "Archive log housekeeping" in oracle/README.md).

ALTER SESSION SET CONTAINER = CDB$ROOT;

-- Expect ARCHIVELOG. If it shows NOARCHIVELOG, run the block at the end of this file first.
SELECT log_mode FROM v$database;

-- Archive destination on the data volume, so archive logs survive the container.
-- SCOPE = BOTH applies it now and keeps it after restarts.
ALTER SYSTEM SET log_archive_dest_1 = 'LOCATION=/opt/oracle/oradata/arch' SCOPE = BOTH;

-- Force a log switch, then check the new archive log landed in the directory.
-- This proves archiving works now, instead of finding out when a redo log first fills.
ALTER SYSTEM SWITCH LOGFILE;
SELECT sequence#, name, completion_time
  FROM v$archived_log
 ORDER BY completion_time DESC
 FETCH FIRST 3 ROWS ONLY;
--- Expect a file like /opt/oracle/oradata/arch/1_1_1247059233.dbf

EXIT;
/*
 * Only if log_mode shows NOARCHIVELOG.
 *
 * Archive log mode can only be changed while the database is mounted but not open, so it
 * needs a restart. On a real database that means a maintenance window agreed with the DBAs.
 * After the restart, the pluggable database may stay MOUNTED unless its open state was saved,
 * so it is opened and its state saved for future restarts.

SHUTDOWN IMMEDIATE
STARTUP MOUNT
ALTER DATABASE ARCHIVELOG;
ALTER DATABASE OPEN;
ALTER PLUGGABLE DATABASE ALL OPEN;
ALTER PLUGGABLE DATABASE ALL SAVE STATE;

 */
