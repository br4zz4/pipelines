#!/usr/bin/env python3
"""conform — fail when a project drifts from the pipelines standard.

Modes:
  check  report violations; exit 1 when there is any (default).
  write  write the rendered workflows to .github/workflows in the working
         tree and print one `wrote <path>` line per file whose bytes changed; no git, no token.
  fix    removed in v4; exits 2. Use write.

Usage: conform.py --root <project> --mode check|write
"""

import argparse
import difflib
import glob
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import render  # noqa: E402

HOOK_DIRS = {
    "code":  {"checks": ("lint", "audit", "test", "regression", "e2e", "build")},
    "infra": {"checks": ("validate", "plan"), "deploy": ("start", "apply", "deployment", "migrate", "rollout", "verify", "notify")},
}
OPTIONAL_HOOKS = ("migrate", "rollout", "notify", "start")
PROMOTE_HOOKS = ("regression", "e2e")
GENERATED = set(render.FILES)


def read(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.read()
    except FileNotFoundError:
        return None


def workflow_dir(root):
    return os.path.join(root, ".github", "workflows")


def drift(root, expected, previous):
    problems, diffs = [], []
    for name, text in expected.items():
        path = os.path.join(workflow_dir(root), name)
        current = read(path)
        if current == text:
            continue
        shown = f".github/workflows/{name}"
        if current is not None and current == previous.get(name):
            print(f"::warning::{shown} is in the previous format of the render: regenerate it with --mode write")
            continue
        problems.append(f"{shown} differs from the render (missing)" if current is None else f"{shown} differs from the render")
        diff = difflib.unified_diff(
            (current or "").splitlines(keepends=True), text.splitlines(keepends=True), f"a/{shown}", f"b/{shown}"
        )
        diffs.append("".join(diff))
    return problems, diffs


def workflow_files(root):
    directory = workflow_dir(root)
    if not os.path.isdir(directory):
        return []
    return sorted(f for f in os.listdir(directory) if f.endswith((".yml", ".yaml")))


def check_workflows(root, project):
    problems = []
    allowed = GENERATED | set(project["extra"])
    allowed |= set(render.generated_files(project))
    for name in workflow_files(root):
        shown = f".github/workflows/{name}"
        if name not in allowed:
            problems.append(f"{shown} is not part of the standard (declare it in extra_workflows)")
        if name != "deploy.yml":
            text = read(os.path.join(workflow_dir(root), name)) or ""
            if any(key in text for key in {"WARD_KEY_RESTRICTED", project["secrets"][1]}):
                problems.append(f"{shown} mentions the restricted secret outside deploy.yml")
    return problems


def job_names(text):
    """(id, name) of every job of a workflow, read by indentation; name is None without `name:`."""
    jobs, indent, inner, inside = [], 0, 0, False
    for line in text.splitlines():
        content = line.strip()
        if not content or content.startswith("#"):
            continue
        depth = len(line) - len(line.lstrip(" "))
        if depth == 0:
            inside = re.match(r"jobs:\s*(#.*)?$", line) is not None
            indent = inner = 0
            continue
        if not inside:
            continue
        indent = indent or depth
        if depth == indent:
            jobs.append([content.split(":", 1)[0].strip("'\""), None])
            inner = 0
            continue
        inner = inner or depth
        if depth == inner and jobs and content.startswith("name:"):
            value = content[len("name:"):].strip()
            quoted = re.match(r"(['\"])(.*?)\1", value)
            jobs[-1][1] = quoted.group(2) if quoted else value.split(" #", 1)[0].strip()
    return [tuple(job) for job in jobs]


def check_reserved_job(root, project):
    """The ruleset matches the required check by name: no extra workflow may publish it."""
    problems = []
    for name in project["extra"]:
        text = read(os.path.join(workflow_dir(root), name)) or ""
        if any(label == "check" or (job_id == "check" and label is None) for job_id, label in job_names(text)):
            problems.append(f".github/workflows/{name}: job name 'check' is reserved for the pr workflow")
    return problems


RUN_HOOKS = ("lint", "audit", "test", "regression", "e2e")

SEED_PATTERN = re.compile(r"db[:.](seed|setup|reset)\b|seed:replant")
BOOT_FILES = ("run/server", "bin/docker-entrypoint", "bin/entrypoint", "run/start", "run/entrypoint")
BOOT_GLOBS = ("Dockerfile*", "Containerfile*")


def seed_files(root, module):
    code = os.path.join(root, module["code"])
    infra = os.path.join(root, module["infra"])
    found = [os.path.join(code, name) for name in BOOT_FILES]
    for pattern in BOOT_GLOBS:
        found += glob.glob(os.path.join(code, pattern))
    found += glob.glob(os.path.join(infra, "ci", "deploy", "*.sh"))
    found += glob.glob(os.path.join(infra, "ci", "deploy", "*", "*.sh"))
    return sorted(path for path in set(found) if os.path.isfile(path))


def check_no_seed(root, project):
    problems = []
    for module in project["modules"]:
        for path in seed_files(root, module):
            match = SEED_PATTERN.search(read(path) or "")
            if match:
                shown = os.path.relpath(path, root)
                problems.append(f"module {module['name']}: {shown} runs {match.group(0)}; seeds never run in production (create reference data with a data migration or lazily, and the first user through a first-access screen)")
    return problems


def check_hooks(root, directory, side, module, promote=False):
    problems = []
    base = os.path.join(root, directory)
    if not os.path.isfile(os.path.join(base, "mise.toml")):
        problems.append(f"module {module}: {directory}/mise.toml is missing")
    for context, hooks in HOOK_DIRS[side].items():
        ctx_dir = os.path.join(base, "ci", context)
        present = sorted(f for f in os.listdir(ctx_dir) if f.endswith(".sh")) if os.path.isdir(ctx_dir) else []
        for hook in hooks:
            if f"{hook}.sh" in present:
                continue
            if side == "infra" and hook in OPTIONAL_HOOKS:
                continue
            if side == "code" and hook in PROMOTE_HOOKS and not promote:
                continue
            if side == "code" and hook in RUN_HOOKS and os.path.isfile(os.path.join(base, "run", hook)):
                continue
            problems.append(f"module {module}: {directory}/ci/{context}/{hook}.sh is missing ({context} hook)")
        for name in present:
            if name == "rollback.sh" and context == "deploy":
                problems.append(f"module {module}: {directory}/ci/{context}/rollback.sh is not a hook: dispatch the deploy of an older release by hand")
            elif name[:-3] not in hooks:
                problems.append(f"module {module}: {directory}/ci/{context}/{name} is outside the {context} vocabulary ({', '.join(hooks)})")
    return problems


def diff_test_warnings(root, project):
    """pr and build run run/test.diff. A warning, not an error: inside v6 a passing project stays passing."""
    return [
        f"module {module['name']}: {module['code']}/run/test.diff is missing; pr and build run it, "
        "so the test step will fail when this code changes"
        for module in project["modules"]
        if not os.path.isfile(os.path.join(root, module["code"], "run", "test.diff"))
    ]


def check_modules(root, project):
    problems = []
    for module in project["modules"]:
        problems += check_hooks(root, module["code"], "code", module["name"], project["promote"] is not None)
        problems += check_hooks(root, module["infra"], "infra", module["name"])
    if not os.path.isfile(os.path.join(root, ".github", "actions", "setup", "action.yml")):
        problems.append(".github/actions/setup/action.yml is missing")
    return problems


def summarize(diffs):
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if not path or not diffs:
        return
    with open(path, "a", encoding="utf-8") as handle:
        handle.write("## conform\n\nThe workflows differ from the render:\n\n```diff\n" + "\n".join(diffs) + "\n```\n")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", required=True)
    parser.add_argument("--mode", choices=("check", "write", "fix"), default="check")
    parser.add_argument("--ref", default=render.DEFAULT_REF, help="ref of br4zz4/pipelines the workflows call")
    args = parser.parse_args(argv)
    if args.mode == "fix":
        print("::error::the fix mode was removed in v4")
        print("regenerate locally with: python3 conform.py --root . --mode write")
        return 2
    root = os.path.abspath(args.root)

    try:
        project = render.load_project(root)
        expected = render.render(project, args.ref)
        previous = render.previous_formats(project, args.ref)
    except render.RenderError as error:
        print(f"::error::{error}")
        return 1

    if args.mode == "write":
        os.makedirs(workflow_dir(root), exist_ok=True)
        for name, text in expected.items():
            path = os.path.join(workflow_dir(root), name)
            if os.path.isfile(path):
                with open(path, encoding="utf-8", newline="") as handle:
                    if handle.read() == text:
                        continue
            with open(path, "w", encoding="utf-8", newline="\n") as handle:
                handle.write(text)
            print(f"wrote .github/workflows/{name}")
        return 0

    problems, diffs = drift(root, expected, previous)
    summarize(diffs)
    hint = f"regenerate with: python3 conform.py --root . --mode write (conform.py and render.py of br4zz4/pipelines@{args.ref})"
    problems = [f"{problem}; {hint}" for problem in problems]
    problems += check_workflows(root, project)
    problems += check_reserved_job(root, project)
    problems += check_modules(root, project)
    problems += check_no_seed(root, project)
    for warning in diff_test_warnings(root, project):
        print(f"::warning::{warning}")
    for problem in problems:
        print(f"::error::{problem}")
    if problems:
        return 1
    print(f"ok: {len(project['modules'])} modules")
    return 0


if __name__ == "__main__":
    sys.exit(main())
