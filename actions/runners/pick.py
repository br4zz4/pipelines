#!/usr/bin/env python3
"""pick — choose the runner label of each size, self-hosted or hosted fallback.

Reads PICK (one line per size: `<size> <self> <fallback> <max>`), counts the
runners of the org that carry each self-hosted label and writes `<size>=<label>`
to GITHUB_OUTPUT. A size goes to its fallback when the count reaches max.
Without a token or when the API fails, every size keeps its self-hosted label.
"""

import json
import os
import re
import sys
import urllib.request

SIZES = ("mid", "large")


def parse(pick):
    lines = []
    for raw in pick.splitlines():
        line = raw.strip()
        if not line:
            continue
        parts = line.split()
        if (
            len(parts) != 4
            or parts[0] not in SIZES
            or not re.fullmatch(r"[0-9]+", parts[3])
            or int(parts[3]) < 1
        ):
            print(f"runners: invalid pick line '{line}'", file=sys.stderr)
            sys.exit(2)
        lines.append((parts[0], parts[1], parts[2], int(parts[3])))
    return lines


def next_url(link):
    for part in (link or "").split(","):
        match = re.match(r'\s*<([^>]+)>\s*;\s*rel="next"', part)
        if match:
            return match.group(1)
    return None


def fetch_runners(api, owner, token, timeout):
    url = f"{api}/orgs/{owner}/actions/runners?per_page=100"
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    }
    runners = []
    while url:
        request = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(request, timeout=timeout) as response:
            body = json.loads(response.read().decode("utf-8"))
            link = response.headers.get("Link")
        runners.extend(body["runners"])
        url = next_url(link)
    return runners


def write(path, text):
    if path:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(text)


def reason(error):
    if getattr(error, "code", None):
        return f"HTTP {error.code}"
    text = str(getattr(error, "reason", None) or error)
    return " ".join(text.split())[:80] or type(error).__name__


def main():
    lines = parse(os.environ.get("PICK", ""))
    token = os.environ.get("GH_TOKEN", "")
    output = os.environ.get("GITHUB_OUTPUT")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")

    def selfhosted():
        write(output, "".join(f"{size}={own}\n" for size, own, _, _ in lines))

    if not token:
        selfhosted()
        print("::notice::runners: no token, using the self-hosted labels")
        return 0

    api = os.environ.get("GITHUB_API_URL") or "https://api.github.com"
    owner = os.environ.get("GITHUB_REPOSITORY_OWNER", "")
    try:
        timeout = float(os.environ.get("PICK_TIMEOUT") or 10)
        runners = fetch_runners(api.rstrip("/"), owner, token, timeout)
        names = [
            {label.get("name") for label in runner.get("labels", [])}
            for runner in runners
        ]
    except Exception as error:
        selfhosted()
        print(
            f"::warning::runners: GitHub API unavailable ({reason(error)}), "
            "using the self-hosted labels"
        )
        return 0

    out = []
    rows = ["| size | runner | count/max | choice |", "| ---|---|---|---|"]
    for size, own, fallback, limit in lines:
        count = sum(1 for labels in names if own in labels)
        full = count >= limit
        out.append(f"{size}={fallback if full else own}\n")
        rows.append(
            f"| {size} | {fallback if full else own} | {count}/{limit} | "
            f"{'fallback' if full else 'self-hosted'} |"
        )
    write(output, "".join(out))
    write(summary, "\n".join(rows) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
