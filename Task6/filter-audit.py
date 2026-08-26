#!/usr/bin/env python3
"""Выделяет подозрительные события из Kubernetes audit.log."""

from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any, Iterable


FINAL_STAGE_PRIORITY = {
    "RequestReceived": 1,
    "ResponseStarted": 2,
    "ResponseComplete": 3,
    "Panic": 4,
}


def load_events(path: Path) -> Iterable[dict[str, Any]]:
    """Читает журнал в формате JSON Lines или JSON-массива."""
    with path.open(encoding="utf-8") as source:
        first_character = ""
        while character := source.read(1):
            if not character.isspace():
                first_character = character
                break

        source.seek(0)
        if first_character == "[":
            data = json.load(source)
            if not isinstance(data, list):
                raise ValueError("ожидался JSON-массив событий")
            for event in data:
                if not isinstance(event, dict):
                    raise ValueError("каждое событие должно быть JSON-объектом")
                yield event
            return

        for line_number, line in enumerate(source, start=1):
            if not line.strip():
                continue
            try:
                event = json.loads(line)
            except json.JSONDecodeError as error:
                raise ValueError(
                    f"строка {line_number}: некорректный JSON: {error.msg}"
                ) from error
            if not isinstance(event, dict):
                raise ValueError(f"строка {line_number}: ожидался JSON-объект")
            yield event


def pod_is_privileged(request_object: Any) -> bool:
    if not isinstance(request_object, dict):
        return False

    spec = request_object.get("spec")
    if not isinstance(spec, dict):
        return False

    containers: list[Any] = []
    for field in ("containers", "initContainers", "ephemeralContainers"):
        value = spec.get(field, [])
        if isinstance(value, list):
            containers.extend(value)

    for container in containers:
        if not isinstance(container, dict):
            continue
        security_context = container.get("securityContext")
        if isinstance(security_context, dict) and security_context.get("privileged") is True:
            return True
    return False


def grants_cluster_admin(request_object: Any) -> bool:
    if not isinstance(request_object, dict):
        return False
    role_ref = request_object.get("roleRef")
    return (
        isinstance(role_ref, dict)
        and role_ref.get("kind") == "ClusterRole"
        and role_ref.get("name") == "cluster-admin"
    )


def mentions_audit_policy(event: dict[str, Any]) -> bool:
    searchable = {
        "requestURI": event.get("requestURI"),
        "objectRef": event.get("objectRef"),
        "requestObject": event.get("requestObject"),
    }
    return "audit-policy" in json.dumps(searchable, ensure_ascii=False).lower()


def is_suspicious(event: dict[str, Any]) -> bool:
    object_ref = event.get("objectRef")
    if not isinstance(object_ref, dict):
        object_ref = {}

    verb = event.get("verb")
    resource = object_ref.get("resource")
    subresource = object_ref.get("subresource")
    request_object = event.get("requestObject")

    secret_access = resource == "secrets" and verb in {"get", "list"}
    # При WebSocket-транспорте новые версии kubectl используют GET, а при
    # резервном SPDY-транспорте встречается POST, который аудит называет create.
    pod_exec = resource == "pods" and subresource == "exec" and verb in {"create", "get"}
    privileged_pod = (
        resource == "pods"
        and verb in {"create", "update", "patch"}
        and pod_is_privileged(request_object)
    )
    dangerous_binding = (
        resource in {"rolebindings", "clusterrolebindings"}
        and verb in {"create", "update", "patch"}
        and grants_cluster_admin(request_object)
    )
    audit_policy_change = verb in {"create", "delete", "update", "patch"} and mentions_audit_policy(event)

    return any(
        (
            secret_access,
            pod_exec,
            privileged_pod,
            dangerous_binding,
            audit_policy_change,
        )
    )


def filter_events(events: Iterable[dict[str, Any]]) -> list[dict[str, Any]]:
    """Убирает безопасные события и повторные стадии одного запроса."""
    selected: dict[str, dict[str, Any]] = {}
    without_audit_id: list[dict[str, Any]] = []

    for event in events:
        if not is_suspicious(event):
            continue

        audit_id = event.get("auditID")
        if not isinstance(audit_id, str) or not audit_id:
            without_audit_id.append(event)
            continue

        previous = selected.get(audit_id)
        current_priority = FINAL_STAGE_PRIORITY.get(str(event.get("stage")), 0)
        previous_priority = FINAL_STAGE_PRIORITY.get(str(previous.get("stage")), 0) if previous else -1
        if previous is None or current_priority >= previous_priority:
            selected[audit_id] = event

    result = [*selected.values(), *without_audit_id]
    return sorted(
        result,
        key=lambda event: (
            str(event.get("requestReceivedTimestamp", "")),
            str(event.get("auditID", "")),
        ),
    )


def main(arguments: list[str]) -> int:
    if len(arguments) not in {2, 3}:
        print(
            "Использование: python3 filter-audit.py AUDIT_LOG [OUTPUT_JSON]",
            file=sys.stderr,
        )
        return 2

    source_path = Path(arguments[1])
    output_path = Path(arguments[2]) if len(arguments) == 3 else Path("audit-extract.json")

    try:
        events = filter_events(load_events(source_path))
        with output_path.open("w", encoding="utf-8") as output:
            json.dump(events, output, ensure_ascii=False, indent=2)
            output.write("\n")
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"Ошибка: {error}", file=sys.stderr)
        return 1

    print(f"Найдено подозрительных событий: {len(events)}")
    print(f"Результат сохранён в {output_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
