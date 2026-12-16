#!/bin/sh
# run.sh — fixture tests for actions/warm/plan.py.
#
# Usage: sh tests/warm/run.sh
set -eu

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
PLAN="${ROOT}/actions/warm/plan.py"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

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

cat > "${WORK}/modules.json" <<'JSON'
{
  "shared": [".github/"],
  "modules": {
    "alpha": {"code": {}},
    "beta": {"code": {"dir": "services/beta", "timeout_minutes": 12}, "services": ["postgres", "redis"]},
    "gamma": {"code": {"services": ["postgres"]}},
    "delta": {"code": {}},
    "infra-only": {}
  }
}
JSON

plan() {
  : > "${WORK}/out"
  CHANGES="${1}" REGISTRY="${WORK}/modules.json" GITHUB_OUTPUT="${WORK}/out" python3 "${PLAN}"
}

field() {
  sed -n "s/^${1}=//p" "${WORK}/out"
}

matrix_has() {
  python3 - "$(field matrix)" "${1}" <<'PY'
import json, sys
include = json.loads(sys.argv[1])["include"]
want = json.loads(sys.argv[2])
sys.exit(0 if want in include else 1)
PY
}

matrix_modules() {
  python3 - "$(field matrix)" <<'PY'
import json, sys
print(",".join(i["module"] for i in json.loads(sys.argv[1])["include"]))
PY
}

check() {
  scenario="${1}"
  shift
  if "$@"; then
    pass "${scenario}"
  else
    fail "${scenario}"
  fi
}

echo "# modules with a changed code side enter the matrix"
plan '{"alpha":{"code":true,"infra":false},"beta":{"code":true,"infra":true},"gamma":{"code":true,"infra":false}}'
check "any is true" test "$(field any)" = "true"
check "default code_dir is modules/<m>/code, services empty, timeout 5" \
  matrix_has '{"module":"alpha","code_dir":"modules/alpha/code","services":"","timeout_minutes":5}'
check "custom code_dir, services and timeout_minutes come from the registry" \
  matrix_has '{"module":"beta","code_dir":"services/beta","services":"postgres,redis","timeout_minutes":12}'
check "services declared under code are used" \
  matrix_has '{"module":"gamma","code_dir":"modules/gamma/code","services":"postgres","timeout_minutes":5}'
check "matrix is sorted by module name" test "$(matrix_modules)" = "alpha,beta,gamma"

echo "# modules without code changes or outside the registry stay out"
plan '{"alpha":{"code":false,"infra":true},"delta":{"code":true,"infra":false},"ghost":{"code":true,"infra":false},"infra-only":{"code":false,"infra":true}}'
check "any is true when one module qualifies" test "$(field any)" = "true"
check "only the module with code=true in the registry enters" test "$(matrix_modules)" = "delta"

echo "# nothing to warm"
plan '{"alpha":{"code":false,"infra":true},"ghost":{"code":true,"infra":false}}'
check "any is false" test "$(field any)" = "false"
check "matrix is the empty include" test "$(field matrix)" = '{"include":[]}'

plan '{}'
check "empty changes: any is false" test "$(field any)" = "false"
check "empty changes: matrix is the empty include" test "$(field matrix)" = '{"include":[]}'

echo
echo "passed=${PASSED} failed=${FAILED}"
[ "${FAILED}" -eq 0 ]
