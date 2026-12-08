-- Creates the common user Debezium uses for LogMiner.
-- Run as SYSDBA in the CDB root.

ALTER SESSION SET CONTAINER = CDB$ROOT;
-- ACCEPT cdc_password CHAR PROMPT 'Password for C##DBZUSER: ' HIDE
-- above command can be used in interative SQLPlus session to prompt for a password, where later variable can be referred as "&cdc_password".

-- 1. Tablespace in the root and in the PDB. A common user's default
--    tablespace must exist in every container it uses.
CREATE TABLESPACE logminer_tbs
  DATAFILE '/opt/oracle/oradata/FREE/logminer_tbs.dbf'
  SIZE 25M REUSE AUTOEXTEND ON MAXSIZE UNLIMITED;

ALTER SESSION SET CONTAINER = FREEPDB1;
CREATE TABLESPACE logminer_tbs
  DATAFILE '/opt/oracle/oradata/FREE/FREEPDB1/logminer_tbs.dbf'
  SIZE 25M REUSE AUTOEXTEND ON MAXSIZE UNLIMITED;

ALTER SESSION SET CONTAINER = CDB$ROOT;

-- 2. Common user (c## prefix), present in every container
CREATE USER c##dbzuser IDENTIFIED BY "dbz"
  DEFAULT TABLESPACE logminer_tbs
  QUOTA UNLIMITED ON logminer_tbs
  CONTAINER = ALL;

-- 3. Log in and move between root and PDB
GRANT CREATE SESSION TO c##dbzuser CONTAINER = ALL;
GRANT SET CONTAINER  TO c##dbzuser CONTAINER = ALL;

-- 4. Run LogMiner
GRANT LOGMINING                TO c##dbzuser CONTAINER = ALL;
GRANT EXECUTE ON DBMS_LOGMNR   TO c##dbzuser CONTAINER = ALL;
GRANT EXECUTE ON DBMS_LOGMNR_D TO c##dbzuser CONTAINER = ALL;

-- 5. Read the dictionary and transactions
GRANT SELECT_CATALOG_ROLE    TO c##dbzuser CONTAINER = ALL;
GRANT EXECUTE_CATALOG_ROLE   TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ANY DICTIONARY  TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ANY TRANSACTION TO c##dbzuser CONTAINER = ALL;

-- 6. Initial snapshot: read tables as of one SCN, briefly lock for schema
GRANT SELECT ANY TABLE    TO c##dbzuser CONTAINER = ALL;
GRANT FLASHBACK ANY TABLE TO c##dbzuser CONTAINER = ALL;
GRANT LOCK ANY TABLE      TO c##dbzuser CONTAINER = ALL;

-- 7. Debezium's flush table in its own schema
GRANT CREATE TABLE    TO c##dbzuser CONTAINER = ALL;
GRANT CREATE SEQUENCE TO c##dbzuser CONTAINER = ALL;

-- 8. Redo, archive and session views (granted on the underlying V_$ views,
--    because V$ names are public synonyms and can't take grants)
GRANT SELECT ON V_$DATABASE            TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ON V_$LOG                 TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ON V_$LOG_HISTORY         TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ON V_$LOGFILE             TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ON V_$ARCHIVED_LOG        TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ON V_$ARCHIVE_DEST_STATUS TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ON V_$LOGMNR_LOGS         TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ON V_$LOGMNR_CONTENTS     TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ON V_$LOGMNR_PARAMETERS   TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ON V_$TRANSACTION         TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ON V_$MYSTAT              TO c##dbzuser CONTAINER = ALL;
GRANT SELECT ON V_$STATNAME            TO c##dbzuser CONTAINER = ALL;

EXIT;