#!/bin/bash
set -euo pipefail

NAMESPACE="logging"
TIMEOUT="300s"
KIBANA_NODEPORT="32561"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "[1/6] Adding/updating Elastic Helm repo..."
helm repo add elastic https://helm.elastic.co >/dev/null 2>&1 || true
helm repo update elastic >/dev/null

echo "[2/6] Ensuring namespace '${NAMESPACE}' exists..."
kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

# --- Elasticsearch ---
if helm status elasticsearch -n "${NAMESPACE}" >/dev/null 2>&1; then
  echo "[3/6] Elasticsearch release already exists. Skipping helm install."
else
  echo "[3/6] Installing Elasticsearch via Helm..."
  helm install elasticsearch elastic/elasticsearch \
    -n "${NAMESPACE}" \
    -f "${SCRIPT_DIR}/elasticsearch-values.yaml"
fi

echo "[4/6] Waiting for elasticsearch-master statefulset to appear..."
for i in $(seq 1 30); do
  if kubectl get statefulset elasticsearch-master -n "${NAMESPACE}" >/dev/null 2>&1; then
    break
  fi
  echo "  ... not found yet (${i}/30)"
  sleep 2
done

echo "Waiting for elasticsearch-master rollout to complete (timeout: ${TIMEOUT})..."
kubectl rollout status statefulset/elasticsearch-master -n "${NAMESPACE}" --timeout="${TIMEOUT}"

echo "Waiting for all elasticsearch-master pods to be Ready 1/1 (timeout: ${TIMEOUT})..."
kubectl wait --for=condition=ready pod \
  -l app=elasticsearch-master \
  -n "${NAMESPACE}" \
  --timeout="${TIMEOUT}"

echo "Elasticsearch is fully ready."

# --- Kibana ---
if helm status kibana -n "${NAMESPACE}" >/dev/null 2>&1; then
  echo "[5/6] Kibana release already exists. Skipping helm install."
else
  echo "[5/6] Installing Kibana via Helm..."
  helm install kibana elastic/kibana \
    -n "${NAMESPACE}" \
    -f "${SCRIPT_DIR}/kibana-values.yaml"
fi

echo "Waiting for kibana-kibana deployment to appear..."
for i in $(seq 1 30); do
  if kubectl get deployment kibana-kibana -n "${NAMESPACE}" >/dev/null 2>&1; then
    break
  fi
  echo "  ... not found yet (${i}/30)"
  sleep 2
done

echo "Waiting for kibana-kibana rollout to complete (timeout: ${TIMEOUT})..."
kubectl rollout status deployment/kibana-kibana -n "${NAMESPACE}" --timeout="${TIMEOUT}"

echo "Waiting for kibana pod to be Ready 1/1 (timeout: ${TIMEOUT})..."
kubectl wait --for=condition=ready pod \
  -l app=kibana \
  -n "${NAMESPACE}" \
  --timeout="${TIMEOUT}"

# --- NodePort ---
echo "[6/6] Patching kibana-kibana service to NodePort ${KIBANA_NODEPORT}..."
kubectl patch -n "${NAMESPACE}" svc/kibana-kibana \
  -p "{\"spec\": {\"ports\": [{\"port\": 5601, \"nodePort\": ${KIBANA_NODEPORT}}], \"type\": \"NodePort\"}}"

echo ""
echo "=========================================="
echo "Elastic Stack deployment completed."
echo "=========================================="
echo ""
echo "Pods:"
kubectl get pod -n "${NAMESPACE}"
echo ""
echo "Services:"
kubectl get svc -n "${NAMESPACE}"
echo ""
ES_PASSWORD="$(kubectl get secret -n "${NAMESPACE}" elasticsearch-master-credentials -o jsonpath='{.data.password}' | base64 -d)"
echo "Elastic credentials:"
echo "  User: elastic"
echo "  Pass: ${ES_PASSWORD}"
echo ""
echo "Kibana NodePort: ${KIBANA_NODEPORT}  (http://<node-ip>:${KIBANA_NODEPORT})"
