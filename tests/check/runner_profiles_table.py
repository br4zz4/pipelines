import itertools
import os
import re
import sys

import yaml

PROD = "inputs.environment=='production'&&(inputs.runner_production||'ubuntu-24.04')||"
NANO = "inputs.runner_nano||inputs.runner_small"
DEPLOY = "inputs.runner_deploy||inputs.runner_small"
LINT = "inputs.runner_lint||inputs.runner_small"
E2E = "inputs.runner_e2e||inputs.runner_large"

NEW = {
    "code": {
        "lint": LINT,
        "audit": LINT,
        "test": "inputs.runner_test||(inputs.services!=''&&inputs.runner_large)||inputs.runner_mid||inputs.runner_large",
    },
    "build": {
        "reuse-code": NANO,
        "reuse-infra": NANO,
        "image": "inputs.runner_build||inputs.runner_large",
        "release": NANO,
    },
    "promote": {
        "regression": E2E,
        "e2e": E2E,
        "promote": NANO,
        "notify": NANO,
    },
    "warm": {"deps": "inputs.runner_warm||inputs.runner_mid||inputs.runner_large"},
    "infra": {"validate": DEPLOY, "plan": DEPLOY},
    "deploy": {
        "preflight": PROD + NANO,
        "apply": PROD + DEPLOY,
        "deployment": PROD + DEPLOY,
        "migrate": PROD + DEPLOY,
        "rollout": PROD + NANO,
        "verify": PROD + DEPLOY,
        "record": PROD + NANO,
        "notify": PROD + NANO,
    },
}

OLD = {
    "code": {
        "lint": "inputs.runner_small",
        "audit": "inputs.runner_small",
        "test": "(inputs.services!=''&&inputs.runner_large)||inputs.runner_mid||inputs.runner_large",
    },
    "build": {
        "reuse-code": "inputs.runner_small",
        "reuse-infra": "inputs.runner_small",
        "image": "inputs.runner_large",
        "release": "inputs.runner_small",
    },
    "promote": {
        "regression": "inputs.runner_large",
        "e2e": "inputs.runner_large",
        "promote": "inputs.runner_small",
        "notify": "inputs.runner_small",
    },
    "warm": {"deps": "inputs.runner_mid||inputs.runner_large"},
    "infra": {"validate": "inputs.runner_small", "plan": "inputs.runner_small"},
    "deploy": {job: PROD + "inputs.runner_small" for job in NEW["deploy"]},
}

PROFILE_INPUTS = ("runner_nano", "runner_lint", "runner_test", "runner_build", "runner_deploy", "runner_e2e", "runner_warm")
TOKEN = re.compile(r"\s*(inputs\.[A-Za-z0-9_]+|'[^']*'|==|!=|&&|\|\||[()])")


def squash(value):
    return "".join(str(value).split())


def tokens(text):
    out = []
    position = 0
    text = text.strip()
    while position < len(text):
        match = TOKEN.match(text, position)
        if not match:
            raise ValueError(f"cannot tokenise {text!r} at {position}")
        out.append(match.group(1))
        position = match.end()
    return out


def evaluate(text, env):
    items = tokens(text)
    state = {"i": 0}

    def peek():
        return items[state["i"]] if state["i"] < len(items) else None

    def take():
        state["i"] += 1
        return items[state["i"] - 1]

    def atom():
        item = take()
        if item == "(":
            value = either()
            take()
            return value
        if item.startswith("inputs."):
            return env.get(item.split(".", 1)[1], "")
        return item[1:-1]

    def compare():
        left = atom()
        if peek() in ("==", "!="):
            operator = take()
            right = atom()
            return (left == right) if operator == "==" else (left != right)
        return left

    def both():
        value = compare()
        while peek() == "&&":
            take()
            right = compare()
            value = right if value else value
        return value

    def either():
        value = both()
        while peek() == "||":
            take()
            right = both()
            value = value if value else right
        return value

    return either()


def runs_on(directory):
    found = {}
    for name in NEW:
        with open(os.path.join(directory, f"{name}.yml"), encoding="utf-8") as handle:
            found[name] = yaml.safe_load(handle)["jobs"]
    return found


def strip(value):
    body = squash(value)
    assert body.startswith("${{") and body.endswith("}}"), body
    return body[3:-2]


def table(directory):
    problems = []
    jobs = runs_on(directory)
    for name, expected in NEW.items():
        for job_id, expression in expected.items():
            got = jobs[name].get(job_id, {}).get("runs-on")
            if got is None or squash(got) != "${{" + squash(expression) + "}}":
                problems.append(f"{name}.yml#{job_id}: runs-on {got!r}, expected '${{{{ {expression} }}}}'")
    return problems


def scenarios():
    for small, mid, large in itertools.product(("", "S"), ("", "M"), ("", "L")):
        for environment in ("staging", "production"):
            yield {"runner_small": small, "runner_mid": mid, "runner_large": large, "environment": environment, "services": ""}
            yield {"runner_small": small, "runner_mid": mid, "runner_large": large, "environment": environment, "services": "postgres"}


def equivalence(directory):
    problems = []
    jobs = runs_on(directory)
    for name, olds in OLD.items():
        for job_id, old in olds.items():
            got = jobs[name].get(job_id, {}).get("runs-on")
            if got is None:
                problems.append(f"{name}.yml#{job_id}: no runs-on")
                continue
            expression = strip(got)
            for env in scenarios():
                if evaluate(expression, env) != evaluate(old, env):
                    problems.append(f"{name}.yml#{job_id}: with no profile inputs and {env} resolves to {evaluate(expression, env)!r}, today {evaluate(old, env)!r}")
                    break
    return problems


def production(directory):
    problems = []
    jobs = runs_on(directory)["deploy"]
    for job_id, job in jobs.items():
        expression = strip(job["runs-on"])
        if not expression.startswith(PROD):
            problems.append(f"deploy.yml#{job_id}: runs-on does not start with the hosted production term")
            continue
        for profile in PROFILE_INPUTS:
            env = {"environment": "production", "runner_small": "S", "runner_mid": "M", "runner_large": "L", profile: "brazza-x", "services": "postgres"}
            if evaluate(expression, env) != "ubuntu-24.04":
                problems.append(f"deploy.yml#{job_id}: production with {profile} set and an empty runner_production resolves to {evaluate(expression, env)!r}")
            env["runner_production"] = "blacksmith-2vcpu-ubuntu-2404"
            if evaluate(expression, env) != "blacksmith-2vcpu-ubuntu-2404":
                problems.append(f"deploy.yml#{job_id}: production with {profile} and runner_production set resolves to {evaluate(expression, env)!r}")
        for environment in ("staging", ""):
            env = {"environment": environment, "runner_production": "blacksmith-2vcpu-ubuntu-2404", "runner_small": "S", "services": ""}
            if evaluate(expression, env) == "blacksmith-2vcpu-ubuntu-2404":
                problems.append(f"deploy.yml#{job_id}: environment {environment!r} must not use runner_production")
        env = {"environment": "production", "runner_small": "S", "runner_production": ""}
        if evaluate(expression, env) != "ubuntu-24.04":
            problems.append(f"deploy.yml#{job_id}: production with an empty runner_production resolves to {evaluate(expression, env)!r}, expected 'ubuntu-24.04'")
    return problems


KIND = {
    ("code", "lint"): "runner_lint",
    ("code", "audit"): "runner_lint",
    ("code", "test"): "runner_test",
    ("build", "reuse-code"): "runner_nano",
    ("build", "reuse-infra"): "runner_nano",
    ("build", "image"): "runner_build",
    ("build", "release"): "runner_nano",
    ("promote", "regression"): "runner_e2e",
    ("promote", "e2e"): "runner_e2e",
    ("promote", "promote"): "runner_nano",
    ("promote", "notify"): "runner_nano",
    ("warm", "deps"): "runner_warm",
    ("infra", "validate"): "runner_deploy",
    ("infra", "plan"): "runner_deploy",
    ("deploy", "preflight"): "runner_nano",
    ("deploy", "apply"): "runner_deploy",
    ("deploy", "deployment"): "runner_deploy",
    ("deploy", "migrate"): "runner_deploy",
    ("deploy", "rollout"): "runner_nano",
    ("deploy", "verify"): "runner_deploy",
    ("deploy", "record"): "runner_nano",
    ("deploy", "notify"): "runner_nano",
}


def profile_wins(directory):
    problems = []
    jobs = runs_on(directory)
    base = {"runner_small": "S", "runner_mid": "M", "runner_large": "L", "environment": "staging", "services": ""}
    for name, table_jobs in NEW.items():
        for job_id in table_jobs:
            expression = strip(jobs[name][job_id]["runs-on"])
            own = KIND[(name, job_id)]
            got = evaluate(expression, dict(base, **{own: "brazza-x"}))
            if got != "brazza-x":
                problems.append(f"{name}.yml#{job_id}: with {own} set resolves to {got!r}, expected 'brazza-x'")
            want = evaluate(expression, base)
            for profile in PROFILE_INPUTS:
                if profile == own:
                    continue
                got = evaluate(expression, dict(base, **{profile: "brazza-x"}))
                if got != want:
                    problems.append(f"{name}.yml#{job_id}: with {profile} set resolves to {got!r}, expected {want!r} (ignored)")
    for services, want in (("", "M"), ("postgres", "L")):
        env = dict(base, runner_lint="brazza-lint", runner_e2e="brazza-e2e", runner_warm="brazza-warm", services=services)
        got = evaluate(strip(jobs["code"]["test"]["runs-on"]), env)
        if got != want:
            problems.append(f"code.yml#test with services {services!r} and the other kinds set resolves to {got!r}, expected {want!r}")
    for services in ("", "postgres"):
        env = dict(base, runner_test="brazza-test", services=services)
        got = evaluate(strip(jobs["code"]["test"]["runs-on"]), env)
        if got != "brazza-test":
            problems.append(f"code.yml#test with runner_test and services {services!r} resolves to {got!r}, expected 'brazza-test'")
    return problems


def fallback(directory):
    problems = []
    jobs = runs_on(directory)
    sizes = {
        ("code", "lint"): ("S", {}),
        ("code", "audit"): ("S", {}),
        ("build", "image"): ("L", {}),
        ("promote", "regression"): ("L", {}),
        ("promote", "e2e"): ("L", {}),
        ("warm", "deps"): ("M", {}),
        ("infra", "validate"): ("S", {}),
        ("infra", "plan"): ("S", {}),
        ("code", "test"): ("M", {}),
    }
    base = {"runner_small": "S", "runner_mid": "M", "runner_large": "L", "environment": "staging", "services": ""}
    for (name, job_id), (want, extra) in sizes.items():
        expression = strip(jobs[name][job_id]["runs-on"])
        got = evaluate(expression, dict(base, **extra))
        if got != want:
            problems.append(f"{name}.yml#{job_id}: without kind keys resolves to {got!r}, expected {want!r}")
    for name, job_id, want in (("warm", "deps", "L"), ("code", "test", "L")):
        expression = strip(jobs[name][job_id]["runs-on"])
        got = evaluate(expression, dict(base, runner_mid=""))
        if got != want:
            problems.append(f"{name}.yml#{job_id}: without kind keys and without mid resolves to {got!r}, expected {want!r}")
    return problems


def removed(directory):
    problems = []
    jobs = runs_on(directory)
    for name, table_jobs in NEW.items():
        for job_id in table_jobs:
            text = squash(jobs[name][job_id]["runs-on"])
            for old in ("runner_ruby", "runner_ruby_test", "runner_browser"):
                if old + "|" in text or old + "}" in text or old + "&" in text:
                    problems.append(f"{name}.yml#{job_id}: runs-on still references {old}")
    return problems


def partial(directory):
    problems = []
    expression = strip(runs_on(directory)["code"]["test"]["runs-on"])
    base = {"runner_small": "S", "runner_mid": "M", "runner_large": "L", "environment": "staging"}
    cases = [
        ("services + only lint", {"services": "postgres", "runner_lint": "R"}, "L"),
        ("no services + lint", {"services": "", "runner_lint": "R"}, "M"),
        ("no services + lint, no mid", {"services": "", "runner_lint": "R", "runner_mid": ""}, "L"),
        ("services + test", {"services": "postgres", "runner_lint": "R", "runner_test": "T"}, "T"),
        ("services + only test", {"services": "postgres", "runner_test": "T"}, "T"),
        ("no services + only test", {"services": "", "runner_test": "T"}, "T"),
        ("no services + test, no mid", {"services": "", "runner_test": "T", "runner_mid": ""}, "T"),
        ("no keys", {"services": ""}, "M"),
        ("services, no keys", {"services": "postgres"}, "L"),
        ("services, no keys, no mid", {"services": "postgres", "runner_mid": ""}, "L"),
    ]
    for label, extra, want in cases:
        env = dict(base)
        env.update(extra)
        got = evaluate(expression, env)
        if got != want:
            problems.append(f"code.yml#test {label}: resolves to {got!r}, expected {want!r}")
    return problems


def main():
    command, directory = sys.argv[1], sys.argv[2]
    found = {"table": table, "equivalence": equivalence, "production": production, "profile-wins": profile_wins, "partial": partial, "fallback": fallback, "removed": removed}[command](directory)
    print("\n".join(found))
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
