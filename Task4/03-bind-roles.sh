#!/usr/bin/env bash

set -euo pipefail

if ! command -v kubectl >/dev/null 2>&1; then
  echo "Не найдена команда kubectl" >&2
  exit 1
fi

for role in \
  propdevelopment-viewer \
  propdevelopment-configurator \
  propdevelopment-secret-reader; do
  if ! kubectl get clusterrole "${role}" >/dev/null 2>&1; then
    echo "Не найдена роль ${role}. Сначала запустите 02-create-roles.sh." >&2
    exit 1
  fi
done

for domain in sales housing finance data; do
  if ! kubectl get namespace "${domain}" >/dev/null 2>&1; then
    echo "Не найдено пространство имён ${domain}. Сначала запустите 02-create-roles.sh." >&2
    exit 1
  fi
done

for domain in sales housing finance data; do
  kubectl -n "${domain}" create rolebinding "${domain}-readers" \
    --clusterrole=propdevelopment-viewer \
    --group="propdevelopment:${domain}:readers" \
    --dry-run=client -o yaml | kubectl apply -f -

  kubectl -n "${domain}" create rolebinding "${domain}-configurators" \
    --clusterrole=propdevelopment-configurator \
    --group="propdevelopment:${domain}:configurators" \
    --dry-run=client -o yaml | kubectl apply -f -

  kubectl -n "${domain}" create rolebinding "${domain}-secret-readers" \
    --clusterrole=propdevelopment-secret-reader \
    --group=propdevelopment:security \
    --dry-run=client -o yaml | kubectl apply -f -
done

kubectl create clusterrolebinding propdevelopment-security-view \
  --clusterrole=propdevelopment-viewer \
  --group=propdevelopment:security \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl create clusterrolebinding propdevelopment-cluster-admins \
  --clusterrole=cluster-admin \
  --group=propdevelopment:cluster-admins \
  --dry-run=client -o yaml | kubectl apply -f -
