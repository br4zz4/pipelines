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
expect_ok green-module-box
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
expect_ok green-restricted-job-env-guarded

expect_violation bad-name-expr-job ci.yml 'ci.yml#core'
expect_violation bad-name-expr-step ci.yml 'ci.yml#core'
expect_violation bad-step-no-name ci.yml 'ci.yml#core'
expect_violation bad-job-no-name ci.yml 'ci.yml#core'
expect_violation bad-matrix ci.yml 'ci.yml#core'
expect_violation bad-module-box pr.yml 'pr.yml#module-'
expect_violation bad-job-environment ci.yml 'ci.yml#core'
expect_violation bad-deploy-environment-always deploy.yml 'deploy.yml#deploy'
expect_violation bad-restricted-other-file ci.yml 'ci.yml'
expect_violation bad-restricted-no-production deploy.yml 'deploy.yml'
expect_violation bad-restricted-caller-other-file build.yml 'build.yml'
expect_violation bad-restricted-guard-not-equal deploy.yml 'deploy.yml'
expect_violation bad-restricted-job-env-unguarded deploy.yml 'deploy.yml'
expect_violation bad-restricted-job-no-environment deploy.yml 'deploy.yml#deploy'
expect_violation bad-gate-missing pr.yml 'pr.yml'
expect_violation bad-gate-no-always pr.yml 'pr.yml'
expect_violation bad-gate-always pr.yml 'pr.yml'
expect_violation bad-gate-needs-incomplete pr.yml 'pr.yml'
expect_violation bad-gate-wrong-name pr.yml 'pr.yml'
expect_violation bad-gate-uses pr.yml 'pr.yml'
expect_violation bad-invalid-yaml ci.yml 'ci.yml'
expect_violation bad-needs-result-no-status ci.yml 'ci.yml#tag'
expect_violation bad-needs-not-declared ci.yml 'ci.yml#use.*needs.detect'
expect_violation bad-build-environment build.yml 'build.yml#image'
expect_violation bad-build-step-no-name build.yml 'build.yml#image'
expect_violation bad-promote-token-in-e2e promote.yml 'promote.yml#e2e: job must not use GH_PIPELINES_TOKEN or secrets.ci.common'
expect_violation bad-promote-ci-common-in-regression promote.yml 'promote.yml#regression: job must not use GH_PIPELINES_TOKEN or secrets.ci.common'
expect_violation bad-promote-checkout-no-persist promote.yml 'promote.yml#regression: checkout step must set `persist-credentials: false`'
expect_violation bad-record-persist deploy.yml 'deploy.yml#record: checkout step must set `persist-credentials: false`'
expect_violation bad-image-persist build.yml 'build.yml#image: checkout step must set `persist-credentials: false`'
expect_violation bad-restricted-record deploy.yml 'deploy.yml#record: the restricted key is read by a job without'
expect_violation bad-node20-actions ci.yml 'ci.yml: action actions/cache@v4 targets Node 20; use actions/cache@v5$'
expect_violation bad-node20-actions ci.yml 'ci.yml: action jdx/mise-action@v2 targets Node 20; use jdx/mise-action@v4$'
expect_violation bad-node20-actions ci.yml 'ci.yml: action actions/upload-artifact@v4 targets Node 20; use actions/upload-artifact@v6$'
expect_violation bad-node20-actions ci.yml 'ci.yml: action actions/download-artifact@v4 targets Node 20; use actions/download-artifact@v7$'
expect_violation bad-node20-actions ci.yml 'ci.yml: action actions/setup-node@v4 targets Node 20; use actions/setup-node@v6$'
expect_violation bad-contents-write-outside-release build.yml 'build.yml#prepare'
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

consumer_ok() {
  name="${1}"
  run_consumer "${name}"
  if [ "${status}" -eq 0 ] && ! grep -q '::error::' "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
    pass "${name}"
  else
    fail "${name}: expected exit 0, got ${status}"
    cat "${WORK}/out" "${WORK}/err"
  fi
}

consumer_bad() {
  name="${1}"
  pattern="${2}"
  run_consumer "${name}"
  if [ "${status}" -eq 1 ] && grep -q "^::error::.*${pattern}" "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
    pass "${name}"
  else
    fail "${name}: expected exit 1 with ::error::${pattern}, got ${status}"
    cat "${WORK}/out" "${WORK}/err"
  fi
}

echo "# consumer: runs-on and with.runners"
consumer_ok green-consumer-runners-by-job
consumer_ok green-consumer-runners-hosted
consumer_bad bad-consumer-runners-label 'deploy.yml#conform.*brazza-mystery'
consumer_bad bad-consumer-runners-invalid-json 'deploy.yml#deploy.*[Jj][Ss][Oo][Nn]'
consumer_bad bad-consumer-runners-not-object 'deploy.yml#deploy.*[Jj][Ss][Oo][Nn]'

echo "# the reusable workflows of this repo: input runners and canonical runs-on"
REPO="${WORK}/repo"
fresh_repo() {
  rm -rf "${REPO}"
  mkdir -p "${REPO}"
  cp -R "${ROOT}/tasks" "${ROOT}/.github" "${ROOT}/actions" "${REPO}/"
}
reusable_case() {
  mode="${1}"
  fresh_repo
  "${PY}" "${HERE}/reusables_canon.py" "${REPO}" "${mode}"
  status=0
  "${PY}" "${REPO}/tasks/check.py" >"${WORK}/out" 2>"${WORK}/err" || status=$?
}
reusable_case canonical
if [ "${status}" -eq 0 ] && ! grep -q '::error::' "${WORK}/out" && ! grep -rq 'runner_' "${REPO}/.github/workflows"; then
  pass "reusables with the canonical runs-on and the runners input pass check.py"
else
  fail "reusables with the canonical runs-on and the runners input pass check.py, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi
echo "# check.py knows no platform exception"
for token in PLATFORM_EXEMPT DEPLOY_RUNNER brazza-deploy; do
  if ! grep -q "${token}" "${CHECK}"; then
    pass "check.py no longer carries ${token}"
  else
    fail "check.py no longer carries ${token}"
  fi
done
if ! grep -q '"platform"' "${CHECK}"; then
  pass "check.py has no platform job in the build job map"
else
  fail "check.py has no platform job in the build job map"
fi
if ! grep -q "brazza-deploy" "${ROOT}/.github/workflows/deploy.yml"; then
  pass "deploy.yml in this repo never names brazza-deploy"
else
  fail "deploy.yml in this repo never names brazza-deploy"
fi

reusable_case hosted
if [ "${status}" -eq 0 ] && ! grep -q '::error::' "${WORK}/out"; then
  pass "a hosted runs-on in a reusable job is accepted"
else
  fail "a hosted runs-on in a reusable job is accepted, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi
reusable_case wrong-key
if [ "${status}" -eq 1 ] && grep -q '^::error::.*checks.yml#lint' "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err" \
  && [ "$(grep -c '^::error::' "${WORK}/out")" -eq 1 ]; then
  pass "a reusable job with the key of another job fails pointing at the job"
else
  fail "a reusable job with the key of another job fails pointing at checks.yml#lint only, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi
reusable_case foreign-label
if [ "${status}" -eq 1 ] && grep -q '^::error::.*checks.yml#plan' "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err" \
  && [ "$(grep -c '^::error::' "${WORK}/out")" -eq 1 ]; then
  pass "a reusable job with a runs-on outside the canonical form fails pointing at the job"
else
  fail "a reusable job with a runs-on outside the canonical form fails pointing at checks.yml#plan only, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi
reusable_case no-input
if [ "${status}" -eq 1 ] && grep -q '^::error::.*runners' "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
  pass "a reusable without the runners input fails"
else
  fail "a reusable without the runners input fails, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

echo "# the pipeline workflows hand out no secret wholesale"
for name in bad-secrets-inherit bad-secrets-tojson; do
  fresh_repo
  cp "${FIXTURES}/${name}/deploy.yml" "${REPO}/.github/workflows/deploy.yml"
  status=0
  "${PY}" "${REPO}/tasks/check.py" >"${WORK}/out" 2>"${WORK}/err" || status=$?
  if [ "${status}" -eq 1 ] && grep -q '^::error::.*deploy.yml.*hands out every secret' "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
    pass "${name}"
  else
    fail "${name}: expected exit 1 with 'hands out every secret' on deploy.yml, got ${status}"
    cat "${WORK}/out" "${WORK}/err"
  fi
done

echo "# internal references must be @v6 when check.py scans this repository"
fresh_repo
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
t, n = re.subn(r"(br4zz4/pipelines/[A-Za-z0-9_./-]*)@v6", r"\1@v3", t, count=1)
assert n == 1
open(p, "w").write(t)' "${REPO}/.github/workflows/checks.yml"
status=0
"${PY}" "${REPO}/tasks/check.py" >"${WORK}/out" 2>"${WORK}/err" || status=$?
if [ "${status}" -eq 1 ] && grep -q '^::error::.*must reference @v6' "${WORK}/out"; then
  pass "a @v3 internal reference fails check.py with must reference @v6"
else
  fail "a @v3 internal reference fails check.py with must reference @v6, got ${status}"
  cat "${WORK}/out" "${WORK}/err"
fi

echo "# neutrality: the pipeline carries no consumer, org, host or stack"
inject() {
  rel="${1}"
  body="${2}"
  fresh_repo
  mkdir -p "$(dirname "${REPO}/${rel}")"
  printf '%s\n' "${body}" >> "${REPO}/${rel}"
  status=0
  "${PY}" "${REPO}/tasks/check.py" >"${WORK}/out" 2>"${WORK}/err" || status=$?
}

neutral_bad() {
  scenario="${1}"
  rel="${2}"
  body="${3}"
  rule="${4}"
  inject "${rel}" "${body}"
  if [ "${status}" -eq 1 ] \
    && grep -qE "^::error::${rel}:[0-9]+: neutrality: ${rule}" "${WORK}/out" \
    && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
    pass "${scenario}"
  else
    fail "${scenario}: expected exit 1 with ::error::${rel}:<line>: neutrality: ${rule}, got ${status}"
    cat "${WORK}/out" "${WORK}/err"
  fi
}

neutral_ok() {
  scenario="${1}"
  rel="${2}"
  body="${3}"
  inject "${rel}" "${body}"
  if [ "${status}" -eq 0 ] && ! grep -q 'neutrality' "${WORK}/out" && ! grep -q 'Traceback' "${WORK}/out" "${WORK}/err"; then
    pass "${scenario}"
  else
    fail "${scenario}: expected exit 0 without neutrality, got ${status}"
    cat "${WORK}/out" "${WORK}/err"
  fi
}

NEUTRAL_ACTION="actions/zz-neutral/action.yml"
NEUTRAL_SCRIPT="actions/zz-neutral/run.sh"

neutral_bad "github.repository_owner in an action is barred" "${NEUTRAL_ACTION}" \
  "if: github.repository_owner == 'x'" '.*repository_owner'
neutral_bad "github.repository_owner in a workflow is barred" ".github/workflows/checks.yml" \
  "# if: github.repository_owner == 'x'" '.*repository_owner'
neutral_bad "an external uses outside the allowlist is barred" "${NEUTRAL_ACTION}" \
  "      uses: some-org/some-action@v1" '.*some-org/some-action'
neutral_ok "jdx/mise-action@v4 passes" "${NEUTRAL_ACTION}" "      uses: jdx/mise-action@v4"
neutral_ok "actions/checkout@v7 passes" "${NEUTRAL_ACTION}" "      uses: actions/checkout@v7"
neutral_ok "the local setup action passes" "${NEUTRAL_ACTION}" "      uses: ./.github/actions/setup"
neutral_ok "a br4zz4 action passes" "${NEUTRAL_ACTION}" "      uses: br4zz4/pipelines/actions/gate@v6"
neutral_bad "an unknown host in a yml action is barred" "${NEUTRAL_ACTION}" \
  "      run: curl https://registry.example.com/x" '.*registry\.example\.com'
neutral_bad "an unknown host in a sh script is barred" "${NEUTRAL_SCRIPT}" \
  "curl https://registry.example.com/x" '.*registry\.example\.com'
neutral_ok "https://github.com is allowed" "${NEUTRAL_SCRIPT}" "curl https://github.com/x"
neutral_ok "https://api.github.com is allowed" "${NEUTRAL_SCRIPT}" "curl https://api.github.com"
neutral_bad "kubectl in an action script is barred" "${NEUTRAL_SCRIPT}" \
  "kubectl rollout status deploy/app" '.*kubectl'

neutral_bad "crane in an action script is barred" "${NEUTRAL_SCRIPT}" \
  "crane copy a b" '.*crane'
neutral_bad "flux in an action script is barred" "${NEUTRAL_SCRIPT}" \
  "flux reconcile kustomization app" '.*flux'
neutral_bad "fluxcd in an action script is barred" "${NEUTRAL_SCRIPT}" \
  "echo fluxcd" '.*fluxcd'

EXAMPLE_SCRIPT="examples/zz-neutral/deploy.sh"
neutral_ok "examples may name a stack tool" "${EXAMPLE_SCRIPT}" "kubectl apply -f x.yaml"
neutral_ok "examples may name a foreign host" "${EXAMPLE_SCRIPT}" "curl https://registry.example.com/x"
neutral_ok "examples may use a foreign action" "${EXAMPLE_SCRIPT}" "uses: some-org/some-action@v1"
neutral_ok "tests may name a stack tool" "tests/zz-neutral/case.sh" "kubectl apply -f x.yaml"
neutral_ok "docs may name a foreign host" "docs/zz-neutral.md" "see https://registry.example.com/x"

echo "# cross-platform: no GNU-only tokens in the scripts"
for token in 'sed -i ' 'sed -i$' 'readlink -f' 'date -d'; do
  hits="$(grep -nE -- "${token}" "${ROOT}"/actions/*/*.sh "${ROOT}"/tasks/*.sh 2>/dev/null | grep -vE "sed -i ?['\"]?\.[a-z]|sed -i ''" || true)"
  if [ -z "${hits}" ]; then
    pass "no '${token}' in actions/*/*.sh and tasks/*.sh"
  else
    fail "no '${token}' in actions/*/*.sh and tasks/*.sh: ${hits}"
  fi
done

echo "${PASSED} passed, ${FAILED} failed"
[ "${FAILED}" -eq 0 ]
