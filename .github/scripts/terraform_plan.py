#!/usr/bin/env python3
"""Initialize and plan one Terraform root, then emit a redacted change summary."""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from contextlib import contextmanager
from pathlib import Path
from typing import Iterator

from terraform_fis import FIS_ROOT, write_ci_variables
from terraform_plan_summary import render_summary
from terraform_roots import ROOT_ORDER, root_dir


# Keyed by root ID. Paths are relative to the root's Terraform directory.
BACKEND_CONFIGS = {
    "messaging": "environments/dev/backend.hcl",
    "messaging@prod": "environments/prod/backend.hcl",
    "redis": "environments/dev/backend.hcl",
    "redis@prod": "environments/prod/backend.hcl",
}

VAR_FILES = {
    "monitoring": "environments/prod/terraform.tfvars.example",
    "ecs": "environments/prod/terraform.tfvars.example",
    "messaging": "environments/dev/terraform.tfvars.example",
    "messaging@prod": "environments/prod/terraform.tfvars.example",
    "redis": "environments/dev/terraform.tfvars.example",
    "redis@prod": "environments/prod/terraform.tfvars.example",
    # S3에 배포된 중앙 모니터링 서버와 개발 연결을 CI에서도 유지한다.
    "monitoring": "development.tfvars.example",
}

MESSAGING_ROOTS = {"messaging", "messaging@prod"}
REPOSITORY_ROOT = Path(__file__).resolve().parents[2]
DB_FIS_ROOT = "fis/database/terraform"
DB_FIS_STATE_KEY = "fis/database/terraform.tfstate"
TERRAFORM_CI_POLICY_PATH = "app-server/terraform_github_actions_policies.tf"
ROOT_DIR_OVERRIDES: dict[str, str] = {}


def run(root: str, *args: str, capture: bool = False) -> subprocess.CompletedProcess[str]:
    command = ["terraform", f"-chdir={ROOT_DIR_OVERRIDES.get(root, root_dir(root))}", *args]
    print(f"[{root}] terraform {' '.join(args)}", flush=True)
    result = subprocess.run(command, text=True, capture_output=capture, check=False)
    if result.returncode != 0:
        output = "\n".join(filter(None, [result.stdout, result.stderr]))
        if output:
            print(f"Command failed in {root}: {' '.join(command)}", file=sys.stderr)
            print("\n".join(output.splitlines()[-40:]), file=sys.stderr)
        raise subprocess.CalledProcessError(result.returncode, command)
    return result


def build_local_artifacts(root: str) -> None:
    if root not in MESSAGING_ROOTS:
        return

    command = [
        "bash",
        str(REPOSITORY_ROOT / "messaging/lambda/build_db_write_replay_package.sh"),
    ]
    result = subprocess.run(command, cwd=REPOSITORY_ROOT, text=True, capture_output=True, check=False)
    output = "\n".join(filter(None, [result.stdout, result.stderr]))
    if result.returncode != 0:
        if output:
            print(f"Command failed while preparing artifacts for {root}: {' '.join(command)}", file=sys.stderr)
            print("\n".join(output.splitlines()[-40:]), file=sys.stderr)
        raise subprocess.CalledProcessError(result.returncode, command)
    if output:
        print(output, end="" if output.endswith("\n") else "\n")


def initialize(root: str) -> None:
    args = ["init", "-input=false", "-lockfile=readonly"]
    if uses_bootstrap_backend(root):
        # The plan role's live IAM policy cannot read a newly introduced state
        # key until the app-server policy change is applied after merge. For
        # this one-time PR bootstrap, plan the empty DB FIS root locally while
        # still reading its existing app-server and ECS remote-state inputs.
        print(
            f"[{root}] new state permission is being bootstrapped; initializing without the root backend.",
            flush=True,
        )
        args.append("-backend=false")
    else:
        args.append("-reconfigure")
    if root in BACKEND_CONFIGS:
        args.append(f"-backend-config={BACKEND_CONFIGS[root]}")
    run(root, *args, capture=True)


def uses_bootstrap_backend(root: str) -> bool:
    """Use a local empty state only while this PR first grants DB FIS state access."""
    if root != DB_FIS_ROOT:
        return False

    base_sha = os.environ.get("TERRAFORM_PLAN_BASE_SHA")
    if not base_sha:
        return False

    base_policy = subprocess.run(
        ["git", "show", f"{base_sha}:{TERRAFORM_CI_POLICY_PATH}"],
        cwd=REPOSITORY_ROOT,
        text=True,
        capture_output=True,
        check=False,
    )
    if base_policy.returncode != 0:
        return False

    base_has_state_permission = f'"{DB_FIS_STATE_KEY}"' in base_policy.stdout
    current_policy = (REPOSITORY_ROOT / TERRAFORM_CI_POLICY_PATH).read_text(encoding="utf-8")
    current_has_state_permission = f'"{DB_FIS_STATE_KEY}"' in current_policy
    return not base_has_state_permission and current_has_state_permission


@contextmanager
def backendless_bootstrap_root(root: str) -> Iterator[None]:
    """Copy the initial DB FIS root without its S3 backend for PR-only planning."""
    if not uses_bootstrap_backend(root):
        yield
        return

    source = REPOSITORY_ROOT / root_dir(root)
    with tempfile.TemporaryDirectory(prefix="terraform-bootstrap-root-") as temp_dir:
        target = Path(temp_dir) / root_dir(root)
        shutil.copytree(
            source,
            target,
            ignore=shutil.ignore_patterns("backend.tf", ".terraform", "terraform.tfstate*"),
        )
        ROOT_DIR_OVERRIDES[root] = str(target)
        try:
            yield
        finally:
            ROOT_DIR_OVERRIDES.pop(root, None)


def prepare(root: str) -> None:
    run(root, "fmt", "-check", "-recursive")
    initialize(root)
    build_local_artifacts(root)
    run(root, "validate", "-no-color")


def create_plan(root: str, plan_path: Path) -> dict:
    args = [
        "plan",
        "-input=false",
        "-lock-timeout=5m",
        "-no-color",
        f"-out={plan_path}",
    ]
    if root in VAR_FILES:
        args.append(f"-var-file={VAR_FILES[root]}")
    if root == FIS_ROOT:
        args.append(f"-var-file={write_ci_variables(plan_path.parent)}")
    run(root, *args, capture=True)

    result = run(root, "show", "-json", str(plan_path), capture=True)
    return json.loads(result.stdout)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("root")
    parser.add_argument("--summary", default="terraform-plan-summary.md")
    args = parser.parse_args()

    if args.root not in ROOT_ORDER:
        raise SystemExit(f"unknown Terraform root: {args.root}")

    with backendless_bootstrap_root(args.root):
        prepare(args.root)
        with tempfile.TemporaryDirectory(prefix="terraform-plan-") as temp_dir:
            plan_path = Path(temp_dir) / "tfplan"
            plan = create_plan(args.root, plan_path)
            summary = render_summary(plan, args.root, include_value_details=True)
            Path(args.summary).write_text(summary, encoding="utf-8")
            step_summary = os.environ.get("GITHUB_STEP_SUMMARY")
            if step_summary:
                with open(step_summary, "a", encoding="utf-8") as summary_file:
                    summary_file.write(summary)
                    summary_file.write("\n")
            print(summary, end="")


if __name__ == "__main__":
    main()
