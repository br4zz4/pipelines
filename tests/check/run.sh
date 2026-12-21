#!/bin/sh
set -eu

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
HERE="${ROOT}/tests/check"
CHECK="${ROOT}/tasks/check.py"
FIXTURES="${ROOT}/tests/check/fixtures"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

. "${ROOT}/tests/lib/python.sh"
ensure_python "${ROOT}" "${WORK}"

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

run_case() {
  name="${1}"
  rm -rf "${WORK}/dir"
  mkdir -p "${WORK}/dir"
  cp "${FIXTURES}/${name}"/*.yml "${WORK}/dir/"
  status=0
  "${PY}" "${CHECK}" --standard "${WORK}/dir" >"${WORK}/out" 2>"${WORK}/err" || status=$?
}

expect_ok() {
  name="${1}"
  run_case "${name}"
  if [ "${status}" -eq 0 ] && grep -q '^ok:' "${WORK}/out" && ! grep -q '::error::' "${WORK}/out"; then
    pass "${name}"
  else
    fail "${name}: expected exit 0 with ok line, got ${status}"
    cat "${WORK}/out" "${WORK}/err"
  fi
}

expect_violation() {
  name="${1}"
  file="${2}"
  pattern="${3}"
  run_case "${name}"
  if [ "${status}" -eq 1 ] \
    && grep -q "^::error::${pattern}" "${WORK}/out" \
    && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
    pass "${name}"
  else
    fail "${name}: expected exit 1 with ::error::${pattern}, got ${status}"
    cat "${WORK}/out" "${WORK}/err"
  fi
  if grep '^::error::' "${WORK}/out" | grep -vq "^::error::${file}"; then
    fail "${name}: every message must cite ${file}"
  fi
}

expect_ok green-pr
expect_ok green-deploy-reusable
expect_ok green-consumer-deploy
expect_ok green-reusable-pr-no-gate
expect_ok green-main-no-gate
expect_ok green-with-environment
expect_ok green-needs-result-status
expect_ok green-needs-declared
expect_ok green-build
expect_ok green-promote
expect_ok green-node24-actions
expect_ok green-checkout-v4-only
expect_ok green-node-above-limit
expect_ok green-contents-write-allowed

expect_violation bad-name-expr-job ci.yml 'ci.yml#core'
expect_violation bad-name-expr-step ci.yml 'ci.yml#core'
expect_violation bad-step-no-name ci.yml 'ci.yml#core'
expect_violation bad-job-no-name ci.yml 'ci.yml#core'
expect_violation bad-matrix ci.yml 'ci.yml#core'
expect_violation bad-job-environment ci.yml 'ci.yml#core'
expect_violation bad-deploy-environment-always deploy.yml 'deploy.yml#deploy'
expect_violation bad-restricted-other-file ci.yml 'ci.yml'
expect_violation bad-restricted-no-production deploy.yml 'deploy.yml'
expect_violation bad-restricted-caller-other-file build.yml 'build.yml'
expect_violation bad-gate-missing pr.yml 'pr.yml'
expect_violation bad-gate-no-always pr.yml 'pr.yml'
expect_violation bad-gate-always pr.yml 'pr.yml'
expect_violation bad-gate-needs-incomplete pr.yml 'pr.yml'
expect_violation bad-gate-wrong-name pr.yml 'pr.yml'
expect_violation bad-gate-uses pr.yml 'pr.yml'
expect_violation bad-main-no-check-main main.yml 'main.yml: the generated main.yml has no `check-main` job'
expect_violation bad-invalid-yaml ci.yml 'ci.yml'
expect_violation bad-needs-result-no-status ci.yml 'ci.yml#tag'
expect_violation bad-needs-not-declared ci.yml 'ci.yml#use.*needs.detect'
expect_violation bad-build-environment build.yml 'build.yml#image'
expect_violation bad-build-step-no-name build.yml 'build.yml#image'
expect_violation bad-promote-token-in-e2e promote.yml 'promote.yml#e2e: job must not use GH_PIPELINES_TOKEN or secrets.ci.common'
expect_violation bad-promote-ci-common-in-regression promote.yml 'promote.yml#regression: job must not use GH_PIPELINES_TOKEN or secrets.ci.common'
expect_violation bad-promote-checkout-no-persist promote.yml 'promote.yml#regression: checkout step must set `persist-credentials: false`'
expect_violation bad-node20-actions ci.yml 'ci.yml: action actions/cache@v4 targets Node 20; use actions/cache@v5$'
expect_violation bad-node20-actions ci.yml 'ci.yml: action jdx/mise-action@v2 targets Node 20; use jdx/mise-action@v4$'
expect_violation bad-node20-actions ci.yml 'ci.yml: action actions/upload-artifact@v4 targets Node 20; use actions/upload-artifact@v6$'
expect_violation bad-node20-actions ci.yml 'ci.yml: action actions/download-artifact@v4 targets Node 20; use actions/download-artifact@v7$'
expect_violation bad-node20-actions ci.yml 'ci.yml: action actions/setup-node@v4 targets Node 20; use actions/setup-node@v6$'
expect_violation bad-contents-write-outside-release build.yml 'build.yml#image'
expect_violation bad-contents-write-main-detect main.yml 'main.yml#detect'
expect_violation bad-token-reference build.yml 'build.yml.*GH_PIPELINES_TOKEN'

run_consumer() {
  name="${1}"
  rm -rf "${WORK}/project"
  mkdir -p "${WORK}/project"
  cp -R "${FIXTURES}/${name}/.github" "${WORK}/project/.github"
  status=0
  "${PY}" "${CHECK}" --consumers "${WORK}/project" >"${WORK}/out" 2>"${WORK}/err" || status=$?
}

run_consumer green-runner-declared
if [ "${status}" -eq 0 ] && ! grep -q '::error::' "${WORK}/out"; then
  pass "green-runner-declared"
else
  fail "green-runner-declared: runners declared in modules.json must be accepted, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

run_consumer green-runner-expression
if [ "${status}" -eq 0 ] && ! grep -q '::error::' "${WORK}/out"; then
  pass "green-runner-expression"
else
  fail "green-runner-expression: inputs.runner_* expressions must be accepted, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

run_consumer bad-runner-expression
if [ "${status}" -eq 1 ] && grep -q '^::error::.*deploy.yml#deploy' "${WORK}/out"; then
  pass "bad-runner-expression"
else
  fail "bad-runner-expression: expected exit 1 pointing at deploy.yml#deploy, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

run_consumer bad-runner-unknown
if [ "${status}" -eq 1 ] \
  && grep -q '^::error::.*ci.yml#core' "${WORK}/out" \
  && grep -q 'self-hosted-mystery' "${WORK}/out" \
  && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
  pass "bad-runner-unknown"
else
  fail "bad-runner-unknown: expected exit 1 pointing at ci.yml#core, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

run_consumer green-runner-production-input-deploy
if [ "${status}" -eq 0 ] && ! grep -q '::error::' "${WORK}/out"; then
  pass "green-runner-production-input-deploy"
else
  fail "green-runner-production-input-deploy: the hosted production term with inputs.runner_production must be accepted in deploy.yml, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

run_consumer bad-runner-production-old-form
if [ "${status}" -eq 1 ] && grep -q '^::error::.*deploy.yml#deploy' "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
  pass "bad-runner-production-old-form"
else
  fail "bad-runner-production-old-form: the production term without inputs.runner_production must be rejected, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

run_consumer green-consumer-production-hosted
if [ "${status}" -eq 0 ] && ! grep -q '::error::' "${WORK}/out"; then
  pass "green-consumer-production-hosted"
else
  fail "green-consumer-production-hosted: a consumer passing a hosted runner_production must be accepted, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

run_consumer bad-consumer-production-selfhosted
if [ "${status}" -eq 1 ] \
  && grep -q '^::error::.*deploy.yml#deploy.*runner_production.*hosted' "${WORK}/out" \
  && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
  pass "bad-consumer-production-selfhosted"
else
  fail "bad-consumer-production-selfhosted: a self-hosted runner_production must be rejected as not hosted, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

for bad in bad-runner-production-outside-deploy bad-runner-environment-alone bad-runner-production-label; do
  run_consumer "${bad}"
  if [ "${status}" -eq 1 ] && grep -q '^::error::.*ci.yml#core' "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
    pass "${bad}"
  else
    fail "${bad}: expected exit 1 pointing at ci.yml#core, got ${status}"
    cat "${WORK}/out" "${WORK}/err"
  fi
done

run_consumer green-runner-profiles
if [ "${status}" -eq 0 ] && ! grep -q '::error::' "${WORK}/out"; then
  pass "green-runner-profiles"
else
  fail "green-runner-profiles: inputs.runner_<profile> expressions must be accepted, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

run_consumer bad-runner-profile-unknown
if [ "${status}" -eq 1 ] && grep -q '^::error::.*deploy.yml#deploy' "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
  pass "bad-runner-profile-unknown"
else
  fail "bad-runner-profile-unknown: inputs.runner_xyz must be rejected, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

run_consumer bad-runner-profile-only
if [ "${status}" -eq 1 ] && grep -q '^::error::.*ci.yml#core' "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
  pass "bad-runner-profile-only"
else
  fail "bad-runner-profile-only: a runs-on with only a profile input must be rejected, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

run_consumer bad-consumer-deploy-profile-no-guard
if [ "${status}" -eq 1 ] && grep -q '^::error::.*deploy.yml#deploy' "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
  pass "bad-consumer-deploy-profile-no-guard"
else
  fail "bad-consumer-deploy-profile-no-guard: a consumer deploy.yml profile expression without the production term must be rejected, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

run_consumer green-runner-declared
rm -f "${WORK}/project/.github/modules.json"
status=0
"${PY}" "${CHECK}" --consumers "${WORK}/project" >"${WORK}/out" 2>"${WORK}/err" || status=$?
if [ "${status}" -eq 1 ] && grep -q '^::error::.*ci.yml#core' "${WORK}/out"; then
  pass "declared label is rejected without runners in modules.json"
else
  fail "declared label is rejected without runners in modules.json, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

echo "# the reusable workflows of this repo follow the runner size table"
if "${PY}" "${HERE}/runner_table.py" "${ROOT}/.github/workflows" >"${WORK}/table" 2>&1; then
  pass "runner inputs and runs-on match the size table"
else
  fail "runner inputs and runs-on match the size table"
  cat "${WORK}/table"
fi

echo "# runner profiles: runs-on of the reusable workflows"
for mode in table equivalence production profile-wins partial fallback removed; do
  if "${PY}" "${HERE}/runner_profiles_table.py" "${mode}" "${ROOT}/.github/workflows" >"${WORK}/profiles-${mode}" 2>&1; then
    pass "runner profiles ${mode}"
  else
    fail "runner profiles ${mode}"
    cat "${WORK}/profiles-${mode}"
  fi
done
if "${PY}" "${HERE}/allowed_runner_props.py" >"${WORK}/allowed" 2>&1; then
  pass "check.py allowed_runner accepts the profile expressions and rejects unknown profiles"
else
  fail "check.py allowed_runner accepts the profile expressions and rejects unknown profiles"
  cat "${WORK}/allowed"
fi

echo "# internal references must be @v4 when check.py scans this repository"
REPO="${WORK}/repo"
rm -rf "${REPO}"
mkdir -p "${REPO}"
cp -R "${ROOT}/tasks" "${ROOT}/.github" "${ROOT}/actions" "${REPO}/"
status=0
"${PY}" "${REPO}/tasks/check.py" >"${WORK}/out" 2>"${WORK}/err" || status=$?
if [ "${status}" -eq 0 ] && ! grep -q '::error::' "${WORK}/out"; then
  pass "intact copy of the repository passes check.py"
else
  fail "intact copy of the repository passes check.py, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi
"${PY}" -I -c 'import re, sys
p = sys.argv[1]
t = open(p).read()
t, n = re.subn(r"(br4zz4/pipelines/[A-Za-z0-9_./-]*)@v4", r"\1@v3", t, count=1)
assert n == 1
open(p, "w").write(t)' "${REPO}/.github/workflows/code.yml"
status=0
"${PY}" "${REPO}/tasks/check.py" >"${WORK}/out" 2>"${WORK}/err" || status=$?
if [ "${status}" -eq 1 ] && grep -q '^::error::.*must reference @v4' "${WORK}/out"; then
  pass "a @v3 internal reference fails check.py with must reference @v4"
else
  fail "a @v3 internal reference fails check.py with must reference @v4, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

echo "${PASSED} passed, ${FAILED} failed"
[ "${FAILED}" -eq 0 ]
