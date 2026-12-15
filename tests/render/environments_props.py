import os
import sys

import yaml


def load(directory, name):
    with open(os.path.join(directory, name), encoding="utf-8") as handle:
        return yaml.safe_load(handle)


def dispatch(directory, expected):
    data = load(directory, "deploy.yml")
    on = data.get("on") if "on" in data else data.get(True)
    field = on["workflow_dispatch"]["inputs"]["environment"]
    if field.get("options") != [expected] or field.get("default") != expected:
        print(f"environment input is {field!r}, expected only {expected!r}")
        return 1
    return 0


def deploy_job(directory):
    jobs = load(directory, "deploy.yml")["jobs"]
    job = jobs.get("deploy")
    if job is None or "/.github/workflows/deploy.yml@" not in job.get("uses", ""):
        print("no deploy job calling the reusable deploy")
        return 1
    if "staging" in repr(jobs):
        print("a job mentions staging")
        return 1
    return 0


def main():
    if sys.argv[1] == "dispatch":
        return dispatch(sys.argv[2], sys.argv[3])
    if sys.argv[1] == "deploy-job":
        return deploy_job(sys.argv[2])
    return 2


if __name__ == "__main__":
    sys.exit(main())
