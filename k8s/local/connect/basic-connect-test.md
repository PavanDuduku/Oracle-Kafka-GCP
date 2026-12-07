For test-purposes, we can bring up a test container 
- **curlimages/curl**: Docker image for executing a one off curl command inside K8s network & namespace.
- **alpine:3**: Lightweight image to have running container and have necessary packages loaded into it.

```
kubectl run checkbox -it --rm --image=curlimages/curl -- -s kafka-connect.cdc.svc.cluster.local:8083/connector-plugins
```

```
kubectl run checkbox -it --rm --image=alpine:3 -- sh -c "apk add --no-cache curl && curl -s kafka-connect.cdc.svc.cluster.local:8083/connector-plugins"
```

If we want the container to stay up and test more things in the same container we'd remove '-rm' & use something like:  
```
kubectl run checkbox -it --image=alpine:3 -- sh -c "apk add --no-cache curl && curl -s kafka-connect.cdc.svc.cluster.local:8083/connector-plugins && sleep infinity"
```
and then exec/enter into the pod later

Another useful testing container could be busybox, where curl doesn't work but nc, telnet works. So helpful in checking networking
```
kubectl run checkbox --image=busybox -it --rm -- sh
```