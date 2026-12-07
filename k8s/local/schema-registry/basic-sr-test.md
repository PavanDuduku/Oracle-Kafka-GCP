To smoke test Schema registry: (I used alpine with curl in a 'checkbox' pod)
```
curl schema-registry.cdc.svc.cluster.local:8081/subjects        # expect []
curl schema-registry.cdc.svc.cluster.local:8081/config          # default compatibility level

# Register a test schema
curl -X POST -H "Content-Type: application/vnd.schemaregistry.v1+json" \
  --data '{"schema": "{\"type\":\"string\"}"}' \
  schema-registry.cdc.svc.cluster.local:8081/subjects/smoke-test-value/versions     # expect {"id":1}

curl schema-registry.cdc.svc.cluster.local:8081/subjects        # expect ["smoke-test-value"]
```