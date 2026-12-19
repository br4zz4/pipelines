import os
import sys

import yaml

INPUTS = ("runner_small", "runner_large", "runner_mid")
INFRA_INPUTS = ("runner_small", "runner_large")
MID_EXPRESSION = "${{inputs.runner_mid||inputs.runner_large}}"
DEPLOY_EXPRESSION = "${{inputs.environment=='production'&&'ubuntu-24.04'||inputs.runner_small}}"
TABLE = {
    "code": {"lint": "small", "audit": "small", "test": "mid"},
    "infra": {"validate": "small", "plan": "small"},
    "build": {"reuse-code": "small", "reuse-infra": "small", "image": "large", "release": "small"},
    "promote": {"regression": "mid", "e2e": "mid", "promote": "small", "notify": "small"},
}
DEPLOY_JOBS = ("preflight", "apply", "deployment", "migrate", "rollout", "verify", "record", "notify")
FORWARDED = {"build": {"code": INPUTS, "infra": INFRA_INPUTS}}


def squash(value):
    return "".join(str(value).split())


def workflow(directory, name):
    with open(os.path.join(directory, f"{name}.yml"), encoding="utf-8") as handle:
        return yaml.safe_load(handle)


def declared_inputs(document):
    triggers = document.get("on", document.get(True)) or {}
    return (triggers.get("workflow_call") or {}).get("inputs") or {}


def check(directory):
    problems = []
    for name in ("code", "infra", "build", "deploy", "promote"):
        document = workflow(directory, name)
        declared = declared_inputs(document)
        for key in INPUTS:
            spec = declared.get(key)
            if spec is None:
                problems.append(f"{name}.yml: input {key} is not declared")
                continue
            if spec.get("type") != "string" or spec.get("required"):
                problems.append(f"{name}.yml: input {key} must be an optional string")
        if "runner_production" in declared:
            problems.append(f"{name}.yml: input runner_production must not be declared")
        jobs = document["jobs"]
        if name == "deploy":
            for job_id in DEPLOY_JOBS:
                if squash(jobs[job_id].get("runs-on")) != DEPLOY_EXPRESSION:
                    problems.append(f"deploy.yml#{job_id}: runs-on {jobs[job_id].get('runs-on')!r} is not the production/small expression")
            continue
        for job_id, size in TABLE[name].items():
            expected = MID_EXPRESSION if size == "mid" else "${{inputs.runner_%s}}" % size
            if squash(jobs[job_id].get("runs-on")) != expected:
                problems.append(f"{name}.yml#{job_id}: runs-on {jobs[job_id].get('runs-on')!r} is not the {size} expression")
        for job_id, keys in FORWARDED.get(name, {}).items():
            passed = jobs[job_id].get("with") or {}
            for key in keys:
                if squash(passed.get(key)) != "${{inputs.%s}}" % key:
                    problems.append(f"{name}.yml#{job_id}: with.{key} is not forwarded from inputs.{key}")
            if job_id == "infra" and "runner_mid" in passed:
                problems.append(f"{name}.yml#{job_id}: with.runner_mid must not be forwarded")
    return problems


if __name__ == "__main__":
    found = check(sys.argv[1])
    print("\n".join(found))
    sys.exit(1 if found else 0)
