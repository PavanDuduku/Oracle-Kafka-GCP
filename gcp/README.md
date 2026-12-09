# Google Cloud setup

The BigQuery dataset the sink writes to, and the identity it writes with. For 1.0.0 these are
created by hand; the equivalent commands are below so the setup can be repeated, and moved to
Terraform later.

## What is needed

| Resource | Value in this lab | Purpose |
|---|---|---|
| BigQuery dataset | `oracle_replica` | Target for the replicated tables. The sink creates the tables itself |
| Service account | `bq-sink` | The identity the BigQuery sink connector uses |
| Role on the project | `roles/bigquery.jobUser` | Run load and merge jobs. Jobs are a project-level permission |
| Role on the dataset only | `roles/bigquery.dataEditor` | Create and write tables in this dataset, and nowhere else |
| Service account key | `bq-sink-key.json`, kept outside the repository | Lets the sink authenticate from the local cluster |
| Kubernetes Secret | `bq-sink-credentials` in namespace `cdc` | Holds the key, mounted on Kafka Connect |

Two grants at different levels keep the account to the least it needs: it can run jobs in the
project, but can only change data in the one dataset.

## Commands

```bash
PROJECT=<project-id>
REGION=<region>            # the dataset's location cannot be changed after creation
DATASET=oracle_replica
SA_NAME=bq-sink
SA="${SA_NAME}@${PROJECT}.iam.gserviceaccount.com"

gcloud config set project "$PROJECT"
gcloud services enable bigquery.googleapis.com iam.googleapis.com
```

**Dataset**

```bash
bq --location="$REGION" mk --dataset \
  --description "Replica of the Oracle SHOP schema, written by the Kafka Connect BigQuery sink" \
  "${PROJECT}:${DATASET}"
```

**Service account and roles**

```bash
gcloud iam service-accounts create "$SA_NAME" \
  --display-name "Kafka Connect BigQuery sink (local lab)"

gcloud projects add-iam-policy-binding "$PROJECT" \
  --member "serviceAccount:${SA}" --role roles/bigquery.jobUser

bq query --use_legacy_sql=false \
  "GRANT \`roles/bigquery.dataEditor\` ON SCHEMA \`${PROJECT}.${DATASET}\` TO \"serviceAccount:${SA}\""
```

In BigQuery's SQL, a "schema" means a dataset.

**Key, outside the repository**

```bash
mkdir -p ~/secure && chmod 700 ~/secure
gcloud iam service-accounts keys create ~/secure/bq-sink-key.json --iam-account "$SA"
chmod 600 ~/secure/bq-sink-key.json
```

If key creation is refused, an organisation policy (`iam.disableServiceAccountKeyCreation`) is
blocking it.

**Kubernetes Secret**

The key name in the Secret becomes the file name when it is mounted, so it must match the
`keyfile` path in `k8s/local/connect/connectors/bigquery-sink.json`
(`/mnt/secrets/gcp/bq-sink-key.json`):

```bash
kubectl -n cdc create secret generic bq-sink-credentials \
  --from-file=bq-sink-key.json="$HOME/secure/bq-sink-key.json"
```

## Check

```bash
# dataEditor on the dataset
bq show --format=prettyjson "${PROJECT}:${DATASET}" | grep -A3 "$SA"

# Only jobUser at project level
gcloud projects get-iam-policy "$PROJECT" \
  --flatten="bindings[].members" --filter="bindings.members:${SA}" \
  --format="table(bindings.role)"
```

## The key

The key is the one long-lived credential in the lab. It never goes into Git (`.gitignore` blocks
`*-key.json` as a safeguard), and it is local-only: on GKE, Workload Identity lets Kafka Connect
act as the service account with no key at all, and the sink's `keySource` changes from `FILE` to
`APPLICATION_DEFAULT`.

When finished with the lab, delete the key:

```bash
gcloud iam service-accounts keys list --iam-account "$SA"
gcloud iam service-accounts keys delete <key-id> --iam-account "$SA"
```
