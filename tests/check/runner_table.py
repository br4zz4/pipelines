import os
import sys

import yaml

INPUTS = ("runner_small", "runner_large", "runner_mid")
INFRA_INPUTS = ("runner_small", "runner_large")
NANO = "inputs.runner_nano||inputs.runner_small"
DEPLOY = "inputs.runner_deploy||inputs.runner_small"
LINT = "inputs.runner_lint||inputs.runner_small"
E2E = "inputs.runner_e2e||inputs.runner_large"
PROFILES = ("runner_nano", "runner_lint", "runner_test", "runner_build", "runner_deploy", "runner_e2e", "runner_warm")
PRODUCTION = "inputs.environment=='production'&&(inputs.runner_production||'ubuntu-24.04')||"
TABLE = {
    "code": {
        "lint": LINT,
        "audit": LINT,
        "test": "inputs.runner_test||(inputs.services!=''&&inputs.runner_large)||inputs.runner_mid||inputs.runner_large",
    },
    "infra": {"validate": DEPLOY, "plan": DEPLOY},
    "build": {"reuse-code": NANO, "reuse-infra": NANO, "image": "inputs.runner_build||inputs.runner_large", "release": NANO},
    "promote": {"regression": E2E, "e2e": E2E, "promote": NANO, "notify": NANO},
    "warm": {"deps": "inputs.runner_warm||inputs.runner_mid||inputs.runner_large"},
}
DEPLOY_JOBS = {
    "preflight": NANO,
    "apply": DEPLOY,
    "deployment": DEPLOY,
    "migrate": DEPLOY,
    "rollout": NANO,
    "verify": DEPLOY,
    "record": NANO,
    "notify": NANO,
}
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
    for name in ("code", "infra", "build", "deploy", "promote", "warm"):
        document = workflow(directory, name)
        declared = declared_inputs(document)
        for key in INPUTS:
            spec = declared.get(key)
            if spec is None:
                problems.append(f"{name}.yml: input {key} is not declared")
                continue
            if spec.get("type") != "string" or spec.get("required"):
                problems.append(f"{name}.yml: input {key} must be an optional string")
        for key in PROFILES:
            spec = declared.get(key)
            if spec is None:
                problems.append(f"{name}.yml: input {key} is not declared")
            elif spec.get("type") != "string" or spec.get("required"):
                problems.append(f"{name}.yml: input {key} must be an optional string")
        for key in ("runner_ruby", "runner_ruby_test", "runner_browser"):
            if key in declared:
                problems.append(f"{name}.yml: input {key} is no longer valid")
        production = declared.get("runner_production")
        if name == "deploy":
            if production is None:
                problems.append("deploy.yml: input runner_production is not declared")
            elif production.get("type") != "string" or production.get("required") is not False or production.get("default") != "ubuntu-24.04":
                problems.append("deploy.yml: input runner_production must be an optional string defaulting to 'ubuntu-24.04'")
        elif production is not None:
            problems.append(f"{name}.yml: input runner_production must not be declared")
        jobs = document["jobs"]
        if name == "deploy":
            for job_id, tail in DEPLOY_JOBS.items():
                if squash(jobs[job_id].get("runs-on")) != "${{" + PRODUCTION + tail + "}}":
                    problems.append(f"deploy.yml#{job_id}: runs-on {jobs[job_id].get('runs-on')!r} is not the production-guarded expression")
            continue
        for job_id, expression in TABLE[name].items():
            if squash(jobs[job_id].get("runs-on")) != "${{" + expression + "}}":
                problems.append(f"{name}.yml#{job_id}: runs-on {jobs[job_id].get('runs-on')!r} is not {expression}")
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
