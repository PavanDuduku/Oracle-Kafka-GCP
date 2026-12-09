# Verify CDC end to end

Proves the pipeline works from Oracle to BigQuery in two parts: the initial snapshot (existing rows)
and streaming (changes made after the snapshot), including inserts, updates and deletes.

## Before starting

- Oracle running and healthy, both connectors `RUNNING`:

  ```bash
  curl -s "localhost:8083/connectors?expand=status"
  ```

- A port-forward to Connect (`localhost:8083`) and the `kt` helper from
  [Access](kafka-operations.md#access):

  ```bash
  BOOTSTRAP=kafka-broker-0.kafka-headless.cdc.svc.cluster.local:9092
  kt() { kubectl -n cdc exec -i kafka-broker-0 -- "$@" --bootstrap-server "$BOOTSTRAP"; }
  ```

- `bq` set up for the project holding the `oracle_replica` dataset:

  ```bash
  PROJECT=<project-id>
  ```

## 1. The snapshot

The seed data in `oracle/setup/05_seed_data.sql` loads 200 products, 5,000 customers and 20,000
orders. Each step of the pipeline should hold the same numbers.

**In Kafka.** Each topic's end offset is the number of events written to it:

```bash
kt kafka-get-offsets --topic oracle.SHOP.PRODUCTS
kt kafka-get-offsets --topic oracle.SHOP.CUSTOMERS
kt kafka-get-offsets --topic oracle.SHOP.ORDERS
```

After a fresh snapshot, and before any other changes: 200, 5000 and 20000.

**In BigQuery**, once the sink's first merges have run (about 30 seconds after it starts):

```bash
bq query --use_legacy_sql=false "
SELECT 'products' AS table_name, COUNT(*) AS row_count FROM \`${PROJECT}.oracle_replica.oracle_SHOP_PRODUCTS\`
UNION ALL
SELECT 'customers', COUNT(*) FROM \`${PROJECT}.oracle_replica.oracle_SHOP_CUSTOMERS\`
UNION ALL
SELECT 'orders', COUNT(*) FROM \`${PROJECT}.oracle_replica.oracle_SHOP_ORDERS\`"
```

The counts should match Oracle's:

```sql
-- as shop, in FREEPDB1
SELECT 'products', COUNT(*) FROM products
UNION ALL SELECT 'customers', COUNT(*) FROM customers
UNION ALL SELECT 'orders', COUNT(*) FROM orders;
```

Kafka can hold more events than BigQuery has rows: Kafka keeps every change, while BigQuery holds
the current state of each row after merging.

## 2. Streaming

### Watch the topic

In one terminal, watch the products topic for new events only (no `--from-beginning`):

```bash
kubectl -n cdc exec -it deploy/schema-registry -- kafka-avro-console-consumer \
  --bootstrap-server "$BOOTSTRAP" \
  --topic oracle.SHOP.PRODUCTS \
  --property schema.registry.url=http://localhost:8081 \
  --property print.key=true
```

Give it about 10 seconds to join before making changes.

### Make changes in Oracle

In a second terminal, connect as `shop`:

```bash
docker exec -it oracle sqlplus shop/<shop-password>@//localhost:1521/FREEPDB1
```

Run each change with its own `COMMIT`, a few seconds apart. Debezium only sends committed changes.

```sql
INSERT INTO products (sku, name, unit_price, weight_kg) VALUES ('SKU-TEST-1', 'Streaming test', 9.99, 1.25);
COMMIT;

UPDATE products SET unit_price = 12.50 WHERE sku = 'SKU-TEST-1';
COMMIT;

DELETE FROM products WHERE sku = 'SKU-TEST-1';
COMMIT;
```

To check BigQuery after each step rather than at the end, wait for a merge (about 30 seconds) and
run the query in [Check BigQuery](#check-bigquery) before the next change.

### Check the events in Kafka

Each change appears within a few seconds as a key (the product ID) and a Debezium envelope:

| Change | `op` | `before` | `after` | Then |
|---|---|---|---|---|
| Insert | `c` | `null` | The new row | |
| Update | `u` | The full row before | The full row after | |
| Delete | `d` | The row before | `null` | A second message with the same key and a `null` value: the tombstone |

Also check:

- `source.snapshot` is `false`, showing the event came from streaming rather than the snapshot.
- `before` on the update holds every column, not just the key and the changed column. That is the
  all-column supplemental logging set in `04_schema.sql`.
- All four messages carry the same key, so they land in the same partition and stay in order.

Decimal columns such as `UNIT_PRICE` print as escaped byte strings, because Avro stores decimals as
bytes; the schema's precision and scale say how to read them. `WEIGHT_KG` prints as a record of
`scale` and `value`, because the column is an unbounded `NUMBER`.

### Check BigQuery

```bash
bq query --use_legacy_sql=false "
SELECT PRODUCT_ID, SKU, NAME, UNIT_PRICE, WEIGHT_KG
FROM \`${PROJECT}.oracle_replica.oracle_SHOP_PRODUCTS\`
WHERE SKU = 'SKU-TEST-1'"
```

After each merge:

| After | Expected result |
|---|---|
| Insert | One row, `UNIT_PRICE` 9.99 |
| Update | The same row, `UNIT_PRICE` 12.50 (not a second row) |
| Delete | No rows |

A single row after the update shows the upsert works: the sink merged the change into the existing
row, matching on the record key (the `kafkakey` column). No rows after the delete shows the
tombstone became a delete.

## If something does not appear

| Symptom | Check |
|---|---|
| No event in Kafka | Source task `RUNNING`? Change committed? Connect logs (`kubectl -n cdc logs deploy/kafka-connect --tail=50`) |
| Event in Kafka, nothing in BigQuery | Sink task `RUNNING`? Waited for a merge? Sink lag (`kt kafka-consumer-groups --describe --group connect-bigquery-sink`) |
| Update creates a second row in BigQuery | `upsertEnabled` and `kafkaKeyFieldName` set in `bigquery-sink.json` |
| Deleted row stays in BigQuery | `deleteEnabled` set, and the transform keeps tombstones (`delete.tombstone.handling.mode` = `tombstone`) |

Failed tasks show their error in the `trace` field of `/connectors/<name>/status`. Fixes for
problems met while building the lab are in [`operations.md`](operations.md#troubleshooting).
