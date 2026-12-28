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


def pr(number, head):
    return [{"number": number, "merged_at": "2026-12-01T00:00:00Z", "head": {"sha": head}}]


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
elif scenario.startswith("shard"):
    config["range"] = [sha["pr10"], sha["docs"]]
    commits[sha["pr10"]] = {"parents": ["p0"], "files": code10, "pulls": pr(10, head10)}
    commits[sha["docs"]] = {"parents": [sha["pr10"]], "files": docs, "pulls": []}
    config["pull_files"]["10"] = code10
    base = {k: v for k, v in green.items() if k != "core / check / test"}
    shards = {f"core / check / test ({i}/3)": "success" for i in (1, 2, 3)}
    if scenario == "shard-missing":
        del shards["core / check / test (2/3)"]
    elif scenario == "shard-red":
        shards["core / check / test (2/3)"] = "failure"
    elif scenario == "shard-mixed":
        shards = {"core / check / test (1/2)": "success", "core / check / test (2/3)": "success",
                  "core / check / test (3/3)": "success"}
    elif scenario == "shard-both":
        shards["core / check / test"] = "failure"
    config["checks"][head10] = dict(base, **shards)
elif scenario == "error":
    config = {"fail": True}
elif scenario == "infra":
    config["range"] = [sha["pr10"], sha["docs"]]
    commits[sha["pr10"]] = {"parents": ["p0"], "files": code10, "pulls": []}
    commits[sha["docs"]] = {"parents": [sha["pr10"]], "files": docs, "pulls": []}
elif scenario == "single":
    config["base"] = None
    config["sha"] = sha["pr10"]
    commits[sha["pr10"]] = {"parents": ["p0"], "files": code10, "pulls": pr(10, head10)}
    config["pull_files"]["10"] = code10
    config["checks"][head10] = green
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

echo "# sharded test job: every shard green proves the step"
write_config shard-green
STEPS="${CODE_STEPS}" SIDE_DIR="modules/core/code" BASE="core.2026-11-01.001" SHA="${SHA_DOCS}"
run_reuse
check_all "sharded green" true lint audit test

echo "# sharded test job: a missing shard does not prove the step"
write_config shard-missing
run_reuse
check "missing shard" test false
check "missing shard" reuse false

echo "# sharded test job: a red shard does not prove the step"
write_config shard-red
run_reuse
check "red shard" test false
check "red shard" reuse false

echo "# sharded test job: mixed totals do not prove the step"
write_config shard-mixed
run_reuse
check "mixed totals" test false
check "mixed totals" reuse false

echo "# sharded test job: a red plain name does not hide complete green shards"
write_config shard-both
run_reuse
check "plain red and shards green" test true

echo "# plain test name keeps working"
write_config docs
run_reuse
check_all "plain name" true lint audit test

echo
echo "passed=${PASSED} failed=${FAILED}"
[ "${FAILED}" -eq 0 ] || exit 1
