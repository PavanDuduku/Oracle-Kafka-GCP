# Schema Registry smoke test

To smoke test Schema registry: (I used alpine with curl in a 'checkbox' pod, check [`testing-inside-the-cluster`](../README.md#testing-inside-the-cluster))
```bash
curl schema-registry.cdc.svc.cluster.local:8081/subjects        # expect []
curl schema-registry.cdc.svc.cluster.local:8081/config          # default compatibility level
```

Register a test schema
```bash
curl -X POST -H "Content-Type: application/vnd.schemaregistry.v1+json" \
  --data '{"schema": "{\"type\":\"string\"}"}' \
  schema-registry.cdc.svc.cluster.local:8081/subjects/smoke-test-value/versions     # expect {"id":1}

curl schema-registry.cdc.svc.cluster.local:8081/subjects        # expect ["smoke-test-value"]
```
Delete the test schema
```bash
curl -X DELETE schema-registry.cdc.svc.cluster.local:8081/subjects/smoke-test-value  # expect [1]

curl -X DELETE schema-registry.cdc.svc.cluster.local:8081/subjects/smoke-test-value?permanent=true   # expect [1]
```