#!/usr/bin/env bash
# Cordon em todos os nós + rollout restart. Os novos pods ficam Pending; o Karpenter
# lança nós novos para agendá-los; os nós antigos (em cordon) podem ser descartados depois.
# Uso: ./scripts/cordon-and-rollout.sh
set -e

echo "=== 1. Cordon em todos os nós ==="
kubectl get nodes -o name | xargs -I {} kubectl cordon {}
echo ""

echo "=== 2. Rollout restart: deployments ==="
for ns in $(kubectl get ns -o jsonpath='{.items[*].metadata.name}'); do
  for d in $(kubectl get deployment -n "$ns" -o name 2>/dev/null); do
    kubectl rollout restart -n "$ns" "$d" 2>/dev/null || true
  done
done
echo ""

echo "=== 3. Rollout restart: statefulsets ==="
for ns in $(kubectl get ns -o jsonpath='{.items[*].metadata.name}'); do
  for s in $(kubectl get statefulset -n "$ns" -o name 2>/dev/null); do
    kubectl rollout restart -n "$ns" "$s" 2>/dev/null || true
  done
done
echo ""

echo "=== 4. Rollout restart: daemonsets ==="
for ns in $(kubectl get ns -o jsonpath='{.items[*].metadata.name}'); do
  for d in $(kubectl get daemonset -n "$ns" -o name 2>/dev/null); do
    kubectl rollout restart -n "$ns" "$d" 2>/dev/null || true
  done
done
echo ""

echo "Concluído. Nós antigos estão em cordon; novos pods Pending farão o Karpenter lançar nós novos."
echo "Os nós antigos podem ser removidos depois (drain/delete ou deixar o Karpenter desprovisionar)."
