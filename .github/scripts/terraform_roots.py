#!/usr/bin/env python3
"""Find Terraform roots affected by changed paths, including remote-state consumers."""

from __future__ import annotations

import argparse
import json
import os
from graphlib import CycleError, TopologicalSorter
from pathlib import PurePosixPath


# A root ID is a Terraform directory, optionally suffixed with "@<env>" when the
# same directory is planned and applied with another backend and var file.
# A bare directory name uses DEFAULT_ENVIRONMENTS, falling back to dev.
ROOT_DEPENDENCIES = {
    "shared-infra": set(),
    "test-infra": set(),
    "test-infra/sse-k6": {"test-infra", "shared-infra", "ecs"},
    "fis/market-http/terraform": {"ecs"},
    "fis/database/terraform": {"app-server", "ecs"},
    # The app-server root owns Terraform CI permissions required to create this bucket.
    "storage": {"app-server"},
    "ecr": set(),
    "ai-server/dashboard": set(),
    # 이름으로 참조하는 버킷·이미지 저장소도 기존 배포 의존성에 포함한다.
    "iam": {"storage"},
    "app-server": {"shared-infra", "ecr"},
    "messaging": {"shared-infra"},
    "messaging@prod": {"shared-infra"},
    "ai-server/dev-infra": {"test-infra", "messaging"},
    "redis": {"test-infra", "ai-server/dev-infra"},
    "redis@prod": {"shared-infra"},
    "ai-server/infra": {"shared-infra", "app-server", "redis@prod", "messaging@prod"},
    # 선택 기능의 state 참조도 포함해 기능 활성화 시 적용 순서를 보장한다.
    "monitoring": {
        "shared-infra", "app-server", "test-infra",
        "ai-server/dev-infra", "ai-server/infra",
    },
    "ecs": {
        "shared-infra", "app-server", "ecr", "redis@prod", "storage",
        "messaging@prod", "ai-server/infra", "monitoring",
    },
}

MODULE_CONSUMERS = {
    "modules/terraform-ci-policies": {"app-server"},
}

TERRAFORM_CI_POLICY_PATHS = {"app-server/terraform_github_actions_policies.tf"}
ROOT_SELECTION_HELPER_PATH = ".github/scripts/terraform_roots.py"

DEFAULT_ENVIRONMENTS = {"ecs": "prod", "monitoring": "prod", "fis/market-http/terraform": "prod"}
MARKET_HTTP_FIS_ECS_PATHS = {
    "ecs/market_http_fis.tf",
    "ecs/locals.tf",
    "ecs/platform_cluster.tf",
    "ecs/remote_state.tf",
    "ecs/service_scaling.tf",
    "ecs/svc_market_common.tf",
    "ecs/svc_market_http.tf",
    "ecs/variables.tf",
    "ecs/environments/prod/terraform.tfvars.example",
}


def dependency_order(
    dependencies: dict[str, set[str]], selected: set[str] | None = None,
) -> list[str]:
    """전체 그래프를 검증하고 선택된 root만 안정적인 위상 순서로 반환한다."""
    known = set(dependencies)
    unknown = set().union(*dependencies.values()) - known if dependencies else set()
    if selected is not None:
        unknown.update(selected - known)
    if unknown:
        raise ValueError(f"unknown Terraform roots: {', '.join(sorted(unknown))}")

    sorter = TopologicalSorter({root: sorted(dependencies[root]) for root in sorted(known)})
    try:
        sorter.prepare()
    except CycleError as error:
        raise ValueError(f"Terraform root dependency cycle: {' -> '.join(error.args[1])}") from error

    ordered = []
    while sorter.is_active():
        ready = sorted(sorter.get_ready())
        ordered.extend(ready)
        sorter.done(*ready)
    return ordered if selected is None else [root for root in ordered if root in selected]


# 영향 범위와 적용 순서는 같은 정의에서 도출한다.
ROOT_ORDER = dependency_order(ROOT_DEPENDENCIES)
DEPENDENTS = {root: set() for root in ROOT_DEPENDENCIES}
for _consumer, _dependencies in ROOT_DEPENDENCIES.items():
    for _dependency in _dependencies:
        DEPENDENTS[_dependency].add(_consumer)


def root_dir(root: str) -> str:
    """Return the Terraform directory for a root ID such as ``messaging@prod``."""
    return root.split("@", 1)[0]


def root_environment(root: str) -> str:
    return root.split("@", 1)[1] if "@" in root else DEFAULT_ENVIRONMENTS.get(root, "dev")


def changes_workflow(path: PurePosixPath) -> bool:
    """Workflow/plan/apply helper changes validate all roots; selector edits do not."""
    return (
        path.as_posix() in {
            ".github/workflows/terraform-plan.yml",
            ".github/workflows/terraform-apply.yml",
        }
        or (path.parent.as_posix() == ".github/scripts"
            and path.name.startswith("terraform_") and path.name != "terraform_roots.py"
            and path.suffix == ".py")
    )


def changes_market_http_fis_target(paths: list[str]) -> bool:
    """Return whether a change can alter the market-http ECS target or its scope."""
    return any(
        PurePosixPath(raw_path.strip()).as_posix() in MARKET_HTTP_FIS_ECS_PATHS
        for raw_path in paths
    )


def changes_only_terraform_ci_policies(paths: list[str]) -> bool:
    """Detect policy-only changes that bootstrap permissions for the PR plan role."""
    relevant_paths = []
    for raw_path in paths:
        raw_path = raw_path.strip()
        if not raw_path:
            continue
        normalized = PurePosixPath(raw_path).as_posix()
        path = PurePosixPath(normalized)
        if path.name == ".DS_Store":
            continue
        if path.suffix.lower() in {".md", ".rst"}:
            continue
        if normalized == ROOT_SELECTION_HELPER_PATH:
            continue
        if normalized in TERRAFORM_CI_POLICY_PATHS:
            relevant_paths.append(normalized)
            continue
        if normalized.startswith("modules/terraform-ci-policies/"):
            relevant_paths.append(normalized)
            continue
        return False
    return bool(relevant_paths)


def affected_roots(paths: list[str], *, pr_plan: bool = False) -> list[str]:
    selected: set[str] = set()

    for raw_path in paths:
        path = PurePosixPath(raw_path.strip())
        if not raw_path.strip() or path.name == ".DS_Store":
            continue
        if path.suffix.lower() in {".md", ".rst"}:
            continue

        if changes_workflow(path):
            return ROOT_ORDER.copy()

        normalized = path.as_posix()
        for module, consumers in MODULE_CONSUMERS.items():
            if normalized == module or normalized.startswith(f"{module}/"):
                selected.update(consumers)
        matching_directories = [
            root_dir(root) for root in ROOT_ORDER
            if normalized == root_dir(root) or normalized.startswith(f"{root_dir(root)}/")
        ]
        closest_directory = max(matching_directories, key=len, default=None)
        for root in ROOT_ORDER:
            directory = root_dir(root)
            if directory == closest_directory:
                relative = path.relative_to(directory)
                if relative.parts[:1] == ("environments",) and len(relative.parts) >= 2:
                    environments = {
                        root_environment(candidate)
                        for candidate in ROOT_ORDER if root_dir(candidate) == directory
                    }
                    if relative.parts[1] not in environments:
                        raise ValueError(f"unknown Terraform environment: {directory}/{relative.parts[1]}")
                    environment = root_environment(root)
                    if relative.parts[1] != environment:
                        continue
                selected.add(root)

    # A PR that changes only the Terraform CI policies cannot plan downstream
    # ECS state until its new read permission is applied. Plan the owning
    # app-server root; keep full dependency propagation for pushes so the
    # apply workflow still updates app-server before its consumers.
    is_policy_bootstrap_pr = (
        pr_plan and changes_only_terraform_ci_policies(paths)
    )

    pending = [] if is_policy_bootstrap_pr else list(selected)
    while pending:
        current = pending.pop()
        for dependent in DEPENDENTS.get(current, set()):
            # FIS deployment variables resolve a live market-http task at plan
            # time. Only market-http-related ECS changes should refresh that
            # target; unrelated ECS changes otherwise create task-ARN diffs.
            # FIS source changes still select the root directly.
            if (
                dependent == "fis/market-http/terraform"
                and not changes_market_http_fis_target(paths)
            ):
                continue
            if dependent not in selected:
                selected.add(dependent)
                pending.append(dependent)

    return [root for root in ROOT_ORDER if root in selected]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("changed_paths")
    parser.add_argument(
        "--all-if-affected",
        action="store_true",
        help="select every root when any Terraform root changed",
    )
    args = parser.parse_args()

    with open(args.changed_paths, encoding="utf-8") as changed_file:
        paths = changed_file.readlines()

    roots = affected_roots(
        paths,
        pr_plan=os.environ.get("GITHUB_EVENT_NAME") == "pull_request",
    )
    if args.all_if_affected and roots:
        roots = ROOT_ORDER.copy()

    matrix = {"include": [{"root": root, "dir": root_dir(root)} for root in roots]}
    print(f"matrix={json.dumps(matrix, separators=(',', ':'))}")
    print(f"roots={json.dumps(roots, separators=(',', ':'))}")
    print(f"has_roots={'true' if roots else 'false'}")


if __name__ == "__main__":
    main()
