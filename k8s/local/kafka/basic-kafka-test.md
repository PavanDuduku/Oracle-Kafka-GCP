Create a Test topic
```  
kubectl exec -it kafka-broker-0 -- kafka-topics \
  --bootstrap-server kafka-broker-0.kafka-headless.cdc.svc.cluster.local:9092 \
  --create --topic cdc-smoke-test --partitions 1 --replication-factor 1
```

Produce a test message
```
kubectl exec -i kafka-broker-0 -- kafka-console-producer \
  --bootstrap-server kafka-broker-0.kafka-headless.cdc.svc.cluster.local:9092 \
  --topic cdc-smoke-test << 'EOF'
hello kafka-broker-0
EOF
```

Consume the test message back
```
kubectl exec -it kafka-broker-0 -- kafka-console-consumer \
  --bootstrap-server kafka-broker-0.kafka-headless.cdc.svc.cluster.local:9092 \
  --topic cdc-smoke-test --from-beginning --max-messages 1
```

Delete the test topic  
```
kubectl exec -it kafka-broker-0 -- kafka-topics \
  --bootstrap-server kafka-broker-0.kafka-headless.cdc.svc.cluster.local:9092 \
  --delete --topic cdc-smoke-test
```


Note: During Dev/Test, when tearing down all objects, remember to empty the directory used for PV. Below command can be used after entering into directory
```
ls | xargs rm -rf
```