# Local Kubernetes stack

The Kafka side of the CDC pipeline, running on Docker Desktop's single-node Kubernetes cluster:
a single-node Kafka broker in KRaft mode, Schema Registry, and Kafka Connect running two
connectors, the Debezium Oracle source and the BigQuery sink. Oracle itself runs outside the
cluster, in Docker (see [`oracle/`](../../oracle/README.md)), and the sink writes to a BigQuery
dataset (see [`gcp/`](../../gcp/README.md)).

```
k8s/local/
├── namespace.yaml               Namespace "cdc" for everything below
├── oracle-service.yaml          Service "oracle", pointing at the Oracle container on the host
├── kafka/
│   ├── kafka-pv.yaml            PersistentVolume on a folder of the host machine
│   └── confluent-kafka.yaml     Headless Service, PersistentVolumeClaim and StatefulSet
├── schema-registry/
│   └── schema-registry.yaml     Service and Deployment
└── connect/
    ├── kafka-connect.yaml       Service and Deployment (custom image)
    └── connectors/
        ├── oracle-source.json   Debezium Oracle source connector config
        └── bigquery-sink.json   BigQuery sink connector config
```

```
 Oracle container (Docker, port 1521 on the host)
        ▲
        │  host.docker.internal:1521
 ┌──────┼───────────────────────────────────────────── namespace cdc ─┐
 │  Service "oracle" (ExternalName)                                   │
 │        ▲                                                           │
 │  Kafka Connect                                                     │
 │   ├─ oracle-source ──────► Kafka broker (KRaft, combined)          │
 │   └─ bigquery-sink ◄─────┘        ▲                                │
 │        │   └────────► Schema Registry (both connectors)            │
 └────────┼───────────────────────────────────────────────────────────┘
          ▼
   BigQuery dataset (Google Cloud)
```

## Prerequisites

- Docker Desktop with Kubernetes enabled, and `kubectl config current-context` showing `docker-desktop`
- Docker Desktop memory set to about 6 GB (Oracle takes about 1.5 to 2 GB, the stack below about 2.5 GB)
- Oracle running and set up as described in [`oracle/README.md`](../../oracle/README.md)
- The BigQuery dataset, service account and key from [`gcp/README.md`](../../gcp/README.md)
- The folder used by the Kafka PersistentVolume exists on the host (see `kafka/kafka-pv.yaml`)

## Bring the stack up

Run from `k8s/local/`. Each step waits until the previous component is ready, because
Schema Registry needs Kafka and Connect needs both.

**1. Namespace and the Oracle Service**

```bash
kubectl apply -f namespace.yaml -f oracle-service.yaml  
# Change namespace in context
kubectl config set-context --current --namespace=cdc
```

**2. Kafka**

```bash
kubectl apply -f kafka/
kubectl rollout status statefulset/kafka-broker
```

The PersistentVolume is cluster-scoped and the claim binds to it by its `storageClassName`
(`local-storage`). If the claim shows `Pending` for long, see [Tearing down](#tearing-down-and-starting-again). For smoke test, see [`kafka/basic-kafka-test.md`](kafka/basic-kafka-test.md)

**3. Schema Registry**

```bash
kubectl apply -f schema-registry/
kubectl rollout status deployment/schema-registry
```

For smoke test, see [`schema-registry/basic-sr-test.md`](schema-registry/basic-sr-test.md)

**4. Kafka Connect**

**Important**: build the [custom image](#the-custom-kafka-connect-image) and create **both**
[Secrets](#secrets) first. The Deployment mounts them, so the pod stays in `ContainerCreating`
until they exist. Then:

```bash
kubectl apply -f connect/kafka-connect.yaml
kubectl rollout status deployment/kafka-connect
```
Check the connector plugins loaded: [`connect/basic-connect-test.md`](connect/basic-connect-test.md)

**5. The connectors**

Connect's REST API is reached through a port-forward. `PUT .../config` creates the connector or
updates it, so it is safe to run again after editing the file:

Open a separate terminal and run below command
```bash
kubectl port-forward svc/kafka-connect 8083:8083
```
Switch to regular terminal
```bash
curl -X PUT -H "Content-Type: application/json" \
  --data @connect/connectors/oracle-source.json \
  localhost:8083/connectors/oracle-source/config

curl -s localhost:8083/connectors/oracle-source/status
```

Wait until the snapshot has finished (the topic message counts in
[`docs/verify-cdc.md`](../../docs/verify-cdc.md#1-the-snapshot)), then deploy the sink the same way:

```bash
curl -X PUT -H "Content-Type: application/json" \
  --data @connect/connectors/bigquery-sink.json \
  localhost:8083/connectors/bigquery-sink/config

curl -s localhost:8083/connectors/bigquery-sink/status
```

Each connector and its task should be `RUNNING`. The sink creates the tables in BigQuery itself.
Day-to-day start, stop and pause routines are in [`docs/operations.md`](../../docs/operations.md),
and connector operations in [`docs/kafka-operations.md`](../../docs/kafka-operations.md).

## The Oracle Service

`oracle-service.yaml` is a Service of type `ExternalName`. It has no pods behind it. It is a DNS
alias: a lookup of `oracle.cdc.svc.cluster.local` returns a CNAME to `host.docker.internal`, which
Docker Desktop resolves to the host machine. The connector then connects to port 1521 there, which
`docker run -p 1521:1521` published from the Oracle container.

An `ExternalName` Service does no proxying, load balancing or port mapping. The port in the
connector config must be the port Oracle is actually published on.

Connectors only ever refer to `oracle.cdc.svc.cluster.local`, never to `host.docker.internal`.
When Oracle moves, for example to a VM in a cloud network, only this Service changes (to a Service
without a selector, with an endpoint at the VM's IP), and the connector config stays the same.

## Which address goes where

The manifests use four kinds of address. Choosing the wrong one is the most common reason a
component starts but cannot be reached.

| Kind | Used for | Examples in this stack | Why |
|---|---|---|---|
| `0.0.0.0` | What a process **listens** on | `KAFKA_LISTENERS`, `SCHEMA_REGISTRY_LISTENERS` | Accept connections on every network interface of the pod. With `localhost`, only processes inside the same pod could connect |
| `localhost` | A process talking **to itself** | `KAFKA_CONTROLLER_QUORUM_VOTERS=1@localhost:9093` | The broker and controller run in the same process, so the controller quorum is reached locally. This only works for a single combined node: with several nodes, each voter must be reachable by the others |
| Pod IP (Downward API) | How an instance **identifies itself** to other instances of the same component | `SCHEMA_REGISTRY_HOST_NAME`, `CONNECT_REST_ADVERTISED_HOST_NAME` | Followers forward requests to the leader at this address. It must point at one specific pod, so a Service name would be wrong as soon as there are two replicas |
| DNS name | How **clients** find a component | `schema-registry.cdc.svc.cluster.local`, `kafka-connect.cdc.svc.cluster.local`, `oracle.cdc.svc.cluster.local` | Stable while pods are replaced. Stateless components are reached through their Service name |
| Pod DNS name (headless Service) | Kafka's **advertised** address and the bootstrap address | `kafka-broker-0.kafka-headless.cdc.svc.cluster.local:9092` | A Kafka client connects to the bootstrap address, then uses the address the broker advertises for everything else. It must resolve from wherever the clients run. Never advertise `0.0.0.0` or `localhost` |

Because Kafka advertises a cluster DNS name, clients outside the cluster cannot use the broker even
through a port-forward: the first connection works, then the client is told to use an address it
cannot resolve. Reaching Kafka from outside needs a second listener with its own advertised address.

## Secrets

Kafka Connect needs two credentials, each kept in a Kubernetes Secret, created by command rather
than from a committed file, and mounted read-only as files:

| Secret | Contents | Mounted at | Used by |
|---|---|---|---|
| `oracle-cdc-credentials` | `oracle.properties` with the `c##dbzuser` password | `/mnt/secrets/oracle` | `oracle-source` |
| `bq-sink-credentials` | `bq-sink-key.json`, the service account key | `/mnt/secrets/gcp` | `bigquery-sink` |

### The Oracle password

A connector's config is stored in plain text in the `_connect-configs` topic and returned by the
REST API, so the password never appears in it. Three pieces work together:

1. **A Secret holding a properties file.** The key becomes the file name, the value its contents.
   The password must match the one set for `c##dbzuser` in `oracle/setup/03_cdc_user.sql`:

   ```bash
   kubectl create secret generic oracle-cdc-credentials \
     --from-literal=oracle.properties='password=<cdc-password>'
   ```

   It is created by command, not from a committed file, so it never enters Git.

2. **A volume mount on the Connect Deployment.** The Secret is mounted read-only at
   `/mnt/secrets/oracle`, so the container sees `/mnt/secrets/oracle/oracle.properties`.

3. **A config provider registered on the Connect worker**, with two environment variables:

   ```yaml
   - name: CONNECT_CONFIG_PROVIDERS
     value: "file"
   - name: CONNECT_CONFIG_PROVIDERS_FILE_CLASS
     value: "org.apache.kafka.common.config.provider.FileConfigProvider"
   ```

   The connector config then refers to the password as
   `${file:/mnt/secrets/oracle/oracle.properties:password}`. Connect replaces it with the value
   when it starts the connector. The stored config and the REST API only ever show the placeholder.

Without step 3, the placeholder is passed to Oracle as the literal password, and the connector
fails with ORA-01017. To change the password, update the Secret and restart the connector.

### The BigQuery key

Created from the key file as described in [`gcp/README.md`](../../gcp/README.md#commands):

```bash
kubectl create secret generic bq-sink-credentials \
  --from-file=bq-sink-key.json="$HOME/secure/bq-sink-key.json"
```

The sink reads the file directly: `keySource` is `FILE` and `keyfile` is
`/mnt/secrets/gcp/bq-sink-key.json` in `bigquery-sink.json`, so no config provider is needed. The
key name in the Secret becomes the file name, so the two must match.

## The custom Kafka Connect image

The base `confluentinc/cp-kafka-connect` image ships without the connectors this pipeline needs.
`connect-image/Dockerfile` builds an image with them added, in three stages:

- **Download stage:** fetches the Debezium Oracle connector plugin and Oracle's JDBC driver
  (`ojdbc17`) from Maven Central, with both versions as build arguments.
- **Hub stage:** installs the BigQuery sink connector with `confluent-hub`.
- **Final stage:** the same Confluent base image, with both plugins copied into
  `/usr/share/confluent-hub-components`. The download tools never reach the final image.

The JDBC driver sits **inside the Debezium plugin folder**. Connect loads each plugin folder with
its own isolated classloader, so the driver is only visible to Debezium if it is in the same folder.

Build from the repository root:

```bash
docker build -t cdc-kafka-connect:0.1.0 connect-image/
```

Docker Desktop's Kubernetes uses the same image store as the local Docker engine, so the image
does not need pushing to a registry. Give every rebuild with different contents a new tag and
update `kafka-connect.yaml`: with the same tag, a pod could keep running the old cached image.


## Common to every component

- **`enableServiceLinks: false`** in every pod spec. Kubernetes otherwise injects variables such as
  `KAFKA_PORT` for each Service, and the Confluent images read any variable with their prefix
  as configuration.
- **Replication factor 1** for every internal topic (`_schemas`, `_connect-configs`,
  `_connect-offsets`, `_connect-status`, consumer offsets). Their defaults expect three brokers.
- **Fixed heap sizes with memory limits above them**, leaving room for memory the JVM uses outside
  the heap:

  | Component | Heap | Memory request and limit |
  |---|---|---|
  | Kafka broker | 512 MB | 768Mi request, 1Gi limit |
  | Schema Registry | 256 MB | 512Mi |
  | Kafka Connect | 512 MB | 1Gi |

  These are starting values, to be revised from measurements.
- **Connect uses the `Recreate` update strategy.** A rolling update starts the new pod before
  stopping the old one, and two 1 GiB Connect pods do not fit alongside the rest on a laptop.
  `Recreate` stops the old pod first, at the cost of a short gap; the connectors resume from their
  saved offsets.

## Testing inside the cluster

Services in the cluster are not reachable from the host directly, apart from Connect through a
port-forward. Short-lived pods in the `cdc` namespace are the simplest way to test from the inside.

**One-off HTTP request** with `curlimages/curl`, deleted when it finishes:

```bash
kubectl run checkbox -it --rm --restart=Never --image=curlimages/curl -- \
  -s kafka-connect.cdc.svc.cluster.local:8083/connector-plugins
```

**A pod that stays up** for several tests, with `alpine` and `curl` installed:

```bash
kubectl run checkbox --image=alpine:3 -- sh -c "apk add --no-cache curl && sleep infinity"
kubectl exec -it checkbox -- sh  
# when finished
kubectl delete pod checkbox
```

**Network checks** with `busybox`, which has `nc`, `nslookup` and `telnet` but no `curl`:

```bash
kubectl run checkbox -it --rm --restart=Never --image=busybox -- sh
nslookup oracle
nc -zv oracle 1521
```

## Tearing down and starting again

Remove components in the reverse order they were created:

```bash
curl -X DELETE localhost:8083/connectors/bigquery-sink
curl -X DELETE localhost:8083/connectors/oracle-source
kubectl delete -f connect/kafka-connect.yaml
kubectl delete -f schema-registry/
kubectl delete -f kafka/
```

Deleting the manifests does not delete Kafka's data. The PersistentVolume uses the `Retain`
policy, so the files stay in the host folder set in `kafka/kafka-pv.yaml`. That is what lets the
stack come back with its topics intact.

**For a completely clean start**, empty that folder before applying again:

```bash
rm -rf /path/to/pv-folder/*
```

Use the full path rather than running a delete in the current directory, so it cannot remove
the wrong folder by mistake. A clean start is needed when changing `CLUSTER_ID`, which Kafka
writes into the data folder on first start and checks on every start after.

Wiping Kafka also wipes everything stored in its topics: Schema Registry's schemas and Connect's
connector configs and offsets. Both connectors then need deploying again: the source takes a new
snapshot of the Oracle tables, and the sink reads the new topics from the beginning. The Secrets
and the BigQuery tables are not affected.

**If the PersistentVolumeClaim stays `Pending` after reapplying**, the PersistentVolume is probably
in `Released` state: a `Retain` volume keeps a reference to its old claim and will not bind to a
new one. Delete and recreate it (the data in the folder is not affected):

```bash
kubectl get pv kafka-broker-pv
kubectl delete pv kafka-broker-pv
kubectl apply -f kafka/kafka-pv.yaml
```
