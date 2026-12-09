# Oracle source database

The "on-premises" Oracle database that the CDC pipeline reads from. In the lab it runs as
Oracle Database 26ai Free in a container, using Oracle's official image
`container-registry.oracle.com/database/free:23.26.4.0-lite`, which runs natively on ARM.

Pulling the image needs an Oracle account and an auth token generated in the
[Oracle Container Registry](https://container-registry.oracle.com/ords/ocr/ba/database/free).
Log in once with `docker login container-registry.oracle.com`, using the token as the password.

The scripts in `setup/` prepare the database for LogMiner-based change data capture.

## Run the database

```bash
docker volume create oracle-data

docker run -d --name oracle \
  -p 1521:1521 \
  -e ORACLE_PWD=<sys-password> \
  -v oracle-data:/opt/oracle/oradata \
  container-registry.oracle.com/database/free:23.26.4.0-lite

# Directory for archived redo logs, on the data volume
docker exec oracle mkdir -p /opt/oracle/oradata/arch
```

Wait until the database is ready before running the scripts:

```bash
until [ "$(docker inspect -f '{{.State.Health.Status}}' oracle)" = "healthy" ]; do sleep 5; done
```

`ORACLE_PWD` sets the SYS and SYSTEM passwords only when the database is first created.
Starting a new container on an existing volume with a different value changes nothing.

| Container | Service name | Used by |
|---|---|---|
| CDB root | `FREE` | The CDC user (`c##dbzuser`) |
| Pluggable database | `FREEPDB1` | The application schema (`shop`) |

## Setup scripts

Run in order. They are not idempotent: run them once against a fresh database.

| Script | Run as | What it does |
|---|---|---|
| `01_archivelog.sql` | SYSDBA, CDB root | Checks ARCHIVELOG mode and writes archive logs to `/opt/oracle/oradata/arch`. No restart |
| `02_supplemental_logging.sql` | SYSDBA, CDB root | Turns on minimal supplemental logging for the database |
| `03_cdc_user.sql` | SYSDBA, CDB root | Creates the common user `c##dbzuser`, its tablespace and the LogMiner grants |
| `04_schema.sql` | SYSDBA (switches to `FREEPDB1`) | Creates the `shop` user and tables, with all-column supplemental logging and foreign key indexes |
| `05_seed_data.sql` | `shop`, `FREEPDB1` | Loads 200 products, 5,000 customers and 20,000 orders as history for the initial snapshot |

Run from the `oracle/` folder, so `setup` is found:

```bash
docker cp setup oracle:/tmp/
# Scripts 01 to 04
docker exec -it oracle sqlplus / as sysdba @/tmp/setup/0X_name.sql

# Script 05
docker exec -it oracle sqlplus shop/<shop-password>@//localhost:1521/FREEPDB1 @/tmp/setup/05_seed_data.sql
```

## Verify

For an interactive SQL session:

```bash
docker exec -it oracle sqlplus / as sysdba
```

```sql
-- CDB root, as SYSDBA
ARCHIVE LOG LIST
SELECT log_mode, supplemental_log_data_min FROM v$database;
SELECT username, common FROM dba_users WHERE username = 'C##DBZUSER';

-- FREEPDB1
SELECT owner, table_name, log_group_type FROM dba_log_groups WHERE owner = 'SHOP';
SELECT COUNT(*) FROM shop.orders;
```

Expect `ARCHIVELOG` with minimal supplemental logging `YES`, a common CDC user,
`ALL COLUMN LOGGING` on all three tables, and 20,000 orders.

`ARCHIVE LOG LIST` can still show `USE_DB_RECOVERY_FILE_DEST` for the destination, depending on
the client and when it was run. The reliable check is the destination Oracle actually uses:

```sql
SELECT dest_id, status, destination, error FROM v$archive_dest WHERE status <> 'INACTIVE';
```

Expect one `VALID` row for `/opt/oracle/oradata/arch`.

`troubleshoot/miscellaneous.sql` holds a few queries that help when moving between the CDB root and
the pluggable database: the current container, the PDBs and their open mode, and tablespaces.

## Archive log housekeeping

Debezium reads changes from the redo logs, including archived ones, and Oracle never deletes
archive logs by itself. Even an idle database writes some redo from its background jobs, so the
archive directory keeps growing until something removes old files.

### Check usage

```bash
docker exec oracle du -sh /opt/oracle/oradata/arch
docker exec oracle ls -lh /opt/oracle/oradata/arch
```

List the directory to see what is on disk. `v$archived_log` is not a reliable list: Oracle records
every archive log it writes but is not told when a file is deleted by hand, so it keeps listing
deleted files until their records are reused (after `control_file_record_keep_time`, 7 days by
default).

### Decide what is safe to delete

Retention follows the connector's position, not the clock. Debezium resumes by mining redo from
the SCN it last saved, so every archive log from that point onwards must stay.

- **Before the connector has ever run:** any archive log can be deleted. A new connector takes its
  history from a snapshot of the tables, not from old logs.
- **After it has run:** only delete logs that end before its saved SCN, with a margin.

Find the connector's saved position in the `_connect-offsets` topic. The latest message for
`oracle-source` contains an `scn` field:

```bash
kubectl -n cdc exec -it kafka-broker-0 -- kafka-console-consumer \
  --bootstrap-server kafka-broker-0.kafka-headless.cdc.svc.cluster.local:9092 \
  --topic _connect-offsets --from-beginning \
  --property print.key=true --timeout-ms 5000
```

List the archive logs that end before it, as SYSDBA in the CDB root:

```sql
SELECT name FROM v$archived_log
 WHERE next_change# < <connector-scn-minus-margin> AND deleted = 'NO'
 ORDER BY sequence#;
```

### Delete

Delete exactly the files listed:

```bash
docker exec oracle rm <file> [<file> ...]
```

If a log the connector still needs is deleted, it fails with an error saying the SCN it needs is
not available, and recovering means a new snapshot.

This is a lab procedure, needed because the Free image has no RMAN. In production, RMAN backs up
archive logs and deletes them under a retention policy, and that policy must keep every log the
CDC connector has not yet read.

## Notes

- **Archive log mode** is already on in the lite image, so `01_archivelog.sql` only moves the
  archive destination. The script keeps the steps for turning it on, commented out: that needs a
  restart in `MOUNT` mode, which on a real database means a maintenance window agreed with the DBAs.
- **Archive logs** go to a plain directory, not the fast recovery area, because there is no RMAN to
  keep the recovery area's space accounting correct after deletions. Retention must outlast the
  longest connector outage.
- **Supplemental logging** is set per captured table rather than database-wide, to keep extra redo
  to the tables that need it. Any new table added to capture needs it too.
- **The CDC user's grants** follow Debezium's Oracle setup guide. `SELECT ANY TABLE` and
  `FLASHBACK ANY TABLE` are broad; a production setup could grant them per table instead.
- **Passwords** in `03_cdc_user.sql` (`c##dbzuser`) and `04_schema.sql` (`shop`) are lab-only
  values. The `c##dbzuser` password must match the one in the `oracle-cdc-credentials` Kubernetes
  Secret (see [`k8s/local/README.md`](../k8s/local/README.md#secrets)), or the source connector
  fails with ORA-01017.