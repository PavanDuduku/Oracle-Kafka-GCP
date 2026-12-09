# Kafka operations

Reference for working with the Kafka side of the pipeline: Kafka Connect's REST API, Schema
Registry's REST API and the Kafka command-line tools, followed by step-by-step procedures for the
tasks met while building the lab (deploying connectors, resetting them, handling schema changes).

Two connectors run in the `cdc` namespace:

| Connector | Type | Config file | Reads | Writes |
|---|---|---|---|---|
| `oracle-source` | Debezium Oracle source | `k8s/local/connect/connectors/oracle-source.json` | Oracle redo (`SHOP` tables) | Topics `oracle.SHOP.CUSTOMERS`, `oracle.SHOP.PRODUCTS`, `oracle.SHOP.ORDERS` |
| `bigquery-sink` | BigQuery sink | `k8s/local/connect/connectors/bigquery-sink.json` | The three `oracle.SHOP.*` topics | Tables `oracle_SHOP_*` in the `oracle_replica` dataset |

## Access

Connect and Schema Registry are plain HTTP services, so a port-forward reaches them from the host.
Keep each running in its own terminal:

```bash
kubectl -n cdc port-forward svc/kafka-connect 8083:8083
kubectl -n cdc port-forward svc/schema-registry 8081:8081
```

The commands below then use `localhost:8083` and `localhost:8081`. Piping JSON responses through
`jq` makes them readable, if it is installed.

Kafka cannot be reached through a port-forward (the broker advertises a cluster DNS name), so the
Kafka tools run inside the broker pod. A small shell function saves repeating the address:

```bash
BOOTSTRAP=kafka-broker-0.kafka-headless.cdc.svc.cluster.local:9092
kt() { kubectl -n cdc exec -i kafka-broker-0 -- "$@" --bootstrap-server "$BOOTSTRAP"; }

kt kafka-topics --list
```

## Kafka Connect REST API

### Inspect

```bash
curl -s localhost:8083/                                   # worker version, Kafka cluster ID
curl -s localhost:8083/connector-plugins                  # installed connector plugins
curl -s localhost:8083/connectors                         # connector names
curl -s "localhost:8083/connectors?expand=status"         # every connector with its status
curl -s localhost:8083/connectors/oracle-source/status    # one connector and its tasks
curl -s localhost:8083/connectors/oracle-source/config    # stored config (secrets stay as placeholders)
curl -s localhost:8083/connectors/oracle-source/topics    # topics the connector has used
```

A connector and its tasks have separate states. The connector holds the config and creates tasks;
tasks do the work. A `RUNNING` connector with a `FAILED` task is the usual failure pattern, so
always read the task state. A failed task's `trace` field holds the full error.

### Create or update

`PUT .../config` creates the connector if it does not exist and updates it if it does, so the same
command works for both. The body is the config object only; the name comes from the URL.

```bash
curl -s -X PUT -H "Content-Type: application/json" \
  --data @k8s/local/connect/connectors/oracle-source.json \
  localhost:8083/connectors/oracle-source/config
```

To check a config without deploying it, validate it against the plugin. The response lists any
errors per setting (`error_count` should be `0`):

```bash
curl -s -X PUT -H "Content-Type: application/json" \
  --data @k8s/local/connect/connectors/oracle-source.json \
  localhost:8083/connector-plugins/io.debezium.connector.oracle.OracleConnector/config/validate
```

### Pause, stop, resume, restart, delete

| Action | Command | Effect |
|---|---|---|
| Pause | `curl -X PUT localhost:8083/connectors/<name>/pause` | Tasks stop processing but stay allocated. Quick to resume |
| Stop | `curl -X PUT localhost:8083/connectors/<name>/stop` | Tasks are shut down; config and offsets are kept. Required before changing offsets |
| Resume | `curl -X PUT localhost:8083/connectors/<name>/resume` | Continues from the saved offsets, after a pause or a stop |
| Restart failed parts | `curl -X POST "localhost:8083/connectors/<name>/restart?includeTasks=true&onlyFailed=true"` | Restarts only what has failed |
| Restart one task | `curl -X POST localhost:8083/connectors/<name>/tasks/0/restart` | |
| Delete | `curl -X DELETE localhost:8083/connectors/<name>` | Removes the connector and its config. **Offsets are kept**, so a new connector with the same name resumes where the old one stopped |

Restarting a failed task without fixing the cause only fails again. Read the `trace` first.

### Offsets

Offsets are each connector's saved position. For the Debezium source, that is a position in
Oracle's redo (an SCN). For the sink, it is how far it has read each topic.

```bash
curl -s localhost:8083/connectors/oracle-source/offsets      # read
curl -X PUT localhost:8083/connectors/oracle-source/stop      # must be STOPPED to change offsets
curl -X DELETE localhost:8083/connectors/oracle-source/offsets
```

Deleting the source's offsets makes it behave as if it had never run: on resume it takes a new
snapshot. Deleting the sink's offsets makes it read its topics from the beginning again.

The source's offsets are also visible in the `_connect-offsets` topic:

```bash
kt kafka-console-consumer --topic _connect-offsets --from-beginning \
  --property print.key=true --timeout-ms 5000
```

### Log levels

Connect's log level can be changed at runtime, without a restart. Useful for a short debugging
session on one connector:

```bash
curl -s localhost:8083/admin/loggers
curl -s -X PUT -H "Content-Type: application/json" --data '{"level": "DEBUG"}' \
  localhost:8083/admin/loggers/io.debezium.connector.oracle
curl -s -X PUT -H "Content-Type: application/json" --data '{"level": "INFO"}' \
  localhost:8083/admin/loggers/io.debezium.connector.oracle
kubectl -n cdc logs deploy/kafka-connect --tail=100
```

## Schema Registry REST API

Each topic has two subjects, named `<topic>-key` and `<topic>-value`, each holding the versions of
its Avro schema.

### Inspect

```bash
curl -s localhost:8081/subjects                                                     # all subjects
curl -s localhost:8081/subjects/oracle.SHOP.ORDERS-value/versions                   # version numbers
curl -s localhost:8081/subjects/oracle.SHOP.ORDERS-value/versions/latest            # latest, with metadata
curl -s localhost:8081/subjects/oracle.SHOP.ORDERS-value/versions/latest/schema     # latest schema only
curl -s localhost:8081/schemas/ids/10                                               # schema by global ID
curl -s "localhost:8081/subjects?deleted=true"                                      # include soft-deleted
```

Schema IDs are global across the registry and are never reused, even after a subject is deleted.
The `ts` field shows when a version was registered, which helps tell a leftover schema from a new
one.

### Compatibility

```bash
curl -s localhost:8081/config                                  # global level (BACKWARD by default)
curl -s localhost:8081/config/oracle.SHOP.ORDERS-value         # per-subject level, if set
```

`BACKWARD` means a consumer using the new schema must be able to read data written with the old
one. A change that fails this check is refused with error code `40901`, and the connector task that
tried to register it fails.

A new schema can be tested before it is registered:

```bash
curl -s -X POST -H "Content-Type: application/vnd.schemaregistry.v1+json" \
  --data '{"schema": "<escaped Avro schema JSON>"}' \
  localhost:8081/compatibility/subjects/oracle.SHOP.ORDERS-value/versions/latest
```

Compatibility can be relaxed for one subject (`PUT /config/<subject>` with
`{"compatibility": "NONE"}`), but that lets a breaking change through to every consumer. Use it only
as part of a planned change, and remove the override afterwards with `DELETE /config/<subject>`.

### Delete subjects

Deleting is two steps: a soft delete, which can be undone, then a permanent delete, which is only
accepted after the soft one.

```bash
curl -s -X DELETE localhost:8081/subjects/oracle.SHOP.ORDERS-value
curl -s -X DELETE "localhost:8081/subjects/oracle.SHOP.ORDERS-value?permanent=true"
```

To delete every subject belonging to the source connector:

```bash
for s in $(curl -s localhost:8081/subjects | tr -d '[]"' | tr ',' '\n' | grep '^oracle'); do
  echo "deleting $s"
  curl -s -X DELETE "localhost:8081/subjects/$s" > /dev/null
  curl -s -X DELETE "localhost:8081/subjects/$s?permanent=true"; echo
done
curl -s localhost:8081/subjects
```

Always delete through the API, never by deleting the `_schemas` topic. The API writes delete
markers into `_schemas` and keeps the ID counter going up. Deleting the topic empties the registry
on its next restart and can make it hand out old IDs again, so messages still in Kafka could be
decoded with the wrong schema.

## Kafka command-line tools

All run inside the broker pod, using the `kt` function from [Access](#access).

### Topics

```bash
kt kafka-topics --list
kt kafka-topics --describe --topic oracle.SHOP.ORDERS
kt kafka-topics --delete --topic oracle.SHOP.ORDERS
```

Topics the pipeline creates:

| Topic | Written by | Contents |
|---|---|---|
| `oracle.SHOP.CUSTOMERS`, `...PRODUCTS`, `...ORDERS` | Source | One change event per row change (Avro) |
| `oracle` | Source | Table structure changes (`include.schema.changes`, on by default) |
| `schema-changes.oracle` | Source | Debezium's schema history (DDL of captured tables). Needed to restart the connector |
| `_connect-configs`, `_connect-offsets`, `_connect-status` | Connect | Connector configs, offsets and status |
| `_schemas` | Schema Registry | Every registered schema |
| `__consumer_offsets` | Kafka | Consumer group positions, including the sink's |

### Count messages

```bash
kt kafka-get-offsets --topic oracle.SHOP.CUSTOMERS
kt kafka-get-offsets --topic oracle.SHOP.PRODUCTS
kt kafka-get-offsets --topic oracle.SHOP.ORDERS
```

Each line shows a partition and its end offset, which is the number of messages written to it.
After a fresh snapshot: 5,000 customers, 200 products and 20,000 orders.

### Read messages

Plain consumer, for JSON or text topics:

```bash
kt kafka-console-consumer --topic _connect-status --from-beginning --timeout-ms 5000
```

Avro topics need the Avro-aware consumer, which is in the Schema Registry image:

```bash
kubectl -n cdc exec -it deploy/schema-registry -- kafka-avro-console-consumer \
  --bootstrap-server "$BOOTSTRAP" \
  --topic oracle.SHOP.PRODUCTS --from-beginning --max-messages 3 \
  --property schema.registry.url=http://localhost:8081 \
  --property print.key=true
```

Leave out `--from-beginning` to see only new events, for example while testing changes in Oracle.

### Sink progress

The sink reads its topics as the consumer group `connect-bigquery-sink`. `LAG` is how many messages
it has not yet processed:

```bash
kt kafka-consumer-groups --list
kt kafka-consumer-groups --describe --group connect-bigquery-sink
```

## BigQuery checks

```bash
PROJECT=<project-id>

bq ls "${PROJECT}:oracle_replica"
bq query --use_legacy_sql=false \
  "SELECT COUNT(*) FROM \`${PROJECT}.oracle_replica.oracle_SHOP_ORDERS\`"
```

The sink writes to intermediate tables first and merges them into the real tables every
`mergeIntervalMs` (30 seconds here), so changes appear in BigQuery after a short delay. Tables with
the intermediate suffix are part of that process; leave them alone while the sink runs.

## Procedures

### Deploy or change a connector

1. Edit the JSON file.
2. Validate it (see [Create or update](#create-or-update)).
3. `PUT` it to `/connectors/<name>/config`.
4. Check `/connectors/<name>/status` until the connector and task are `RUNNING`.

Changes made directly through the API or a UI are lost the next time the file is applied. The JSON
files are the source of truth.

### Restart after a failure

1. Read the task's `trace` from `/connectors/<name>/status`, and the Connect logs.
2. Fix the cause: Oracle down, wrong credentials, schema incompatible, and so on.
3. `POST /connectors/<name>/restart?includeTasks=true&onlyFailed=true`.

If Oracle was down, the source resumes from its saved SCN, as long as the archive logs from that
point still exist (see [Archive log housekeeping](../oracle/README.md#archive-log-housekeeping)).

### Re-snapshot the source without wiping Kafka

Use this to load the Oracle tables again from scratch, for example after recreating them. The rest
of the platform keeps running.

1. Stop both connectors, so the sink does not read half-deleted topics:
   ```bash
   curl -X PUT localhost:8083/connectors/bigquery-sink/stop
   curl -X PUT localhost:8083/connectors/oracle-source/stop
   ```
2. Delete the source's offsets:
   ```bash
   curl -X DELETE localhost:8083/connectors/oracle-source/offsets
   ```
3. Delete the source's topics:
   ```bash
   kt kafka-topics --delete --topic oracle.SHOP.CUSTOMERS
   kt kafka-topics --delete --topic oracle.SHOP.PRODUCTS
   kt kafka-topics --delete --topic oracle.SHOP.ORDERS
   kt kafka-topics --delete --topic oracle
   kt kafka-topics --delete --topic schema-changes.oracle
   ```
4. Delete every `oracle` subject (the loop in [Delete subjects](#delete-subjects)), and check that
   none is left. A leftover subject makes the new snapshot fail with error `40901`.
5. Reset the sink, so it reads the new topics from the beginning:
   ```bash
   curl -X DELETE localhost:8083/connectors/bigquery-sink/offsets
   ```
   If the column types changed, also drop the BigQuery tables so the sink recreates them
   (`bq rm -f -t <project-id>:oracle_replica.<table>`).
6. Resume the source, check the snapshot completes ([Count messages](#count-messages)), then resume
   the sink:
   ```bash
   curl -X PUT localhost:8083/connectors/oracle-source/resume
   curl -X PUT localhost:8083/connectors/bigquery-sink/resume
   ```

### Change an Oracle table's structure

- **Compatible changes**, such as adding a nullable column, need nothing: Debezium records the DDL,
  registers a new schema version that passes the compatibility check, and the sink adds the column
  to the BigQuery table (`allowNewBigQueryFields`).
- **Incompatible changes**, such as changing a column's type, are refused by Schema Registry. In the
  lab, recreate the table in Oracle and follow
  [Re-snapshot the source](#re-snapshot-the-source-without-wiping-kafka). In production this needs
  a planned migration, agreed with the teams using the data, rather than a reset.

### Start completely clean

Wipe Kafka's data folder, which removes every topic, offset and schema in one go. See
[Tearing down and starting again](../k8s/local/README.md#tearing-down-and-starting-again).
