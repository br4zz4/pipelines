import json
import os
import re
import sys

import yaml

CALLERS = ("pr.yml", "main.yml", "build.yml", "deploy.yml", "promote.yml")
DEFAULT_LABEL = "ubuntu-24.04"
REUSABLES = ("code", "infra", "warm", "build", "deploy", "promote")
DEPLOY_JOBS = ("preflight", "apply", "deployment", "migrate", "rollout", "verify", "record", "notify")
JOB_OF = {
    "code": {"lint": "lint", "audit": "audit", "test": "test"},
    "infra": {"validate": "validate", "plan": "plan"},
    "warm": {"deps": "warm"},
    "build": {"reuse-code": "reuse", "reuse-infra": "reuse", "image": "build", "release": "release"},
    "deploy": {job: job for job in DEPLOY_JOBS},
    "promote": {"regression": "regression", "e2e": "e2e", "promote": "promote", "notify": "notify"},
}
GENERATED = {
    "conform": "conform",
    "detect": "detect",
    "split": "split",
    "target": "target",
    "gate": "gate",
    "check-main": "gate",
    "release-start": "release",
}
TOKEN = re.compile(r"\s*(fromJSON\(inputs\.[A-Za-z0-9_]+\)|needs\.[A-Za-z0-9_.-]+|\.[A-Za-z0-9_-]+|\['[^']*'\]|'[^']*'|\|\||&&|==|\(|\))")
PLATFORM_DEFAULT = "brazza-deploy"


def load(path):
    with open(path, encoding="utf-8") as handle:
        return yaml.safe_load(handle)


def declared(fixture):
    with open(os.path.join(fixture, ".github", "modules.json"), encoding="utf-8") as handle:
        return json.load(handle).get("runners")


def resolve(runners, key, platform="false"):
    runners = runners or {}
    fallback = PLATFORM_DEFAULT if key == "deployment" and platform == "true" else DEFAULT_LABEL
    return runners.get(key) or runners.get("*") or fallback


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

    def primary():
        item = take()
        if item == "(":
            value = either()
            take()
            return value
        if item.startswith("fromJSON("):
            name = item[len("fromJSON(inputs."):-1]
            value = json.loads(env.get(name, "") or "null")
            if peek() is not None and (peek().startswith(".") or peek().startswith("[")):
                accessor = take()
                key = accessor[2:-2] if accessor.startswith("[") else accessor[1:]
                return (value or {}).get(key)
            return value
        if item.startswith("needs."):
            return env.get(item)
        return item[1:-1]

    def equality():
        value = primary()
        if peek() == "==":
            take()
            return value == primary()
        return value

    def conjunction():
        value = equality()
        while peek() == "&&":
            take()
            right = equality()
            value = right if value else value
        return value

    def either():
        value = conjunction()
        while peek() == "||":
            take()
            right = conjunction()
            value = value if value else right
        return value

    return either()


def strip(value):
    body = " ".join(str(value).split())
    if not (body.startswith("${{") and body.endswith("}}")):
        return None
    return body[3:-2].strip()


def canonical(key):
    tail = f"'{DEFAULT_LABEL}'"
    if key == "deployment":
        tail = f"(needs.preflight.outputs.platform == 'true' && '{PLATFORM_DEFAULT}' || '{DEFAULT_LABEL}')"
    return f"fromJSON(inputs.runners).{key} || fromJSON(inputs.runners)['*'] || {tail}"


def calls(out, fixture):
    runners = declared(fixture)
    seen = 0
    for name in CALLERS:
        text = open(os.path.join(out, name), encoding="utf-8").read()
        if re.search(r"^\s+runner_[a-z_]+:", text, re.M):
            print(f"{name}: carries a runner_ input")
            return 1
        for job_id, job in (load(os.path.join(out, name)).get("jobs") or {}).items():
            if not re.search(r"/\.github/workflows/[a-z]+\.yml@", job.get("uses", "")):
                continue
            seen += 1
            keys = list((job.get("with") or {}).keys())
            if runners is None:
                if "runners" in keys:
                    print(f"{name}#{job_id}: passes runners without runners declared")
                    return 1
                continue
            expected = json.dumps(runners, sort_keys=True, separators=(",", ":"))
            if keys[-1:] != ["runners"]:
                print(f"{name}#{job_id}: with keys end in {keys[-1:]}, expected ['runners']")
                return 1
            if job["with"]["runners"] != expected:
                print(f"{name}#{job_id}: runners {job['with']['runners']!r}, expected {expected!r}")
                return 1
            if not re.search(rf"^      runners: '{re.escape(expected)}'$", text, re.M):
                print(f"{name}#{job_id}: runners is not the single-quoted last with: line")
                return 1
            order = list(job.keys())
            if "secrets" in order and order.index("with") > order.index("secrets"):
                print(f"{name}#{job_id}: with after secrets")
                return 1
    if seen == 0:
        print("no reusable workflow calls found")
        return 1
    return 0


def generated(out, fixture):
    runners = declared(fixture)
    seen = set()
    for name in CALLERS:
        for job_id, job in (load(os.path.join(out, name)).get("jobs") or {}).items():
            if "runs-on" not in job:
                continue
            key = "changes" if job_id.endswith("-changes") else GENERATED.get(job_id)
            if key is None:
                print(f"{name}#{job_id}: unexpected generated job with runs-on")
                return 1
            seen.add(key)
            expected = resolve(runners, key)
            if job["runs-on"] != expected:
                print(f"{name}#{job_id}: runs-on {job['runs-on']!r}, expected {expected!r}")
                return 1
    if not {"conform", "detect", "changes", "gate", "split", "target", "release"} <= seen:
        print(f"generated jobs seen: {sorted(seen)}")
        return 1
    return 0


def reusables(workflows, fixture):
    runners = declared(fixture)
    env = {"runners": json.dumps(runners if runners is not None else {})}
    problems = []
    for name in REUSABLES:
        node = load(os.path.join(workflows, f"{name}.yml"))
        inputs = node[True]["workflow_call"]["inputs"]
        spec = inputs.get("runners") or {}
        if spec.get("type") != "string" or spec.get("required") or spec.get("default") != "{}":
            problems.append(f"{name}.yml: input runners must be an optional string defaulting to '{{}}', got {spec!r}")
        leftovers = [key for key in inputs if key.startswith("runner_")]
        if leftovers:
            problems.append(f"{name}.yml: still declares {leftovers}")
        jobs = node["jobs"]
        for job_id, key in JOB_OF[name].items():
            runs_on = (jobs.get(job_id) or {}).get("runs-on")
            body = strip(runs_on) if runs_on is not None else None
            if body is None or body != canonical(key):
                problems.append(f"{name}.yml#{job_id}: runs-on {runs_on!r}, expected '${{{{ {canonical(key)} }}}}'")
                continue
            for platform in ("true", "false"):
                env["needs.preflight.outputs.platform"] = platform
                got = evaluate(body, env)
                want = resolve(runners, key, platform)
                if got != want:
                    problems.append(f"{name}.yml#{job_id} with platform={platform}: evaluates to {got!r}, expected {want!r}")
    forwarded = [job for job in load(os.path.join(workflows, "build.yml"))["jobs"].values() if re.search(r"/(code|infra)\.yml@", str(job.get("uses", "")))]
    if len(forwarded) != 2 or any((job.get("with") or {}).get("runners") != "${{ inputs.runners }}" for job in forwarded):
        problems.append("build.yml: does not forward runners: ${{ inputs.runners }} to code.yml and infra.yml")
    print("\n".join(problems))
    return 1 if problems else 0


def production(workflows, fixture):
    runners = declared(fixture)
    env = {"runners": json.dumps(runners or {})}
    text = open(os.path.join(workflows, "deploy.yml"), encoding="utf-8").read()
    problems = []
    if "runner_production" in text or any("inputs.environment" in line for line in text.splitlines() if "runs-on:" in line):
        problems.append("deploy.yml: still has runner_production or an environment term")
    jobs = load(os.path.join(workflows, "deploy.yml"))["jobs"]
    for environment in ("staging", "production"):
        env["environment"] = environment
        for job_id in DEPLOY_JOBS:
            body = strip(jobs[job_id]["runs-on"]) or ""
            for platform in ("true", "false"):
                env["needs.preflight.outputs.platform"] = platform
                got = evaluate(body, env) if body == canonical(job_id) else None
                want = resolve(runners, job_id, platform)
                if got != want:
                    problems.append(f"deploy.yml#{job_id} in {environment} with platform={platform}: {got!r}, expected {want!r}")
    print("\n".join(problems))
    return 1 if problems else 0


def main():
    command = sys.argv[1]
    handlers = {"calls": calls, "generated": generated, "reusables": reusables, "production": production}
    try:
        return handlers[command](sys.argv[2], sys.argv[3])
    except FileNotFoundError as error:
        print(f"missing file: {error.filename}")
        return 1


if __name__ == "__main__":
    sys.exit(main())
