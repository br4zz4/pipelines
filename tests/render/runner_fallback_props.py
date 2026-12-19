import os
import sys

import yaml

DYNAMIC = {
    "pr.yml": "code.yml",
    "main.yml": "warm.yml",
    "build.yml": "build.yml",
    "promote.yml": "promote.yml",
}
WITH_JOB = ("pr.yml", "main.yml", "build.yml", "promote.yml")
STATIC = {"runner_small": "brazza-1vcpu", "runner_production": "blacksmith-2vcpu-ubuntu-2404"}
STATIC_SIZES = {"runner_mid": "brazza-2vcpu", "runner_large": "brazza-4vcpu"}
PICK = {
    "mid": "mid brazza-2vcpu blacksmith-2vcpu-ubuntu-2404 6",
    "large": "large brazza-4vcpu blacksmith-4vcpu-ubuntu-2404 3",
}


def load(directory, name):
    with open(os.path.join(directory, name), encoding="utf-8") as handle:
        return yaml.safe_load(handle)


def needs_of(job):
    needs = job.get("needs") or []
    return [needs] if isinstance(needs, str) else list(needs)


def calls(spec):
    return {
        job_id: job
        for job_id, job in (spec.get("jobs") or {}).items()
        if "/.github/workflows/" in str(job.get("uses", ""))
    }


def called(job):
    return job["uses"].split("/.github/workflows/")[1].split("@")[0]


def runners_job_problems(name, spec, sizes, vault, key):
    job = (spec.get("jobs") or {}).get("runners")
    if job is None:
        return [f"{name}: job runners missing"]
    out = []
    if job.get("name") != "runners":
        out.append(f"{name}: runners name {job.get('name')!r}")
    if job.get("runs-on") != "ubuntu-24.04":
        out.append(f"{name}: runners runs-on {job.get('runs-on')!r}")
    if job.get("timeout-minutes") != 5:
        out.append(f"{name}: runners timeout-minutes {job.get('timeout-minutes')!r}")
    expected_outputs = {size: "${{ steps.runners.outputs.%s }}" % size for size in sizes}
    if job.get("outputs") != expected_outputs:
        out.append(f"{name}: runners outputs {job.get('outputs')!r}")
    steps = job.get("steps") or []
    if len(steps) != 1:
        out.append(f"{name}: runners has {len(steps)} steps")
        return out
    step = steps[0]
    if step.get("id") != "runners" or step.get("uses") != "br4zz4/pipelines/actions/runners@v4":
        out.append(f"{name}: runners step {step.get('id')!r} {step.get('uses')!r}")
    with_ = step.get("with") or {}
    if with_.get("vault") != vault:
        out.append(f"{name}: vault {with_.get('vault')!r}")
    if with_.get("key") != key:
        out.append(f"{name}: key {with_.get('key')!r}")
    lines = [line.strip() for line in str(with_.get("pick", "")).splitlines() if line.strip()]
    if lines != [PICK[size] for size in sizes]:
        out.append(f"{name}: pick {lines!r}")
    return out


def check(directory, sizes, vault, key):
    problems = []
    for name in WITH_JOB:
        spec = load(directory, name)
        problems += runners_job_problems(name, spec, sizes, vault, key)
        wanted = DYNAMIC[name]
        seen = 0
        for job_id, job in calls(spec).items():
            with_ = job.get("with") or {}
            for field, value in STATIC.items():
                if with_.get(field) != value:
                    problems.append(f"{name}#{job_id}: {field} {with_.get(field)!r}")
            dynamic = called(job) == wanted
            if dynamic:
                seen += 1
                if "runners" not in needs_of(job):
                    problems.append(f"{name}#{job_id}: runners missing from needs")
            for size in ("mid", "large"):
                field = f"runner_{size}"
                if field not in with_:
                    continue
                if dynamic and size in sizes:
                    expected = "${{ needs.runners.outputs.%s }}" % size
                else:
                    expected = STATIC_SIZES[field]
                if with_[field] != expected:
                    problems.append(f"{name}#{job_id}: {field} {with_[field]!r}, expected {expected!r}")
        if seen == 0:
            problems.append(f"{name}: no call to {wanted}")
    pr = load(directory, "pr.yml")
    if "runners" not in needs_of(pr["jobs"]["gate"]):
        problems.append("pr.yml: gate without runners in needs")
    for job_id, job in calls(pr).items():
        if called(job) == "infra.yml" and "runners" in needs_of(job):
            problems.append(f"pr.yml#{job_id}: infra call must not wait for runners")
    main = load(directory, "main.yml")
    check_main = [job for job in main["jobs"].values() if job.get("name") == "check/main"]
    if len(check_main) != 1 or "runners" not in needs_of(check_main[0]):
        problems.append("main.yml: check-main without runners in needs")
    deploy_path = os.path.join(directory, "deploy.yml")
    with open(deploy_path, encoding="utf-8") as handle:
        text = handle.read()
    deploy = yaml.safe_load(text)
    if "runners" in (deploy.get("jobs") or {}) or "needs.runners" in text:
        problems.append("deploy.yml: must not carry the runners job")
    for line in problems:
        print(line)
    return 1 if problems else 0


def main():
    mode, directory = sys.argv[1], sys.argv[2]
    if mode == "both":
        return check(directory, ["mid", "large"], sys.argv[3], sys.argv[4])
    if mode == "large":
        return check(directory, ["large"], sys.argv[3], sys.argv[4])
    return 2


if __name__ == "__main__":
    sys.exit(main())
