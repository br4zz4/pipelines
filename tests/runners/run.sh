#!/bin/sh
# run.sh — fixture tests for actions/runners/pick.py.
#
# Usage: sh tests/runners/run.sh
#
# Starts a fake GitHub API (tests/runners/fake_api.py) and points pick.py at it through
# GITHUB_API_URL. PICK_TIMEOUT (seconds, default 10 in pick.py) is an optional env that
# shortens the request timeout so the unresponsive-server scenario takes 1 s instead of 10 s.
# Every assertion prints PASS or FAIL; the script exits 1 when at least one of them fails.
set -eu

HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
ROOT="$(CDPATH='' cd -- "${HERE}/../.." && pwd)"
PICKPY="${ROOT}/actions/runners/pick.py"
WORK="$(mktemp -d)"
CONFIG="${WORK}/config.json"
PORT_FILE="${WORK}/port"
HITS="${WORK}/hits"
OUT="${WORK}/output"
SUMMARY="${WORK}/summary"
STDOUT="${WORK}/stdout"
STDERR="${WORK}/stderr"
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
: > "${HITS}"
python3 "${HERE}/fake_api.py" "${CONFIG}" "${PORT_FILE}" "${HITS}" &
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

write_config() {
  python3 - "${CONFIG}" "$@" <<'PY'
import json
import sys

path, mode = sys.argv[1], sys.argv[2]
specs = sys.argv[3:]
config = {}
if mode == "runners":
    runners = []
    for spec in specs:
        label, count = spec.split(":")
        for index in range(int(count)):
            runners.append({"name": f"{label}-{index}", "status": "online" if index % 2 == 0 else "offline",
                            "busy": index % 2 == 0, "labels": [{"name": "self-hosted"}, {"name": label}]})
    config["runners"] = runners
elif mode == "status":
    config["status"] = int(specs[0])
elif mode == "hang":
    config["hang"] = 5
with open(path, "w", encoding="utf-8") as handle:
    json.dump(config, handle)
PY
}

run_pick() {
  : > "${OUT}"
  : > "${SUMMARY}"
  : > "${HITS}"
  CODE=0
  env GITHUB_REPOSITORY_OWNER=brazza-tech GH_TOKEN="${TOKEN-tok}" GITHUB_OUTPUT="${OUT}" \
    GITHUB_STEP_SUMMARY="${SUMMARY}" GITHUB_API_URL="http://127.0.0.1:${PORT}" PICK_TIMEOUT=1 \
    PICK="${PICK}" python3 "${PICKPY}" > "${STDOUT}" 2> "${STDERR}" || CODE=$?
}

field() {
  sed -n "s/^${1}=//p" "${OUT}" | tail -n 1
}

check() {
  if [ "$(field "${2}")" = "${3}" ]; then
    pass "${1}: ${2}=${3}"
  else
    fail "${1}: ${2} expected '${3}', got '$(field "${2}")' ($(tr '\n' ' ' < "${STDERR}"))"
  fi
}

check_has() {
  if grep -qF -- "${3}" "${2}"; then
    pass "${1}: contains '${3}'"
  else
    fail "${1}: expected '${3}' in $(basename "${2}"), got '$(tr '\n' ' ' < "${2}")'"
  fi
}

check_exit() {
  if [ "${CODE}" -eq "${2}" ]; then
    pass "${1}: exit ${2}"
  else
    fail "${1}: exit expected ${2}, got ${CODE}"
  fi
}

LARGE_PICK="large brazza-large blacksmith-4vcpu-ubuntu-2404 3"
MID_PICK="mid brazza-medium blacksmith-2vcpu-ubuntu-2404 6"
SELF="brazza-large"

echo "# below the limit"
write_config runners brazza-large:2
PICK="${LARGE_PICK}"
run_pick
check_exit "below limit" 0
check "below limit" large brazza-large
check_has "below limit" "${SUMMARY}" "large | brazza-large | 2/3 | self-hosted"

echo "# at the limit"
write_config runners brazza-large:3
run_pick
check_exit "at limit" 0
check "at limit" large blacksmith-4vcpu-ubuntu-2404
check_has "at limit" "${SUMMARY}" "large | blacksmith-4vcpu-ubuntu-2404 | 3/3 | fallback"

echo "# sizes are decided independently"
write_config runners brazza-medium:6 brazza-large:1
PICK="${MID_PICK}
${LARGE_PICK}"
run_pick
check_exit "independent" 0
check "independent" mid blacksmith-2vcpu-ubuntu-2404
check "independent" large brazza-large

echo "# runners across pages"
write_config runners other:100 brazza-large:3
PICK="${LARGE_PICK}"
run_pick
check_exit "pagination" 0
check "pagination" large blacksmith-4vcpu-ubuntu-2404
check_has "pagination" "${SUMMARY}" "large | blacksmith-4vcpu-ubuntu-2404 | 3/3 | fallback"

echo "# api 5xx"
write_config status 503
run_pick
check_exit "api 5xx" 0
check "api 5xx" large "${SELF}"
check_has "api 5xx" "${STDOUT}" "::warning::runners: GitHub API unavailable"

echo "# api 401"
write_config status 401
run_pick
check_exit "api 401" 0
check "api 401" large "${SELF}"
check_has "api 401" "${STDOUT}" "::warning::runners: GitHub API unavailable"

echo "# api timeout"
write_config hang
run_pick
check_exit "timeout" 0
check "timeout" large "${SELF}"
check_has "timeout" "${STDOUT}" "::warning::runners: GitHub API unavailable"

echo "# empty token"
write_config runners brazza-large:3
TOKEN=""
run_pick
check_exit "no token" 0
check "no token" large "${SELF}"
check_has "no token" "${STDOUT}" "::notice::runners: no token, using the self-hosted labels"
if [ ! -s "${HITS}" ]; then
  pass "no token: no api request"
else
  fail "no token: api received $(tr '\n' ' ' < "${HITS}")"
fi
unset TOKEN

echo "# invalid pick lines"
write_config runners brazza-large:1
for line in "small brazza-small blacksmith-2vcpu-ubuntu-2404 3" \
  "large brazza-large blacksmith-4vcpu-ubuntu-2404 0" \
  "large brazza-large blacksmith-4vcpu-ubuntu-2404 x" \
  "large brazza-large blacksmith-4vcpu-ubuntu-2404"; do
  PICK="${line}"
  run_pick
  check_exit "invalid '${line}'" 2
  check_has "invalid '${line}'" "${STDERR}" "runners: invalid pick line '${line}'"
done

echo "# size without a pick line"
write_config runners brazza-large:1
PICK="${LARGE_PICK}"
run_pick
check "single size" large brazza-large
if grep -q '^mid=' "${OUT}"; then
  fail "single size: mid must not be written, got '$(field mid)'"
else
  pass "single size: mid absent"
fi

echo
echo "passed=${PASSED} failed=${FAILED}"
[ "${FAILED}" -eq 0 ] || exit 1
