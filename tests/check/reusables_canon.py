import os
import re
import sys

JOB_OF = {
    "code": {"lint": "lint", "audit": "audit", "test": "test"},
    "infra": {"validate": "validate", "plan": "plan"},
    "warm": {"deps": "warm"},
    "build": {"reuse-code": "reuse", "reuse-infra": "reuse", "image": "build", "release": "release"},
    "deploy": {job: job for job in ("preflight", "apply", "deployment", "migrate", "rollout", "verify", "record", "notify")},
    "promote": {"regression": "regression", "e2e": "e2e", "promote": "promote", "notify": "notify"},
}
INPUT = "      runners:\n        description: Runner label by job as a JSON object\n        required: false\n        type: string\n        default: '{}'\n"


def canonical(key):
    return f"${{{{ fromJSON(inputs.runners).{key} || fromJSON(inputs.runners)['*'] || 'ubuntu-24.04' }}}}"


def rewrite(path, name, overrides, keep_input):
    lines = open(path, encoding="utf-8").read().split("\n")
    out = []
    job = None
    in_jobs = False
    index = 0
    inserted = False
    in_inputs = False
    while index < len(lines):
        line = lines[index]
        if line == "jobs:":
            in_jobs = True
            in_inputs = False
        if line == "    inputs:":
            in_inputs = True
        match = re.match(r"^  ([a-z0-9-]+):$", line)
        if in_jobs and match:
            job = match.group(1)
        if not keep_input and in_inputs and line == "      runners:":
            index += 1
            while index < len(lines) and lines[index].startswith("        "):
                index += 1
            continue
        if re.match(r"^      runner_[a-z_]+:$", line):
            index += 1
            while index < len(lines) and lines[index].startswith("        "):
                index += 1
            if not inserted and keep_input:
                out.extend(INPUT.rstrip("\n").split("\n"))
                inserted = True
            continue
        forward = re.match(r"^(\s+)runner_[a-z_]+: \$\{\{ inputs\.runner_[a-z_]+ \}\}$", line)
        if forward:
            if not out[-1].strip().startswith("runners:") and keep_input:
                out.append(f"{forward.group(1)}runners: ${{{{ inputs.runners }}}}")
            index += 1
            continue
        if in_jobs and re.match(r"^    runs-on: ", line) and job in JOB_OF.get(name, {}):
            key = overrides.get(job, JOB_OF[name][job])
            body = overrides.get(("raw", job))
            out.append(f"    runs-on: {body if body else canonical(key)}")
            index += 1
            continue
        out.append(line)
        index += 1
    open(path, "w", encoding="utf-8").write("\n".join(out))


def main():
    repo, mode = sys.argv[1], sys.argv[2]
    overrides = {}
    keep_input = True
    if mode == "wrong-key":
        overrides = {"lint": "test"}
    elif mode == "foreign-label":
        overrides = {("raw", "plan"): "brazza-mystery"}
    elif mode == "no-input":
        keep_input = False
        overrides = {("raw", job): "blacksmith-2vcpu-ubuntu-2404" for jobs in JOB_OF.values() for job in jobs}
    elif mode == "hosted":
        overrides = {("raw", "plan"): "blacksmith-2vcpu-ubuntu-2404"}
    elif mode != "canonical":
        return 2
    for name in JOB_OF:
        rewrite(os.path.join(repo, ".github", "workflows", f"{name}.yml"), name, overrides, keep_input)
    return 0


if __name__ == "__main__":
    sys.exit(main())
