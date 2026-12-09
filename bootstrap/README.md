# Bootstrap

Terraform stores its state in GCS, so the state bucket has to exist before Terraform can run.
It is created once, by hand, with the commands below.

## Design

- State buckets live in a dedicated state project, separate from the environments they serve.
  Deleting an environment project never deletes its state.
- One bucket per environment, named `<environment-project-id>-tfstate`.
  This limits the blast radius and allows per-environment access for CI.
- Buckets are versioned, private and IAM-only. Lifecycle rules that limit old versions were set
  in the console and are not scripted here. Soft delete covers accidental deletion.

## Create a state bucket

```bash
STATE_PROJECT=<state-project-id>
ENV_PROJECT=<environment-project-id>
BUCKET="${ENV_PROJECT}-tfstate"

gcloud storage buckets create "gs://${BUCKET}" \
  --project="${STATE_PROJECT}" \
  --location=us-central1 \
  --uniform-bucket-level-access \
  --public-access-prevention

gcloud storage buckets update "gs://${BUCKET}" --versioning
```