# Oracle source database

The "on-premises" Oracle database that the CDC pipeline reads from. In the lab it runs as
Oracle Database 26ai Free in a container (`container-registry.oracle.com/database/free:latest-lite`), with native ARM support.
The scripts in `setup/` prepare it for LogMiner-based change data capture.

## Run the database

```bash
docker volume create oracle-data

docker run -d --name oracle \
  -p 1521:1521 \
  -e ORACLE_PWD=<sys-password> \
  -v oracle-data:/opt/oracle/oradata \
  container-registry.oracle.com/database/free:latest-lite

docker exec oracle mkdir -p /opt/oracle/oradata/fra
```

Wait for the logs to report that the database is ready before running the scripts.

| Container | Service name | Used by |
|---|---|---|
| CDB root | `FREE` | The CDC user (`c##dbzuser`) |
| Pluggable database | `FREEPDB1` | The application schema (`shop`) |

## Setup scripts

Run in order. They are not idempotent: run them once against a fresh database.

| Script | Run as | What it does |
|---|---|---|
| `01_archivelog.sql` | SYSDBA, CDB root | Moves archived redo logs to a size-limited recovery area on the data volume |
| `02_supplemental_logging.sql` | SYSDBA, CDB root | Turns on minimal supplemental logging for the database |
| `03_cdc_user.sql` | SYSDBA, CDB root | Creates the common user `c##dbzuser`, its tablespace and the LogMiner grants. Prompts for the password |
| `04_schema.sql` | SYSDBA (switches to `FREEPDB1`) | Creates the `shop` user and tables, with all-column supplemental logging and foreign key indexes |
| `05_seed_data.sql` | `shop`, `FREEPDB1` | Loads 200 products, 5,000 customers and 20,000 orders as history for the initial snapshot |

```bash
# Scripts 01 to 04
docker cp setup/0X_name.sql oracle:/tmp/
docker exec -it oracle sqlplus / as sysdba @/tmp/0X_name.sql

# Script 05
docker cp setup/05_seed_data.sql oracle:/tmp/
docker exec -it oracle sqlplus shop/<shop-password>@//localhost:1521/FREEPDB1 @/tmp/05_seed_data.sql
```

## Verify

```sql
-- CDB root, as SYSDBA
ARCHIVE LOG LIST
SELECT log_mode, supplemental_log_data_min FROM v$database;
SELECT username, common FROM dba_users WHERE username = 'C##DBZUSER';

-- FREEPDB1
SELECT owner, table_name, log_group_type FROM dba_log_groups WHERE owner = 'SHOP';
SELECT COUNT(*) FROM shop.orders;
```

Expect `ARCHIVELOG`, minimal supplemental logging `YES`, a common CDC user, `ALL COLUMN LOGGING`
on all three tables, and 20,000 orders.

## Notes

- **Archive log mode** is already on in this image. On a real database, turning it on means
  restarting in `MOUNT` mode, so it needs a maintenance window agreed with the DBAs.
- **Recovery area size** is 1 GB. If the connector is stopped for long enough, archived logs fill it
  and the database stops accepting writes. Retention must outlast the longest connector outage.
- **Supplemental logging** is set per captured table rather than database-wide, to keep extra redo
  to the tables that need it. Any new table added to capture needs it too.
- **The CDC user's grants** follow Debezium's Oracle setup guide. `SELECT ANY TABLE` and
  `FLASHBACK ANY TABLE` are broad; a production setup could grant them per table instead.
- **The `shop` password** in `04_schema.sql` is a lab-only value.