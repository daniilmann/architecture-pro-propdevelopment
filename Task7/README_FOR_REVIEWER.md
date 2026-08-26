# Задание 7. Безопасность контейнеров

В пространстве `audit-zone` включён PodSecurity уровня `restricted`.

Gatekeeper проверяет четыре правила:

- запрещён `privileged: true`;
- запрещён `hostPath`;
- нужен `runAsNonRoot: true`;
- нужен `readOnlyRootFilesystem: true`.

## Файлы

- `insecure-manifests/` содержит три небезопасных пода;
- `secure-manifests/` содержит исправленные поды;
- `gatekeeper/constraint-templates/` содержит правила Gatekeeper;
- `gatekeeper/constraints/` включает эти правила для `audit-zone`;
- `audit-policy.yaml` задаёт аудит изменений подов и политик;
- `verify/` содержит скрипты проверки.

## Проверка файлов

```bash
./Task7/verify/validate-security.sh
```

## Проверка в Minikube

Установить Gatekeeper:

```bash
kubectl apply -f https://raw.githubusercontent.com/open-policy-agent/gatekeeper/v3.23.0/deploy/gatekeeper.yaml
kubectl wait --for=condition=Available deployment --all -n gatekeeper-system --timeout=180s
```

Запустить проверку:

```bash
./Task7/verify/verify-admission.sh
```

Небезопасные поды должны быть отклонены, а исправленные должны пройти проверку.

`audit-policy.yaml` нельзя применить через `kubectl apply`. Этот файл подключается
к API-серверу через параметр `--audit-policy-file`.
