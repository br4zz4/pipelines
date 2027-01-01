#!/usr/bin/env python3
"""reuse — may main skip the steps a green pull request already proved?

A commit that landed through a pull request carries the change that request
tested, so main would run the same steps a second time. This action answers
"may main skip them?" and says why.

It never compares commit shas: a squash or rebase merge writes a new one. The
pull requests are found through the API, and two proofs are tried in order:

1. Tree proof: walking the first-parent chain from `SHA` back to `BASE` (only
   `SHA` when `BASE` is empty), the first merged pull request whose head has
   the same git tree of `SIDE_DIR` as `SHA` and is green on every step proves
   them all ("PR #<n> tested the tree of <side_dir>/ at <sha7>").
2. Commit proof: every commit of the chain that touches `SIDE_DIR` landed
   through a merged pull request green on every step whose files have the
   same content the request tested.

A doubt of any kind answers `false`, and an error answers `false`, so the
steps run.
"""

import json
import os
import urllib.error
import urllib.request

TOKEN = os.environ.get("TOKEN", "")
REPOSITORY = os.environ["REPOSITORY"]
SHA = os.environ["SHA"]
MODULE = os.environ["MODULE"]
STEPS = os.environ.get("STEPS", "")
CHECK_PREFIX = os.environ.get("CHECK_PREFIX", "")
BASE = os.environ.get("BASE", "")
SIDE_DIR = os.environ.get("SIDE_DIR", "")
API = os.environ.get("GITHUB_API_URL", "https://api.github.com")


def call(path):
    request = urllib.request.Request(
        f"{API}{path}",
        headers={
            "Authorization": f"Bearer {TOKEN}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "br4zz4-pipelines-reuse",
        },
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def pages(path):
    separator = "&" if "?" in path else "?"
    items, page = [], 1
    while page <= 30:
        chunk = call(f"{path}{separator}per_page=100&page={page}")
        if not isinstance(chunk, list) or not chunk:
            break
        items.extend(chunk)
        if len(chunk) < 100:
            break
        page += 1
    return items


def check_names():
    prefix = CHECK_PREFIX or f"{MODULE} / check"
    return [f"{prefix} / {step}" for step in STEPS.split(",") if step]


def conclusions(head):
    page = 1
    state = {}
    while page <= 30:
        chunk = call(f"/repos/{REPOSITORY}/commits/{head}/check-runs?filter=latest&per_page=100&page={page}")
        runs = chunk.get("check_runs") or []
        for run in runs:
            state.setdefault(run["name"], run.get("conclusion"))
        if len(runs) < 100:
            break
        page += 1
    return state


def commit_blobs(commit):
    files = call(f"/repos/{REPOSITORY}/commits/{commit}").get("files") or []
    return {entry["filename"]: entry.get("sha") for entry in files}


def request_blobs(number):
    return {entry["filename"]: entry.get("sha") for entry in pages(f"/repos/{REPOSITORY}/pulls/{number}/files")}


def green_steps(request, steps):
    prefix = CHECK_PREFIX or f"{MODULE} / check"
    state = conclusions(request["head"]["sha"])
    # A pull request from another repository, or a deleted one, is green without running plan.
    foreign = (request["head"].get("repo") or {}).get("full_name") != REPOSITORY
    return {step for step in steps if not (step == "plan" and foreign) and state.get(f"{prefix} / {step}") == "success"}


def prove(sha, landed=None):
    steps = [step for step in STEPS.split(",") if step]
    landed = commit_blobs(sha) if landed is None else landed
    merged = [request for request in call(f"/repos/{REPOSITORY}/commits/{sha}/pulls") if request.get("merged_at")]
    proved = {step: False for step in steps}
    if not merged:
        return proved, f"no merged pull request delivered {sha[:7]}"

    reasons = []
    for request in merged:
        number = request["number"]
        tested = request_blobs(number)
        if tested != landed:
            differing = sorted(set(tested) ^ set(landed)) or [path for path in landed if tested[path] != landed[path]]
            reasons.append(f"PR #{number} tested other content ({', '.join(differing[:3])})")
            continue
        green = green_steps(request, steps)
        for step in steps:
            proved[step] = proved[step] or step in green
        missing = [step for step in steps if not proved[step]]
        if missing:
            reasons.append(f"PR #{number} is not green on {', '.join(missing)}")
        else:
            return proved, f"PR #{number} is green on {', '.join(steps)} for this content"
    return proved, "; ".join(reasons)


def first_parent_range():
    commits, page = {}, 1
    while page <= 30:
        chunk = call(f"/repos/{REPOSITORY}/compare/{BASE}...{SHA}?per_page=100&page={page}").get("commits") or []
        for entry in chunk:
            commits[entry["sha"]] = entry
        if len(chunk) < 100:
            break
        page += 1
    chain, current = [], SHA
    while current in commits:
        chain.append(current)
        parents = commits[current].get("parents") or []
        current = parents[0]["sha"] if parents else None
    return chain


def tree_of(commit, side_dir):
    tree = call(f"/repos/{REPOSITORY}/commits/{commit}")["commit"]["tree"]["sha"]
    for segment in [part for part in side_dir.split("/") if part]:
        entries = call(f"/repos/{REPOSITORY}/git/trees/{tree}").get("tree") or []
        tree = next((entry["sha"] for entry in entries if entry.get("path") == segment and entry.get("type") == "tree"), None)
        if tree is None:
            return None
    return tree


def prove_tree(chain):
    steps = [step for step in STEPS.split(",") if step]
    unproved = {step: False for step in steps}
    side = f"{SIDE_DIR or 'the repository'}/"
    target = tree_of(SHA, SIDE_DIR)
    if target is None:
        return unproved, f"{side} does not exist at {SHA[:7]}"

    reasons, seen = [], set()
    for sha in chain:
        for request in call(f"/repos/{REPOSITORY}/commits/{sha}/pulls"):
            number = request["number"]
            if not request.get("merged_at") or number in seen:
                continue
            seen.add(number)
            if tree_of(request["head"]["sha"], SIDE_DIR) != target:
                continue
            missing = [step for step in steps if step not in green_steps(request, steps)]
            if missing:
                reasons.append(f"PR #{number} tested the tree of {side} but is not green on {', '.join(missing)}")
                continue
            return {step: True for step in steps}, f"PR #{number} tested the tree of {side} at {SHA[:7]}"
    return unproved, "; ".join(reasons) or f"no merged pull request tested the tree of {side} at {SHA[:7]}"


def decide():
    steps = [step for step in STEPS.split(",") if step]
    if not BASE:
        if SIDE_DIR:
            proved, reason = prove_tree([SHA])
            if all(proved.values()):
                return proved, reason
        return prove(SHA)

    side = f"{SIDE_DIR}/" if SIDE_DIR else ""
    chain = first_parent_range()
    if chain:
        proved, reason = prove_tree(chain)
        if all(proved.values()):
            return proved, reason
    if not chain:
        return {step: False for step in steps}, f"no commits found in {BASE}..{SHA[:7]}"

    proven = []
    for sha in reversed(chain):
        landed = commit_blobs(sha)
        if not any(path.startswith(side) for path in landed):
            continue
        proved, reason = prove(sha, landed)
        if not all(proved.values()):
            return {step: False for step in steps}, f"{sha[:7]} has no proof: {reason}"
        proven.append(sha[:7])
    if not proven:
        return {step: True for step in steps}, f"no commit in {BASE}..{SHA[:7]} touches {SIDE_DIR or 'the repository'}/"
    return {step: True for step in steps}, f"every commit touching {SIDE_DIR or 'the repository'}/ is proved ({', '.join(proven)})"


def main():
    steps = [step for step in STEPS.split(",") if step]
    try:
        proved, reason = decide()
    except (urllib.error.URLError, KeyError, ValueError, TimeoutError) as error:
        proved, reason = {step: False for step in steps}, f"could not prove the pull request ({error})"

    everything = bool(steps) and all(proved.values())
    print(f"reuse={str(everything).lower()} — {reason}")
    for step in steps:
        print(f"  {step}={str(proved[step]).lower()}")
    with open(os.environ.get("GITHUB_OUTPUT", os.devnull), "a", encoding="utf-8") as output:
        output.write(f"reuse={str(everything).lower()}\n")
        output.write(f"reason={reason}\n")
        for step in steps:
            output.write(f"{step}={str(proved[step]).lower()}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
