import os
import sys

import yaml

CALLERS = ("pr.yml", "build.yml", "deploy.yml", "promote.yml")
FALLBACK = "${{ inputs.runner_mid || inputs.runner_large }}"
LARGE = "${{ inputs.runner_large }}"


def load(path):
    with open(path, encoding="utf-8") as handle:
        return yaml.safe_load(handle)


def reusable_calls(directory, name):
    path = os.path.join(directory, name)
    if not os.path.exists(path):
        return []
    jobs = load(path).get("jobs") or {}
    return [(job_id, job) for job_id, job in jobs.items() if "/.github/workflows/" in job.get("uses", "")]


def calls(directory, label):
    seen = 0
    for name in CALLERS:
        for job_id, job in reusable_calls(directory, name):
            with_ = job.get("with") or {}
            if "runner_large" not in with_:
                continue
            seen += 1
            got = with_.get("runner_mid")
            if label is None and "runner_mid" in with_:
                print(f"{name}#{job_id}: unexpected runner_mid {got!r}")
                return 1
            if label is not None and got != label:
                print(f"{name}#{job_id}: runner_mid {got!r}, expected {label!r}")
                return 1
    if seen == 0:
        print("no reusable call with runner_large found")
        return 1
    return 0


def agent(directory):
    path = os.path.join(directory, "agent-image.yml")
    if not os.path.exists(path):
        print("agent-image.yml missing")
        return 1
    if "runner_mid" in open(path, encoding="utf-8").read():
        print("agent-image.yml must not receive runner_mid")
        return 1
    return 0


def input_declared(root, name):
    spec = load(os.path.join(root, ".github", "workflows", name))
    inputs = ((spec.get(True) or spec.get("on") or {}).get("workflow_call") or {}).get("inputs") or {}
    declared = inputs.get("runner_mid")
    if declared is None:
        print(f"{name}: input runner_mid missing")
        return 1
    if declared.get("type") != "string" or declared.get("required") or declared.get("default") != "":
        print(f"{name}: runner_mid must be an optional string with default ''")
        return 1
    return 0


def runs_on(root, name, job_id, expected):
    spec = load(os.path.join(root, ".github", "workflows", name))
    got = spec["jobs"][job_id]["runs-on"]
    if got != expected:
        print(f"{name}#{job_id}: runs-on {got!r}, expected {expected!r}")
        return 1
    return 0


def passes_mid(root):
    spec = load(os.path.join(root, ".github", "workflows", "build.yml"))
    with_ = spec["jobs"]["code"]["with"] if "code" in spec["jobs"] else None
    if with_ is None:
        for job in spec["jobs"].values():
            if str(job.get("uses", "")).endswith("code.yml") or "code.yml" in str(job.get("uses", "")):
                with_ = job.get("with") or {}
                break
    if not with_ or with_.get("runner_mid") != "${{ inputs.runner_mid }}":
        print(f"build.yml code call does not forward runner_mid: {with_}")
        return 1
    return 0


def main():
    command = sys.argv[1]
    if command == "calls":
        return calls(sys.argv[2], None if sys.argv[3] == "none" else sys.argv[3])
    if command == "agent":
        return agent(sys.argv[2])
    if command == "input":
        return input_declared(sys.argv[2], sys.argv[3])
    if command == "runs-on":
        expected = {"mid": FALLBACK, "large": LARGE}[sys.argv[5]]
        return runs_on(sys.argv[2], sys.argv[3], sys.argv[4], expected)
    if command == "forward":
        return passes_mid(sys.argv[2])
    return 2


if __name__ == "__main__":
    sys.exit(main())
