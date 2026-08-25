#!/usr/bin/env bash

set -euo pipefail

TASK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_NAMESPACE="task7-gatekeeper-test"
TEST_NAMESPACE_CREATED=false

fail() {
  echo "ОШИБКА: $*" >&2
  exit 1
}

cleanup() {
  if [[ "$TEST_NAMESPACE_CREATED" == true ]]; then
    kubectl delete namespace "$TEST_NAMESPACE" --ignore-not-found --wait=false >/dev/null \
      || echo "ПРЕДУПРЕЖДЕНИЕ: не удалось удалить $TEST_NAMESPACE" >&2
  fi
}

wait_for_crd() {
  local crd="$1"
  local attempt

  for attempt in {1..30}; do
    if kubectl get crd "$crd" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done

  fail "Gatekeeper не создал CRD $crd"
}

expect_denied() {
  local manifest="$1"
  local namespace="$2"
  local output

  if output=$(sed "s/namespace: audit-zone/namespace: $namespace/" "$manifest" \
    | kubectl apply --dry-run=server -f - 2>&1); then
    fail "небезопасный манифест $(basename "$manifest") был разрешён в $namespace"
  fi

  echo "Отклонён $(basename "$manifest"): $output"
}

expect_gatekeeper_denied() {
  local manifest="$1"
  local output=""
  local attempt

  for attempt in {1..10}; do
    if output=$(sed "s/namespace: audit-zone/namespace: $TEST_NAMESPACE/" "$manifest" \
      | kubectl apply --dry-run=server -f - 2>&1); then
      sleep 1
      continue
    fi

    if grep -qi "gatekeeper" <<<"$output"; then
      echo "Gatekeeper отклонил $(basename "$manifest"): $output"
      return 0
    fi

    sleep 1
  done

  fail "нет подтверждения отклонения $(basename "$manifest") со стороны Gatekeeper: $output"
}

command -v kubectl >/dev/null 2>&1 || fail "kubectl не найден"
trap cleanup EXIT

kubectl cluster-info >/dev/null 2>&1 || fail "кластер Kubernetes недоступен"
kubectl get crd constrainttemplates.templates.gatekeeper.sh >/dev/null 2>&1 \
  || fail "Gatekeeper не установлен; выполните установку из README_FOR_REVIEWER.md"

kubectl apply -f "$TASK_DIR/01-create-namespace.yaml" >/dev/null
enforce_level=$(kubectl get namespace audit-zone \
  -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}')
[[ "$enforce_level" == "restricted" ]] \
  || fail "для audit-zone не включён уровень PodSecurity restricted"

kubectl apply -f "$TASK_DIR/gatekeeper/constraint-templates" >/dev/null
wait_for_crd k8sblockprivileged.constraints.gatekeeper.sh
wait_for_crd k8sblockhostpath.constraints.gatekeeper.sh
wait_for_crd k8srequiredcontainersecurity.constraints.gatekeeper.sh
kubectl apply -f "$TASK_DIR/gatekeeper/constraints" >/dev/null

for manifest in "$TASK_DIR"/insecure-manifests/*.yaml; do
  expect_denied "$manifest" audit-zone
done

for manifest in "$TASK_DIR"/secure-manifests/*.yaml; do
  kubectl apply --dry-run=server -f "$manifest" >/dev/null \
    || fail "безопасный манифест $(basename "$manifest") не прошёл проверку"
  echo "Разрешён $(basename "$manifest")"
done

if kubectl get namespace "$TEST_NAMESPACE" >/dev/null 2>&1; then
  fail "временное пространство имён $TEST_NAMESPACE уже существует"
fi

kubectl create namespace "$TEST_NAMESPACE" >/dev/null
TEST_NAMESPACE_CREATED=true
kubectl label namespace "$TEST_NAMESPACE" \
  pod-security.kubernetes.io/enforce=privileged \
  pod-security.kubernetes.io/enforce-version=latest \
  security.prodevelopment.local/container-policy=restricted \
  --overwrite >/dev/null

for manifest in "$TASK_DIR"/insecure-manifests/*.yaml; do
  expect_gatekeeper_denied "$manifest"
done

echo "Проверка завершена: PodSecurity и Gatekeeper применяют ограничения."
