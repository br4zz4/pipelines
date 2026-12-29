#!/usr/bin/env python3
"""newest — the newest release of a module with any record in an environment.

A release that was recorded, green or failed, may have applied its infrastructure.
A deploy of an older one must not apply its own on top, so the comparison is by
version (date, then NNN as an integer) and never by the order of the records.

Outputs (GITHUB_OUTPUT): `newest` (empty without any record) and `older` (`true`
only when the tag is lower than `newest`). It fails closed: when the API does not
answer, the step fails before the deploy touches anything.

Environment: INPUT_ENVIRONMENT, INPUT_MODULE, INPUT_TAG, GITHUB_REPOSITORY,
GH_TOKEN, RETRY_SECONDS (default 5).
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "resolve"))
from resolve import MAX_PAGES, PAGE, emit, gh, payload  # noqa: E402

RELEASE_TAG = re.compile(r"^([a-z][a-z0-9_]*)\.(\d{4}-\d{2}-\d{2})\.(\d{3,})$")
ATTEMPTS = 3


def version(module, tag):
    match = RELEASE_TAG.match(tag)
    if not match or match.group(1) != module:
        return None
    return match.group(2), int(match.group(3))


def page_of(environment, page):
    repo = os.environ["GITHUB_REPOSITORY"]
    path = f"repos/{repo}/deployments?environment={environment}&per_page={PAGE}&page={page}"
    for attempt in range(1, ATTEMPTS + 1):
        try:
            chunk = gh(path)
            if not isinstance(chunk, list):
                raise ValueError("the answer is not a list")
            return chunk
        except (SystemExit, ValueError) as error:
            print(f"attempt {attempt}/{ATTEMPTS}: {error}")
            if attempt < ATTEMPTS:
                time.sleep(float(os.environ.get("RETRY_SECONDS", "5")))
    print(f"::error::could not list the deployments of {environment}: nothing was deployed")
    sys.exit(1)


def recorded(environment, module):
    for page in range(1, MAX_PAGES + 1):
        chunk = page_of(environment, page)
        for deployment in chunk:
            data = payload(deployment)
            if not isinstance(data, dict) or data.get("module") != module:
                continue
            tag = str(data.get("tag", ""))
            found = version(module, tag)
            if found:
                yield found, tag
        if len(chunk) < PAGE:
            return


def main():
    environment = os.environ["INPUT_ENVIRONMENT"]
    module = os.environ["INPUT_MODULE"]
    tag = os.environ["INPUT_TAG"]
    current = version(module, tag)
    if not current:
        print(f"::error::'{tag}' is not a release of {module}")
        sys.exit(1)
    newest_version, newest = max(recorded(environment, module), default=(current, ""))
    older = current < newest_version
    print(f"newest release of {module} recorded in {environment}: {newest or 'none'}; older={str(older).lower()}")
    emit("newest", newest)
    emit("older", str(older).lower())


if __name__ == "__main__":
    main()
