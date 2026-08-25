#!/usr/bin/env bash

set -euo pipefail

for command_name in kubectl openssl base64; do
  if ! command -v "${command_name}" >/dev/null 2>&1; then
    echo "Не найдена команда: ${command_name}" >&2
    exit 1
  fi
done

if ! kubectl cluster-info >/dev/null 2>&1; then
  echo "Кластер Kubernetes недоступен. Сначала запустите Minikube." >&2
  exit 1
fi

OUTPUT_DIR="${1:-${TMPDIR:-/tmp}/propdevelopment-kube-users}"
mkdir -p "${OUTPUT_DIR}"
chmod 700 "${OUTPUT_DIR}"

CURRENT_CLUSTER="$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')"
SERVER="$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')"
CA_DATA="$(kubectl config view --minify --flatten --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')"

if [[ -z "${CURRENT_CLUSTER}" || -z "${SERVER}" || -z "${CA_DATA}" ]]; then
  echo "Не удалось получить адрес или сертификат текущего кластера." >&2
  exit 1
fi

decode_base64() {
  if base64 --help 2>&1 | grep -q -- '--decode'; then
    base64 --decode
  else
    base64 -D
  fi
}

CA_FILE="${OUTPUT_DIR}/cluster-ca.crt"
printf '%s' "${CA_DATA}" | decode_base64 >"${CA_FILE}"
chmod 600 "${CA_FILE}"

# Имя пользователя | группа RBAC | пространство имён по умолчанию
USERS=(
  "sales-viewer|propdevelopment:sales:readers|sales"
  "housing-configurator|propdevelopment:housing:configurators|housing"
  "security-auditor|propdevelopment:security|default"
  "platform-admin|propdevelopment:cluster-admins|default"
)

for record in "${USERS[@]}"; do
  IFS='|' read -r username group namespace <<<"${record}"

  key_file="${OUTPUT_DIR}/${username}.key"
  csr_file="${OUTPUT_DIR}/${username}.csr"
  cert_file="${OUTPUT_DIR}/${username}.crt"
  kubeconfig_file="${OUTPUT_DIR}/${username}.kubeconfig"
  csr_name="propdevelopment-${username}"

  openssl genrsa -out "${key_file}" 3072 >/dev/null 2>&1
  chmod 600 "${key_file}"
  openssl req -new \
    -key "${key_file}" \
    -out "${csr_file}" \
    -subj "/CN=${username}/O=${group}"

  request="$(base64 <"${csr_file}" | tr -d '\n')"

  if kubectl get certificatesigningrequest "${csr_name}" >/dev/null 2>&1; then
    kubectl delete certificatesigningrequest "${csr_name}" >/dev/null
  fi

  kubectl apply -f - >/dev/null <<EOF
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: ${csr_name}
spec:
  request: ${request}
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 7776000
  usages:
    - client auth
EOF

  kubectl certificate approve "${csr_name}" >/dev/null

  certificate_data=""
  for _ in {1..20}; do
    certificate_data="$(kubectl get certificatesigningrequest "${csr_name}" \
      -o jsonpath='{.status.certificate}')"
    if [[ -n "${certificate_data}" ]]; then
      break
    fi
    sleep 0.5
  done

  if [[ -z "${certificate_data}" ]]; then
    echo "Кластер не выпустил сертификат для ${username}." >&2
    exit 1
  fi

  printf '%s' "${certificate_data}" | decode_base64 >"${cert_file}"
  chmod 600 "${cert_file}"

  kubectl config set-cluster "${CURRENT_CLUSTER}" \
    --server="${SERVER}" \
    --certificate-authority="${CA_FILE}" \
    --embed-certs=true \
    --kubeconfig="${kubeconfig_file}" >/dev/null
  kubectl config set-credentials "${username}" \
    --client-certificate="${cert_file}" \
    --client-key="${key_file}" \
    --embed-certs=true \
    --kubeconfig="${kubeconfig_file}" >/dev/null
  kubectl config set-context "${username}@${CURRENT_CLUSTER}" \
    --cluster="${CURRENT_CLUSTER}" \
    --user="${username}" \
    --namespace="${namespace}" \
    --kubeconfig="${kubeconfig_file}" >/dev/null
  kubectl config use-context "${username}@${CURRENT_CLUSTER}" \
    --kubeconfig="${kubeconfig_file}" >/dev/null

  chmod 600 "${kubeconfig_file}"
  echo "Создан пользователь ${username} (группа ${group})"
done

echo "Файлы пользователей сохранены в ${OUTPUT_DIR}"
