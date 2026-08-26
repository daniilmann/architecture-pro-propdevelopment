#!/usr/bin/env bash

set -euo pipefail

TASK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ERRORS=0

error() {
  echo "ОШИБКА: $*" >&2
  ERRORS=$((ERRORS + 1))
}

require_pattern() {
  local file="$1"
  local pattern="$2"
  local description="$3"

  if ! grep -Eq -- "$pattern" "$file"; then
    error "в $file отсутствует $description"
  fi
}

namespace_manifest="$TASK_DIR/01-create-namespace.yaml"
require_pattern "$namespace_manifest" 'pod-security\.kubernetes\.io/enforce: restricted' \
  'PodSecurity enforce: restricted'
require_pattern "$namespace_manifest" 'pod-security\.kubernetes\.io/audit: restricted' \
  'PodSecurity audit: restricted'
require_pattern "$namespace_manifest" 'pod-security\.kubernetes\.io/warn: restricted' \
  'PodSecurity warn: restricted'
require_pattern "$namespace_manifest" \
  'security\.prodevelopment\.local/container-policy: restricted' \
  'метка выбора политик Gatekeeper'

for manifest in "$TASK_DIR"/secure-manifests/*.yaml; do
  require_pattern "$manifest" 'runAsNonRoot: true' 'runAsNonRoot: true'
  require_pattern "$manifest" 'runAsUser: 65532' 'ненулевой UID'
  require_pattern "$manifest" 'readOnlyRootFilesystem: true' 'readOnlyRootFilesystem: true'
  require_pattern "$manifest" 'allowPrivilegeEscalation: false' 'запрет повышения привилегий'
  require_pattern "$manifest" 'privileged: false' 'privileged: false'
  require_pattern "$manifest" 'type: RuntimeDefault' 'профиль seccomp RuntimeDefault'
  require_pattern "$manifest" 'drop:' 'сброс Linux capabilities'
  require_pattern "$manifest" '- ALL' 'сброс всех Linux capabilities'

  if grep -Eq '^[[:space:]]*hostPath:' "$manifest"; then
    error "в безопасном манифесте $manifest найден hostPath"
  fi
done

require_pattern "$TASK_DIR/insecure-manifests/01-privileged-pod.yaml" \
  'privileged: true' 'демонстрационное нарушение privileged: true'
require_pattern "$TASK_DIR/insecure-manifests/02-hostpath-pod.yaml" \
  'hostPath:' 'демонстрационное нарушение hostPath'
require_pattern "$TASK_DIR/insecure-manifests/03-root-user-pod.yaml" \
  'runAsUser: 0' 'демонстрационный запуск с UID 0'

require_pattern "$TASK_DIR/gatekeeper/constraint-templates/privileged.yaml" \
  'privileged == true' 'проверка privileged в Rego'
require_pattern "$TASK_DIR/gatekeeper/constraint-templates/hostpath.yaml" \
  'volume\.hostPath' 'проверка hostPath в Rego'
require_pattern "$TASK_DIR/gatekeeper/constraint-templates/runasnonroot.yaml" \
  'runAsNonRoot' 'проверка runAsNonRoot в Rego'
require_pattern "$TASK_DIR/gatekeeper/constraint-templates/runasnonroot.yaml" \
  'readOnlyRootFilesystem' 'проверка readOnlyRootFilesystem в Rego'

for constraint in "$TASK_DIR"/gatekeeper/constraints/*.yaml; do
  require_pattern "$constraint" 'enforcementAction: deny' 'режим Gatekeeper deny'
  require_pattern "$constraint" 'namespaceSelector:' 'ограничение по метке пространства имён'
done

if command -v ruby >/dev/null 2>&1; then
  if ! ruby -e 'require "yaml"; ARGV.each { |file| YAML.load_stream(File.read(file)) }' \
    "$TASK_DIR"/*.yaml \
    "$TASK_DIR"/insecure-manifests/*.yaml \
    "$TASK_DIR"/secure-manifests/*.yaml \
    "$TASK_DIR"/gatekeeper/constraint-templates/*.yaml \
    "$TASK_DIR"/gatekeeper/constraints/*.yaml; then
    error "один или несколько YAML-файлов имеют неверный синтаксис"
  fi
else
  echo "ПРЕДУПРЕЖДЕНИЕ: Ruby не найден, синтаксис YAML отдельно не проверен."
fi

if ((ERRORS > 0)); then
  echo "Проверка завершилась с ошибками: $ERRORS" >&2
  exit 1
fi

echo "Статическая проверка безопасности пройдена."
