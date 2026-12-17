#!/bin/sh
set -u

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
HOOK="${ROOT}/actions/hook/hook.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASSED=0
FAILED=0

ok() {
  echo "PASS ${1}"
  PASSED=$(( PASSED + 1 ))
}

ko() {
  echo "FAIL ${1}"
  FAILED=$(( FAILED + 1 ))
}

check_status() {
  if [ "${2}" -eq "${3}" ]; then ok "${1}"; else ko "${1}: expected exit ${3}, got ${2}"; fi
}

check_nonzero() {
  if [ "${2}" -ne 0 ]; then ok "${1}"; else ko "${1}: expected non-zero exit"; fi
}

check_has() {
  if grep -qF -- "${3}" "${2}" 2>/dev/null; then ok "${1}"; else ko "${1}: '${3}' not found in ${2##*/}"; fi
}

check_lacks() {
  if grep -qF -- "${3}" "${2}" 2>/dev/null; then ko "${1}: '${3}' unexpectedly in ${2##*/}"; else ok "${1}"; fi
}

mkmodule() {
  m="${WORK}/${1}"
  rm -rf "${m}"
  mkdir -p "${m}/run" "${m}/ci/checks"
  echo "${m}"
}

run_deps() {
  status=0
  (cd "${1}" && env STEP=deps sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
}

deps_prefers_run_deps() {
  # arrange
  m="$(mkmodule deps-first)"
  printf '#!/bin/sh\necho ran-deps\n' > "${m}/run/deps"
  printf '#!/bin/sh\necho ran-lint\n' > "${m}/run/lint"
  printf '#!/bin/sh\necho ran-checks-lint\n' > "${m}/ci/checks/lint.sh"
  # act
  run_deps "${m}"
  # assert
  check_status "deps with run/deps exits 0" "${status}" 0
  check_has "deps announces run/deps" "${WORK}/out" "== run/deps"
  check_has "deps runs run/deps" "${WORK}/out" "ran-deps"
  check_lacks "deps with run/deps does not run run/lint" "${WORK}/out" "ran-lint"
  check_lacks "deps with run/deps does not run ci/checks/lint.sh" "${WORK}/out" "ran-checks-lint"
}

deps_runs_non_executable() {
  # arrange
  m="$(mkmodule deps-noexec)"
  printf 'echo plain-deps\n' > "${m}/run/deps"
  chmod 644 "${m}/run/deps"
  # act
  run_deps "${m}"
  # assert
  check_status "deps runs a non-executable run/deps" "${status}" 0
  check_has "deps non-executable output" "${WORK}/out" "plain-deps"
}

deps_falls_back_to_run_lint() {
  # arrange
  m="$(mkmodule deps-lint)"
  printf '#!/bin/sh\necho ran-lint\n' > "${m}/run/lint"
  printf '#!/bin/sh\necho ran-checks-lint\n' > "${m}/ci/checks/lint.sh"
  # act
  run_deps "${m}"
  # assert
  check_status "deps without run/deps falls back to run/lint" "${status}" 0
  check_has "deps fallback announces run/lint" "${WORK}/out" "== run/lint"
  check_has "deps fallback runs run/lint" "${WORK}/out" "ran-lint"
  check_lacks "deps fallback to run/lint skips ci/checks/lint.sh" "${WORK}/out" "ran-checks-lint"
}

deps_falls_back_to_checks_lint() {
  # arrange
  m="$(mkmodule deps-checks)"
  printf '#!/bin/sh\necho ran-checks-lint\n' > "${m}/ci/checks/lint.sh"
  # act
  run_deps "${m}"
  # assert
  check_status "deps without run/ falls back to ci/checks/lint.sh" "${status}" 0
  check_has "deps fallback announces ci/checks/lint.sh" "${WORK}/out" "== ci/checks/lint.sh"
  check_has "deps fallback runs ci/checks/lint.sh" "${WORK}/out" "ran-checks-lint"
}

deps_fails_without_any_hook() {
  # arrange
  m="$(mkmodule deps-none)"
  # act
  run_deps "${m}"
  # assert
  check_nonzero "deps with no hook fails" "${status}"
  check_has "deps with no hook reports an error" "${WORK}/err" "::error::"
  check_has "deps with no hook names run/deps" "${WORK}/err" "run/deps"
  check_has "deps with no hook names run/lint" "${WORK}/err" "run/lint"
  check_has "deps with no hook names ci/checks/lint.sh" "${WORK}/err" "ci/checks/lint.sh"
}

deps_propagates_exit() {
  # arrange
  m="$(mkmodule deps-fail)"
  printf '#!/bin/sh\nexit 7\n' > "${m}/run/deps"
  # act
  run_deps "${m}"
  # assert
  check_status "deps propagates the exit code of run/deps" "${status}" 7
}

deps_fallback_propagates_exit() {
  # arrange
  m="$(mkmodule deps-lint-fail)"
  printf '#!/bin/sh\nexit 9\n' > "${m}/run/lint"
  # act
  run_deps "${m}"
  # assert
  check_status "deps propagates the exit code of the lint fallback" "${status}" 9
}

deps_exports_cache_dir() {
  # arrange
  m="$(mkmodule deps-cache)"
  printf '#!/bin/sh\necho "cache=$CI_CACHE_DIR"\n' > "${m}/run/deps"
  # act
  run_deps "${m}"
  expected="$(cd "${m}" && pwd)/.ci-cache"
  # assert
  check_status "deps with cache dir exits 0" "${status}" 0
  check_has "deps exports CI_CACHE_DIR" "${WORK}/out" "cache=${expected}"
}

deps_does_not_need_test_diff() {
  # arrange
  m="$(mkmodule deps-diff-only)"
  printf '#!/bin/sh\necho ran-deps\n' > "${m}/run/deps"
  printf '#!/bin/sh\necho ran-test-diff\n' > "${m}/run/test.diff"
  # act
  status=0
  (cd "${m}" && env STEP=deps DIFF_ONLY=true sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "deps ignores diff_only" "${status}" 0
  check_has "deps with diff_only runs run/deps" "${WORK}/out" "ran-deps"
  check_lacks "deps with diff_only never runs run/test.diff" "${WORK}/out" "ran-test-diff"
}

deps_prefers_run_deps
deps_runs_non_executable
deps_falls_back_to_run_lint
deps_falls_back_to_checks_lint
deps_fails_without_any_hook
deps_propagates_exit
deps_fallback_propagates_exit
deps_exports_cache_dir
deps_does_not_need_test_diff

echo "${PASSED} passed, ${FAILED} failed"
[ "${FAILED}" -eq 0 ]
