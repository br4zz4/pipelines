#!/bin/sh
# run.sh — fixture tests for actions/reuse/reuse.py.
#
# Usage: sh tests/reuse/run.sh
#
# Starts a fake GitHub API (tests/reuse/fake_api.py) and points reuse.py at it through
# GITHUB_API_URL. Every assertion prints PASS or FAIL; the script exits 1 when at least
# one of them fails.
set -eu

HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
ROOT="$(CDPATH='' cd -- "${HERE}/../.." && pwd)"
REUSE="${ROOT}/actions/reuse/reuse.py"
WORK="$(mktemp -d)"
CONFIG="${WORK}/config.json"
PORT_FILE="${WORK}/port"
OUT="${WORK}/output"
LOG="${WORK}/log"
SERVER_PID=""
cleanup() {
  code=$?
  if [ -n "${SERVER_PID}" ]; then
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
  rm -rf "${WORK}"
  exit "${code}"
}
trap cleanup EXIT

PASSED=0
FAILED=0

pass() {
  echo "PASS ${1}"
  PASSED=$(( PASSED + 1 ))
}

fail() {
  echo "FAIL ${1}"
  FAILED=$(( FAILED + 1 ))
}

echo '{}' > "${CONFIG}"
python3 "${HERE}/fake_api.py" "${CONFIG}" "${PORT_FILE}" &
SERVER_PID=$!
tries=0
while [ ! -s "${PORT_FILE}" ]; do
  tries=$(( tries + 1 ))
  if [ "${tries}" -gt 100 ]; then
    echo "fake api did not start"
    exit 1
  fi
  python3 -c 'import time; time.sleep(0.05)'
done
PORT="$(cat "${PORT_FILE}")"

SHA_PR10="1010101aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA_PR11="1111111bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
SHA_DOCS="d0c5d0c5cccccccccccccccccccccccccccccccc"

write_config() {
  python3 - "${CONFIG}" "$@" <<'PY'
import json
import sys

path, scenario = sys.argv[1], sys.argv[2]
sha = {"pr10": "1010101aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "pr11": "1111111bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
       "docs": "d0c5d0c5cccccccccccccccccccccccccccccccc", "direct": "d1d1d1d1dddddddddddddddddddddddddddddddd"}
head10 = "aaaa10aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
head11 = "bbbb11bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
green = {"core / check / lint": "success", "core / check / audit": "success", "core / check / test": "success",
         "core / check / validate": "success", "core / check / plan": "success"}
code10 = [{"filename": "modules/core/code/a.rb", "sha": "blob10"}]
code11 = [{"filename": "modules/core/code/b.rb", "sha": "blob11"}]
docs = [{"filename": "docs/a.md", "sha": "blobdocs"}]


def pr(number, head, repo="acme/app"):
    source = None if repo is None else {"full_name": repo}
    return [{"number": number, "merged_at": "2026-12-01T00:00:00Z", "head": {"sha": head, "repo": source}}]


config = {"base": "core.2026-11-01.001", "sha": sha["docs"], "range": [], "commits": {}, "pull_files": {}, "checks": {}}
commits = config["commits"]
if scenario == "docs":
    config["range"] = [sha["pr10"], sha["docs"]]
    commits[sha["pr10"]] = {"parents": ["p0"], "files": code10, "pulls": pr(10, head10)}
    commits[sha["docs"]] = {"parents": [sha["pr10"]], "files": docs, "pulls": []}
    config["pull_files"]["10"] = code10
    config["checks"][head10] = green
elif scenario == "two":
    config["range"] = [sha["pr10"], sha["pr11"], sha["docs"]]
    commits[sha["pr10"]] = {"parents": ["p0"], "files": code10, "pulls": pr(10, head10)}
    commits[sha["pr11"]] = {"parents": [sha["pr10"]], "files": code11, "pulls": pr(11, head11)}
    commits[sha["docs"]] = {"parents": [sha["pr11"]], "files": docs, "pulls": []}
    config["pull_files"]["10"] = code10
    config["pull_files"]["11"] = code11
    config["checks"][head10] = green
    config["checks"][head11] = green
elif scenario == "direct":
    config["range"] = [sha["direct"], sha["pr10"]]
    config["sha"] = sha["pr10"]
    commits[sha["direct"]] = {"parents": ["p0"], "files": [{"filename": "modules/core/code/c.rb", "sha": "blobc"}], "pulls": []}
    commits[sha["pr10"]] = {"parents": [sha["direct"]], "files": code10, "pulls": pr(10, head10)}
    config["pull_files"]["10"] = code10
    config["checks"][head10] = green
elif scenario in ("red", "other"):
    config["range"] = [sha["pr10"], sha["pr11"]]
    config["sha"] = sha["pr11"]
    commits[sha["pr10"]] = {"parents": ["p0"], "files": code10, "pulls": pr(10, head10)}
    commits[sha["pr11"]] = {"parents": [sha["pr10"]], "files": code11, "pulls": pr(11, head11)}
    config["pull_files"]["11"] = code11
    config["checks"][head11] = green
    if scenario == "red":
        config["pull_files"]["10"] = code10
        config["checks"][head10] = dict(green, **{"core / check / test": "failure"})
    else:
        config["pull_files"]["10"] = [{"filename": "modules/core/code/a.rb", "sha": "blobother"}]
        config["checks"][head10] = green
elif scenario == "error":
    config = {"fail": True}
elif scenario == "infra":
    config["range"] = [sha["pr10"], sha["docs"]]
    commits[sha["pr10"]] = {"parents": ["p0"], "files": code10, "pulls": []}
    commits[sha["docs"]] = {"parents": [sha["pr10"]], "files": docs, "pulls": []}
elif scenario in ("fork", "deleted-fork"):
    config["base"] = None
    config["sha"] = sha["pr10"]
    source = "someone/app" if scenario == "fork" else None
    commits[sha["pr10"]] = {"parents": ["p0"], "files": code10, "pulls": pr(10, head10, source)}
    config["pull_files"]["10"] = code10
    config["checks"][head10] = green
elif scenario == "single":
    config["base"] = None
    config["sha"] = sha["pr10"]
    commits[sha["pr10"]] = {"parents": ["p0"], "files": code10, "pulls": pr(10, head10)}
    config["pull_files"]["10"] = code10
    config["checks"][head10] = green
if scenario.startswith("tree"):
    config["range"] = [sha["direct"], sha["pr10"]]
    config["sha"] = sha["pr10"]
    commits[sha["direct"]] = {"parents": ["p0"], "files": [{"filename": "modules/core/code/c.rb", "sha": "blobc"}], "pulls": []}
    commits[sha["pr10"]] = {"parents": [sha["direct"]], "files": code10, "pulls": pr(10, head10)}
    config["pull_files"]["10"] = code10
    config["checks"][head10] = dict(green, **{"core / check / test": "failure"}) if scenario == "tree-red" else green
    config["trees"] = {}

    def add_tree(commit, side_tree):
        key = commit[:7]
        config["trees"][f"root-{key}"] = [{"path": "docs", "type": "tree", "sha": f"docs-{key}"}, {"path": "modules", "type": "tree", "sha": f"modules-{key}"}]
        config["trees"][f"modules-{key}"] = [{"path": "core", "type": "tree", "sha": f"core-{key}"}]
        config["trees"][f"core-{key}"] = [{"path": "infra", "type": "tree", "sha": f"infra-{key}"}, {"path": "code", "type": "tree", "sha": side_tree}]
        commits.setdefault(commit, {"parents": [], "files": [], "pulls": []})["tree"] = f"root-{key}"

    add_tree(sha["pr10"], "side-tree-head")
    add_tree(head10, "side-tree-other" if scenario == "tree-other" else "side-tree-head")
    if scenario == "tree-error":
        config["fail_trees"] = True
for entry in list(commits.values()):
    for request in entry.get("pulls", []):
        commits.setdefault(request["head"]["sha"], {"parents": [], "files": [], "pulls": []})
with open(path, "w", encoding="utf-8") as handle:
    json.dump(config, handle)
PY
}

run_reuse() {
  : > "${OUT}"
  TOKEN=t REPOSITORY=acme/app MODULE=core GITHUB_OUTPUT="${OUT}" GITHUB_API_URL="http://127.0.0.1:${PORT}" \
    STEPS="${STEPS}" SHA="${SHA}" BASE="${BASE}" SIDE_DIR="${SIDE_DIR}" CHECK_PREFIX="" \
    python3 "${REUSE}" > "${LOG}" 2>&1 || true
}

field() {
  sed -n "s/^${1}=//p" "${OUT}" | tail -n 1
}

check() {
  if [ "$(field "${2}")" = "${3}" ]; then
    pass "${1}: ${2}=${3}"
  else
    fail "${1}: ${2} expected '${3}', got '$(field "${2}")' ($(tr '\n' ' ' < "${LOG}"))"
  fi
}

check_reason() {
  if field reason | grep -qF "${2}"; then
    pass "${1}: reason cites ${2}"
  else
    fail "${1}: reason expected to cite '${2}', got '$(field reason)'"
  fi
}

check_all() {
  scenario="${1}"
  value="${2}"
  shift 2
  for key in reuse "$@"; do
    check "${scenario}" "${key}" "${value}"
  done
}

CODE_STEPS="lint,audit,test"
BASE="core.2026-11-01.001"
SIDE_DIR="modules/core/code"

echo "# one green pull request and a docs commit"
write_config docs
STEPS="${CODE_STEPS}" SHA="${SHA_DOCS}"
run_reuse
check_all "pr and docs" true lint audit test

echo "# two green pull requests"
write_config two
SHA="${SHA_DOCS}"
run_reuse
check_all "two prs" true lint audit test

echo "# direct commit on the side without a pull request"
write_config direct
SHA="${SHA_PR10}"
run_reuse
check_all "direct commit" false lint audit test
check_reason "direct commit" "d1d1d1d"

echo "# a pull request in the range tested the tree of the side at head"
write_config tree
STEPS="${CODE_STEPS}" SHA="${SHA_PR10}"
run_reuse
check_all "tree proof" true lint audit test
check_reason "tree proof" "PR #10 tested the tree of modules/core/code/ at 1010101"

echo "# the pull request tested another tree of the side"
write_config tree-other
run_reuse
check_all "tree other" false lint audit test
check_reason "tree other" "d1d1d1d"

echo "# same tree but the pull request is red on test"
write_config tree-red
run_reuse
check "tree red" test false
check "tree red" reuse false
check_reason "tree red" "d1d1d1d"

echo "# api error while reading the tree"
write_config tree-error
run_reuse
check_all "tree error" false lint audit test
check_reason "tree error" "could not prove the pull request ("

echo "# red pull request"
write_config red
SHA="${SHA_PR11}"
run_reuse
check "red test" test false
check "red test" reuse false

echo "# pull request with other content"
write_config other
run_reuse
check "other content" test false
check "other content" reuse false

echo "# api error"
write_config error
run_reuse
check_all "api error" false lint audit test

echo "# infra side ignores a range that only touches code"
write_config infra
STEPS="validate,plan" SIDE_DIR="modules/core/infra" SHA="${SHA_DOCS}"
run_reuse
check_all "infra side" true validate plan

echo "# empty base keeps the single commit behavior"
write_config single
STEPS="${CODE_STEPS}" SIDE_DIR="modules/core/code" BASE="" SHA="${SHA_PR10}"
run_reuse
check_all "empty base" true lint audit test

for source in fork deleted-fork; do
  echo "# a pull request from a ${source} never proves plan"
  write_config "${source}"
  STEPS="plan" SIDE_DIR="modules/core/code" BASE="" SHA="${SHA_PR10}"
  run_reuse
  check_all "${source} plan" false plan
  STEPS="lint"
  run_reuse
  check_all "${source} lint" true lint
  STEPS="lint,plan"
  run_reuse
  check "${source} mixed" lint true
  check "${source} mixed" plan false
  check "${source} mixed" reuse false
done

echo
echo "passed=${PASSED} failed=${FAILED}"
[ "${FAILED}" -eq 0 ] || exit 1
