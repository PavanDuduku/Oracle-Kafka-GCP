ALTER SESSION SET CONTAINER = CDB$ROOT;
SELECT LOG_MODE FROM V$DATABASE;
-- If LOG_MODE is NOARCHIVELOG, enable ARCHIVELOG mode
-- first: docker exec <container> mkdir -p /opt/oracle/oradata/fra
ALTER SYSTEM SET db_recovery_file_dest_size = 1G;
ALTER SYSTEM SET db_recovery_file_dest = '/opt/oracle/oradata/fra';
ALTER SYSTEM SWITCH LOGFILE;   -- forces a new archive log
SELECT name, completion_time FROM v$archived_log ORDER BY completion_time DESC FETCH FIRST 3 ROWS ONLY;