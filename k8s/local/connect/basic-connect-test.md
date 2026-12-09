# Kafka Connect smoke test

Check that both connector plugins loaded (from a test pod, see [Testing inside the cluster](../README.md#testing-inside-the-cluster)):

```
curl -s kafka-connect.cdc.svc.cluster.local:8083/connector-plugins
```

The list should include `io.debezium.connector.oracle.OracleConnector` and
`com.wepay.kafka.connect.bigquery.BigQuerySinkConnector`.
