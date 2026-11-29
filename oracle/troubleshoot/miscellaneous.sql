-- To see the current plugged container in Oracle, run:
SHOW CON_NAME;

-- To reduce space occupying by a columnname, run:
COLUMN column_name FORMAT A20;

SELECT con_id, name, open_mode, restricted FROM v$pdbs ORDER BY con_id;

-- To alter the current container, run:
ALTER SESSION SET CONTAINER = FREEPDB1;
-- container_name can be CDB$ROOT or a default pluggable database name like FREEPDB1.

-- To see the tablespaces in the current container, run:
SELECT tablespace_name, contents, status FROM dba_tablespaces;

