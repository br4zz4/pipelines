#!/usr/bin/env python3
"""save — keep the environment a hook would run with, for actions/together.

The setup of the project leaves its variables in the environment of the job, and the
setup of the next hook rewrites them. Each hook gets its own snapshot, private to the
user and never printed; together.py deletes it.

Environment: STEP, RUNNER_TEMP.
"""

import json
import os
import re
import sys


def main():
    step = os.environ.get("STEP", "")
    if not re.fullmatch(r"[a-z]+", step):
        print(f"::error::invalid step '{step}'")
        return 1
    folder = os.path.join(os.environ["RUNNER_TEMP"], "pipelines-hooks")
    os.makedirs(folder, mode=0o700, exist_ok=True)
    os.chmod(folder, 0o700)
    path = os.path.join(folder, f"{step}.json")
    try:
        os.remove(path)
    except FileNotFoundError:
        pass
    descriptor = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
        json.dump(dict(os.environ), handle)
    print(f"saved the environment of {step}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
