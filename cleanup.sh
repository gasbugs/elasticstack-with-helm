#!/bin/bash
set -uo pipefail

NAMESPACE="logging"

echo "Uninstalling Helm releases..."
helm uninstall elasticsearch -n "${NAMESPACE}" 2>/dev/null || true
helm uninstall kibana        -n "${NAMESPACE}" 2>/dev/null || true

echo "Cleaning up residual resources in namespace '${NAMESPACE}'..."
kubectl delete role          --all -n "${NAMESPACE}" 2>/dev/null || true
kubectl delete rolebinding   --all -n "${NAMESPACE}" 2>/dev/null || true
kubectl delete sa            --all -n "${NAMESPACE}" 2>/dev/null || true
kubectl delete configmaps    --all -n "${NAMESPACE}" 2>/dev/null || true
kubectl delete jobs          --all -n "${NAMESPACE}" 2>/dev/null || true
kubectl delete deployment    --all -n "${NAMESPACE}" 2>/dev/null || true
kubectl delete daemonset     --all -n "${NAMESPACE}" 2>/dev/null || true
kubectl delete statefulset   --all -n "${NAMESPACE}" 2>/dev/null || true
kubectl delete pvc           --all -n "${NAMESPACE}" 2>/dev/null || true
kubectl delete secrets       --all -n "${NAMESPACE}" 2>/dev/null || true

echo "Removing Fluent Bit cluster-scoped resources..."
kubectl delete clusterrole         fluent-bit-read              2>/dev/null || true
kubectl delete clusterrole         fluent-bit-event-role        2>/dev/null || true
kubectl delete clusterrolebinding  fluent-bit-read              2>/dev/null || true
kubectl delete clusterrolebinding  fluent-bit-event-role-binding 2>/dev/null || true

echo "Cleanup completed."
