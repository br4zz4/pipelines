import importlib.util
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("check", os.path.join(HERE, "..", "..", "tasks", "check.py"))
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

PROD = "inputs.environment=='production'&&(inputs.runner_production||'ubuntu-24.04')||"
OLD_PROD = "inputs.environment=='production'&&'ubuntu-24.04'||"
ACCEPT_ANYWHERE = [
    "inputs.runner_lint||inputs.runner_small",
    "inputs.runner_test || (inputs.services != '' && inputs.runner_large) || inputs.runner_mid || inputs.runner_large",
    "(inputs.services != '' && inputs.runner_large) || inputs.runner_mid || inputs.runner_large",
    "inputs.runner_build||inputs.runner_large",
    "inputs.runner_nano||inputs.runner_small",
    "inputs.runner_e2e||inputs.runner_large",
    "inputs.runner_warm||inputs.runner_mid||inputs.runner_large",
    "inputs.runner_deploy||inputs.runner_small",
    "inputs.runner_small",
    "inputs.runner_large",
    "inputs.runner_mid||inputs.runner_large",
]
ACCEPT_DEPLOY = [
    PROD + "inputs.runner_deploy||inputs.runner_small",
    PROD + "inputs.runner_nano||inputs.runner_small",
    PROD + "inputs.runner_small",
]
REJECT_DEPLOY = [
    PROD + "inputs.runner_xpto||inputs.runner_small",
    PROD + "inputs.runner_deploy||inputs.runner_xpto",
    PROD + "inputs.runner_production||inputs.runner_small",
    OLD_PROD + "inputs.runner_deploy||inputs.runner_small",
    OLD_PROD + "inputs.runner_nano||inputs.runner_small",
    OLD_PROD + "inputs.runner_small",
    "inputs.environment=='production'&&(inputs.runner_deploy||'ubuntu-24.04')||inputs.runner_small",
    "inputs.environment=='production'&&(inputs.runner_xpto||'ubuntu-24.04')||inputs.runner_small",
    "inputs.environment=='production'&&(inputs.runner_production||'brazza-small')||inputs.runner_small",
    "inputs.environment=='staging'&&(inputs.runner_production||'ubuntu-24.04')||inputs.runner_small",
    "(inputs.runner_production||'ubuntu-24.04')||inputs.runner_small",
    "inputs.runner_production||inputs.runner_small",
    "inputs.runner_deploy||inputs.runner_small",
    "inputs.runner_nano||inputs.runner_small",
    "inputs.environment=='staging'&&'ubuntu-24.04'||inputs.runner_deploy||inputs.runner_small",
]
REJECT_ANYWHERE = [
    "inputs.runner_small && inputs.runner_nano",
    "(inputs.runner_nano || inputs.runner_small) && inputs.runner_e2e",
    "inputs.runner_small || inputs.runner_nano",
    "inputs.runner_xpto",
    "inputs.runner_ruby||inputs.runner_small",
    "inputs.runner_ruby_test||inputs.runner_mid||inputs.runner_large",
    "inputs.runner_browser||inputs.runner_mid||inputs.runner_large",
    "inputs.runner_xpto||inputs.runner_small",
    "inputs.runner_deploy||inputs.runner_xpto",
    "(inputs.services != '' && inputs.runner_xpto) || inputs.runner_lint",
]
REJECT_OUTSIDE_DEPLOY = [PROD + "inputs.runner_deploy||inputs.runner_small", PROD + "inputs.runner_nano||inputs.runner_small", PROD + "inputs.runner_small"]


def wrap(expression):
    return "${{ " + expression + " }}"


def main():
    problems = []
    for expression in ACCEPT_ANYWHERE:
        for production in (False, True):
            if production and "environment" not in expression:
                continue
            if not check.allowed_runner(wrap(expression), set(), False):
                problems.append(f"rejected outside deploy: {expression}")
    for expression in ACCEPT_DEPLOY:
        if not check.allowed_runner(wrap(expression), set(), True):
            problems.append(f"rejected in deploy: {expression}")
    for expression in REJECT_DEPLOY:
        if check.allowed_runner(wrap(expression), set(), True):
            problems.append(f"accepted in deploy: {expression}")
    for expression in REJECT_ANYWHERE:
        for production in (False, True):
            if check.allowed_runner(wrap(expression), set(), production):
                problems.append(f"accepted (production={production}): {expression}")
    for expression in REJECT_OUTSIDE_DEPLOY:
        if check.allowed_runner(wrap(expression), set(), False):
            problems.append(f"accepted outside deploy: {expression}")
    print("\n".join(problems))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
