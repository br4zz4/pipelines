import os
import re
import sys

import yaml

CALLERS = ("pr.yml", "main.yml", "build.yml", "deploy.yml", "promote.yml")
REUSABLE = re.compile(r"/\.github/workflows/([a-z]+)\.yml@")


def load(path):
    with open(path, encoding="utf-8") as handle:
        return yaml.safe_load(handle)


def calls(directory):
    for name in CALLERS:
        path = os.path.join(directory, name)
        if not os.path.exists(path):
            continue
        for job_id, job in (load(path).get("jobs") or {}).items():
            match = REUSABLE.search(str(job.get("uses", "")))
            if match:
                yield name, job_id, match.group(1), job


def tail(directory, expected):
    wanted = [item.split("=", 1) for item in expected]
    deploy_calls = 0
    for name, job_id, reusable, job in calls(directory):
        pairs = [[key, str(value)] for key, value in (job.get("with") or {}).items()]
        if reusable == "deploy":
            deploy_calls += 1
            if pairs[-len(wanted):] != wanted:
                print(f"{name}#{job_id}: with ends in {pairs[-len(wanted):]}, expected {wanted}")
                return 1
            order = list(job.keys())
            if order.index("with") > order.index("secrets"):
                print(f"{name}#{job_id}: with after secrets")
                return 1
        elif "runner_production" in dict(pairs):
            print(f"{name}#{job_id}: {reusable}.yml must not receive runner_production")
            return 1
    if deploy_calls != 1:
        print(f"expected exactly one deploy.yml call, found {deploy_calls}")
        return 1
    return 0


def absent(directory):
    seen = 0
    for name, job_id, reusable, job in calls(directory):
        seen += 1
        if "runner_production" in (job.get("with") or {}):
            print(f"{name}#{job_id}: runner_production present")
            return 1
    if seen == 0:
        print("no reusable calls found")
        return 1
    return 0


def declared(root):
    problems = 0
    for name in ("code", "infra", "build", "deploy", "promote", "warm"):
        spec = load(os.path.join(root, ".github", "workflows", f"{name}.yml"))
        inputs = ((spec.get(True) or spec.get("on") or {}).get("workflow_call") or {}).get("inputs") or {}
        item = inputs.get("runner_production")
        if name == "deploy":
            if item is None:
                print("deploy.yml: input runner_production missing")
                problems = 1
            elif item.get("type") != "string" or item.get("required") is not False or item.get("default") != "ubuntu-24.04":
                print(f"deploy.yml: runner_production must be an optional string defaulting to 'ubuntu-24.04', got {item}")
                problems = 1
        elif item is not None:
            print(f"{name}.yml: must not declare runner_production")
            problems = 1
    return problems


def main():
    command = sys.argv[1]
    if command == "tail":
        return tail(sys.argv[2], sys.argv[3:])
    if command == "absent":
        return absent(sys.argv[2])
    if command == "declared":
        return declared(sys.argv[2])
    return 2


if __name__ == "__main__":
    sys.exit(main())
