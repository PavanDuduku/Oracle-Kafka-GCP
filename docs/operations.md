# Operations

Running the lab day to day: where each kind of task is documented, the routine for starting and
ending a session, a quick health check, and the problems met while building it.

## Where to find what

| Task | Document |
|---|---|
| Create and set up the Oracle database, archive log housekeeping | [`oracle/README.md`](../oracle/README.md) |
| Bring the Kubernetes stack up, tear it down, test inside the cluster | [`k8s/local/README.md`](../k8s/local/README.md) |
| Connector, Schema Registry and topic operations, resets and schema changes | [`docs/kafka-operations.md`](kafka-operations.md) |

Commands below use port-forwards to Connect (`localhost:8083`) and Schema Registry
(`localhost:8081`), as described in [Access](kafka-operations.md#access).

## Session routine

The connectors depend on Oracle, so Oracle starts first and stops last. Pausing the connectors
before stopping Oracle avoids failed tasks.

### Starting a session

1. Start Oracle and wait until it is healthy:

   ```bash
   docker start oracle
   until [ "$(docker inspect -f '{{.State.Health.Status}}' oracle)" = "healthy" ]; do sleep 5; done
   ```

2. Check the pluggable database is open (`READ WRITE`):

   ```sql
   SELECT name, open_mode FROM v$pdbs;
   ```

   If it shows `MOUNTED`, run `ALTER PLUGGABLE DATABASE FREEPDB1 OPEN;` and
   `ALTER PLUGGABLE DATABASE FREEPDB1 SAVE STATE;` as SYSDBA in the root.

3. Check the pods are running:

   ```bash
   kubectl -n cdc get pods
   ```

4. Resume the source, then the sink:

   ```bash
   curl -X PUT localhost:8083/connectors/oracle-source/resume
   curl -X PUT localhost:8083/connectors/bigquery-sink/resume
   ```

5. Run the [health check](#health-check).

### Ending a session

```bash
curl -X PUT localhost:8083/connectors/bigquery-sink/pause
curl -X PUT localhost:8083/connectors/oracle-source/pause
docker stop oracle
```

A stopped database writes no redo and frees about 1.5 GB of memory. To free the Kubernetes side's
memory too, scale the components down and back up later (Connect first, Kafka last):

```bash
kubectl -n cdc scale deployment/kafka-connect --replicas=0
kubectl -n cdc scale deployment/schema-registry --replicas=0
kubectl -n cdc scale statefulset/kafka-broker --replicas=0
```

Kafka's data is on the persistent volume, so topics, offsets and schemas are still there when the
components come back.

## Health check

```bash
# Both connectors and their tasks RUNNING
curl -s "localhost:8083/connectors?expand=status"

# Sink keeping up (LAG near 0)
kubectl -n cdc exec kafka-broker-0 -- kafka-consumer-groups \
  --bootstrap-server kafka-broker-0.kafka-headless.cdc.svc.cluster.local:9092 \
  --describe --group connect-bigquery-sink

# Archive log directory size
docker exec oracle du -sh /opt/oracle/oradata/arch
```

To check end to end, make a change in Oracle and look for it in BigQuery after the next merge
(about 30 seconds), using the steps in [`verify-cdc.md`](verify-cdc.md).

Once the connectors have caught up, it is a good moment for
[archive log housekeeping](../oracle/README.md#archive-log-housekeeping): purge only logs older than
the source connector's saved position, never by date alone.

## Troubleshooting

Each entry is a problem met, or caught in review, while building this lab.

### Oracle

**ORA-65040: operation is not allowed from within a pluggable database**
- *When:* changing memory settings such as `sga_max_size`.
- *Cause:* the session was connected to `FREEPDB1`. Memory belongs to the whole instance, so it can
  only be changed from the CDB root.
- *Fix:* connect with `docker exec -it oracle sqlplus / as sysdba` and check `SHOW CON_NAME` says
  `CDB$ROOT`. The `ispdb_modifiable` column of `v$parameter` shows which settings a PDB may change
  for itself.

**ORA-65050: common DDLs only allowed in root**
- *When:* creating `c##dbzuser` in `03_cdc_user.sql`.
- *Cause:* the session was still in `FREEPDB1` after creating the PDB's tablespace. A common user
  exists in every container, so it, and every `GRANT ... CONTAINER = ALL`, can only be created
  from the root.
- *Fix:* `ALTER SESSION SET CONTAINER = CDB$ROOT;` straight after the PDB tablespace.

**ORA-03405: end of query reached; no additional text should follow**
- *Cause:* a comment after the `;` on the same line. In SQL*Plus, a semicolon only ends a statement
  when it is the last thing on the line, so the next line was joined to it.
- *Fix:* put comments on their own line, never after a terminating `;`.

**`ARCHIVE LOG LIST` shows `USE_DB_RECOVERY_FILE_DEST` after changing the archive destination**
- *Cause:* the output came from before the change took effect, or from a client that does not
  refresh it. `ARCHIVE LOG LIST` is a SQL*Plus command.
- *Fix:* trust `v$archive_dest` instead:
  `SELECT dest_id, status, destination, error FROM v$archive_dest WHERE status <> 'INACTIVE';`
  should show one `VALID` row for `/opt/oracle/oradata/arch`. Forcing a log switch and checking the
  newest name in `v$archived_log` proves it.

**`v$archived_log` returns no rows**
- *Cause:* on a new database nothing has been archived yet. A redo log is only archived when Oracle
  switches away from it.
- *Fix:* `ALTER SYSTEM SWITCH LOGFILE;`, wait a few seconds, query again.

**Recovery area full, database stops accepting changes; deleting files does not help**
- *Cause:* archive logs in the fast recovery area are counted against `db_recovery_file_dest_size`
  using Oracle's own records. Deleting files with `rm` does not update those records, and only RMAN
  can, which the Free image does not include.
- *Fix:* archive to a plain directory instead (`log_archive_dest_1`, set by `01_archivelog.sql`),
  where deleting old files really frees space. See
  [Archive log housekeeping](../oracle/README.md#archive-log-housekeeping).

**ORA-01017: invalid username/password when connecting through the listener**
- *Symptom:* `docker exec ... sqlplus / as sysdba` works, but a client connecting to
  `localhost:1521/FREEPDB1` is refused.
- *Cause:* `sqlplus / as sysdba` inside the container bypasses the listener and the password. The
  password variable passed to the container only applies when the database is first created;
  starting a new container on an existing volume with a different value changes nothing.
- *Fix:* reset the password as SYSDBA in the root and check the account is `OPEN` in `cdb_users`.
  For the connector, also check the Kubernetes Secret holds the same password as `c##dbzuser`.

**Oracle using most of Docker's memory**
- *Cause:* the image sizes Oracle to Free edition's limit (about 2 GB of SGA and PGA together), plus
  the overhead of its background processes.
- *Fix:* back up the parameter file, then lower the targets from the CDB root and restart:

  ```sql
  CREATE PFILE = '/opt/oracle/oradata/init_backup.ora' FROM SPFILE;
  ALTER SYSTEM SET sga_max_size = 1G SCOPE = SPFILE;
  ALTER SYSTEM SET sga_target = 1G SCOPE = SPFILE;
  ALTER SYSTEM SET pga_aggregate_target = 256M SCOPE = SPFILE;
  ```

  Do not go much below 1 GB of SGA: LogMiner works inside it.

### Kafka and Kubernetes

**Kafka data not on the persistent volume**
- *Cause:* `KAFKA_LOG_DIRS` pointed at one path while the volume was mounted at another.
- *Fix:* mount the volume at exactly the path in `KAFKA_LOG_DIRS`.

**Broker does not start in KRaft mode**
- *Cause:* the cluster ID was set as `KAFKA_CLUSTER_ID`. The image's start-up script looks for
  `CLUSTER_ID`; anything with the `KAFKA_` prefix is turned into a broker property instead.
- *Fix:* set `CLUSTER_ID`, generated once with `kafka-storage random-uuid`. It is written into the
  data folder on first start, so empty the folder before changing it.

**Pods crash after a Service is added, with an error about `port` being deprecated**
- *Cause:* Kubernetes injects variables such as `KAFKA_PORT` for every Service in the namespace, and
  the Confluent images read any variable with their prefix as configuration. They are only injected
  for Services that exist when a pod starts, so the failure appears at the next restart.
- *Fix:* `enableServiceLinks: false` in every pod spec.

**Connect rollout stuck at "old replicas are pending termination", kubectl loses its connection**
- *Cause:* a rolling update starts the new pod before stopping the old one, so two 1 GiB Connect
  pods ran at once on a machine with no spare memory, and the Docker Desktop VM struggled.
- *Fix:* `strategy: type: Recreate` on the Connect Deployment, which stops the old pod first at the
  cost of a short gap. With spare capacity and several replicas, a rolling update is the better
  choice.

**Deployment rejected: unknown field `env[n].fieldRef`**
- *Cause:* `fieldRef` was placed directly under the environment variable.
- *Fix:* nest it under `valueFrom`. `kubectl explain` shows the structure, and
  `kubectl apply --dry-run=server` validates a file without creating anything.

### Schema Registry and Connect

**Internal topics cannot be created on a single broker**
- *Cause:* `_schemas` and Connect's three internal topics default to a replication factor of 3.
- *Fix:* set each replication factor to `1`.

**Connect heap setting ignored**
- *Cause:* `CONNECT_HEAP_OPTS` is not a real setting; the image turns it into an unused worker
  property.
- *Fix:* use `KAFKA_HEAP_OPTS`, the same variable as the broker.

**Connector logs in with a literal `${file:...}` password**
- *Cause:* the file config provider was not registered on the worker.
- *Fix:* set `CONNECT_CONFIG_PROVIDERS=file` and
  `CONNECT_CONFIG_PROVIDERS_FILE_CLASS=org.apache.kafka.common.config.provider.FileConfigProvider`.

**Connector config rejected, or connector finds no tables** (caught in review)
- *Causes:* a `name` in the request body that did not match the URL, and the PDB set as
  `oracle.pdb.name` instead of `database.pdb.name`. Unknown keys are ignored, so the second would
  not fail; the connector would look for the tables in the CDB root.
- *Fix:* leave `name` out of the JSON files, and check key names against the documentation, or
  validate the config first ([Create or update](kafka-operations.md#create-or-update)).

**Source task fails with `Schema being registered is incompatible ... error code: 40901`**
- *When:* re-snapshotting after changing column types.
- *Cause:* a subject from before the change was still registered. The new schema (for example a
  `long` ID instead of a decimal record) is not backward compatible, so Schema Registry refused it.
- *Fix:* delete every `oracle` subject and check none is left before resuming
  ([Re-snapshot the source](kafka-operations.md#re-snapshot-the-source-without-wiping-kafka)).

**IDs arrive as a record of `scale` and `value` bytes**
- *Cause:* the Oracle columns were `NUMBER` with no precision. Debezium cannot pick one fixed type,
  so it sends each value as a variable-scale decimal. In BigQuery that becomes a nested record, and
  it makes a poor key for the sink's MERGE.
- *Fix:* `NUMBER(10)` for ID columns, which Debezium sends as `long`. `weight_kg` is left unbounded
  on purpose to show the behaviour.

**Upserts and deletes cannot be combined with renaming topics** (caught in the documentation)
- *Cause:* the BigQuery sink's upsert and delete features do not work with transforms that change
  the topic name, such as `RegexRouter`.
- *Fix:* no renaming transform; tables are named after the topics, with `sanitizeTopics` turning
  `oracle.SHOP.ORDERS` into `oracle_SHOP_ORDERS`.

**Debezium plugin missing from `/connector-plugins`** (not met; the likeliest failure when changing
the image)
- *Cause to check first:* `CONNECT_PLUGIN_PATH` not including the folder the plugin was unpacked into.
- *Fix:* `kubectl -n cdc logs deploy/kafka-connect | grep -i "loading plugin"` shows what Connect
  found. The Oracle JDBC driver must sit inside the Debezium plugin folder, because each plugin
  folder gets its own isolated classloader.
