#!/bin/bash
set -euo pipefail

# 1. 기존 Secret에서 Elasticsearch 패스워드 추출
ES_PASSWORD=$(kubectl get secret -n logging elasticsearch-master-credentials -o jsonpath='{.data.password}' | base64 -d)

if [ -z "$ES_PASSWORD" ]; then
    echo "Error: Could not fetch password from secret 'elasticsearch-master-credentials' in 'logging' namespace."
    exit 1
fi

echo "Successfully fetched Elasticsearch password."

# 2. 로깅 네임스페이스 생성 (이미 존재하면 무시)
kubectl create namespace logging --dry-run=client -o yaml | kubectl apply -f -

# 3. 메인 Fluent Bit용 ServiceAccount 생성
kubectl create sa fluent-bit -n logging --dry-run=client -o yaml | kubectl apply -f -

# 4. 전체 매니페스트 적용 (Secrets, ConfigMaps, DaemonSet, Deployment 등)
cat <<EOF | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: fluent-bit-read
rules:
- apiGroups: [""]
  resources:
  - namespaces
  - pods
  - pods/log
  verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: fluent-bit-read
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: fluent-bit-read
subjects:
- kind: ServiceAccount
  name: fluent-bit
  namespace: logging
---
apiVersion: v1
kind: Secret
metadata:
  name: fluent-bit-secrets
  namespace: logging
type: Opaque
stringData:
  ES_USER_LOGS: "elastic"
  ES_PASS_LOGS: "$ES_PASSWORD"
  ES_USER_EVENTS: "elastic"
  ES_PASS_EVENTS: "$ES_PASSWORD"
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: fluent-bit-config
  namespace: logging
  labels:
    k8s-app: fluent-bit
data:
  fluent-bit.conf: |
    [SERVICE]
        Flush         1
        Log_Level     info
        Daemon        off
        Parsers_File  parsers.conf
        Health_Check  On
        HTTP_Server   On
        HTTP_Listen   0.0.0.0
        HTTP_Port     2020

    @INCLUDE input-kubernetes.conf
    @INCLUDE input-syslog.conf
    @INCLUDE filter-kubernetes.conf
    @INCLUDE output-elasticsearch.conf

  input-syslog.conf: |
    [INPUT]
        Name           tail
        Tag            node.syslog
        Path           /var/log/syslog
        Parser         syslog
        DB             /var/log/flb_syslog.db
        Mem_Buf_Limit  5MB
        Skip_Long_Lines On
        Refresh_Interval 10

  input-kubernetes.conf: |
    [INPUT]
        Name             tail
        Tag              kube.app.*
        Path             /var/log/containers/*.log
        Exclude_Path     /var/log/containers/nx*.log
        Parser           containerd
        DB               /var/log/flb_kube.db
        Mem_Buf_Limit    5MB
        Skip_Long_Lines  On
        Refresh_Interval 10

    [INPUT]
        Name              tail
        Tag               kube.nginx.*
        Path              /var/log/containers/nx*.log
        Parser            containerd
        DB                /var/log/flb_kube_nginx.db
        Mem_Buf_Limit     5MB
        Skip_Long_Lines   On
        Refresh_Interval  10

  filter-kubernetes.conf: |
    [FILTER]
        Name                kubernetes
        Match               kube.app.*
        Kube_URL            https://kubernetes.default.svc:443
        Kube_CA_File        /var/run/secrets/kubernetes.io/serviceaccount/ca.crt
        Kube_Token_File     /var/run/secrets/kubernetes.io/serviceaccount/token
        Kube_Tag_Prefix     kube.app.var.log.containers.
        Merge_Log           On
        Merge_Log_Key       log_processed
        K8S-Logging.Parser  On
        K8S-Logging.Exclude Off
        Annotations         Off

    [FILTER]
        Name                kubernetes
        Match               kube.nginx.*
        Kube_URL            https://kubernetes.default.svc:443
        Kube_CA_File        /var/run/secrets/kubernetes.io/serviceaccount/ca.crt
        Kube_Token_File     /var/run/secrets/kubernetes.io/serviceaccount/token
        Kube_Tag_Prefix     kube.nginx.var.log.containers.
        Merge_Log           On
        Merge_Log_Key       log_processed
        K8S-Logging.Parser  On
        K8S-Logging.Exclude Off
        Annotations         Off

    [FILTER]
        Name         parser
        Match        kube.nginx.*
        Key_Name     log
        Parser       nginx
        Reserve_Data On

  output-elasticsearch.conf: |
    [OUTPUT]
        Name            es
        Match           kube.app.*
        Host            elasticsearch-master.logging
        Port            9200
        Logstash_Format On
        Logstash_Prefix k8s-app
        Logstash_DateFormat %Y.%m.%d
        HTTP_User       \${ES_USER_LOGS}
        HTTP_Passwd     \${ES_PASS_LOGS}
        TLS             On
        TLS.Verify      Off
        Suppress_Type_Name On
        Retry_Limit     False

    [OUTPUT]
        Name            es
        Match           kube.nginx.*
        Host            elasticsearch-master.logging
        Port            9200
        Logstash_Format On
        Logstash_Prefix k8s-nginx
        Logstash_DateFormat %Y.%m.%d
        HTTP_User       \${ES_USER_LOGS}
        HTTP_Passwd     \${ES_PASS_LOGS}
        TLS             On
        TLS.Verify      Off
        Suppress_Type_Name On
        Retry_Limit     False

    [OUTPUT]
        Name            es
        Match           node.syslog
        Host            elasticsearch-master.logging
        Port            9200
        Logstash_Format On
        Logstash_Prefix k8s-node-syslog
        Logstash_DateFormat %Y.%m.%d
        HTTP_User       \${ES_USER_LOGS}
        HTTP_Passwd     \${ES_PASS_LOGS}
        TLS             On
        TLS.Verify      Off
        Suppress_Type_Name On
        Retry_Limit     False

  parsers.conf: |
    [PARSER]
        Name   apache
        Format regex
        Regex  ^(?<host>[^ ]*) [^ ]* (?<user>[^ ]*) \[(?<time>[^\]]*)\] "(?<method>\S+)(?: +(?<path>[^\"]*?)(?: +\S*)?)?" (?<code>[^ ]*) (?<size>[^ ]*)(?: "(?<referer>[^\"]*)" "(?<agent>[^\"]*)")?$
        Time_Key time
        Time_Format %d/%b/%Y:%H:%M:%S %z

    [PARSER]
        Name   apache2
        Format regex
        Regex  ^(?<host>[^ ]*) [^ ]* (?<user>[^ ]*) \[(?<time>[^\]]*)\] "(?<method>\S+)(?: +(?<path>[^ ]*) +\S*)?" (?<code>[^ ]*) (?<size>[^ ]*)(?: "(?<referer>[^\"]*)" "(?<agent>[^\"]*)")?$
        Time_Key time
        Time_Format %d/%b/%Y:%H:%M:%S %z

    [PARSER]
        Name   apache_error
        Format regex
        Regex  ^\[[^ ]* (?<time>[^\]]*)\] \[(?<level>[^\]]*)\](?: \[pid (?<pid>[^\]]*)\])?( \[client (?<client>[^\]]*)\])? (?<message>.*)$

    [PARSER]
        Name   nginx
        Format regex
        Regex  ^(?<remote>[^ ]*) (?<host>[^ ]*) (?<user>[^ ]*) \[(?<time>[^\]]*)\] "(?<method>\S+)(?: +(?<path>[^\"]*?)(?: +\S*)?)?" (?<code>[^ ]*) (?<size>[^ ]*)(?: "(?<referer>[^\"]*)" "(?<agent>[^\"]*)")?(?: "(?<extra>[^\"]*)")?$
        Time_Key time
        Time_Format %d/%b/%Y:%H:%M:%S %z

    [PARSER]
        Name   json
        Format json
        Time_Key time
        Time_Format %d/%b/%Y:%H:%M:%S %z

    [PARSER]
        Name        docker
        Format      json
        Time_Key    time
        Time_Format %Y-%m-%dT%H:%M:%S.%L
        Time_Keep   On

    [PARSER]
        Name        syslog
        Format      regex
        Regex       ^\<(?<pri>[0-9]+)\>(?<time>[^ ]* {1,2}[^ ]* [^ ]*) (?<host>[^ ]*) (?<ident>[a-zA-Z0-9_\/\.\-]*)(?:\[(?<pid>[0-9]+)\])?(?:[^\:]*\:)? *(?<message>.*)$
        Time_Key    time
        Time_Format %b %d %H:%M:%S

    [PARSER]
        Name containerd
        Format regex
        Regex ^(?<time>[^ ]+) (?<stream>stdout|stderr) (?<logtag>[^ ]*) (?<log>.*)$
        Time_Key time
        Time_Format %Y-%m-%dT%H:%M:%S.%LZ
---
apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: fluent-bit
  namespace: logging
  labels:
    k8s-app: fluent-bit-logging
    version: v1
    kubernetes.io/cluster-service: "true"
spec:
  selector:
    matchLabels:
      k8s-app: fluent-bit-logging
  template:
    metadata:
      labels:
        k8s-app: fluent-bit-logging
        version: v1
        kubernetes.io/cluster-service: "true"
      annotations:
        prometheus.io/scrape: "true"
        prometheus.io/port: "2020"
        prometheus.io/path: /api/v1/metrics/prometheus
    spec:
      serviceAccountName: fluent-bit
      tolerations:
      - key: node-role.kubernetes.io/master
        operator: Exists
        effect: NoSchedule
      - key: node-role.kubernetes.io/control-plane
        operator: Exists
        effect: NoSchedule
      containers:
      - name: fluent-bit
        image: amazon/aws-for-fluent-bit:2.32.4
        imagePullPolicy: Always
        env:
          - name: ES_USER_LOGS
            valueFrom:
              secretKeyRef:
                name: fluent-bit-secrets
                key: ES_USER_LOGS
          - name: ES_PASS_LOGS
            valueFrom:
              secretKeyRef:
                name: fluent-bit-secrets
                key: ES_PASS_LOGS
        resources:
          limits:
            memory: 200Mi
          requests:
            cpu: 100m
            memory: 100Mi
        livenessProbe:
          httpGet:
            path: /api/v1/health
            port: 2020
          initialDelaySeconds: 30
          periodSeconds: 15
        readinessProbe:
          httpGet:
            path: /api/v1/health
            port: 2020
          initialDelaySeconds: 15
          periodSeconds: 15
        ports:
          - containerPort: 2020
        volumeMounts:
        - name: varlog
          mountPath: /var/log
        - name: varlibdockercontainers
          mountPath: /var/lib/docker/containers
          readOnly: true
        - name: fluent-bit-config
          mountPath: /fluent-bit/etc/
      terminationGracePeriodSeconds: 10
      volumes:
      - name: varlog
        hostPath:
          path: /var/log
      - name: varlibdockercontainers
        hostPath:
          path: /var/lib/docker/containers
      - name: fluent-bit-config
        configMap:
          name: fluent-bit-config
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: fluent-bit-event-collector
  namespace: logging
spec:
  replicas: 1
  selector:
    matchLabels:
      app: fluent-bit-event-collector
  template:
    metadata:
      labels:
        app: fluent-bit-event-collector
    spec:
      serviceAccountName: fluent-bit-event-sa
      containers:
      - name: fluent-bit
        image: fluent/fluent-bit:latest
        env:
          - name: ES_USER_EVENTS
            valueFrom:
              secretKeyRef:
                name: fluent-bit-secrets
                key: ES_USER_EVENTS
          - name: ES_PASS_EVENTS
            valueFrom:
              secretKeyRef:
                name: fluent-bit-secrets
                key: ES_PASS_EVENTS
        resources:
          limits:
            memory: 100Mi
          requests:
            cpu: 50m
            memory: 50Mi
        livenessProbe:
          httpGet:
            path: /api/v1/health
            port: 2020
          initialDelaySeconds: 30
          periodSeconds: 15
        readinessProbe:
          httpGet:
            path: /api/v1/health
            port: 2020
          initialDelaySeconds: 15
          periodSeconds: 15
        volumeMounts:
        - name: fluent-bit-event-config
          mountPath: /fluent-bit/etc/
      volumes:
      - name: fluent-bit-event-config
        configMap:
          name: fluent-bit-event-config
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: fluent-bit-event-config
  namespace: logging
data:
  fluent-bit.conf: |
    [SERVICE]
        Flush        1
        Log_Level    info
        Health_Check On
        HTTP_Server  On
        HTTP_Listen  0.0.0.0
        HTTP_Port    2020

    [INPUT]
        Name              kubernetes_events
        Tag               k8s_events
        Interval_Sec      5
        Kube_URL          https://kubernetes.default.svc
        Kube_CA_File      /var/run/secrets/kubernetes.io/serviceaccount/ca.crt
        Kube_Token_File   /var/run/secrets/kubernetes.io/serviceaccount/token

    [OUTPUT]
        Name            es
        Match           k8s_events
        Host            elasticsearch-master.logging
        Port            9200
        Logstash_Format On
        Logstash_Prefix k8s-events
        Logstash_DateFormat %Y.%m.%d
        HTTP_User       \${ES_USER_EVENTS}
        HTTP_Passwd     \${ES_PASS_EVENTS}
        TLS             On
        TLS.Verify      Off
        Suppress_Type_Name On
        Retry_Limit     False
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: fluent-bit-event-sa
  namespace: logging
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: fluent-bit-event-role
rules:
  - apiGroups: [""]
    resources:
      - namespaces
      - pods
      - events
    verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: fluent-bit-event-role-binding
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: fluent-bit-event-role
subjects:
  - kind: ServiceAccount
    name: fluent-bit-event-sa
    namespace: logging
EOF

echo "------------------------------------------------"
echo "Deployment completed. Checking pod status..."
echo "------------------------------------------------"
kubectl get pod -n logging
