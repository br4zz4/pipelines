import os
import re
import sys

import yaml

CALLERS = ("pr.yml", "main.yml", "build.yml", "deploy.yml", "promote.yml")
RUNNER_INPUTS = ["runner_small", "runner_large", "runner_production"]


def load(directory, name):
    with open(os.path.join(directory, name), encoding="utf-8") as handle:
        return yaml.safe_load(handle)


def runs_on(directory, expected):
    seen = 0
    for name in CALLERS:
        for job_id, job in (load(directory, name).get("jobs") or {}).items():
            if "runs-on" in job:
                seen += 1
                if job["runs-on"] != expected:
                    print(f"{name}#{job_id}: runs-on {job['runs-on']!r}, expected {expected!r}")
                    return 1
    if seen == 0:
        print("no runs-on found")
        return 1
    return 0


def with_inputs(directory, small, large, production):
    expected = [small, large, production]
    calls = 0
    for name in CALLERS:
        text = open(os.path.join(directory, name), encoding="utf-8").read()
        reusable = len(re.findall(r"uses: br4zz4/pipelines/\.github/workflows/[a-z]+\.yml@v3", text))
        for job_id, job in (load(directory, name).get("jobs") or {}).items():
            if not re.search(r"/\.github/workflows/[a-z]+\.yml@", job.get("uses", "")):
                continue
            calls += 1
            keys = list((job.get("with") or {}).keys())
            if keys[-3:] != RUNNER_INPUTS:
                print(f"{name}#{job_id}: with keys end in {keys[-3:]}, expected {RUNNER_INPUTS}")
                return 1
            values = [str(job["with"][key]) for key in RUNNER_INPUTS]
            if values != expected:
                print(f"{name}#{job_id}: values {values}, expected {expected}")
                return 1
            order = list(job.keys())
            if "secrets" in order and order.index("with") > order.index("secrets"):
                print(f"{name}#{job_id}: with after secrets")
                return 1
        if reusable == 0 and name in ("build.yml", "deploy.yml", "promote.yml"):
            print(f"{name}: no reusable workflow call")
            return 1
    if calls == 0:
        print("no reusable workflow calls found")
        return 1
    return 0


def main():
    command = sys.argv[1]
    if command == "runs-on":
        return runs_on(sys.argv[2], sys.argv[3])
    if command == "with":
        return with_inputs(*sys.argv[2:6])
    return 2


if __name__ == "__main__":
    sys.exit(main())
