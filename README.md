# Oracle to BigQuery CDC lab

Change data capture (CDC) from a private Oracle database into Google BigQuery, through Kafka.
Existing rows are loaded with an initial snapshot, then every insert, update and delete in Oracle
is streamed to BigQuery, where the tables hold the current state of each row.

This is a from-scratch rebuild, for learning and demonstration, of a platform I worked on: an
on-premises Oracle RAC cluster replicated into BigQuery with Kafka Connect, without exposing the
database to the internet. It contains none of the original client's code, configuration or data.

**Version 1.0.0** runs the whole pipeline locally: Oracle in Docker, the Kafka stack on Docker
Desktop's Kubernetes, and a real BigQuery dataset as the target.

## Architecture

```mermaid
flowchart LR
    subgraph Docker["Docker (the 'on-premises' side)"]
        Oracle[("Oracle 26ai Free<br/>ARCHIVELOG, LogMiner")]
    end

    subgraph K8s["Kubernetes, namespace cdc"]
        Svc["Service 'oracle'<br/>(ExternalName)"]
        subgraph Connect["Kafka Connect"]
            Src["Debezium Oracle<br/>source"]
            Sink["BigQuery<br/>sink"]
        end
        Kafka["Kafka<br/>(KRaft, single node)"]
        SR["Schema Registry"]
    end

    BQ[("BigQuery<br/>dataset oracle_replica")]

    Oracle -->|redo and archived logs| Svc --> Src
    Src -->|Avro change events| Kafka
    Kafka --> Sink -->|merge: upserts and deletes| BQ
    Src -.->|register schemas| SR
    Sink -.->|read schemas| SR
```

1. **Snapshot:** the Debezium source connector reads each table as of one SCN (Oracle's change
   number) and sends every row to Kafka.
2. **Streaming:** from that SCN onwards, it reads committed changes from Oracle's redo logs with
   LogMiner, using all-column supplemental logging so each update carries the full row.
3. **Kafka and Schema Registry:** each table has its own topic. Events are Avro, with their schemas
   held in Schema Registry, which refuses incompatible schema changes.
4. **Sink:** the BigQuery sink flattens each event to a row and merges it into the target table,
   matching on the primary key, so updates replace rows and deletes remove them.

## Stack

| Component | Version |
|---|---|
| Oracle Database Free (26ai), official image | `23.26.4.0-lite` |
| Confluent Platform: Kafka (KRaft), Schema Registry, Kafka Connect | 8.4.1 |
| Debezium Oracle connector | 3.7.1.Final |
| Oracle JDBC driver | `ojdbc17` 23.26.4.0.0 |
| BigQuery sink connector | 2.5.15 |
| Kubernetes | Docker Desktop (kubeadm), single node |

## Repository layout

```
.
├── oracle/              The source database: setup scripts, archive log housekeeping
├── gcp/                 BigQuery dataset, service account and key for the sink
├── connect-image/       Custom Kafka Connect image with the Debezium and BigQuery plugins
├── k8s/local/           Kubernetes manifests and connector configs for the local stack
├── docs/                Verification, operations, Kafka operations, design decisions
├── infra/, bootstrap/   Terraform groundwork for the cloud phase (not used by 1.0.0)
└── LICENSE
```

## Getting started

Follow these in order. Each document ends with a check that its part works.

1. **[`oracle/README.md`](oracle/README.md):** run Oracle in Docker and prepare it for CDC.
2. **[`gcp/README.md`](gcp/README.md):** create the BigQuery dataset and the sink's credentials.
3. **[`k8s/local/README.md`](k8s/local/README.md):** build the Connect image, bring up Kafka,
   Schema Registry and Connect, and deploy both connectors.
4. **[`docs/verify-cdc.md`](docs/verify-cdc.md):** prove the snapshot and streaming work, from
   Oracle through to BigQuery.

Then, for running it day to day:

- **[`docs/operations.md`](docs/operations.md):** starting and ending a session, a health check,
  and troubleshooting for every problem met while building it.
- **[`docs/kafka-operations.md`](docs/kafka-operations.md):** Kafka Connect and Schema Registry
  APIs, Kafka tools, resetting connectors and handling schema changes.
- **[`docs/decisions.md`](docs/decisions.md):** why the main design choices were made.

### Prerequisites

- Docker Desktop with Kubernetes enabled, and about 6 GB of memory allocated to it
- An Oracle account, to pull the Oracle image from Oracle's container registry
- A Google Cloud project with BigQuery enabled, and the `gcloud` and `bq` command-line tools
- `kubectl` and `curl`

## Designed for extension

1.0.0 runs locally, but the pieces that change when it moves to the cloud are kept separate:

- **Where Oracle lives** is defined only by the `oracle` Service. Pointing it at a VM's address
  changes nothing in the connector config.
- **Connectors are JSON files** in the repository, applied through Connect's REST API, rather than
  settings changed by hand.
- **Credentials are Kubernetes Secrets**, mounted as files. On GKE, the BigQuery key would be
  replaced by Workload Identity and the Oracle password could come from Secret Manager.
- **Every image and plugin version is pinned**, so a rebuild gives the same result.

Not part of 1.0.0: the cloud infrastructure (network, hybrid connectivity, GKE), managing the
Kafka stack with an operator, monitoring, and sizing the JVMs from measurements.

## Licence

[MIT](LICENSE).
