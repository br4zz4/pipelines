import os
import re
import sys

import yaml

CALLERS = ("pr.yml", "main.yml", "build.yml", "deploy.yml", "promote.yml")
PROFILES = ("nano", "ruby", "ruby_test", "build", "deploy", "browser")
NEW_INPUTS = tuple(f"runner_{name}" for name in PROFILES)


def load(path):
    with open(path, encoding="utf-8") as handle:
        return yaml.safe_load(handle)


def reusable_calls(directory):
    for name in CALLERS:
        path = os.path.join(directory, name)
        if not os.path.exists(path):
            continue
        for job_id, job in (load(path).get("jobs") or {}).items():
            if re.search(r"/\.github/workflows/[a-z]+\.yml@", str(job.get("uses", ""))):
                yield name, job_id, job


def with_tail(directory, tail):
    expected = [item.split("=", 1) for item in tail]
    seen = 0
    for name, job_id, job in reusable_calls(directory):
        seen += 1
        pairs = [(key, str(value)) for key, value in (job.get("with") or {}).items()]
        got = [list(pair) for pair in pairs[-len(expected):]]
        if got != expected:
            print(f"{name}#{job_id}: with ends in {got}, expected {expected}")
            return 1
        order = list(job.keys())
        if "secrets" in order and order.index("with") > order.index("secrets"):
            print(f"{name}#{job_id}: with after secrets")
            return 1
    if seen == 0:
        print("no reusable calls found")
        return 1
    return 0


def only_inputs(directory, present):
    wanted = {f"runner_{name}" for name in present}
    seen = 0
    for name, job_id, job in reusable_calls(directory):
        seen += 1
        keys = set((job.get("with") or {}).keys())
        if keys & set(NEW_INPUTS) != wanted:
            print(f"{name}#{job_id}: profile inputs {sorted(keys & set(NEW_INPUTS))}, expected {sorted(wanted)}")
            return 1
    if seen == 0:
        print("no reusable calls found")
        return 1
    return 0


def declared(root, workflows):
    for name in workflows:
        spec = load(os.path.join(root, ".github", "workflows", name))
        inputs = ((spec.get(True) or spec.get("on") or {}).get("workflow_call") or {}).get("inputs") or {}
        for key in NEW_INPUTS:
            item = inputs.get(key)
            if item is None:
                print(f"{name}: input {key} missing")
                return 1
            if item.get("type") != "string" or item.get("required") is not False or item.get("default") != "":
                print(f"{name}: {key} must be an optional string with default '', got {item}")
                return 1
    return 0


def main():
    command = sys.argv[1]
    if command == "with-tail":
        return with_tail(sys.argv[2], sys.argv[3:])
    if command == "only":
        return only_inputs(sys.argv[2], sys.argv[3:])
    if command == "declared":
        return declared(sys.argv[2], sys.argv[3:])
    return 2


if __name__ == "__main__":
    sys.exit(main())
