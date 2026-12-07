FROM alpine:3 AS downloader

ARG DEBEZIUM_VERSION=3.7.1.Final
ARG OJDBC_VERSION=23.26.4.0.0

RUN apk add --no-cache curl tar \
    && mkdir -p /out/debezium-connector-oracle-${DEBEZIUM_VERSION} \
    && curl -fsSL "https://repo1.maven.org/maven2/io/debezium/debezium-connector-oracle/${DEBEZIUM_VERSION}/debezium-connector-oracle-${DEBEZIUM_VERSION}-plugin.tar.gz" \
       | tar -xz -C "/out/debezium-connector-oracle-${DEBEZIUM_VERSION}" --strip-components=1

RUN curl -fsSL "https://repo1.maven.org/maven2/com/oracle/database/jdbc/ojdbc17/${OJDBC_VERSION}/ojdbc17-${OJDBC_VERSION}.jar" \
    -o "/out/debezium-connector-oracle-${DEBEZIUM_VERSION}/ojdbc17-${OJDBC_VERSION}.jar"


# Hub stage: use confluent-hub CLI to install the BigQuery sink connector
FROM confluentinc/cp-kafka-connect:8.4.1 AS hub

USER root
RUN confluent-hub install --no-prompt wepay/kafka-connect-bigquery:2.5.15
# For kafka-connect:8.4.1, the latest version of the BigQuery sink connector is 2.5.15. As per documentation there is version 2.6, but we can't find it in the hub. So, we are using 2.5.15 which is the latest available version.


# Final runtime image: combine hub plugins + Debezium 3.7.1 + ojdbc17 23.26.x
FROM confluentinc/cp-kafka-connect:8.4.1

ARG DEBEZIUM_VERSION=3.7.1.Final
ARG PLUGIN_ROOT=/usr/share/confluent-hub-components

COPY --chown=appuser:approot --from=hub "${PLUGIN_ROOT}/" "${PLUGIN_ROOT}/"
COPY --chown=appuser:approot --from=downloader /out/debezium-connector-oracle-${DEBEZIUM_VERSION}/ "${PLUGIN_ROOT}/debezium-connector-oracle-${DEBEZIUM_VERSION}/"