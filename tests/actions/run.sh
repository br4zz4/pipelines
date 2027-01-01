#!/bin/sh
set -u

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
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

new_dir() {
  d="${WORK}/${1}"
  rm -rf "${d}"
  mkdir -p "${d}"
  echo "${d}"
}

HOOK="${ROOT}/actions/hook/hook.sh"

mkmodule() {
  m="$(new_dir "${1}")"
  mkdir -p "${m}/ci/checks" "${m}/ci/deploy"
  echo "${m}"
}

hook_runs_script() {
  # arrange
  m="$(mkmodule hook-run)"
  printf '#!/bin/sh\necho ran-build\n' > "${m}/ci/checks/build.sh"
  # act
  status=0
  (cd "${m}" && env STEP=build sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook runs existing script" "${status}" 0
  check_has "hook script output" "${WORK}/out" "ran-build"
}

hook_runs_non_executable() {
  # arrange
  m="$(mkmodule hook-noexec)"
  printf 'echo plain\n' > "${m}/ci/checks/test.sh"
  chmod 644 "${m}/ci/checks/test.sh"
  # act
  status=0
  (cd "${m}" && env STEP=test sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook runs non-executable script" "${status}" 0
  check_has "hook non-executable output" "${WORK}/out" "plain"
}

hook_runs_executable() {
  # arrange
  m="$(mkmodule hook-exec)"
  printf '#!/bin/sh\necho direct\n' > "${m}/ci/checks/lint.sh"
  chmod 755 "${m}/ci/checks/lint.sh"
  # act
  status=0
  (cd "${m}" && env STEP=lint sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook runs executable script" "${status}" 0
  check_has "hook executable output" "${WORK}/out" "direct"
}

hook_propagates_exit() {
  # arrange
  m="$(mkmodule hook-fail)"
  printf '#!/bin/sh\nexit 7\n' > "${m}/ci/checks/build.sh"
  # act
  status=0
  (cd "${m}" && env STEP=build sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook propagates script exit code" "${status}" 7
}

hook_exports_cache_dir() {
  # arrange
  m="$(mkmodule hook-cache)"
  printf '#!/bin/sh\necho "$CI_CACHE_DIR"\n' > "${m}/ci/checks/build.sh"
  # act
  status=0
  (cd "${m}" && env STEP=build sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  expected="$(cd "${m}" && pwd)/.ci-cache"
  # assert
  check_status "hook cache dir run" "${status}" 0
  if grep -qxF -- "${expected}" "${WORK}/out"; then ok "hook exports CI_CACHE_DIR"; else ko "hook exports CI_CACHE_DIR: want '${expected}' got '$(cat "${WORK}/out")'"; fi
}

hook_local_cache_dir() {
  # arrange
  m="$(mkmodule hook-local-cache)"
  lc="$(new_dir hook-local-cache-root)"
  printf '#!/bin/sh\necho "$CI_CACHE_DIR"\n' > "${m}/ci/checks/build.sh"
  # act
  status=0
  (cd "${m}" && env STEP=build MODULE=core CI_LOCAL_CACHE="${lc}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  expected="${lc}/core-$(basename "${m}")"
  # assert
  check_status "hook local cache run" "${status}" 0
  if grep -qxF -- "${expected}" "${WORK}/out"; then ok "hook exports local CI_CACHE_DIR"; else ko "hook exports local CI_CACHE_DIR: want '${expected}' got '$(cat "${WORK}/out")'"; fi
  if [ -d "${expected}" ]; then ok "hook creates local cache dir"; else ko "hook creates local cache dir: ${expected}"; fi
}

hook_local_cache_missing_dir() {
  # arrange
  m="$(mkmodule hook-local-cache-missing)"
  printf '#!/bin/sh\necho "$CI_CACHE_DIR"\n' > "${m}/ci/checks/build.sh"
  missing="${WORK}/hook-local-cache-nonexistent"
  # act
  status=0
  (cd "${m}" && env STEP=build MODULE=core CI_LOCAL_CACHE="${missing}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  expected="$(cd "${m}" && pwd)/.ci-cache"
  # assert
  check_status "hook missing local cache run" "${status}" 0
  if grep -qxF -- "${expected}" "${WORK}/out"; then ok "hook falls back to .ci-cache when CI_LOCAL_CACHE is missing"; else ko "hook falls back to .ci-cache when CI_LOCAL_CACHE is missing: want '${expected}' got '$(cat "${WORK}/out")'"; fi
  if [ ! -e "${missing}" ]; then ok "hook does not create a missing CI_LOCAL_CACHE"; else ko "hook does not create a missing CI_LOCAL_CACHE"; fi
}

hook_local_cache_diff_only() {
  # arrange
  m="$(mkrun hook-local-cache-diff)"
  lc="$(new_dir hook-local-cache-diff-root)"
  printf '#!/bin/sh\necho "diff-cache=$CI_CACHE_DIR"\n' > "${m}/run/test.diff"
  chmod 755 "${m}/run/test.diff"
  # act
  status=0
  (cd "${m}" && env STEP=test DIFF_ONLY=true MODULE=core CI_LOCAL_CACHE="${lc}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  expected="${lc}/core-$(basename "${m}")"
  # assert
  check_status "hook diff-only local cache exit" "${status}" 0
  check_has "hook diff-only announces run/test.diff" "${WORK}/out" "== run/test.diff"
  check_has "hook diff-only receives local CI_CACHE_DIR" "${WORK}/out" "diff-cache=${expected}"
}

CACHE_ENV_TABLE="BUNDLE_PATH:bundle npm_config_cache:npm YARN_CACHE_FOLDER:yarn PNPM_STORE_DIR:pnpm GOMODCACHE:go-mod GOCACHE:go-build PIP_CACHE_DIR:pip UV_CACHE_DIR:uv CARGO_HOME:cargo"

cache_env_dump() {
  printf '#!/bin/sh\nfor v in BUNDLE_PATH npm_config_cache YARN_CACHE_FOLDER PNPM_STORE_DIR GOMODCACHE GOCACHE PIP_CACHE_DIR UV_CACHE_DIR CARGO_HOME; do eval "x=\\${$v-UNSET}"; echo "$v=$x"; done\n'
}

hook_cache_env_table_file() {
  # arrange
  f="${ROOT}/actions/hook/cache-env.tsv"
  # act
  ok_file=0
  [ -f "${f}" ] && ok_file=1
  # assert
  if [ "${ok_file}" -eq 1 ]; then ok "hook ships cache-env.tsv"; else ko "hook ships cache-env.tsv"; return; fi
  for pair in ${CACHE_ENV_TABLE}; do
    var="${pair%%:*}"
    dir="${pair#*:}"
    if grep -qxF "$(printf '%s\t%s' "${var}" "${dir}")" "${f}"; then ok "cache-env.tsv maps ${var} to ${dir}"; else ko "cache-env.tsv maps ${var} to ${dir}"; fi
  done
}

hook_cache_env_exports_all() {
  # arrange
  m="$(mkmodule hook-cenv-all)"
  cache_env_dump > "${m}/ci/checks/lint.sh"
  # act
  status=0
  (cd "${m}" && env -u BUNDLE_PATH -u npm_config_cache -u YARN_CACHE_FOLDER -u PNPM_STORE_DIR -u GOMODCACHE -u GOCACHE -u PIP_CACHE_DIR -u UV_CACHE_DIR -u CARGO_HOME STEP=lint sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook cache env run" "${status}" 0
  base="$(cd "${m}" && pwd)/.ci-cache"
  for pair in ${CACHE_ENV_TABLE}; do
    var="${pair%%:*}"
    dir="${pair#*:}"
    check_has "hook exports ${var} absolute under CI_CACHE_DIR" "${WORK}/out" "${var}=${base}/${dir}"
    if [ -d "${base}/${dir}" ]; then ok "hook creates ${dir} cache folder"; else ko "hook creates ${dir} cache folder: ${base}/${dir}"; fi
  done
}

hook_cache_env_local_cache() {
  # arrange
  m="$(mkmodule hook-cenv-local)"
  lc="$(new_dir hook-cenv-local-root)"
  cache_env_dump > "${m}/ci/checks/test.sh"
  # act
  status=0
  (cd "${m}" && env -u GOCACHE STEP=test MODULE=core CI_LOCAL_CACHE="${lc}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  expected="${lc}/core-$(basename "${m}")/go-build"
  check_status "hook cache env local run" "${status}" 0
  check_has "hook cache env follows CI_LOCAL_CACHE" "${WORK}/out" "GOCACHE=${expected}"
  if [ -d "${expected}" ]; then ok "hook creates local go-build folder"; else ko "hook creates local go-build folder"; fi
}

hook_cache_env_keeps_defined() {
  # arrange
  m="$(mkmodule hook-cenv-keep)"
  cache_env_dump > "${m}/ci/checks/build.sh"
  # act
  status=0
  (cd "${m}" && env -u GOCACHE BUNDLE_PATH=/custom/bundle npm_config_cache= STEP=build sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook cache env keep run" "${status}" 0
  check_has "hook keeps a defined BUNDLE_PATH" "${WORK}/out" "BUNDLE_PATH=/custom/bundle"
  check_has "hook keeps a defined empty npm_config_cache" "${WORK}/out" "npm_config_cache="
  check_lacks "hook does not override a defined variable" "${WORK}/out" "BUNDLE_PATH=$(cd "${m}" && pwd)/.ci-cache/bundle"
  check_has "hook still exports the undefined ones" "${WORK}/out" "GOCACHE=$(cd "${m}" && pwd)/.ci-cache/go-build"
  if [ ! -e "${m}/.ci-cache/bundle" ]; then ok "hook does not create the folder of a defined variable"; else ko "hook does not create the folder of a defined variable"; fi
}

hook_cache_env_checks_steps() {
  for step in lint audit test build regression e2e; do
    # arrange
    m="$(mkmodule hook-cenv-step-${step})"
    cache_env_dump > "${m}/ci/checks/${step}.sh"
    # act
    status=0
    (cd "${m}" && env -u GOCACHE STEP="${step}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook cache env ${step} run" "${status}" 0
    check_has "hook exports cache env for ${step}" "${WORK}/out" "GOCACHE=$(cd "${m}" && pwd)/.ci-cache/go-build"
  done
  for step in validate plan; do
    m="$(mkmodule hook-cenv-step-${step})"
    cache_env_dump > "${m}/ci/checks/${step}.sh"
    status=0
    (cd "${m}" && env -u GOCACHE STEP="${step}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    check_status "hook cache env ${step} run" "${status}" 0
    check_has "hook exports cache env for ${step}" "${WORK}/out" "GOCACHE=$(cd "${m}" && pwd)/.ci-cache/go-build"
  done
}

hook_cache_env_diff_only() {
  # arrange
  m="$(mkrun hook-cenv-diff)"
  cache_env_dump > "${m}/run/test.diff"
  # act
  status=0
  (cd "${m}" && env -u GOCACHE STEP=test DIFF_ONLY=true sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook cache env diff-only run" "${status}" 0
  check_has "hook cache env reaches run/test.diff" "${WORK}/out" "GOCACHE=$(cd "${m}" && pwd)/.ci-cache/go-build"
}

hook_cache_env_skips_deploy() {
  for step in apply deployment verify migrate rollout; do
    # arrange
    m="$(mkmodule hook-cenv-deploy-${step})"
    cache_env_dump > "${m}/ci/deploy/${step}.sh"
    # act
    status=0
    (cd "${m}" && env -u BUNDLE_PATH -u npm_config_cache -u YARN_CACHE_FOLDER -u PNPM_STORE_DIR -u GOMODCACHE -u GOCACHE -u PIP_CACHE_DIR -u UV_CACHE_DIR -u CARGO_HOME STEP="${step}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${step} run" "${status}" 0
    check_has "hook ${step} gets no cache env" "${WORK}/out" "GOCACHE=UNSET"
    check_has "hook ${step} gets no BUNDLE_PATH" "${WORK}/out" "BUNDLE_PATH=UNSET"
    if [ ! -e "${m}/.ci-cache/go-build" ]; then ok "hook ${step} creates no tool cache folder"; else ko "hook ${step} creates no tool cache folder"; fi
  done
}

CACHE_ENV_SCRIPT="${ROOT}/actions/step/cache_env.py"

cenv_run() {
  m="$(mkmodule "hook-cenvjson-${1}")"
  printf '#!/bin/sh\nfor v in %s; do eval "x=\\${$v-UNSET}"; echo "$v=$x"; done\n' "${3}" > "${m}/ci/checks/lint.sh"
  cenv_status=0
  (cd "${m}" && env -u BUNDLE_PATH -u GOCACHE -u MY_TOOL -u OTHER CACHE_ENV_JSON="${2}" STEP=lint sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || cenv_status=$?
  cenv_base="$(cd "${m}" && pwd)/.ci-cache"
}

hook_cache_json_adds() {
  # arrange
  # act
  cenv_run add '{"MY_TOOL":"tool/x"}' "MY_TOOL GOCACHE"
  # assert
  check_status "hook cache json add run" "${cenv_status}" 0
  check_has "hook cache json exports the added variable" "${WORK}/out" "MY_TOOL=${cenv_base}/tool/x"
  check_has "hook cache json keeps the table" "${WORK}/out" "GOCACHE=${cenv_base}/go-build"
  if [ -d "${cenv_base}/tool/x" ]; then ok "hook cache json creates the added folder"; else ko "hook cache json creates the added folder"; fi
}

hook_cache_json_overrides() {
  # arrange
  # act
  cenv_run override '{"BUNDLE_PATH":"gems"}' "BUNDLE_PATH"
  # assert
  check_status "hook cache json override run" "${cenv_status}" 0
  check_has "hook cache json overrides the table subfolder" "${WORK}/out" "BUNDLE_PATH=${cenv_base}/gems"
  if [ -d "${cenv_base}/gems" ]; then ok "hook cache json creates the overriding folder"; else ko "hook cache json creates the overriding folder"; fi
}

hook_cache_json_null() {
  # arrange
  # act
  cenv_run null '{"GOCACHE":null}' "GOCACHE BUNDLE_PATH"
  # assert
  check_status "hook cache json null run" "${cenv_status}" 0
  check_has "hook cache json null does not export" "${WORK}/out" "GOCACHE=UNSET"
  check_has "hook cache json null leaves the others" "${WORK}/out" "BUNDLE_PATH=${cenv_base}/bundle"
  if [ ! -e "${cenv_base}/go-build" ]; then ok "hook cache json null creates no folder"; else ko "hook cache json null creates no folder"; fi
}

hook_cache_json_environment_wins() {
  # arrange
  m="$(mkmodule hook-cenvjson-env)"
  printf '#!/bin/sh\necho "BUNDLE_PATH=$BUNDLE_PATH"\n' > "${m}/ci/checks/lint.sh"
  # act
  status=0
  (cd "${m}" && env BUNDLE_PATH=/from/job CACHE_ENV_JSON='{"BUNDLE_PATH":"gems"}' STEP=lint sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook cache json env wins run" "${status}" 0
  check_has "hook job environment beats cache_env" "${WORK}/out" "BUNDLE_PATH=/from/job"
}

hook_cache_json_invalid() {
  for pair in 'json:{not json' 'array:["a"]' 'name:{"MY-VAR":"x"}' 'digit:{"1X":"x"}' 'absolute:{"MY_TOOL":"/abs"}' 'dotdot:{"MY_TOOL":"../x"}' 'nonstring:{"MY_TOOL":1}'; do
    name="${pair%%:*}"
    value="${pair#*:}"
    # arrange
    # act
    cenv_run "bad-${name}" "${value}" "MY_TOOL GOCACHE"
    # assert
    check_status "hook cache json ${name} does not break" "${cenv_status}" 0
    if cat "${WORK}/out" "${WORK}/err" | grep -q '::warning::cache_env:'; then ok "hook cache json ${name} warns with cache_env:"; else ko "hook cache json ${name} warns with cache_env:"; fi
    check_has "hook cache json ${name} still runs the hook" "${WORK}/out" "GOCACHE="
    check_lacks "hook cache json ${name} exports nothing invalid" "${WORK}/out" "MY_TOOL=${cenv_base}"
  done
}

hook_cache_json_partial_invalid() {
  # arrange
  # act
  cenv_run partial '{"MY_TOOL":"tool/x","OTHER":"../bad"}' "MY_TOOL OTHER"
  # assert
  check_status "hook cache json partial run" "${cenv_status}" 0
  check_has "hook cache json keeps the valid entry" "${WORK}/out" "MY_TOOL=${cenv_base}/tool/x"
  check_has "hook cache json drops the invalid entry" "${WORK}/out" "OTHER=UNSET"
  if cat "${WORK}/out" "${WORK}/err" | grep -q '::warning::cache_env:'; then ok "hook cache json partial warns"; else ko "hook cache json partial warns"; fi
}

hook_cache_json_deploy_ignored() {
  # arrange
  m="$(mkmodule hook-cenvjson-deploy)"
  printf '#!/bin/sh\necho "MY_TOOL=${MY_TOOL-UNSET}"\n' > "${m}/ci/deploy/apply.sh"
  # act
  status=0
  (cd "${m}" && env -u MY_TOOL CACHE_ENV_JSON='{"MY_TOOL":"tool/x"}' STEP=apply sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook cache json deploy run" "${status}" 0
  check_has "hook cache json is ignored by deploy hooks" "${WORK}/out" "MY_TOOL=UNSET"
}

cenv_py_case() {
  t="$(new_dir "cenvpy-${1}")"
  [ -z "${2}" ] || printf '%s\n' "${2}" > "${t}/modules.json"
  cenv_py_status=0
  python3 -I "${CACHE_ENV_SCRIPT}" --registry "${t}/modules.json" --module core >"${t}/out" 2>"${t}/err" || cenv_py_status=$?
  cenv_py_dir="${t}"
}

cache_env_script_values() {
  # arrange
  # act
  cenv_py_case present '{"modules":{"core":{"cache_env":{"MY_TOOL":"tool/x","GOCACHE":null}}}}'
  # assert
  check_status "cache_env.py present exits 0" "${cenv_py_status}" 0
  if [ "$(cat "${cenv_py_dir}/out")" = '{"GOCACHE":null,"MY_TOOL":"tool/x"}' ]; then ok "cache_env.py prints the compact JSON"; else ko "cache_env.py prints the compact JSON: '$(cat "${cenv_py_dir}/out")'"; fi
  for pair in 'absent-key:{"modules":{"core":{}}}' 'absent-module:{"modules":{"other":{"cache_env":{"A":"b"}}}}' 'no-modules:{}'; do
    cenv_py_case "${pair%%:*}" "${pair#*:}"
    check_status "cache_env.py ${pair%%:*} exits 0" "${cenv_py_status}" 0
    if [ "$(cat "${cenv_py_dir}/out")" = "" ]; then ok "cache_env.py ${pair%%:*} prints empty"; else ko "cache_env.py ${pair%%:*} prints empty: '$(cat "${cenv_py_dir}/out")'"; fi
  done
}

cache_env_script_registry_missing() {
  # arrange
  t="$(new_dir cenvpy-missing)"
  # act
  status=0
  python3 -I "${CACHE_ENV_SCRIPT}" --registry "${t}/absent.json" --module core >"${t}/out" 2>"${t}/err" || status=$?
  # assert
  check_status "cache_env.py missing registry exits 0" "${status}" 0
  if [ "$(cat "${t}/out")" = "" ]; then ok "cache_env.py missing registry prints empty"; else ko "cache_env.py missing registry prints empty"; fi
  if grep -q '^::warning::cache_env:' "${t}/err"; then ok "cache_env.py missing registry warns with cache_env:"; else ko "cache_env.py missing registry warns with cache_env:"; fi
}

step_wires_cache_env() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
steps = d["runs"]["steps"]
c = [s for s in steps if s.get("name") == "cache-env"]
h = [s for s in steps if s.get("name") == "hook"]
print("id=" + (str(c[0].get("id")) if c else "missing"))
print("run=" + str("cache_env.py" in str(c[0].get("run")) if c else "missing"))
print("with=" + (str((h[0].get("with") or {}).get("cache-env")) if h else "missing"))
print("order=" + str(bool(c and h and steps.index(c[0]) < steps.index(h[0]))))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  # assert
  case "${got}" in *"id=cache-env"*) ok "step cache-env step has id cache-env";; *) ko "step cache-env step has id cache-env: '${got}'";; esac
  case "${got}" in *"run=True"*) ok "step cache-env step runs cache_env.py";; *) ko "step cache-env step runs cache_env.py: '${got}'";; esac
  case "${got}" in *'with=${{ steps.cache-env.outputs.value }}'*) ok "step hook cache-env input reads the cache-env output";; *) ko "step hook cache-env input reads the cache-env output: '${got}'";; esac
  case "${got}" in *"order=True"*) ok "step cache-env runs before hook";; *) ko "step cache-env runs before hook: '${got}'";; esac
}

hook_action_wires_cache_env() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d["inputs"].get("cache-env") or {}
print("default=" + repr(i.get("default")))
print("env=" + str([s for s in d["runs"]["steps"] if s.get("id") == "run"][0]["env"].get("CACHE_ENV_JSON")))'
  # act
  got="$(yaml_eval "${expr}" "${HOOK_ACTION}")"
  # assert
  case "${got}" in *"default=''"*) ok "hook action declares cache-env defaulting to empty";; *) ko "hook action declares cache-env defaulting to empty: '${got}'";; esac
  case "${got}" in *'env=${{ inputs.cache-env }}'*) ok "hook action maps cache-env to CACHE_ENV_JSON";; *) ko "hook action maps cache-env to CACHE_ENV_JSON: '${got}'";; esac
}

hook_missing_script() {
  # arrange
  m="$(mkmodule hook-missing)"
  # act
  status=0
  (cd "${m}" && env STEP=deployment sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook missing script fails" "${status}" 1
  cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
  check_has "hook missing script error" "${WORK}/both" "::error::missing ci/deploy/deployment.sh"
}

hook_step_unset() {
  # arrange
  m="$(mkmodule hook-unset)"
  # act
  status=0
  (cd "${m}" && env -u STEP sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_nonzero "hook without STEP fails" "${status}"
}

mkrun() {
  m="$(new_dir "${1}")"
  mkdir -p "${m}/run"
  echo "${m}"
}

hook_run_executable_wins() {
  # arrange
  m="$(mkrun hook-run-wins)"
  mkdir -p "${m}/ci/checks"
  printf '#!/bin/sh\necho from-run\n' > "${m}/run/lint"
  chmod 755 "${m}/run/lint"
  printf '#!/bin/sh\necho from-ci\n' > "${m}/ci/checks/lint.sh"
  chmod 755 "${m}/ci/checks/lint.sh"
  # act
  status=0
  (cd "${m}" && env STEP=lint sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook run/lint exit" "${status}" 0
  check_has "hook run/lint announces" "${WORK}/out" "== run/lint"
  check_has "hook run/lint output" "${WORK}/out" "from-run"
  check_lacks "hook run/lint skips ci/checks" "${WORK}/out" "from-ci"
  check_lacks "hook run/lint does not announce ci/checks" "${WORK}/out" "== ci/checks/lint.sh"
}

hook_run_only() {
  # arrange
  m="$(mkrun hook-run-only)"
  printf '#!/bin/sh\necho only-run\n' > "${m}/run/audit"
  chmod 755 "${m}/run/audit"
  # act
  status=0
  (cd "${m}" && env STEP=audit sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook run-only exit" "${status}" 0
  check_has "hook run-only output" "${WORK}/out" "only-run"
}

hook_run_non_executable() {
  # arrange
  m="$(mkrun hook-run-noexec)"
  printf 'echo via-sh\n' > "${m}/run/test"
  chmod 644 "${m}/run/test"
  # act
  status=0
  (cd "${m}" && env STEP=test sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook run non-executable exit" "${status}" 0
  check_has "hook run non-executable announces" "${WORK}/out" "== run/test"
  check_has "hook run non-executable output" "${WORK}/out" "via-sh"
}

hook_legacy_checks_flow() {
  # arrange
  m="$(mkmodule hook-legacy)"
  printf '#!/bin/sh\necho legacy-lint\n' > "${m}/ci/checks/lint.sh"
  chmod 755 "${m}/ci/checks/lint.sh"
  # act
  status=0
  (cd "${m}" && env STEP=lint sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook legacy exit" "${status}" 0
  check_has "hook legacy announces" "${WORK}/out" "== ci/checks/lint.sh"
  check_has "hook legacy output" "${WORK}/out" "legacy-lint"
}

hook_missing_run_and_checks() {
  for s in lint audit test; do
    # arrange
    m="$(mkmodule "hook-none-${s}")"
    # act
    status=0
    (cd "${m}" && env STEP="${s}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${s} without run or checks fails" "${status}" 1
    cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
    check_has "hook ${s} missing message" "${WORK}/both" "missing run/${s} or ci/checks/${s}.sh"
  done
}

hook_build_ignores_run() {
  # arrange
  m="$(mkrun hook-build-run)"
  mkdir -p "${m}/ci/checks"
  printf '#!/bin/sh\necho run-build\n' > "${m}/run/build"
  chmod 755 "${m}/run/build"
  # act
  status=0
  (cd "${m}" && env STEP=build sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook build without ci/checks fails" "${status}" 1
  cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
  check_has "hook build requires ci/checks" "${WORK}/both" "missing ci/checks/build.sh"
  check_lacks "hook build does not run run/build" "${WORK}/both" "run-build"
  printf '#!/bin/sh\necho ci-build\n' > "${m}/ci/checks/build.sh"
  status=0
  (cd "${m}" && env STEP=build sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  check_status "hook build with ci/checks exit" "${status}" 0
  check_has "hook build runs ci/checks" "${WORK}/out" "ci-build"
  check_lacks "hook build ignores run/build" "${WORK}/out" "run-build"
}

hook_run_exports_cache_dir() {
  # arrange
  m="$(mkrun hook-run-cache)"
  printf '#!/bin/sh\necho "$CI_CACHE_DIR"\n' > "${m}/run/lint"
  chmod 755 "${m}/run/lint"
  # act
  status=0
  (cd "${m}" && env STEP=lint sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  expected="$(cd "${m}" && pwd)/.ci-cache"
  # assert
  check_status "hook run cache dir exit" "${status}" 0
  if grep -qxF -- "${expected}" "${WORK}/out"; then ok "hook run exports CI_CACHE_DIR"; else ko "hook run exports CI_CACHE_DIR: want '${expected}' got '$(cat "${WORK}/out")'"; fi
}

hook_run_propagates_exit() {
  for mode in 755 644; do
    # arrange
    m="$(mkrun "hook-run-fail-${mode}")"
    printf '#!/bin/sh\nexit 9\n' > "${m}/run/test"
    chmod "${mode}" "${m}/run/test"
    # act
    status=0
    (cd "${m}" && env STEP=test sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook run propagates exit (${mode})" "${status}" 9
  done
}

hook_output_log_for_step() {
  for s in regression e2e; do
    # arrange
    m="$(mkrun "hook-output-${s}")"
    printf '#!/bin/sh\necho visible-%s\necho err-%s >&2\nexit 3\n' "${s}" "${s}" > "${m}/run/${s}"
    chmod 755 "${m}/run/${s}"
    # act
    status=0
    (cd "${m}" && env STEP="${s}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${s} preserves exit 3" "${status}" 3
    cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
    check_has "hook ${s} still prints stdout" "${WORK}/out" "visible-${s}"
    check_has "hook ${s} output.log has stdout" "${m}/tmp/artifacts/output.log" "visible-${s}"
    check_has "hook ${s} output.log has stderr" "${m}/tmp/artifacts/output.log" "err-${s}"
  done
}

hook_output_log_exit_zero() {
  # arrange
  m="$(mkrun hook-output-zero)"
  printf '#!/bin/sh\necho fine\n' > "${m}/run/e2e"
  chmod 755 "${m}/run/e2e"
  # act
  status=0
  (cd "${m}" && env STEP=e2e sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook e2e keeps exit 0" "${status}" 0
  check_has "hook e2e exit 0 prints stdout" "${WORK}/out" "fine"
  check_has "hook e2e exit 0 writes output.log" "${m}/tmp/artifacts/output.log" "fine"
}

hook_output_log_via_checks() {
  # arrange
  m="$(mkmodule hook-output-checks)"
  printf '#!/bin/sh\necho from-checks\nexit 4\n' > "${m}/ci/checks/regression.sh"
  # act
  status=0
  (cd "${m}" && env STEP=regression sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook regression via checks preserves exit" "${status}" 4
  check_has "hook regression via checks writes output.log" "${m}/tmp/artifacts/output.log" "from-checks"
}

hook_output_log_absent_for_other_steps() {
  for s in test lint; do
    # arrange
    m="$(mkrun "hook-output-other-${s}")"
    printf '#!/bin/sh\necho ran-%s\n' "${s}" > "${m}/run/${s}"
    chmod 755 "${m}/run/${s}"
    # act
    status=0
    (cd "${m}" && env STEP="${s}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${s} exits 0" "${status}" 0
    if [ -e "${m}/tmp/artifacts/output.log" ]; then ko "hook ${s} writes no output.log"; else ok "hook ${s} writes no output.log"; fi
  done
  # arrange
  m="$(mkmodule hook-output-other-apply)"
  printf '#!/bin/sh\necho ran-apply\n' > "${m}/ci/deploy/apply.sh"
  # act
  status=0
  (cd "${m}" && env STEP=apply sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook apply exits 0" "${status}" 0
  check_has "hook apply runs the deploy script" "${WORK}/out" "ran-apply"
  if [ -e "${m}/tmp/artifacts/output.log" ]; then ko "hook apply writes no output.log"; else ok "hook apply writes no output.log"; fi
}

hook_output_log_redaction_failure() {
  for pair in "0:fine" "3:broken"; do
    code="${pair%%:*}"
    # arrange
    m="$(mkrun "hook-output-redact-fail-${code}")"
    hookdir="$(new_dir "hook-copy-${code}")"
    cp "${HOOK}" "${hookdir}/hook.sh"
    printf 'import sys\nsys.exit(1)\n' > "${hookdir}/redact.py"
    printf '#!/bin/sh\necho visible-%s\nexit %s\n' "${code}" "${code}" > "${m}/run/e2e"
    chmod 755 "${m}/run/e2e"
    # act
    status=0
    (cd "${m}" && env STEP=e2e sh "${hookdir}/hook.sh") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook keeps exit ${code} when redact.py fails" "${status}" "${code}"
    check_has "hook still prints stdout when redact.py fails (${code})" "${WORK}/out" "visible-${code}"
    check_has "hook warns when redact.py fails (${code})" "${WORK}/out" "::warning::could not record tmp/artifacts/output.log"
  done
}

hook_output_log_keeps_pwd() {
  # arrange
  m="$(mkrun hook-output-keeps-pwd-with-a-long-directory-name)"
  printf '#!/bin/sh\necho "cwd=$PWD"\necho "pw=$DB_PASSWORD"\n' > "${m}/run/e2e"
  chmod 755 "${m}/run/e2e"
  # act
  status=0
  (cd "${m}" && env STEP=e2e DB_PASSWORD="s3cret-value-9" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  log="${m}/tmp/artifacts/output.log"
  check_status "hook pwd run exits 0" "${status}" 0
  check_has "hook output.log keeps PWD intact" "${log}" "cwd=${m}"
  printf 'old=/previous/long/working/directory pwd=/current/long/working/directory pw=s3cret-value-9\n' > "${WORK}/raw-pwd"
  env OLDPWD="/previous/long/working/directory" PWD="/current/long/working/directory" DB_PASSWORD="s3cret-value-9" \
    python3 "${ROOT}/actions/hook/redact.py" "${WORK}/raw-pwd" "${WORK}/redacted-pwd"
  check_has "redact keeps OLDPWD intact" "${WORK}/redacted-pwd" "old=/previous/long/working/directory"
  check_has "redact keeps PWD intact" "${WORK}/redacted-pwd" "pwd=/current/long/working/directory"
  check_has "redact still hides DB_PASSWORD" "${WORK}/redacted-pwd" "pw=<redacted>"
  check_lacks "hook output.log still hides DB_PASSWORD" "${log}" "s3cret-value-9"
  check_has "hook output.log marks the DB_PASSWORD redaction" "${log}" "pw=<redacted>"
}

hook_output_log_redacts_more_names() {
  # arrange
  m="$(mkrun hook-output-redact-names)"
  {
    printf '#!/bin/sh\n'
    printf 'echo "a=$DB_PASS"\necho "b=$SSH_PWD"\necho "c=$MY_CREDENTIAL"\necho "d=$BASIC_AUTH"\n'
    printf 'echo "e=$SESSION_COOKIE"\necho "f=$PRIVATE_NOTE"\n'
    printf 'echo "g=$GITHUB_SERVER_URL"\necho "h=$GITHUB_API_URL"\necho "i=$GITHUB_GRAPHQL_URL"\n'
  } > "${m}/run/e2e"
  chmod 755 "${m}/run/e2e"
  # act
  status=0
  (cd "${m}" && env STEP=e2e DB_PASS="pass-value-1" SSH_PWD="pwd-value-22" MY_CREDENTIAL="cred-value-3" BASIC_AUTH="auth-value-44" \
    SESSION_COOKIE="cookie-value-5" PRIVATE_NOTE="private-value-6" \
    GITHUB_SERVER_URL="https://github.example.org" GITHUB_API_URL="https://api.github.example.org" \
    GITHUB_GRAPHQL_URL="https://api.github.example.org/graphql" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  log="${m}/tmp/artifacts/output.log"
  check_status "hook redaction of more names exits 0" "${status}" 0
  for v in pass-value-1 pwd-value-22 cred-value-3 auth-value-44 cookie-value-5 private-value-6; do
    check_lacks "hook output.log hides ${v}" "${log}" "${v}"
  done
  check_has "hook output.log marks the redactions" "${log}" "<redacted>"
  check_has "hook output.log keeps GITHUB_SERVER_URL" "${log}" "g=https://github.example.org"
  check_has "hook output.log keeps GITHUB_API_URL" "${log}" "h=https://api.github.example.org"
  check_has "hook output.log keeps GITHUB_GRAPHQL_URL" "${log}" "i=https://api.github.example.org/graphql"
}

hook_output_log_redacts() {
  # arrange
  m="$(mkrun hook-output-redact)"
  printf '#!/bin/sh\necho "pw=$E2E_PASSWORD"\necho "db=$DATABASE_URL"\necho "short=$MY_TOKEN"\necho keep-this\n' > "${m}/run/e2e"
  chmod 755 "${m}/run/e2e"
  # act
  status=0
  (cd "${m}" && env STEP=e2e E2E_PASSWORD="s3nh4-curta" DATABASE_URL="postgres://u:p@h/db" MY_TOKEN="abc" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  log="${m}/tmp/artifacts/output.log"
  check_status "hook redaction run exits 0" "${status}" 0
  check_lacks "hook output.log hides E2E_PASSWORD" "${log}" "s3nh4-curta"
  check_lacks "hook output.log hides DATABASE_URL" "${log}" "postgres://u:p@h/db"
  check_has "hook output.log has the redaction marker" "${log}" "<redacted>"
  check_has "hook output.log keeps short values" "${log}" "short=abc"
  check_has "hook output.log keeps ordinary lines" "${log}" "keep-this"
}

RECORD="${ROOT}/actions/record/record.sh"

mkgh() {
  g="$(new_dir "${1}")"
  cat > "${g}/gh" <<'GH'
#!/bin/sh
n=0
[ -f "${GH_LOG_DIR}/count" ] && n="$(cat "${GH_LOG_DIR}/count")"
n=$(( n + 1 ))
echo "${n}" > "${GH_LOG_DIR}/count"
printf '%s\n' "$*" > "${GH_LOG_DIR}/args.${n}"
if [ ! -t 0 ]; then cat > "${GH_LOG_DIR}/stdin.${n}" 2>/dev/null; fi
case "$*" in
  *"/deployments --input"*) echo 42 ;;
esac
exit 0
GH
  chmod 755 "${g}/gh"
  echo "${g}"
}

run_record() {
  rdir="${1}"
  shift
  mkdir -p "${rdir}/logs"
  status=0
  env -u STATE -u APP_URL -u RELEASE_URL GH_LOG_DIR="${rdir}/logs" PATH="${rdir}/bin:${PATH}" \
    GITHUB_REPOSITORY="acme/app" MODULE="api" TAG_INPUT="api-v1.2.3" \
    "$@" sh "${RECORD}" >"${rdir}/out" 2>"${rdir}/err" || status=$?
  echo "${status}" > "${rdir}/status"
}

record_success() {
  # arrange
  r="$(new_dir record-ok)"
  mkdir -p "${r}"
  mv "$(mkgh record-ok-bin)" "${r}/bin"
  # act
  run_record "${r}" ENVIRONMENT=staging STATE=success APP_URL=https://app.example.com
  # assert
  check_status "record success exit" "$(cat "${r}/status")" 0
  check_has "record creates deployment" "${r}/logs/args.1" "api -X POST repos/acme/app/deployments --input - --jq .id"
  check_has "record deployment ref" "${r}/logs/stdin.1" '"ref"'
  check_has "record deployment ref value" "${r}/logs/stdin.1" 'api-v1.2.3'
  check_has "record deployment environment" "${r}/logs/stdin.1" 'staging'
  check_has "record payload module" "${r}/logs/stdin.1" '"module"'
  check_has "record payload tag key" "${r}/logs/stdin.1" '"tag"'
  compact="$(tr -d ' \n\t' < "${r}/logs/stdin.1")"
  case "${compact}" in *'"production_environment":false'*) ok "record production_environment false";; *) ko "record production_environment false: ${compact}";; esac
  case "${compact}" in *'"auto_merge":false'*) ok "record auto_merge false";; *) ko "record auto_merge false: ${compact}";; esac
  case "${compact}" in *'"required_contexts":[]'*) ok "record required_contexts empty";; *) ko "record required_contexts empty: ${compact}";; esac
  case "${compact}" in *'"module":"api"'*) ok "record payload module value";; *) ko "record payload module value: ${compact}";; esac
  case "${compact}" in *'"tag":"api-v1.2.3"'*) ok "record payload tag value";; *) ko "record payload tag value: ${compact}";; esac
  check_has "record status endpoint" "${r}/logs/args.2" "api -X POST repos/acme/app/deployments/42/statuses"
  check_has "record status state" "${r}/logs/args.2" "state=success"
  check_has "record status environment" "${r}/logs/args.2" "environment=staging"
  check_has "record status url" "${r}/logs/args.2" "environment_url=https://app.example.com"
}

record_production() {
  # arrange
  r="$(new_dir record-prod)"
  mv "$(mkgh record-prod-bin)" "${r}/bin"
  # act
  run_record "${r}" ENVIRONMENT=production STATE=success
  # assert
  check_status "record production exit" "$(cat "${r}/status")" 0
  compact="$(tr -d ' \n\t' < "${r}/logs/stdin.1" 2>/dev/null)"
  case "${compact}" in *'"production_environment":true'*) ok "record production_environment true";; *) ko "record production_environment true: ${compact}";; esac
  case "${compact}" in *'"environment":"production"'*) ok "record environment production";; *) ko "record environment production: ${compact}";; esac
}

record_failure_state() {
  # arrange
  r="$(new_dir record-fail)"
  mv "$(mkgh record-fail-bin)" "${r}/bin"
  # act
  run_record "${r}" ENVIRONMENT=staging STATE=failure
  # assert
  check_status "record failure exit" "$(cat "${r}/status")" 0
  check_has "record failure state" "${r}/logs/args.2" "state=failure"
}

record_invalid_state() {
  # arrange
  r="$(new_dir record-bad)"
  mv "$(mkgh record-bad-bin)" "${r}/bin"
  # act
  run_record "${r}" ENVIRONMENT=staging STATE=ok
  # assert
  check_status "record invalid state exit" "$(cat "${r}/status")" 1
  if [ ! -e "${r}/logs/count" ]; then ok "record invalid state does not call gh"; else ko "record invalid state called gh"; fi
}

record_missing_state() {
  # arrange
  r="$(new_dir record-nostate)"
  mv "$(mkgh record-nostate-bin)" "${r}/bin"
  # act
  run_record "${r}" ENVIRONMENT=staging
  # assert
  check_status "record missing state exit" "$(cat "${r}/status")" 1
  if [ ! -e "${r}/logs/count" ]; then ok "record missing state does not call gh"; else ko "record missing state called gh"; fi
}

record_promoted_with_release_url() {
  # arrange
  r="$(new_dir record-promoted)"
  mv "$(mkgh record-promoted-bin)" "${r}/bin"
  # act
  run_record "${r}" ENVIRONMENT=promoted STATE=success RELEASE_URL=https://r1.example.com
  # assert
  check_status "record promoted exit" "$(cat "${r}/status")" 0
  compact="$(tr -d ' \n\t' < "${r}/logs/stdin.1" 2>/dev/null)"
  case "${compact}" in *'"environment":"promoted"'*) ok "record environment promoted";; *) ko "record environment promoted: ${compact}";; esac
  case "${compact}" in *'"production_environment":false'*) ok "record promoted is not production";; *) ko "record promoted is not production: ${compact}";; esac
  case "${compact}" in *'"payload":{"module":"api","tag":"api-v1.2.3","release_url":"https://r1.example.com"}'*) ok "record payload carries release_url";; *) ko "record payload carries release_url: ${compact}";; esac
  check_has "record promoted status environment" "${r}/logs/args.2" "environment=promoted"
}

record_without_release_url() {
  # arrange
  r="$(new_dir record-no-release-url)"
  mv "$(mkgh record-no-release-url-bin)" "${r}/bin"
  # act
  run_record "${r}" ENVIRONMENT=staging STATE=success RELEASE_URL=
  # assert
  check_status "record without release_url exit" "$(cat "${r}/status")" 0
  compact="$(tr -d ' \n\t' < "${r}/logs/stdin.1" 2>/dev/null)"
  case "${compact}" in *'"payload":{"module":"api","tag":"api-v1.2.3"}'*) ok "record payload without release_url is unchanged";; *) ko "record payload without release_url is unchanged: ${compact}";; esac
  check_lacks "record payload has no release_url key" "${r}/logs/stdin.1" "release_url"
}

record_invalid_environment() {
  # arrange
  r="$(new_dir record-bad-env)"
  mv "$(mkgh record-bad-env-bin)" "${r}/bin"
  # act
  run_record "${r}" ENVIRONMENT=qa STATE=success
  # assert
  check_nonzero "record invalid environment fails" "$(cat "${r}/status")"
  if [ ! -e "${r}/logs/count" ]; then ok "record invalid environment does not call gh"; else ko "record invalid environment called gh"; fi
}

record_action_declares_release_url() {
  # arrange
  got="$(python3 -I -c 'import sys, yaml
a = yaml.safe_load(open(sys.argv[1]))
i = a["inputs"].get("release_url")
print("MISSING" if i is None else "required=" + str(i.get("required", False)) + " default=" + repr(i.get("default")))
print("env=" + str(a["runs"]["steps"][0]["env"].get("RELEASE_URL")))' "${ROOT}/actions/record/action.yml" 2>/dev/null)"
  # assert
  case "${got}" in *"required=False"*) ok "record action declares release_url as optional";; *) ko "record action declares release_url as optional: '${got}'";; esac
  case "${got}" in *"default=''"*) ok "record action release_url defaults to empty";; *) ko "record action release_url defaults to empty: '${got}'";; esac
  case "${got}" in *'env=${{ inputs.release_url }}'*) ok "record action passes release_url to RELEASE_URL";; *) ko "record action passes release_url to RELEASE_URL: '${got}'";; esac
}

# The deploy in three jobs: prepare, ship, record.
deploy_dump() {
  PATH="/tmp/pyyaml-venv/bin:${PATH}" python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
on = d.get("on", d.get(True))["workflow_call"]
print("inputs=" + " ".join(sorted(on["inputs"])))
print("jobs=" + " ".join(d["jobs"]))
print("permissions=" + ",".join(k + ":" + v for k, v in sorted(d["permissions"].items())))
for jid, j in d["jobs"].items():
    needs = j.get("needs") or []
    print(jid + ".name=" + j["name"])
    print(jid + ".needs=" + " ".join(sorted([needs] if isinstance(needs, str) else needs)))
    print(jid + ".if=" + str(j.get("if")))
    print(jid + ".environment=" + str(j.get("environment")))
    print(jid + ".timeout=" + str(j.get("timeout-minutes")))
    print(jid + ".permissions=" + ",".join(k + ":" + v for k, v in sorted((j.get("permissions") or {}).items())))
    for k, v in sorted((j.get("env") or {}).items()):
        print(jid + ".env." + k + "=" + str(v))
    for k, v in sorted((j.get("outputs") or {}).items()):
        print(jid + ".output." + k + "=" + str(v))
    print(jid + ".steps=" + " ".join(str(s.get("name")) for s in j["steps"]))
    for s in j["steps"]:
        at = jid + "." + str(s.get("name"))
        for key in ("uses", "if", "id", "timeout-minutes", "continue-on-error"):
            if key in s:
                print(at + "." + key + "=" + str(s[key]))
        for k, v in sorted((s.get("with") or {}).items()):
            print(at + ".with." + k + "=" + str(v))
        for k, v in sorted((s.get("env") or {}).items()):
            print(at + ".env." + k + "=" + str(v))' "${DEPLOY_WORKFLOW}" > "${WORK}/deploy-dump" 2>"${WORK}/deploy-dump.err" || true
}

deploy_has() {
  if grep -qxF -- "${2}" "${WORK}/deploy-dump"; then ok "${1}"; else ko "${1}: '${2}' not in the deploy dump"; fi
}

deploy_three_jobs() {
  deploy_dump
  deploy_has "deploy has exactly prepare, ship and record" "jobs=prepare ship record"
  deploy_has "deploy inputs" "inputs=default_environment environment promote_enabled require_promoted runners staging_wait timeout_deployment timeout_steps timeout_verify"
  deploy_has "deploy workflow permissions are read-only plus id-token" "permissions=contents:read,id-token:write"
  deploy_has "prepare needs nothing" "prepare.needs="
  deploy_has "ship needs prepare" "ship.needs=prepare"
  deploy_has "record needs prepare and ship" "record.needs=prepare ship"
  deploy_has "record runs after a failure" "record.if=\${{ always() && needs.prepare.outputs.module != '' }}"
  deploy_has "prepare has no environment" "prepare.environment=None"
  deploy_has "record has no environment" "record.environment=None"
  deploy_has "ship declares the environment" "ship.environment=\${{ inputs.environment == 'production' && 'production' || 'staging' }}"
  deploy_has "prepare only reads" "prepare.permissions=contents:read,deployments:read"
  deploy_has "record writes deployments and dispatches" "record.permissions=actions:write,contents:read,deployments:write,id-token:write"
  deploy_has "ship takes the workflow permissions" "ship.permissions="
  deploy_has "prepare timeout" "prepare.timeout=15"
  deploy_has "ship timeout" "ship.timeout=60"
  deploy_has "record timeout" "record.timeout=10"
  check_lacks "deploy.yml never mentions rollback" "${DEPLOY_WORKFLOW}" "rollback"
  if [ ! -e "${ROOT}/actions/rollback" ]; then ok "actions/rollback is gone"; else ko "actions/rollback is gone"; fi
  for job in prepare ship record; do
    block="${WORK}/deploy-${job}"
    job_block "${DEPLOY_WORKFLOW}" "${job}" > "${block}"
    check_has "deploy ${job} runs on its own key of runners, then *, then ubuntu-24.04" "${block}" "runs-on: \${{ fromJSON(inputs.runners).${job} || fromJSON(inputs.runners)['*'] || 'ubuntu-24.04' }}"
    check_lacks "deploy ${job} has no services" "${block}" "services:"
  done
}

deploy_secrets_by_job() {
  deploy_dump
  deploy_has "ship gets WARD_KEY" "ship.env.WARD_KEY=\${{ secrets.WARD_KEY }}"
  deploy_has "ship gets the restricted key only in production" "ship.env.WARD_KEY_RESTRICTED=\${{ inputs.environment == 'production' && secrets.WARD_KEY_RESTRICTED || '' }}"
  deploy_has "record gets WARD_KEY" "record.env.WARD_KEY=\${{ secrets.WARD_KEY }}"
  deploy_has "record gets an empty restricted key" "record.env.WARD_KEY_RESTRICTED="
  check_lacks "prepare has no secret env" "${WORK}/deploy-dump" "prepare.env."
  if [ "$(grep -c 'secrets\.WARD_KEY_RESTRICTED' "${DEPLOY_WORKFLOW}")" = 1 ]; then ok "the restricted key is read once, by ship"; else ko "the restricted key is read once, by ship"; fi
}

deploy_prepare() {
  deploy_dump
  deploy_has "prepare steps in order" "prepare.steps=checkout conform releases requirements staged forced apply warning"
  deploy_has "prepare fetches history" "prepare.checkout.with.fetch-depth=0"
  deploy_has "prepare fetches tags" "prepare.checkout.with.fetch-tags=True"
  check_lacks "prepare keeps the read credential for git fetch" "${WORK}/deploy-dump" "prepare.checkout.with.persist-credentials"
  deploy_has "prepare conforms" "prepare.conform.uses=br4zz4/pipelines/actions/conform@v6"
  deploy_has "conform only checks" "prepare.conform.with.mode=check"
  deploy_has "releases reads the environment" "prepare.releases.with.environment=\${{ inputs.environment }}"
  deploy_has "releases reads the default environment" "prepare.releases.with.default_environment=\${{ inputs.default_environment }}"
  deploy_has "requirements takes the release tag" "prepare.requirements.with.tag=\${{ steps.releases.outputs.tag }}"
  check_lacks "requirements stays strict" "${WORK}/deploy-dump" "prepare.requirements.with.strict"
  deploy_has "staged resolves" "prepare.staged.uses=br4zz4/pipelines/actions/resolve@v6"
  deploy_has "staged uses promoted when required" "prepare.staged.with.environment=\${{ inputs.require_promoted && 'promoted' || 'staging' }}"
  deploy_has "staged waits" "prepare.staged.with.wait=\${{ inputs.staging_wait }}"
  deploy_has "staged only in production after staging" "prepare.staged.if=inputs.environment == 'production' && inputs.default_environment != 'production'"
  deploy_has "apply asks apply-needed" "prepare.apply.uses=br4zz4/pipelines/actions/apply-needed@v6"
  for o in module tag code_dir infra_dir; do
    deploy_has "prepare outputs ${o}" "prepare.output.${o}=\${{ steps.releases.outputs.${o} }}"
  done
  for o in previous older newest; do
    deploy_has "prepare outputs ${o}" "prepare.output.${o}=\${{ steps.apply.outputs.${o} }}"
  done
  deploy_has "prepare outputs apply" "prepare.output.apply=\${{ steps.apply.outputs.needed }}"
  deploy_has "the warning only on an older release" "prepare.warning.if=steps.apply.outputs.older == 'true'"
}

deploy_older_release() {
  PATH="/tmp/pyyaml-venv/bin:${PATH}" python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["jobs"]["prepare"]["steps"]:
    if s.get("name") == "warning":
        sys.stdout.write(s["run"])' "${DEPLOY_WORKFLOW}" > "${WORK}/warning.sh" 2>/dev/null || true
  : > "${WORK}/summary"
  TAG=core.1 NEWEST=core.2 ENVIRONMENT=staging GITHUB_STEP_SUMMARY="${WORK}/summary" sh "${WORK}/warning.sh" > "${WORK}/warning.out" 2>&1 || true
  sentence="core.1 is older than core.2, the newest release deployed to staging. The infrastructure stays as core.2 left it and the database is not reverted."
  check_has "deploy warning annotation" "${WORK}/warning.out" "::warning title=infra not applied::${sentence}"
  check_has "deploy warning in the summary" "${WORK}/summary" "${sentence}"
}

deploy_ship() {
  deploy_dump
  deploy_has "ship steps in order" "ship.steps=checkout start apply deployment migrate rollout verify artifacts"
  deploy_has "ship checks out the tag" "ship.checkout.with.ref=\${{ needs.prepare.outputs.tag }}"
  deploy_has "ship checkout has submodules" "ship.checkout.with.submodules=recursive"
  for s in start apply rollout verify; do
    deploy_has "ship ${s} uses the step action" "ship.${s}.uses=br4zz4/pipelines/actions/step@v6"
    deploy_has "ship ${s} hook" "ship.${s}.with.step=${s}"
    deploy_has "ship ${s} side" "ship.${s}.with.side=infra"
    deploy_has "ship ${s} dir" "ship.${s}.with.dir=\${{ needs.prepare.outputs.infra_dir }}"
    deploy_has "ship ${s} tag" "ship.${s}.with.tag=\${{ needs.prepare.outputs.tag }}"
    deploy_has "ship ${s} previous-tag" "ship.${s}.with.previous-tag=\${{ needs.prepare.outputs.previous }}"
  done
  deploy_has "start never blocks the deploy" "ship.start.continue-on-error=True"
  deploy_has "start timeout is the apply timeout" "ship.start.timeout-minutes=\${{ inputs.timeout_steps }}"
  deploy_has "start RUN_URL is the notify one" "ship.start.env.RUN_URL=\${{ github.server_url }}/\${{ github.repository }}/actions/runs/\${{ github.run_id }}"
  deploy_has "start hook is limited to 120 seconds" "ship.start.env.HOOK_TIMEOUT=120"
  check_lacks "start runs unconditionally" "${WORK}/deploy-dump" "ship.start.if="
  deploy_has "apply only when needed" "ship.apply.if=needs.prepare.outputs.apply == 'true'"
  check_lacks "rollout runs only after every earlier step passed" "${WORK}/deploy-dump" "ship.rollout.if="
  check_lacks "verify runs only after every earlier step passed" "${WORK}/deploy-dump" "ship.verify.if="
  deploy_has "deployment runs together with migrate" "ship.deployment.uses=br4zz4/pipelines/actions/together@v6"
  deploy_has "deployment command" "ship.deployment.with.command=run"
  deploy_has "deployment id" "ship.deployment.id=deployment"
  deploy_has "deployment previous-tag" "ship.deployment.with.previous-tag=\${{ needs.prepare.outputs.previous }}"
  deploy_has "migrate reports" "ship.migrate.with.command=report"
  deploy_has "migrate reports after a failed deployment too" "ship.migrate.if=\${{ !cancelled() && (steps.deployment.outcome == 'success' || steps.deployment.outcome == 'failure') }}"
  deploy_has "apply timeout" "ship.apply.timeout-minutes=\${{ inputs.timeout_steps }}"
  deploy_has "deployment timeout" "ship.deployment.timeout-minutes=\${{ inputs.timeout_deployment }}"
  deploy_has "migrate report timeout" "ship.migrate.timeout-minutes=2"
  deploy_has "rollout timeout" "ship.rollout.timeout-minutes=\${{ inputs.timeout_steps }}"
  deploy_has "verify timeout" "ship.verify.timeout-minutes=\${{ inputs.timeout_verify }}"
  deploy_has "artifacts only when verify failed" "ship.artifacts.if=failure() && steps.verify.outcome == 'failure'"
  deploy_has "ship outputs url" "ship.output.url=\${{ steps.verify.outputs.url }}"
  deploy_has "ship outputs release_url" "ship.output.release_url=\${{ steps.verify.outputs.release_url }}"
}

deploy_record_job() {
  deploy_dump
  deploy_has "record steps in order" "record.steps=record promote outcome checkout notify"
  deploy_has "a failed apply is recorded too" "record.record.if=needs.ship.result != 'skipped'"
  deploy_has "record state" "record.record.with.state=\${{ needs.ship.result == 'success' && 'success' || 'failure' }}"
  deploy_has "outcome always" "record.outcome.if=always()"
  deploy_has "checkout always" "record.checkout.if=always()"
  deploy_has "notify always" "record.notify.if=always()"
  deploy_has "record checks out the tag" "record.checkout.with.ref=\${{ needs.prepare.outputs.tag }}"
  deploy_has "record checkout has submodules" "record.checkout.with.submodules=recursive"
  deploy_has "record checkout keeps no credential" "record.checkout.with.persist-credentials=False"
  deploy_has "notify runs actions/step" "record.notify.uses=br4zz4/pipelines/actions/step@v6"
  deploy_has "notify hook" "record.notify.with.step=notify"
  deploy_has "notify scrubs the toolchain token of a job that can write" "record.notify.with.scrub-token=true"
  deploy_has "notify side" "record.notify.with.side=infra"
  deploy_has "notify dir" "record.notify.with.dir=\${{ needs.prepare.outputs.infra_dir }}"
  deploy_has "notify environment" "record.notify.with.environment=\${{ inputs.environment }}"
  deploy_has "notify DEPLOY_RESULT only success when ship succeeded" "record.notify.env.DEPLOY_RESULT=\${{ needs.ship.result == 'success' && 'success' || 'failure' }}"
  deploy_has "notify RUN_URL" "record.notify.env.RUN_URL=\${{ github.server_url }}/\${{ github.repository }}/actions/runs/\${{ github.run_id }}"
  deploy_has "notify RELEASE_URL" "record.notify.env.RELEASE_URL=\${{ needs.ship.outputs.release_url }}"
  deploy_has "notify NOTIFY_KIND" "record.notify.env.NOTIFY_KIND=deploy"
  check_lacks "deploy workflow never references actions/notify" "${DEPLOY_WORKFLOW}" "actions/notify"
}

deploy_declares_promote_inputs() {
  # arrange
  got="$(python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d.get("on", d.get(True))["workflow_call"]["inputs"]
for n in ("require_promoted", "promote_enabled"):
    v = i.get(n)
    print(n + "=" + ("MISSING" if v is None else str(v.get("type")) + " " + repr(v.get("default")) + " " + str(v.get("required", False))))' "${DEPLOY_WORKFLOW}" 2>/dev/null)"
  # assert
  case "${got}" in *"require_promoted=boolean False False"*) ok "deploy declares require_promoted boolean false";; *) ko "deploy declares require_promoted boolean false: '${got}'";; esac
  case "${got}" in *"promote_enabled=boolean False False"*) ok "deploy declares promote_enabled boolean false";; *) ko "deploy declares promote_enabled boolean false: '${got}'";; esac
}


DEPLOY_WORKFLOW="${ROOT}/.github/workflows/deploy.yml"

deploy_runners_input() {
  # arrange
  block="${WORK}/deploy-runners-input"
  awk '/^      runners:$/ { found = 1 } found { print } found && /default:/ { exit }' "${DEPLOY_WORKFLOW}" > "${block}"
  # assert
  check_has "deploy.yml declares the runners input" "${block}" "runners:"
  check_has "deploy.yml runners is an optional string" "${block}" "type: string"
  check_has "deploy.yml runners is not required" "${block}" "required: false"
  check_has "deploy.yml runners defaults to an empty object" "${block}" "default: '{}'"
}
deploy_runners_input

job_block() {
  awk -v job="${2}" '
    /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { current = $1; sub(/:$/, "", current) }
    /^[^ ]/ { current = "" }
    current == job { print }
  ' "${1}"
}

STEP_ACTION="${ROOT}/actions/step/action.yml"

yaml_eval() {
  PATH="/tmp/pyyaml-venv/bin:${PATH}" python3 -I -c "${1}" "${2}" 2>/dev/null
}

HOOK_ACTION="${ROOT}/actions/hook/action.yml"

hook_declares_url_outputs() {
  for n in url release_url; do
    # arrange
    expr="import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
print(((d.get('outputs') or {}).get('${n}') or {}).get('value', 'missing'))"
    # act
    got="$(yaml_eval "${expr}" "${HOOK_ACTION}")"
    # assert
    if [ "${got}" = "\${{ steps.run.outputs.${n} }}" ]; then ok "hook action declares output ${n}"; else ko "hook action declares output ${n}: got '${got}'"; fi
  done
}

hook_declares_every_output_step_forwards() {
  # arrange
  expr='import sys, yaml, re
s = yaml.safe_load(open(sys.argv[1]))
h = yaml.safe_load(open(sys.argv[2]))
declared = set((h.get("outputs") or {}).keys())
for k, o in (s.get("outputs") or {}).items():
    for x in re.findall(r"steps\.hook\.outputs\.([A-Za-z0-9_-]+)", str(o.get("value", ""))):
        if x not in declared:
            print("missing " + x)'
  # act
  got="$(PATH="/tmp/pyyaml-venv/bin:${PATH}" python3 -I -c "${expr}" "${STEP_ACTION}" "${HOOK_ACTION}" 2>&1)"
  # assert
  if [ -z "${got}" ]; then ok "hook declares every output step reads from steps.hook"; else ko "hook declares every output step reads from steps.hook: ${got}"; fi
}

step_passes_step_input() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["runs"]["steps"]:
    if s.get("uses") == "./.github/actions/setup":
        print(s.get("with", {}).get("step", ""))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  # assert
  if [ "${got}" = '${{ inputs.step }}' ]; then ok "step action passes step to setup"; else ko "step action passes step to setup: got '${got}'"; fi
}

example_setup_declares_step() {
  for f in "${ROOT}"/examples/*/setup-action.yml; do
    name="$(basename "$(dirname "${f}")")"
    # arrange
    expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = (d.get("inputs") or {}).get("step")
if i is None:
    print("missing")
else:
    print("optional" if not i.get("required", False) else "required")'
    # act
    got="$(yaml_eval "${expr}" "${f}")"
    # assert
    if [ "${got}" = "optional" ]; then ok "example ${name} setup declares optional step input"; else ko "example ${name} setup declares optional step input: got '${got}'"; fi
  done
}

hook_optional_missing_skips() {
  for s in migrate rollout notify; do
    # arrange
    m="$(mkmodule "hook-optional-none-${s}")"
    # act
    status=0
    (cd "${m}" && env STEP="${s}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${s} without script exits 0" "${status}" 0
    cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
    check_has "hook ${s} without script says skipping" "${WORK}/both" "skipping"
    check_lacks "hook ${s} without script is not an error" "${WORK}/both" "::error::"
  done
}

hook_deps_runs_run_deps() {
  # arrange
  m="$(mkrun hook-deps-run)"
  mkdir -p "${m}/ci/checks"
  printf '#!/bin/sh\necho ran-deps\n' > "${m}/run/deps"
  printf '#!/bin/sh\necho ran-lint\n' > "${m}/run/lint"
  # act
  status=0
  (cd "${m}" && env STEP=deps sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook deps runs run/deps" "${status}" 0
  check_has "hook deps announces run/deps" "${WORK}/out" "== run/deps"
  check_has "hook deps output" "${WORK}/out" "ran-deps"
  check_lacks "hook deps does not run run/lint" "${WORK}/out" "ran-lint"
}

hook_deps_falls_back_to_lint() {
  # arrange
  m="$(mkrun hook-deps-lint)"
  printf '#!/bin/sh\necho ran-lint\n' > "${m}/run/lint"
  # act
  status=0
  (cd "${m}" && env STEP=deps sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook deps falls back to run/lint" "${status}" 0
  check_has "hook deps fallback output" "${WORK}/out" "ran-lint"
}

hook_deps_missing_everything() {
  # arrange
  m="$(mkrun hook-deps-none)"
  # act
  status=0
  (cd "${m}" && env STEP=deps sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_nonzero "hook deps without any script fails" "${status}"
  check_has "hook deps without any script reports ::error::" "${WORK}/err" "::error::"
}

hook_optional_present_runs() {
  for s in migrate rollout notify; do
    for mode in 755 644; do
      # arrange
      m="$(mkmodule "hook-optional-run-${s}-${mode}")"
      printf '#!/bin/sh\necho ran-%s\n' "${s}" > "${m}/ci/deploy/${s}.sh"
      chmod "${mode}" "${m}/ci/deploy/${s}.sh"
      # act
      status=0
      (cd "${m}" && env STEP="${s}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
      # assert
      check_status "hook ${s} runs script (${mode})" "${status}" 0
      check_has "hook ${s} announces (${mode})" "${WORK}/out" "== ci/deploy/${s}.sh"
      check_has "hook ${s} output (${mode})" "${WORK}/out" "ran-${s}"
      check_lacks "hook ${s} present does not skip (${mode})" "${WORK}/out" "skipping"
    done
  done
}

hook_optional_propagates_exit() {
  for s in migrate rollout notify; do
    # arrange
    m="$(mkmodule "hook-optional-fail-${s}")"
    printf '#!/bin/sh\nexit 7\n' > "${m}/ci/deploy/${s}.sh"
    chmod 755 "${m}/ci/deploy/${s}.sh"
    # act
    status=0
    (cd "${m}" && env STEP="${s}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${s} propagates exit" "${status}" 7
  done
}

NOTIFY_ENV_DUMP='#!/bin/sh
{
  echo "DEPLOY_RESULT=${DEPLOY_RESULT-unset}"
  echo "TAG=${TAG-unset}"
  echo "ENVIRONMENT=${ENVIRONMENT-unset}"
  echo "RUN_URL=${RUN_URL-unset}"
  echo "RELEASE_URL=${RELEASE_URL-unset}"
} > "${NOTIFY_DUMP}"
'

hook_notify_without_script_skips() {
  # arrange
  m="$(mkmodule hook-notify-none)"
  # act
  status=0
  (cd "${m}" && env STEP=notify sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook notify without script exits 0" "${status}" 0
  cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
  check_has "hook notify without script says skipping" "${WORK}/both" "no ci/deploy/notify.sh in ${m}: skipping (optional hook)"
  check_lacks "hook notify without script is not an error" "${WORK}/both" "::error::"
  check_lacks "hook notify is a known step" "${WORK}/both" "unknown step"
}

hook_notify_script_receives_deploy_env() {
  # arrange
  m="$(mkmodule hook-notify-env)"
  printf '%s' "${NOTIFY_ENV_DUMP}" > "${m}/ci/deploy/notify.sh"
  # act
  status=0
  (cd "${m}" && env STEP=notify NOTIFY_DUMP="${WORK}/notify-dump" DEPLOY_RESULT=failure TAG=api-v1.2.3 ENVIRONMENT=staging RUN_URL=https://github.com/acme/app/actions/runs/1 RELEASE_URL=https://github.com/acme/app/releases/tag/api-v1.2.3 sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook notify with script exits 0" "${status}" 0
  check_has "hook notify announces the script" "${WORK}/out" "== ci/deploy/notify.sh"
  check_has "hook notify script gets DEPLOY_RESULT" "${WORK}/notify-dump" "DEPLOY_RESULT=failure"
  check_has "hook notify script gets TAG" "${WORK}/notify-dump" "TAG=api-v1.2.3"
  check_has "hook notify script gets ENVIRONMENT" "${WORK}/notify-dump" "ENVIRONMENT=staging"
  check_has "hook notify script gets RUN_URL" "${WORK}/notify-dump" "RUN_URL=https://github.com/acme/app/actions/runs/1"
  check_has "hook notify script gets RELEASE_URL" "${WORK}/notify-dump" "RELEASE_URL=https://github.com/acme/app/releases/tag/api-v1.2.3"
}

notify_job_dump() {
  PATH="/tmp/pyyaml-venv/bin:${PATH}" python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
j = d["jobs"]["notify"]
print("job_env_keys=" + ",".join(sorted((j.get("env") or {}).keys())))
for k, v in sorted((j.get("env") or {}).items()):
    print("env_" + k + "=" + str(v))
uses = [str(s.get("uses")) for s in j["steps"] if s.get("uses")]
print("uses=" + ",".join(uses))
for s in j["steps"]:
    if "actions/step@" in str(s.get("uses")):
        print("step_found=1")
        for k, v in sorted((s.get("with") or {}).items()):
            print("with_" + k + "=" + str(v))
        for k, v in sorted((s.get("env") or {}).items()):
            print("step_env_" + k + "=" + str(v))
    if "actions/checkout" in str(s.get("uses")):
        for k, v in sorted((s.get("with") or {}).items()):
            print("checkout_" + k + "=" + str(v))' "${1}" > "${2}" 2>/dev/null || true
}

promote_notify_runs_the_hook() {
  # arrange
  f="${WORK}/promote-notify"
  # act
  notify_job_dump "${PROMOTE_WORKFLOW}" "${f}"
  # assert
  check_has "promote notify runs actions/step" "${f}" "step_found=1"
  check_lacks "promote workflow never references actions/notify" "${PROMOTE_WORKFLOW}" "actions/notify"
  check_has "promote notify side" "${f}" "with_side=infra"
  check_has "promote notify dir" "${f}" "with_dir=\${{ inputs.infra_dir }}"
  check_has "promote notify step" "${f}" "with_step=notify"
  check_has "promote notify module" "${f}" "with_module=\${{ inputs.module }}"
  check_has "promote notify tag" "${f}" "with_tag=\${{ inputs.tag }}"
  check_has "promote notify checks out the tag" "${f}" "checkout_ref=\${{ inputs.tag }}"
  check_has "promote notify checkout has submodules" "${f}" "checkout_submodules=recursive"
}

promote_notify_env() {
  # arrange
  f="${WORK}/promote-notify-env"
  # act
  notify_job_dump "${PROMOTE_WORKFLOW}" "${f}"
  # assert
  check_has "promote notify NOTIFY_KIND" "${f}" "env_NOTIFY_KIND=promote"
  check_has "promote notify NOTIFY_STATUS is the outcome or failed" "${f}" "env_NOTIFY_STATUS=\${{ needs.promote.outputs.outcome != '' && needs.promote.outputs.outcome || 'failed' }}"
  check_has "promote notify DEPLOY_RESULT success only when promoted" "${f}" "env_DEPLOY_RESULT=\${{ needs.promote.outputs.outcome == 'promoted' && 'success' || 'failure' }}"
  check_has "promote notify RUN_URL" "${f}" "actions/runs/\${{ github.run_id }}"
  check_has "promote notify RELEASE_URL" "${f}" "env_RELEASE_URL=\${{ inputs.release_url }}"
}

promote_declares_infra_dir() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d[True]["workflow_call"]["inputs"].get("infra_dir") or {}
print("infra_dir_type=" + str(i.get("type")))
print("infra_dir_required=" + str(i.get("required")))'
  # act
  got="$(yaml_eval "${expr}" "${PROMOTE_WORKFLOW}")"
  printf '%s\n' "${got}" > "${WORK}/promote-infra-dir"
  # assert
  check_has "promote declares the infra_dir input" "${WORK}/promote-infra-dir" "infra_dir_type=string"
  check_has "promote infra_dir is required" "${WORK}/promote-infra-dir" "infra_dir_required=True"
}

hook_deploy_mandatory_still_fail() {
  for s in apply deployment verify; do
    # arrange
    m="$(mkmodule "hook-mandatory-${s}")"
    # act
    status=0
    (cd "${m}" && env STEP="${s}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${s} without script fails" "${status}" 1
    cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
    check_has "hook ${s} missing message" "${WORK}/both" "missing ci/deploy/${s}.sh"
  done
}

hook_rollback_is_unknown() {
  # arrange
  m="$(mkmodule hook-rollback-retired)"
  printf '#!/bin/sh\necho ran-retired\n' > "${m}/ci/deploy/rollback.sh"
  # act
  status=0
  (cd "${m}" && env STEP=rollback sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook rollback is no longer a step" "${status}" 1
  cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
  check_has "hook rollback is an unknown step" "${WORK}/both" "unknown step 'rollback'"
  check_lacks "hook rollback never runs the script" "${WORK}/both" "ran-retired"
}

deploy_restricted_key_comes_from_caller() {
  # arrange
  declared="${WORK}/deploy-secrets"
  PATH="/tmp/pyyaml-venv/bin:${PATH}" python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
on = d.get("on", d.get(True))
c = on["workflow_call"]
print("secrets=" + " ".join(sorted(c.get("secrets", {}))))
print("inputs=" + " ".join(sorted(c.get("inputs", {}))))
print("restricted_required=" + str(c["secrets"]["WARD_KEY_RESTRICTED"].get("required")))' "${DEPLOY_WORKFLOW}" > "${declared}" 2>"${WORK}/err" || true
  # assert
  check_has "deploy declares the WARD_KEY_RESTRICTED secret" "${declared}" "WARD_KEY_RESTRICTED"
  check_has "deploy WARD_KEY_RESTRICTED is optional" "${declared}" "restricted_required=False"
  check_lacks "deploy has no production_key_secret input" "${declared}" "production_key_secret"
  check_lacks "deploy workflow never mentions production_key_secret" "${DEPLOY_WORKFLOW}" "production_key_secret"
  check_lacks "deploy never indexes secrets dynamically" "${DEPLOY_WORKFLOW}" "secrets["
  check_lacks "production no longer demands a restricted key in preflight" "${DEPLOY_WORKFLOW}" "RESTRICTED_KEY"
  check_lacks "deploy has no restricted vault step" "${DEPLOY_WORKFLOW}" "restricted vault"
  check_lacks "deploy knows no platform-deploy action" "${DEPLOY_WORKFLOW}" "platform-deploy"
  check_lacks "deploy knows no platform-publish action" "${DEPLOY_WORKFLOW}" "platform-publish"
  check_lacks "deploy knows no brazza-deploy runner" "${DEPLOY_WORKFLOW}" "brazza-deploy"
  check_lacks "deploy knows no registry.brazza.tech" "${DEPLOY_WORKFLOW}" "registry.brazza.tech"
  check_lacks "deploy has no platform preflight output" "${DEPLOY_WORKFLOW}" "outputs.platform"
  check_lacks "deploy has no tenant input" "${DEPLOY_WORKFLOW}" "inputs.tenant"
  check_has "ship runs on the runners input with the default runner" "${DEPLOY_WORKFLOW}" "runs-on: \${{ fromJSON(inputs.runners).ship || fromJSON(inputs.runners)['*'] || 'ubuntu-24.04' }}"
  check_lacks "deploy.yml declares no tenant input" "${declared}" "tenant"
}

build_image_hook_runs_the_code_side() {
  # arrange
  block="${WORK}/build-image"
  job_block "${BUILD_WORKFLOW}" image > "${block}"
  # assert
  check_has "build image hook step passes side code" "${block}" "side: code"
  check_lacks "build image hook step no longer passes side infra" "${block}" "side: infra"
}

deploy_outcome_run() {
  # arrange
  PATH="/tmp/pyyaml-venv/bin:${PATH}" python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["jobs"]["record"]["steps"]:
    if s.get("id") == "outcome":
        sys.stdout.write(s["run"])' "${DEPLOY_WORKFLOW}" > "${WORK}/outcome.sh" 2>/dev/null || true
  # assert
  if [ -s "${WORK}/outcome.sh" ]; then ok "deploy notify has an outcome step"; else ko "deploy notify has an outcome step"; fi
}

deploy_outcome_case() {
  label="${1}"; verify="${2}"; previous="${3}"; older="${4}"; want_status="${5}"; want_detail="${6}"; want_command="${7}"
  # arrange
  : > "${WORK}/outcome.out"
  : > "${WORK}/outcome.env"
  : > "${WORK}/outcome.summary"
  # act
  env SHIP="${verify}" TAG=core.2 ENVIRONMENT=staging PREVIOUS="${previous}" OLDER="${older}" NEWEST=core.9 \
    GITHUB_OUTPUT="${WORK}/outcome.out" GITHUB_ENV="${WORK}/outcome.env" GITHUB_STEP_SUMMARY="${WORK}/outcome.summary" \
    sh "${WORK}/outcome.sh" >/dev/null 2>&1 || true
  # assert
  if [ "$(grep '^status=' "${WORK}/outcome.out")" = "status=${want_status}" ]; then ok "deploy outcome ${label} status"; else ko "deploy outcome ${label} status: $(cat "${WORK}/outcome.out")"; fi
  if [ "$(grep '^detail=' "${WORK}/outcome.out")" = "detail=${want_detail}" ]; then ok "deploy outcome ${label} detail"; else ko "deploy outcome ${label} detail: $(cat "${WORK}/outcome.out")"; fi
  check_has "deploy outcome ${label} NOTIFY_STATUS" "${WORK}/outcome.env" "NOTIFY_STATUS=${want_status}"
  if [ -n "${want_command}" ]; then
    check_has "deploy outcome ${label} shows the command" "${WORK}/outcome.summary" "${want_command}"
  else
    check_lacks "deploy outcome ${label} shows no command" "${WORK}/outcome.summary" "gh workflow run"
  fi
}

deploy_outcome() {
  deploy_outcome_run
  deploy_outcome_case "success" success core.1 false ok "" ""
  deploy_outcome_case "success of an older release" success core.1 true ok "infra not applied: older than core.9" ""
  deploy_outcome_case "failure" failure core.1 false failed "last green release: core.1" "gh workflow run deploy.yml --ref core.1 -f environment=staging"
  deploy_outcome_case "failure of the last green release" failure core.2 false failed "last green release: core.2" ""
  deploy_outcome_case "failure without a green release" failure "" false failed "no earlier green release" ""
  deploy_outcome_case "skipped verify" skipped "" false failed "no earlier green release" ""
}

contract_documents_optional_hooks() {
  # arrange
  table="${WORK}/contract-table"
  grep -F '| infra |' "${ROOT}/docs/contract.md" > "${table}"
  # assert
  check_has "contract hooks table cites migrate" "${table}" "migrate"
  check_has "contract hooks table cites rollout" "${table}" "rollout"
  check_has "contract hooks table marks them optional" "${table}" "optional"
}

APPLY_NEEDED_ACTION="${ROOT}/actions/apply-needed/action.yml"

apply_needed_declares_previous_output() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
print(d.get("outputs", {}).get("previous", {}).get("value", "MISSING"))
print(d.get("outputs", {}).get("needed", {}).get("value", "MISSING"))'
  # act
  got="$(yaml_eval "${expr}" "${APPLY_NEEDED_ACTION}")"
  # assert
  if [ "$(echo "${got}" | sed -n 1p)" = '${{ steps.previous.outputs.tag }}' ]; then ok "apply-needed exposes previous output"; else ko "apply-needed exposes previous output: got '$(echo "${got}" | sed -n 1p)'"; fi
  if [ "$(echo "${got}" | sed -n 2p)" = '${{ steps.needed.outputs.needed }}' ]; then ok "apply-needed keeps needed output"; else ko "apply-needed keeps needed output: got '$(echo "${got}" | sed -n 2p)'"; fi
}

apply_needed_previous_is_optional() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["runs"]["steps"]:
    if s.get("id") == "previous":
        print("optional=" + repr((s.get("with") or {}).get("optional")))'
  # act
  got="$(yaml_eval "${expr}" "${APPLY_NEEDED_ACTION}")"
  # assert
  case "${got}" in *"optional='true'"*) ok "apply-needed passes optional 'true' to the previous release step";; *) ko "apply-needed passes optional 'true' to the previous release step: '${got}'";; esac
}

resolve_action_declares_optional() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
print("default=" + repr((d["inputs"].get("optional") or {}).get("default", "MISSING")))
s = [s for s in d["runs"]["steps"] if s.get("id") == "resolve"][0]
print("env=" + str(s["env"].get("INPUT_OPTIONAL")))'
  # act
  got="$(yaml_eval "${expr}" "${ROOT}/actions/resolve/action.yml")"
  # assert
  case "${got}" in *"default='false'"*) ok "resolve action declares optional defaulting to 'false'";; *) ko "resolve action declares optional defaulting to 'false': '${got}'";; esac
  case "${got}" in *'env=${{ inputs.optional }}'*) ok "resolve action maps optional to INPUT_OPTIONAL";; *) ko "resolve action maps optional to INPUT_OPTIONAL: '${got}'";; esac
}

apply_needed_resolves_in_every_environment() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["runs"]["steps"]:
    if s.get("id") == "previous":
        print("uses=" + str(s.get("uses")))
        print("if=" + str(s.get("if", "")))'
  # act
  got="$(yaml_eval "${expr}" "${APPLY_NEEDED_ACTION}")"
  printf '%s\n' "${got}" > "${WORK}/previous-step"
  # assert
  check_has "apply-needed resolves the previous release" "${WORK}/previous-step" "uses=br4zz4/pipelines/actions/resolve@v6"
  if grep -qx "if=" "${WORK}/previous-step"; then ok "apply-needed resolves in every environment"; else ko "apply-needed resolves in every environment: $(cat "${WORK}/previous-step")"; fi
}

deploy_record_dispatches_promote_on_staging_success() {
  # arrange
  step="${WORK}/record-promote-step"
  awk '/^  record:/{r=1;next} r&&/^  [a-z]/{r=0} r&&/^      - name: promote$/{p=1;print;next} p&&/^      - /{p=0} p{print}' "${ROOT}/.github/workflows/deploy.yml" > "${step}"
  # assert
  check_has "record has a promote step" "${step}" "- name: promote"
  check_has "promote step runs only on staging" "${step}" "inputs.environment == 'staging'"
  check_has "promote step requires promote_enabled" "${step}" "inputs.promote_enabled"
  check_has "promote step skips an older release" "${step}" "needs.prepare.outputs.older != 'true'"
  check_has "promote step requires ship success" "${step}" "needs.ship.result == 'success'"
  check_has "promote step dispatches promote.yml" "${step}" "gh workflow run promote.yml"
  check_has "promote step passes the tag input" "${step}" '-f tag="${TAG}"'
}

promote_step_script() {
  python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["jobs"]["record"]["steps"]:
    if s.get("name") == "promote":
        sys.stdout.write(s["run"])' "${ROOT}/.github/workflows/deploy.yml" > "${1}"
}

promote_step_env() {
  python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["jobs"]["record"]["steps"]:
    if s.get("name") == "promote":
        for k in sorted(s["env"]):
            print(k + "=" + s["env"][k])' "${ROOT}/.github/workflows/deploy.yml" > "${1}"
}

run_promote_step() {
  p="${1}"
  mkdir -p "${p}/bin"
  printf '%s\n' '#!/bin/sh' 'n=$(cat "${P}/clock"); [ "$1" = "+%s" ] && echo "${n}"; echo "date" >> "${P}/dates"' > "${p}/bin/date"
  printf '%s\n' '#!/bin/sh' 'echo "$1" >> "${P}/sleeps"; echo $(( $(cat "${P}/clock") + $1 )) > "${P}/clock"' > "${p}/bin/sleep"
  printf '%s\n' '#!/bin/sh' 'echo "$*" >> "${P}/gh.args"' 'c=$(cat "${P}/gh.count" 2>/dev/null || echo 0); c=$(( c + 1 )); echo "${c}" > "${P}/gh.count"' '[ "${c}" -gt "${FAILS}" ]' > "${p}/bin/gh"
  chmod +x "${p}/bin/date" "${p}/bin/sleep" "${p}/bin/gh"
  echo 1000 > "${p}/clock"
  : > "${p}/sleeps"
  rm -f "${p}/gh.count" "${p}/gh.args"
  P="${p}" FAILS="${2}" PATH="${p}/bin:${PATH}" GITHUB_REPOSITORY=org/repo REF=main TAG=api-v1.2.3 GH_TOKEN=tok \
    sh "${p}/script.sh" > "${p}/out" 2>&1
  echo $? > "${p}/status"
}

deploy_promote_step_retries_dispatch() {
  # arrange
  p="$(new_dir promote-retry)"
  promote_step_script "${p}/script.sh"
  promote_step_env "${p}/env"
  # act
  run_promote_step "${p}" 2
  # assert
  check_status "promote step passes after transient failures" "$(cat "${p}/status")" 0
  check_has "promote step tried until dispatch passed" "${p}/gh.count" "3"
  check_has "promote step dispatches with repo, ref and tag" "${p}/gh.args" "workflow run promote.yml -R org/repo --ref main -f tag=api-v1.2.3"
  check_lacks "promote step success has no error" "${p}/out" "::error"
  if [ "$(wc -l < "${p}/sleeps" | tr -d ' ')" = "2" ]; then ok "promote step sleeps once per failed attempt"; else ko "promote step sleeps once per failed attempt: $(cat "${p}/sleeps")"; fi
  if grep -qvx 3 "${p}/sleeps"; then ko "promote step sleep is short: $(cat "${p}/sleeps")"; else ok "promote step sleep is short"; fi
  check_has "promote step keeps GH_TOKEN env" "${p}/env" "GH_TOKEN=\${{ github.token }}"
  check_has "promote step keeps TAG env" "${p}/env" "TAG=\${{ needs.prepare.outputs.tag }}"
  check_has "promote step keeps REF env" "${p}/env" "REF=\${{ github.event.repository.default_branch }}"
}

deploy_promote_step_first_attempt_has_no_wait() {
  # arrange
  p="$(new_dir promote-first)"
  promote_step_script "${p}/script.sh"
  # act
  run_promote_step "${p}" 0
  # assert
  check_status "promote step passes on first attempt" "$(cat "${p}/status")" 0
  check_has "promote step dispatched once" "${p}/gh.count" "1"
  if [ -s "${p}/sleeps" ]; then ko "promote step sleeps before the first attempt: $(cat "${p}/sleeps")"; else ok "promote step does not sleep before the first attempt"; fi
}

deploy_promote_step_fails_after_deadline() {
  # arrange
  p="$(new_dir promote-deadline)"
  promote_step_script "${p}/script.sh"
  # act
  run_promote_step "${p}" 1000
  # assert
  check_status "promote step fails when dispatch never succeeds" "$(cat "${p}/status")" 1
  check_has "promote step reports the dispatch failure" "${p}/out" "::error::promote dispatch failed for 30s"
  if [ "$(cat "${p}/clock")" -le 1033 ]; then ok "promote step gives up within the 30s window"; else ko "promote step gives up within the 30s window: clock $(cat "${p}/clock")"; fi
  if [ "$(cat "${p}/clock")" -ge 1030 ]; then ok "promote step retries for the whole 30s window"; else ko "promote step retries for the whole 30s window: clock $(cat "${p}/clock")"; fi
}

step_declares_previous_tag_input() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d.get("inputs", {}).get("previous-tag")
print("MISSING" if i is None else repr(i.get("default")) + " " + str(i.get("required", False)))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  # assert
  if [ "${got}" = "'' False" ]; then ok "step declares optional previous-tag input"; else ko "step declares optional previous-tag input: got '${got}'"; fi
}

step_exports_previous_tag_to_hook() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["runs"]["steps"]:
    if s.get("id") == "hook":
        print(s.get("env", {}).get("PREVIOUS_TAG", "MISSING"))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  # assert
  if [ "${got}" = '${{ inputs.previous-tag }}' ]; then ok "step exports PREVIOUS_TAG to the hook"; else ko "step exports PREVIOUS_TAG to the hook: got '${got}'"; fi
}

contract_documents_previous_tag() {
  # assert
  check_has "contract cites PREVIOUS_TAG" "${ROOT}/docs/contract.md" "PREVIOUS_TAG"
}

hook_promote_hooks_via_run() {
  for s in regression e2e; do
    # arrange
    m="$(mkrun "hook-promote-run-${s}")"
    printf '#!/bin/sh\necho "run-%s cwd=$(basename "$(pwd)")"\n' "${s}" > "${m}/run/${s}"
    chmod 755 "${m}/run/${s}"
    # act
    status=0
    (cd "${m}" && env STEP="${s}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${s} via run exit" "${status}" 0
    check_has "hook ${s} via run announces" "${WORK}/out" "== run/${s}"
    check_has "hook ${s} via run output in side dir" "${WORK}/out" "run-${s} cwd=$(basename "${m}")"
  done
}

hook_promote_hooks_via_checks() {
  for s in regression e2e; do
    # arrange
    m="$(mkmodule "hook-promote-checks-${s}")"
    printf '#!/bin/sh\necho "checks-%s"\n' "${s}" > "${m}/ci/checks/${s}.sh"
    chmod 755 "${m}/ci/checks/${s}.sh"
    # act
    status=0
    (cd "${m}" && env STEP="${s}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${s} via ci/checks exit" "${status}" 0
    check_has "hook ${s} via ci/checks announces" "${WORK}/out" "== ci/checks/${s}.sh"
    check_has "hook ${s} via ci/checks output" "${WORK}/out" "checks-${s}"
  done
}

hook_promote_hooks_missing() {
  for s in regression e2e; do
    # arrange
    m="$(mkmodule "hook-promote-none-${s}")"
    # act
    status=0
    (cd "${m}" && env STEP="${s}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${s} without run or checks fails" "${status}" 1
    cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
    check_has "hook ${s} missing message" "${WORK}/both" "::error::missing run/${s} or ci/checks/${s}.sh"
  done
}

hook_receives_base_sha_and_target_url() {
  # arrange
  m="$(mkrun hook-base-target)"
  printf '#!/bin/sh\necho "base=${BASE_SHA} target=${TARGET_URL}"\n' > "${m}/run/regression"
  chmod 755 "${m}/run/regression"
  # act
  status=0
  (cd "${m}" && env STEP=regression BASE_SHA=abc123 TARGET_URL=https://staging.example.com sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook base sha and target url run" "${status}" 0
  check_has "hook receives BASE_SHA and TARGET_URL" "${WORK}/out" "base=abc123 target=https://staging.example.com"
}

hook_test_diff_only_runs_test_diff() {
  # arrange
  m="$(mkrun hook-diff-runs)"
  printf '#!/bin/sh\necho ran-test-diff\n' > "${m}/run/test.diff"
  printf '#!/bin/sh\necho ran-test-full\n' > "${m}/run/test"
  chmod 755 "${m}/run/test.diff" "${m}/run/test"
  # act
  status=0
  (cd "${m}" && env STEP=test DIFF_ONLY=true sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook test diff_only true runs test.diff" "${status}" 0
  check_has "hook test diff_only true output from test.diff" "${WORK}/out" "ran-test-diff"
  check_lacks "hook test diff_only true skips run/test" "${WORK}/out" "ran-test-full"
}

hook_test_diff_only_requires_test_diff() {
  # arrange
  m="$(mkrun hook-diff-missing)"
  printf '#!/bin/sh\necho ran-test-full\n' > "${m}/run/test"
  chmod 755 "${m}/run/test"
  # act
  status=0
  (cd "${m}" && env STEP=test DIFF_ONLY=true sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook test diff_only true without test.diff fails" "${status}" 1
  cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
  check_has "hook test diff_only missing message" "${WORK}/both" "missing run/test.diff"
  check_lacks "hook test diff_only true does not fall back to run/test" "${WORK}/both" "ran-test-full"
}

hook_test_diff_only_false_runs_test() {
  for v in false ""; do
    # arrange
    m="$(mkrun "hook-diff-off-${v:-empty}")"
    printf '#!/bin/sh\necho ran-test-diff\n' > "${m}/run/test.diff"
    printf '#!/bin/sh\necho ran-test-full\n' > "${m}/run/test"
    chmod 755 "${m}/run/test.diff" "${m}/run/test"
    # act
    status=0
    (cd "${m}" && env STEP=test DIFF_ONLY="${v}" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook test diff_only '${v}' runs run/test" "${status}" 0
    check_has "hook test diff_only '${v}' output from run/test" "${WORK}/out" "ran-test-full"
    check_lacks "hook test diff_only '${v}' skips test.diff" "${WORK}/out" "ran-test-diff"
  done
}

hook_test_diff_only_unset_runs_test() {
  # arrange
  m="$(mkrun hook-diff-unset)"
  printf '#!/bin/sh\necho ran-test-full\n' > "${m}/run/test"
  chmod 755 "${m}/run/test"
  # act
  status=0
  (cd "${m}" && env -u DIFF_ONLY STEP=test sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook test without DIFF_ONLY runs run/test" "${status}" 0
  check_has "hook test without DIFF_ONLY output" "${WORK}/out" "ran-test-full"
}

hook_diff_only_ignored_by_regression_and_e2e() {
  for s in regression e2e; do
    # arrange
    m="$(mkrun "hook-diff-ignored-${s}")"
    printf '#!/bin/sh\necho ran-%s-full\n' "${s}" > "${m}/run/${s}"
    printf '#!/bin/sh\necho ran-test-diff\n' > "${m}/run/test.diff"
    chmod 755 "${m}/run/${s}" "${m}/run/test.diff"
    # act
    status=0
    (cd "${m}" && env STEP="${s}" DIFF_ONLY=true sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${s} diff_only true runs" "${status}" 0
    check_has "hook ${s} diff_only true runs run/${s}" "${WORK}/out" "ran-${s}-full"
    check_lacks "hook ${s} diff_only true ignores test.diff" "${WORK}/out" "ran-test-diff"
  done
}

hook_diff_only_regression_without_test_diff() {
  for s in regression e2e; do
    # arrange
    m="$(mkrun "hook-diff-nodiff-${s}")"
    printf '#!/bin/sh\necho ran-%s-full\n' "${s}" > "${m}/run/${s}"
    chmod 755 "${m}/run/${s}"
    # act
    status=0
    (cd "${m}" && env STEP="${s}" DIFF_ONLY=true sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook ${s} diff_only true without test.diff runs" "${status}" 0
    check_has "hook ${s} diff_only true without test.diff output" "${WORK}/out" "ran-${s}-full"
  done
}

hook_test_diff_receives_base_sha() {
  # arrange
  m="$(mkrun hook-diff-base-sha)"
  printf '#!/bin/sh\necho "base=${BASE_SHA}"\n' > "${m}/run/test.diff"
  chmod 755 "${m}/run/test.diff"
  # act
  status=0
  (cd "${m}" && env STEP=test DIFF_ONLY=true BASE_SHA=def456 sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook test.diff with base sha runs" "${status}" 0
  check_has "hook test.diff receives BASE_SHA" "${WORK}/out" "base=def456"
}

diff_only_input_declared() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d.get("inputs", {}).get("diff-only")
print("MISSING" if i is None else repr(i.get("default")) + " " + str(i.get("required", False)))'
  # act
  got_hook="$(yaml_eval "${expr}" "${HOOK_ACTION}")"
  got_step="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  # assert
  if [ "${got_hook}" = "'false' False" ]; then ok "hook declares diff-only input default false"; else ko "hook declares diff-only input default false: got '${got_hook}'"; fi
  if [ "${got_step}" = "'false' False" ]; then ok "step declares diff-only input default false"; else ko "step declares diff-only input default false: got '${got_step}'"; fi
}

diff_only_forwarded_step_to_hook() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["runs"]["steps"]:
    w = s.get("with") or {}
    if "diff-only" in w:
        print(w["diff-only"])
        break
else:
    print("MISSING")'
  hook_expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for s in d["runs"]["steps"]:
    e = s.get("env") or {}
    if "DIFF_ONLY" in e:
        print(e["DIFF_ONLY"])
        break
else:
    print("MISSING")'
  # act
  got_step="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  got_hook="$(yaml_eval "${hook_expr}" "${HOOK_ACTION}")"
  # assert
  if [ "${got_step}" = '${{ inputs.diff-only }}' ]; then ok "step forwards diff-only to hook"; else ko "step forwards diff-only to hook: got '${got_step}'"; fi
  if [ "${got_hook}" = '${{ inputs.diff-only }}' ]; then ok "hook exports DIFF_ONLY from diff-only"; else ko "hook exports DIFF_ONLY from diff-only: got '${got_hook}'"; fi
}

code_workflow_declares_diff_only() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
on = d.get(True, d.get("on"))
i = on["workflow_call"]["inputs"].get("diff_only")
print("MISSING" if i is None else str(i.get("type")) + " " + repr(i.get("default")) + " " + str(i.get("required", False)))'
  # act
  got="$(yaml_eval "${expr}" "${ROOT}/.github/workflows/checks.yml")"
  # assert
  if [ "${got}" = "string 'true' False" ]; then ok "checks workflow declares diff_only default true"; else ko "checks workflow declares diff_only default true: got '${got}'"; fi
}

code_workflow_test_step_passes_diff_only() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
out = {}
for j in d["jobs"].values():
    for s in j.get("steps", []):
        w = s.get("with") or {}
        if "diff-only" in w:
            out[w.get("step")] = w["diff-only"]
print(repr(sorted(out.items())))'
  # act
  got="$(yaml_eval "${expr}" "${ROOT}/.github/workflows/checks.yml")"
  # assert
  if [ "${got}" = "[('test', '\${{ inputs.diff_only }}')]" ]; then ok "checks workflow passes diff-only only to the test step"; else ko "checks workflow passes diff-only only to the test step: got '${got}'"; fi
}

hook_verify_writes_release_url() {
  # arrange
  m="$(mkmodule hook-release-url)"
  printf '#!/bin/sh\necho "release_url=https://r1.example.com" >> "${GITHUB_OUTPUT}"\n' > "${m}/ci/deploy/verify.sh"
  : > "${WORK}/gho-release"
  # act
  status=0
  (cd "${m}" && env STEP=verify GITHUB_OUTPUT="${WORK}/gho-release" sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook verify release_url run" "${status}" 0
  check_has "hook verify output carries release_url" "${WORK}/gho-release" "release_url=https://r1.example.com"
}

step_declares_promote_inputs_and_output() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d["inputs"]
print("base-sha=" + str("base-sha" in i))
print("target-url=" + str("target-url" in i))
for s in d["runs"]["steps"]:
    if s.get("id") == "hook":
        e = s.get("env", {})
        print("BASE_SHA=" + str(e.get("BASE_SHA", "MISSING")))
        print("TARGET_URL=" + str(e.get("TARGET_URL", "MISSING")))
print("release_url=" + str(d.get("outputs", {}).get("release_url", {}).get("value", "MISSING")))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  printf '%s\n' "${got}" > "${WORK}/step-promote"
  # assert
  check_has "step declares base-sha input" "${WORK}/step-promote" "base-sha=True"
  check_has "step declares target-url input" "${WORK}/step-promote" "target-url=True"
  check_has "step exports BASE_SHA to the hook" "${WORK}/step-promote" 'BASE_SHA=${{ inputs.base-sha }}'
  check_has "step exports TARGET_URL to the hook" "${WORK}/step-promote" 'TARGET_URL=${{ inputs.target-url }}'
  check_has "step exposes release_url output" "${WORK}/step-promote" 'release_url=${{ steps.hook.outputs.release_url }}'
}

hook_receives_previous_tag() {
  # arrange
  m="$(mkmodule hook-previous)"
  printf '#!/bin/sh\necho "prev=${PREVIOUS_TAG}"\n' > "${m}/ci/deploy/deployment.sh"
  # act
  status=0
  (cd "${m}" && env STEP=deployment PREVIOUS_TAG=core.20260101.1 sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook previous tag run" "${status}" 0
  check_has "hook script receives PREVIOUS_TAG" "${WORK}/out" "prev=core.20260101.1"
}

hook_runs_script
hook_runs_non_executable
hook_runs_executable
hook_propagates_exit
hook_exports_cache_dir
hook_local_cache_dir
hook_local_cache_missing_dir
hook_local_cache_diff_only
hook_cache_env_table_file
hook_cache_env_exports_all
hook_cache_env_local_cache
hook_cache_env_keeps_defined
hook_cache_env_checks_steps
hook_cache_env_diff_only
hook_cache_env_skips_deploy
hook_missing_script
TAG="${ROOT}/actions/tag/tag.sh"
TAG_ZONE="America/Sao_Paulo"
TAG_DAY="$(TZ="${TAG_ZONE}" date +%Y-%m-%d)"

tag_repo() {
  t="$(new_dir "tag-${1}")"
  git init -q --bare "${t}/origin.git"
  git init -q "${t}/work"
  (
    cd "${t}/work" || exit 1
    git config user.email fixture@example.com
    git config user.name fixture
    git config commit.gpgsign false
    git config tag.gpgsign false
    git commit -q --allow-empty -m base
    git remote add origin "${t}/origin.git"
  )
  echo "${t}"
}

tag_run() {
  : > "${1}/out"
  : > "${1}/gh"
  tag_status=0
  (cd "${1}/work" && env PREFIX=core ZONE="${TAG_ZONE}" GITHUB_OUTPUT="${1}/gh" sh "${TAG}") >"${1}/out" 2>"${1}/err" || tag_status=$?
}

tag_expect() {
  got="$(cat "${1}/out")"
  if [ "${tag_status}" -eq 0 ] && [ "${got}" = "${2}" ]; then ok "${3}"; else ko "${3}: status ${tag_status}, expected '${2}', got '${got}'"; fi
}

tag_build_local_reserves() {
  # arrange
  t="$(tag_repo build-local)"
  (cd "${t}/work" && git tag "build/core.${TAG_DAY}.001")
  # act
  tag_run "${t}"
  # assert
  tag_expect "${t}" "core.${TAG_DAY}.002" "tag skips a number reserved by a local build tag"
  check_has "tag output omits build prefix" "${t}/gh" "tag=core.${TAG_DAY}.002"
  check_lacks "tag output has no build/ in stdout" "${t}/out" "build/"
  check_lacks "tag output has no build/ in GITHUB_OUTPUT" "${t}/gh" "build/"
}

tag_build_remote_reserves() {
  # arrange
  t="$(tag_repo build-remote)"
  (cd "${t}/work" && git tag "build/core.${TAG_DAY}.001" && git push -q origin "refs/tags/build/core.${TAG_DAY}.001" && git tag -d "build/core.${TAG_DAY}.001" >/dev/null)
  # act
  tag_run "${t}"
  # assert
  tag_expect "${t}" "core.${TAG_DAY}.002" "tag skips a number reserved by a remote-only build tag"
}

tag_build_remote_loop_skips() {
  # arrange
  t="$(tag_repo build-loop)"
  (cd "${t}/work" && for n in 001 002 003; do git tag "build/core.${TAG_DAY}.${n}" && git push -q origin "refs/tags/build/core.${TAG_DAY}.${n}" && git tag -d "build/core.${TAG_DAY}.${n}" >/dev/null; done)
  # act
  tag_run "${t}"
  # assert
  tag_expect "${t}" "core.${TAG_DAY}.004" "tag skips consecutive remote-only build tags"
}

tag_release_and_build_max() {
  # arrange
  t="$(tag_repo mixed)"
  (cd "${t}/work" && git tag "core.${TAG_DAY}.002" && git tag "build/core.${TAG_DAY}.005")
  # act
  tag_run "${t}"
  # assert
  tag_expect "${t}" "core.${TAG_DAY}.006" "tag takes the highest of releases and build tags"
}

tag_release_only() {
  # arrange
  t="$(tag_repo release-only)"
  (cd "${t}/work" && git tag "core.${TAG_DAY}.001")
  # act
  tag_run "${t}"
  # assert
  tag_expect "${t}" "core.${TAG_DAY}.002" "tag still counts plain release tags"
}

tag_fresh_day() {
  # arrange
  t="$(tag_repo fresh)"
  # act
  tag_run "${t}"
  # assert
  tag_expect "${t}" "core.${TAG_DAY}.001" "tag starts at 001"
}

tag_other_prefix_ignored() {
  # arrange
  t="$(tag_repo other-prefix)"
  (cd "${t}/work" && git tag "build/gateway.${TAG_DAY}.007")
  # act
  tag_run "${t}"
  # assert
  tag_expect "${t}" "core.${TAG_DAY}.001" "tag ignores build tags of other modules"
}

tag_four_digits() {
  # arrange
  t="$(tag_repo four-digits)"
  (cd "${t}/work" && git tag "build/core.${TAG_DAY}.0999")
  # act
  tag_run "${t}"
  # assert
  tag_expect "${t}" "core.${TAG_DAY}.1000" "tag rolls 0999 to 1000 on build tags"
}

tag_remote_run() {
  : > "${1}/out"
  : > "${1}/gh"
  : > "${1}/err"
  tag_status=0
  (cd "${1}/work" && env PREFIX=core ZONE="${TAG_ZONE}" TAG_REMOTE="${2}" GITHUB_OUTPUT="${1}/gh" sh "${TAG}") >"${1}/out" 2>"${1}/err" || tag_status=$?
}

tag_remote_override() {
  # arrange
  t="$(tag_repo remote-override)"
  git init -q --bare "${t}/other.git"
  (cd "${t}/work" && git tag "build/core.${TAG_DAY}.001" && git push -q "${t}/other.git" "refs/tags/build/core.${TAG_DAY}.001" && git tag -d "build/core.${TAG_DAY}.001" >/dev/null)
  # act
  tag_remote_run "${t}" "${t}/other.git"
  # assert
  tag_expect "${t}" "core.${TAG_DAY}.002" "tag skips a name taken on TAG_REMOTE but free on origin"
}

tag_remote_override_ignores_origin() {
  # arrange
  t="$(tag_repo remote-ignores-origin)"
  git init -q --bare "${t}/other.git"
  (cd "${t}/work" && git tag "build/core.${TAG_DAY}.001" && git push -q origin "refs/tags/build/core.${TAG_DAY}.001" && git tag -d "build/core.${TAG_DAY}.001" >/dev/null)
  # act
  tag_remote_run "${t}" "${t}/other.git"
  # assert
  tag_expect "${t}" "core.${TAG_DAY}.001" "tag with TAG_REMOTE does not consult origin"
}

tag_remote_invalid_fails() {
  # arrange
  t="$(tag_repo remote-invalid)"
  # act
  tag_remote_run "${t}" "${t}/does-not-exist.git"
  # assert
  check_nonzero "tag fails when the remote cannot be listed" "${tag_status}"
  check_has "tag reports the listing failure" "${t}/out" "could not list the tags of the remote"
  check_lacks "tag does not fall back to .001 on a broken remote" "${t}/out" "core.${TAG_DAY}.001"
  check_lacks "tag writes no output on a broken remote" "${t}/gh" "tag="
}

target_declares_reuse_output() {
  # arrange
  got="$(python3 -I -c 'import sys, yaml
a = yaml.safe_load(open(sys.argv[1]))
print("reuse=" + str(a["outputs"].get("reuse", {}).get("value")))' "${ROOT}/actions/target/action.yml" 2>/dev/null)"
  # assert
  case "${got}" in *'reuse=${{ steps.target.outputs.reuse }}'*) ok "target action declares the reuse output";; *) ko "target action declares the reuse output: '${got}'";; esac
}

RESOLVE="${ROOT}/actions/resolve/resolve.py"

resolve_gh() {
  mkdir -p "${1}/bin"
  cat > "${1}/bin/gh" <<'GH'
#!/bin/sh
echo "$2" >> "${GH_CALLS}"
case "$2" in
  *"/statuses"*) echo '[{"state":"success"}]' ;;
  *"&page=1") python3 -I -c 'import json
print(json.dumps([{"id": 1000 + i, "payload": {"module": "other", "tag": "other.%d" % i}} for i in range(100)]))' ;;
  *"&page=2") echo '[{"id":7,"payload":{"module":"core","tag":"core.2026-11-21.001"}}]' ;;
  *) echo '[]' ;;
esac
GH
  chmod 755 "${1}/bin/gh"
}

resolve_run() {
  : > "${1}/out"
  : > "${1}/calls"
  resolve_status=0
  PATH="${1}/bin:${PATH}" GH_CALLS="${1}/calls" GITHUB_OUTPUT="${1}/out" GITHUB_REPOSITORY=o/r GH_TOKEN=t \
    INPUT_ENVIRONMENT=staging INPUT_MODULE="${2}" INPUT_TAG="${3}" python3 -I "${RESOLVE}" >"${1}/log" 2>&1 || resolve_status=$?
}

resolve_paginates() {
  # arrange
  t="$(new_dir resolve-pages)"
  resolve_gh "${t}"
  # act
  resolve_run "${t}" core core.2026-11-21.001
  # assert
  check_status "resolve finds a tag beyond the first page" "${resolve_status}" 0
  check_has "resolve outputs the tag from page 2" "${t}/out" "tag=core.2026-11-21.001"
  check_has "resolve asked for page 2" "${t}/calls" "&page=2"
}

resolve_first_page_wins() {
  # arrange
  t="$(new_dir resolve-first)"
  mkdir -p "${t}/bin"
  cat > "${t}/bin/gh" <<'GH'
#!/bin/sh
echo "$2" >> "${GH_CALLS}"
case "$2" in
  *"/statuses"*) echo '[{"state":"success"}]' ;;
  *"&page=1") python3 -I -c 'import json
rows = [{"id": 1000 + i, "payload": {"module": "other", "tag": "other.%d" % i}} for i in range(99)]
rows.insert(3, {"id": 9, "payload": {"module": "core", "tag": "core.2026-11-21.005"}})
print(json.dumps(rows))' ;;
  *) echo '[{"id":7,"payload":{"module":"core","tag":"core.2026-11-21.001"}}]' ;;
esac
GH
  chmod 755 "${t}/bin/gh"
  # act
  resolve_run "${t}" core ""
  # assert
  check_status "resolve without tag succeeds" "${resolve_status}" 0
  check_has "resolve returns the newest green on page 1" "${t}/out" "tag=core.2026-11-21.005"
  check_lacks "resolve does not ask for page 2 once found" "${t}/calls" "&page=2"
}

STAMP="${ROOT}/actions/stamp/stamp.sh"
STAMP_ACTION="${ROOT}/actions/stamp/action.yml"
STAMP_REPO="owner/repo"
STAMP_URL="https://x-access-token:tok@github.com/${STAMP_REPO}.git"

stamp_repo() {
  t="$(new_dir "stamp-${1}")"
  git init -q --bare "${t}/origin.git"
  git init -q "${t}/work"
  (
    cd "${t}/work" || exit 1
    git config user.email fixture@example.com
    git config user.name fixture
    git config commit.gpgsign false
    git config tag.gpgsign false
    git checkout -q -b main
    mkdir -p .github/workflows
    echo "on: push" > .github/workflows/a.yml
    git add .github
    git commit -q -m base
    git remote add origin "${t}/origin.git"
    git config "url.${t}/origin.git.insteadOf" "${STAMP_URL}"
    git push -q origin main
    git tag "build/core.2026-01-01.001"
    git push -q origin "refs/tags/build/core.2026-01-01.001"
  )
  mkdir -p "${t}/bin"
  cat > "${t}/bin/gh" <<'GH'
#!/bin/sh
echo "$*" >> "${FAKE_DIR}/gh.args"
case "$1 $2" in
  "run list") cat "${FAKE_DIR}/runs" 2>/dev/null; exit 0;;
  "workflow run") if [ "$3" = "deploy.yml" ] && [ -f "${FAKE_DIR}/deploy.fail" ]; then exit 1; fi; exit 0;;
esac
exit 0
GH
  chmod +x "${t}/bin/gh"
  : > "${t}/gh.args"
  : > "${t}/gh"
  echo "${t}"
}

stamp_drift_workflows() {
  (
    cd "${1}/work" || exit 1
    echo "on: pull_request" > .github/workflows/a.yml
    git commit -q -am "change workflow"
  )
  mkdir -p "${1}/origin.git/hooks"
  cat > "${1}/origin.git/hooks/pre-receive" <<'HOOK'
#!/bin/sh
while read -r old new ref; do
  case "${ref}" in refs/tags/*) ;; *) continue;; esac
  if [ "${new}" = "0000000000000000000000000000000000000000" ]; then continue; fi
  a="$(git rev-parse "${new}^{commit}:.github/workflows")"
  b="$(git rev-parse "refs/heads/main:.github/workflows")"
  if [ "${a}" != "${b}" ]; then
    echo "refusing to allow a GitHub App to create or update workflow \`.github/workflows/a.yml\` without \`workflows\` permission" >&2
    exit 1
  fi
done
HOOK
  chmod +x "${1}/origin.git/hooks/pre-receive"
}

stamp_refuse_release_tag() {
  mkdir -p "${1}/origin.git/hooks"
  cat > "${1}/origin.git/hooks/pre-receive" <<'HOOK'
#!/bin/sh
while read -r old new ref; do
  case "${ref}" in refs/tags/core.*) echo "denied by policy" >&2; exit 1;; esac
done
HOOK
  chmod +x "${1}/origin.git/hooks/pre-receive"
}

stamp_lines() {
  grep -cxF -- "${2}" "${1}/gh.args" 2>/dev/null || true
}

stamp_refuse_deletes() {
  mkdir -p "${1}/origin.git/hooks"
  cat > "${1}/origin.git/hooks/pre-receive" <<'HOOK'
#!/bin/sh
while read -r old new ref; do
  if [ "${new}" = "0000000000000000000000000000000000000000" ]; then exit 1; fi
done
HOOK
  chmod +x "${1}/origin.git/hooks/pre-receive"
}

stamp_run() {
  stamp_status=0
  (cd "${1}/work" && env PATH="${1}/bin:${PATH}" FAKE_DIR="${1}" GITHUB_OUTPUT="${1}/gh" TAG_INPUT="core.2026-01-01.001" GH_TOKEN="${STAMP_TOKEN-tok}" HEAL_BASE="${STAMP_BASE-}" GITHUB_REPOSITORY="${STAMP_REPO}" COMMIT="${STAMP_COMMIT-$(git rev-parse HEAD)}" ${2:+BUILD_TAG="${2}"} sh "${STAMP}") >"${1}/out" 2>"${1}/err" || stamp_status=$?
}

stamp_remote_has() {
  git -C "${1}/origin.git" show-ref --verify --quiet "refs/tags/${2}"
}

stamp_deletes_build_tag() {
  # arrange
  t="$(stamp_repo delete)"
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  # assert
  check_status "stamp with BUILD_TAG exits 0" "${stamp_status}" 0
  if stamp_remote_has "${t}" "core.2026-01-01.001"; then ok "stamp pushes the release tag"; else ko "stamp pushes the release tag"; fi
  if stamp_remote_has "${t}" "build/core.2026-01-01.001"; then ko "stamp deletes the build tag on the remote"; else ok "stamp deletes the build tag on the remote"; fi
  check_has "stamp reports the deleted build tag" "${t}/out" "deleted build/core.2026-01-01.001"
}

stamp_without_build_tag_keeps_it() {
  # arrange
  t="$(stamp_repo keep)"
  # act
  stamp_run "${t}"
  # assert
  check_status "stamp without BUILD_TAG exits 0" "${stamp_status}" 0
  if stamp_remote_has "${t}" "core.2026-01-01.001"; then ok "stamp without BUILD_TAG pushes the release tag"; else ko "stamp without BUILD_TAG pushes the release tag"; fi
  if stamp_remote_has "${t}" "build/core.2026-01-01.001"; then ok "stamp without BUILD_TAG leaves the build tag"; else ko "stamp without BUILD_TAG leaves the build tag"; fi
}

stamp_empty_build_tag_keeps_it() {
  # arrange
  t="$(stamp_repo empty)"
  # act
  stamp_status=0
  (cd "${t}/work" && env PATH="${t}/bin:${PATH}" FAKE_DIR="${t}" GITHUB_OUTPUT="${t}/gh" TAG_INPUT="core.2026-01-01.001" GH_TOKEN=tok BUILD_TAG="" GITHUB_REPOSITORY="${STAMP_REPO}" COMMIT="$(git rev-parse HEAD)" sh "${STAMP}") >"${t}/out" 2>"${t}/err" || stamp_status=$?
  # assert
  check_status "stamp with empty BUILD_TAG exits 0" "${stamp_status}" 0
  if stamp_remote_has "${t}" "build/core.2026-01-01.001"; then ok "stamp with empty BUILD_TAG leaves the build tag"; else ko "stamp with empty BUILD_TAG leaves the build tag"; fi
}

stamp_delete_failure_warns() {
  # arrange
  t="$(stamp_repo warn)"
  stamp_refuse_deletes "${t}"
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  # assert
  check_status "stamp exits 0 when the build tag cannot be deleted" "${stamp_status}" 0
  check_has "stamp warns when the build tag cannot be deleted" "${t}/out" "::warning::could not delete build/core.2026-01-01.001"
  if stamp_remote_has "${t}" "core.2026-01-01.001"; then ok "stamp keeps the release tag when the delete fails"; else ko "stamp keeps the release tag when the delete fails"; fi
  check_lacks "stamp delete failure is not an error" "${t}/out" "::error::"
}

stamp_publishes_the_commit_not_head() {
  # arrange
  t="$(stamp_repo commit)"
  want="$(git -C "${t}/work" rev-parse HEAD)"
  git -C "${t}/work" commit -q --allow-empty -m "made by the build hook"
  STAMP_COMMIT="${want}"
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  unset STAMP_COMMIT
  # assert
  check_status "stamp with HEAD past COMMIT exits 0" "${stamp_status}" 0
  got="$(git -C "${t}/origin.git" rev-parse "refs/tags/core.2026-01-01.001^{commit}" 2>/dev/null || true)"
  if [ "${got}" = "${want}" ]; then ok "stamp publishes COMMIT, not HEAD"; else ko "stamp publishes COMMIT, not HEAD: '${got}' != '${want}'"; fi
}

stamp_refuses_a_bad_commit() {
  # arrange
  t="$(stamp_repo badcommit)"
  for bad in "" HEAD abc123; do
    STAMP_COMMIT="${bad}"
    # act
    stamp_run "${t}" "build/core.2026-01-01.001"
    unset STAMP_COMMIT
    # assert
    check_status "stamp with COMMIT '${bad}' exits 1" "${stamp_status}" 1
    check_has "stamp with COMMIT '${bad}' names COMMIT" "${t}/out" "::error::COMMIT"
  done
  if stamp_remote_has "${t}" "core.2026-01-01.001"; then ko "stamp publishes nothing without a commit"; else ok "stamp publishes nothing without a commit"; fi
}

stamp_runs_no_local_hook() {
  # arrange
  t="$(stamp_repo hooks)"
  for hook in pre-push reference-transaction; do
    printf '#!/bin/sh\ntouch "%s/ran-%s"\n' "${t}" "${hook}" > "${t}/work/.git/hooks/${hook}"
    chmod +x "${t}/work/.git/hooks/${hook}"
  done
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  # assert
  check_status "stamp with planted git hooks exits 0" "${stamp_status}" 0
  for hook in pre-push reference-transaction; do
    if [ -e "${t}/ran-${hook}" ]; then ko "stamp does not run a planted ${hook}"; else ok "stamp does not run a planted ${hook}"; fi
  done
}

stamp_writes_no_token_to_the_config() {
  # arrange
  t="$(stamp_repo config)"
  want="$(git -C "${t}/work" config --get remote.origin.url)"
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  # assert
  check_status "stamp leaves the origin url alone" "${stamp_status}" 0
  got="$(git -C "${t}/work" config --get remote.origin.url)"
  if [ "${got}" = "${want}" ]; then ok "stamp writes no token to .git/config"; else ko "stamp writes no token to .git/config: ${got}"; fi
}

stamp_action_requires_commit() {
  # arrange
  got="$(python3 -I -c 'import sys, yaml
a = yaml.safe_load(open(sys.argv[1]))
print("required=" + str(a["inputs"].get("commit", {}).get("required")))
print("env=" + str(a["runs"]["steps"][0]["env"].get("COMMIT")))' "${STAMP_ACTION}" 2>/dev/null)"
  # assert
  case "${got}" in *"required=True"*'env=${{ inputs.commit }}'*) ok "stamp action requires commit";; *) ko "stamp action requires commit: '${got}'";; esac
}

stamp_action_declares_build_tag() {
  # arrange
  got="$(python3 -I -c 'import sys, yaml
a = yaml.safe_load(open(sys.argv[1]))
i = a["inputs"].get("build_tag")
print("MISSING" if i is None else "required=" + str(i.get("required", False)))
s = a["runs"]["steps"][0]["env"]
print("env=" + str(s.get("BUILD_TAG")))' "${STAMP_ACTION}" 2>/dev/null)"
  # assert
  case "${got}" in *"required=False"*) ok "stamp action declares build_tag as optional";; *) ko "stamp action declares build_tag as optional: '${got}'";; esac
  case "${got}" in *'env=${{ inputs.build_tag }}'*) ok "stamp action passes build_tag to BUILD_TAG";; *) ko "stamp action passes build_tag to BUILD_TAG: '${got}'";; esac
}

stamp_dispatches_deploy_once() {
  # arrange
  t="$(stamp_repo deploy)"
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  # assert
  check_status "stamp release exits 0" "${stamp_status}" 0
  check_status "stamp dispatches deploy.yml on the tag once" "$(stamp_lines "${t}" "workflow run deploy.yml --ref core.2026-01-01.001")" 1
  check_has "stamp reports released=true" "${t}/gh" "released=true"
  if stamp_remote_has "${t}" "build/core.2026-01-01.001"; then ko "stamp deletes the build tag after dispatching"; else ok "stamp deletes the build tag after dispatching"; fi
  check_status "stamp does not dispatch the heal workflow on success" "$(grep -c 'workflow run main.yml' "${t}/gh.args" || true)" 0
}

stamp_forces_existing_release_tag() {
  # arrange
  t="$(stamp_repo force)"
  (cd "${t}/work" && git tag core.2026-01-01.001 && git push -q origin refs/tags/core.2026-01-01.001 && git commit -q --allow-empty -m next)
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  # assert
  check_status "stamp re-run exits 0" "${stamp_status}" 0
  want="$(git -C "${t}/work" rev-parse HEAD)"
  got="$(git -C "${t}/origin.git" rev-parse "refs/tags/core.2026-01-01.001^{commit}" 2>/dev/null || true)"
  if [ "${got}" = "${want}" ]; then ok "stamp force-pushes the release tag to HEAD"; else ko "stamp force-pushes the release tag to HEAD: '${got}' != '${want}'"; fi
}

stamp_rerun_with_existing_deploy_run_skips_dispatch() {
  # arrange
  t="$(stamp_repo rerun)"
  echo '[{"status":"in_progress","conclusion":""}]' > "${t}/runs"
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  # assert
  check_status "stamp with an existing deploy run exits 0" "${stamp_status}" 0
  check_has "stamp looks up the deploy runs of the tag" "${t}/gh.args" "run list --workflow deploy.yml --branch core.2026-01-01.001"
  check_status "stamp does not dispatch deploy.yml again" "$(grep -c 'workflow run deploy.yml' "${t}/gh.args" || true)" 0
  check_has "stamp notices the existing deploy run" "${t}/out" "::notice::"
  check_has "stamp still reports released=true on re-run" "${t}/gh" "released=true"
}

stamp_rerun_with_only_cancelled_runs_dispatches() {
  # arrange
  t="$(stamp_repo cancelled)"
  echo '[{"status":"completed","conclusion":"cancelled"}]' > "${t}/runs"
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  # assert
  check_status "stamp with only cancelled runs exits 0" "${stamp_status}" 0
  check_status "stamp dispatches deploy.yml when every run was cancelled" "$(stamp_lines "${t}" "workflow run deploy.yml --ref core.2026-01-01.001")" 1
  check_has "stamp reports released=true after cancelled runs" "${t}/gh" "released=true"
}

stamp_workflow_refusal_dispatches_heal() {
  # arrange
  t="$(stamp_repo heal)"
  stamp_drift_workflows "${t}"
  STAMP_BASE="abc123"
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  unset STAMP_BASE
  # assert
  check_status "stamp exits 0 when workflows are refused" "${stamp_status}" 0
  check_status "stamp dispatches the heal workflow once with base" "$(stamp_lines "${t}" "workflow run main.yml --ref main -f base=abc123")" 1
  check_status "stamp does not dispatch the deploy" "$(grep -c 'workflow run deploy.yml' "${t}/gh.args" || true)" 0
  check_has "stamp reports released=false" "${t}/gh" "released=false"
  check_has "stamp notices superseded" "${t}/out" "superseded"
  check_lacks "stamp workflow refusal is not an error" "${t}/out" "::error::"
  if stamp_remote_has "${t}" "build/core.2026-01-01.001"; then ko "stamp deletes the build tag when superseded"; else ok "stamp deletes the build tag when superseded"; fi
  if stamp_remote_has "${t}" "core.2026-01-01.001"; then ko "stamp leaves no release tag when superseded"; else ok "stamp leaves no release tag when superseded"; fi
}

stamp_workflow_refusal_without_base_omits_it() {
  # arrange
  t="$(stamp_repo healnobase)"
  stamp_drift_workflows "${t}"
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  # assert
  check_status "stamp without base exits 0 when workflows are refused" "${stamp_status}" 0
  check_status "stamp dispatches the heal workflow without -f base" "$(stamp_lines "${t}" "workflow run main.yml --ref main")" 1
}

stamp_other_push_refusal_fails() {
  # arrange
  t="$(stamp_repo refuse)"
  stamp_refuse_release_tag "${t}"
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  # assert
  check_status "stamp exits 1 on another push refusal" "${stamp_status}" 1
  check_has "stamp names the tag it could not push" "${t}/out" "could not push core.2026-01-01.001"
  check_has "stamp reports the push refusal as an error" "${t}/out" "::error::"
  check_lacks "stamp no longer blames the workflow scope" "${t}/out" "workflow' scope"
  check_status "stamp does not dispatch anything" "$(grep -c 'workflow run' "${t}/gh.args" || true)" 0
  if stamp_remote_has "${t}" "build/core.2026-01-01.001"; then ok "stamp keeps the build tag when the push fails"; else ko "stamp keeps the build tag when the push fails"; fi
}

stamp_deploy_dispatch_failure_fails() {
  # arrange
  t="$(stamp_repo dispatchfail)"
  : > "${t}/deploy.fail"
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  # assert
  check_status "stamp exits 1 when the deploy dispatch fails" "${stamp_status}" 1
  check_has "stamp reports the deploy dispatch failure" "${t}/out" "::error::could not start deploy.yml for core.2026-01-01.001"
  check_lacks "stamp does not claim a release on dispatch failure" "${t}/gh" "released=true"
}

stamp_missing_token_fails() {
  # arrange
  t="$(stamp_repo notoken)"
  STAMP_TOKEN=""
  # act
  stamp_run "${t}" "build/core.2026-01-01.001"
  unset STAMP_TOKEN
  # assert
  check_status "stamp without GH_TOKEN exits 1" "${stamp_status}" 1
  check_has "stamp names the missing GH_TOKEN" "${t}/out" "::error::missing token: GH_TOKEN is not set"
  check_status "stamp without token dispatches nothing" "$(grep -c 'workflow run' "${t}/gh.args" || true)" 0
}

stamp_action_reads_github_token() {
  # arrange
  got="$(python3 -I -c 'import sys, yaml
a = yaml.safe_load(open(sys.argv[1]))
e = a["runs"]["steps"][0]["env"]
print("gh_token=" + str(e.get("GH_TOKEN")))
print("legacy=" + str("GH_PIPELINES_TOKEN" in e))' "${STAMP_ACTION}" 2>/dev/null)"
  # assert
  case "${got}" in *'gh_token=${{ inputs.token }}'*) ok "stamp action passes token to GH_TOKEN";; *) ko "stamp action passes token to GH_TOKEN: '${got}'";; esac
  case "${got}" in *"legacy=False"*) ok "stamp action no longer sets GH_PIPELINES_TOKEN";; *) ko "stamp action no longer sets GH_PIPELINES_TOKEN: '${got}'";; esac
}

BUILD_WORKFLOW="${ROOT}/.github/workflows/build.yml"

build_dump() {
  python3 -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
j = d["jobs"]
print("jobs=" + " ".join(j))
print("inputs=" + " ".join(sorted(d.get("on", d.get(True))["workflow_call"]["inputs"])))
for n, v in j.items():
    needs = v.get("needs")
    needs = [needs] if isinstance(needs, str) else sorted(needs or [])
    print(n + "_name=" + str(v.get("name")))
    print(n + "_needs=" + " ".join(needs))
    print(n + "_if=" + str(v.get("if")))
    print(n + "_timeout=" + str(v.get("timeout-minutes")))
    p = v.get("permissions")
    print(n + "_perms=" + ("MISSING" if p is None else " ".join(k + "=" + str(x) for k, x in sorted(p.items()))))
    print(n + "_environment=" + str("environment" in v))
    print(n + "_matrix=" + str("matrix" in (v.get("strategy") or {})))
    print(n + "_steps=" + " ".join(str(s.get("name")) for s in v.get("steps", [])))
    for s in v.get("steps", []):
        key = n + "_" + str(s.get("name"))
        print(key + "_if=" + str(s.get("if")))
        print(key + "_step_timeout=" + str(s.get("timeout-minutes")))
        for k, x in sorted((s.get("with") or {}).items()):
            print(key + "_with_" + k + "=" + str(x))
    for k, x in sorted((v.get("with") or {}).items()):
        print(n + "_with_" + k + "=" + str(x))
for k, x in sorted(j["prepare"]["outputs"].items()):
    print("output_" + k + "=" + str(x))' "${BUILD_WORKFLOW}" > "${WORK}/build-dump" 2>/dev/null || true
}

build_has() {
  if grep -qxF -- "${2}" "${WORK}/build-dump"; then ok "build ${1}"; else ko "build ${1}: '${2}' not in: $(grep -- "^${2%%=*}=" "${WORK}/build-dump")"; fi
}

build_three_jobs() {
  # arrange
  build_dump
  # assert
  build_has "has prepare, checks and image" "jobs=prepare checks image"
  build_has "takes only runners" "inputs=runners"
  build_has "prepare has no needs" "prepare_needs="
  build_has "checks needs prepare" "checks_needs=prepare"
  build_has "checks runs only without proof" "checks_if=\${{ needs.prepare.outputs.checks == 'true' }}"
  build_has "image needs prepare and checks" "image_needs=checks prepare"
  build_has "image runs after green or skipped checks" "image_if=\${{ !cancelled() && needs.prepare.result == 'success' && (needs.checks.result == 'success' || needs.checks.result == 'skipped') }}"
  build_has "prepare timeout" "prepare_timeout=10"
  build_has "image timeout" "image_timeout=40"
  for j in prepare checks image; do
    build_has "${j} has no environment" "${j}_environment=False"
    build_has "${j} has no matrix" "${j}_matrix=False"
  done
  if [ ! -e "${ROOT}/actions/platform-publish" ] && [ ! -e "${ROOT}/actions/platform-deploy" ]; then ok "platform-publish and platform-deploy actions are gone"; else ko "platform-publish and platform-deploy actions are gone"; fi
}

build_prepare_job() {
  # arrange
  build_dump
  # assert
  build_has "prepare steps" "prepare_steps=checkout conform target code infra"
  build_has "prepare only reads" "prepare_perms=checks=read contents=read pull-requests=read"
  build_has "prepare checkout keeps no credential" "prepare_checkout_with_persist-credentials=False"
  build_has "prepare checkout has the history" "prepare_checkout_with_fetch-depth=0"
  build_has "code reuse condition" "prepare_code_if=steps.target.outputs.reuse == 'true' && steps.target.outputs.code == 'true'"
  build_has "infra reuse condition" "prepare_infra_if=steps.target.outputs.reuse == 'true' && steps.target.outputs.infra == 'true'"
  build_has "code reuse asks lint, audit and test" "prepare_code_with_steps=lint,audit,test"
  build_has "infra reuse asks plan" "prepare_infra_with_steps=plan"
  for side in code infra; do
    build_has "${side} reuse prefix is the module" "prepare_${side}_with_check_prefix=\${{ steps.target.outputs.module }}"
    build_has "${side} reuse reads from the last release" "prepare_${side}_with_base=\${{ steps.target.outputs.base }}"
    build_has "${side} reuse looks at its side" "prepare_${side}_with_side_dir=\${{ steps.target.outputs.${side}_dir }}"
  done
  for check in lint audit test; do
    build_has "skip_${check} is the proof or false" "output_skip_${check}=\${{ steps.code.outputs.${check} || 'false' }}"
    build_has "checks skips ${check}" "checks_with_skip_${check}=\${{ needs.prepare.outputs.skip_${check} }}"
  done
  build_has "skip_plan is the proof or false" "output_skip_plan=\${{ steps.infra.outputs.plan || 'false' }}"
  build_has "checks are needed when a changed side has no proof" "output_checks=\${{ (steps.target.outputs.code == 'true' && steps.code.outputs.reuse != 'true') || (steps.target.outputs.infra == 'true' && steps.infra.outputs.reuse != 'true') }}"
  build_has "commit comes from target" "output_commit=\${{ steps.target.outputs.commit }}"
}

build_image_job() {
  # arrange
  build_dump
  # assert
  build_has "image steps" "image_steps=checkout image release"
  build_has "image permissions" "image_perms=actions=write contents=write id-token=write"
  build_has "image checkout keeps no credential" "image_checkout_with_persist-credentials=False"
  build_has "image hook is build" "image_image_with_step=build"
  build_has "image hook runs the code side" "image_image_with_side=code"
  build_has "image hook timeout" "image_image_step_timeout=30"
  build_has "image hook scrubs the toolchain token" "image_image_with_scrub-token=true"
  build_has "release publishes the commit of prepare" "image_release_with_commit=\${{ needs.prepare.outputs.commit }}"
  build_has "release tag" "image_release_with_tag=\${{ needs.prepare.outputs.tag }}"
  build_has "release drops the build tag" "image_release_with_build_tag=build/\${{ needs.prepare.outputs.tag }}"
  build_has "release base" "image_release_with_base=\${{ needs.prepare.outputs.base }}"
  build_has "release gets the token" "image_release_with_token=\${{ github.token }}"
  if [ "$(grep -c '^image_.*github\.token' "${WORK}/build-dump")" -eq 1 ]; then ok "only the release step of image gets the token"; else ko "only the release step of image gets the token"; fi
}

step_scrubs_the_toolchain_token() {
  scrub="${ROOT}/actions/step/scrub.sh"
  env_file="${WORK}/scrub-env"
  # act and assert: the run token is dropped, a token of the project is kept
  : > "${env_file}"
  TOKEN=run MISE_GITHUB_TOKEN=run GITHUB_ENV="${env_file}" sh "${scrub}"
  if grep -qxF 'MISE_GITHUB_TOKEN=' "${env_file}"; then ok "scrub empties the run token"; else ko "scrub empties the run token: $(cat "${env_file}")"; fi
  : > "${env_file}"
  TOKEN=run MISE_GITHUB_TOKEN=own GITHUB_ENV="${env_file}" sh "${scrub}"
  if [ ! -s "${env_file}" ]; then ok "scrub keeps a token the project set"; else ko "scrub keeps a token the project set: $(cat "${env_file}")"; fi
  : > "${env_file}"
  env -u MISE_GITHUB_TOKEN TOKEN=run GITHUB_ENV="${env_file}" sh "${scrub}"
  if [ ! -s "${env_file}" ]; then ok "scrub does nothing without a toolchain token"; else ko "scrub does nothing without a toolchain token"; fi
}

WORKERS="${ROOT}/actions/step/workers.py"
PROMOTE_WORKFLOW="${ROOT}/.github/workflows/promote.yml"

workers_case() {
  # arrange
  t="$(new_dir "workers-${1}")"
  printf '%s\n' "${2}" > "${t}/modules.json"
  # act
  wstatus=0
  python3 -I "${WORKERS}" --registry "${t}/modules.json" --module core >"${t}/out" 2>"${t}/err" || wstatus=$?
  # assert
  got="$(cat "${t}/out" 2>/dev/null)"
  if [ "${wstatus}" -eq 0 ] && [ "${got}" = "${3}" ]; then ok "workers ${1} prints ${3}"; else ko "workers ${1}: expected ${3}, got '${got}' status=${wstatus}"; fi
}

workers_values() {
  workers_case one '{"modules":{"core":{"code":{"test_workers":1}}}}' 1
  workers_case eight '{"modules":{"core":{"code":{"test_workers":8}}}}' 8
  workers_case absent-key '{"modules":{"core":{"code":{}}}}' 4
  workers_case absent-code '{"modules":{"core":{}}}' 4
  workers_case unknown-module '{"modules":{"other":{"code":{"test_workers":8}}}}' 4
}

workers_registry_missing() {
  # arrange
  t="$(new_dir workers-missing)"
  # act
  wstatus=0
  python3 -I "${WORKERS}" --registry "${t}/absent.json" --module core >"${t}/out" 2>"${t}/err" || wstatus=$?
  # assert
  check_status "workers with a missing registry exits 0" "${wstatus}" 0
  if [ "$(cat "${t}/out" 2>/dev/null)" = "4" ]; then ok "workers with a missing registry prints exactly 4"; else ko "workers with a missing registry prints exactly 4: '$(cat "${t}/out" 2>/dev/null)'"; fi
  if grep -q '^::warning::' "${t}/err" 2>/dev/null; then ok "workers with a missing registry warns on stderr"; else ko "workers with a missing registry warns on stderr"; fi
}

step_wires_workers() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
steps = d["runs"]["steps"]
w = [s for s in steps if s.get("name") == "workers"]
h = [s for s in steps if s.get("name") == "hook"]
print("workers_run=" + str("workers.py" in str(w[0].get("run")) if w else "missing"))
print("hook_env=" + (str((h[0].get("env") or {}).get("TEST_WORKERS")) if h else "missing"))
print("order=" + str(bool(w and h and steps.index(w[0]) < steps.index(h[0]))))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  # assert
  case "${got}" in *"workers_run=True"*) ok "step action has a workers step running workers.py";; *) ko "step action has a workers step running workers.py: '${got}'";; esac
  case "${got}" in *'hook_env=${{ steps.workers.outputs.value }}'*) ok "step hook env TEST_WORKERS reads the workers output";; *) ko "step hook env TEST_WORKERS reads the workers output: '${got}'";; esac
  case "${got}" in *"order=True"*) ok "step workers runs before hook";; *) ko "step workers runs before hook: '${got}'";; esac
}

deploy_timeout_inputs() {
  # arrange
  inputs="${WORK}/deploy-timeout-inputs"
  awk '/^  workflow_call:/{f=1} f{print} /^jobs:/{exit}' "${DEPLOY_WORKFLOW}" > "${inputs}"
  # assert
  check_has "deploy declares timeout_verify" "${inputs}" "      timeout_verify:"
  check_has "deploy declares timeout_steps" "${inputs}" "      timeout_steps:"
  v="$(awk '/^      timeout_verify:/{f=1;next} f&&/^      [a-z_]+:/{exit} f{print}' "${inputs}")"
  s="$(awk '/^      timeout_steps:/{f=1;next} f&&/^      [a-z_]+:/{exit} f{print}' "${inputs}")"
  case "${v}" in *"type: number"*"default: 15"*) ok "timeout_verify is a number defaulting to 15";; *) ko "timeout_verify is a number defaulting to 15: ${v}";; esac
  case "${s}" in *"type: number"*"default: 10"*) ok "timeout_steps is a number defaulting to 10";; *) ko "timeout_steps is a number defaulting to 10: ${s}";; esac
  t="$(awk '/^      timeout_deployment:/{f=1;next} f&&/^      [a-z_]+:/{exit} f{print}' "${inputs}")"
  case "${t}" in *"type: number"*"default: 15"*) ok "timeout_deployment is a number defaulting to 15";; *) ko "timeout_deployment is a number defaulting to 15: ${t}";; esac
}

missing_run() {
  # arrange
  d="$(new_dir "missing-${1}")"
  mkdir -p "${d}/bin" "${d}/work"
  : > "${d}/out"
  case "${1}" in
    empty) printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "%s/args"\necho "{}"\n' "${d}" > "${d}/bin/mise" ;;
    emptylist) printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "%s/args"\necho "[]"\n' "${d}" > "${d}/bin/mise" ;;
    listed) printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "%s/args"\necho %s\n' "${d}" "'{\"ruby\":[{\"version\":\"3.4.13\"}]}'" > "${d}/bin/mise" ;;
    error) printf '#!/bin/sh\necho boom >&2\nexit 1\n' > "${d}/bin/mise" ;;
    absent) ;;
  esac
  [ -f "${d}/bin/mise" ] && chmod +x "${d}/bin/mise"
  # act
  status=0
  (cd "${d}/work" && env PATH="${d}/bin:/usr/bin:/bin" GITHUB_OUTPUT="${d}/out" /bin/sh "${ROOT}/actions/step/missing.sh") >"${d}/stdout" 2>"${d}/stderr" || status=$?
  missing_dir="${d}"
}

missing_empty_object() {
  missing_run empty
  check_status "missing: empty object exits 0" "${status}" 0
  check_has "missing: empty object writes any=false" "${missing_dir}/out" "any=false"
  check_has "missing: asks mise for missing tools as json" "${missing_dir}/args" "ls --missing --json"
}

missing_empty_list() {
  missing_run emptylist
  check_has "missing: empty list writes any=false" "${missing_dir}/out" "any=false"
}

missing_listed_tool() {
  missing_run listed
  check_has "missing: listed tool writes any=true" "${missing_dir}/out" "any=true"
  check_lacks "missing: listed tool never writes any=false" "${missing_dir}/out" "any=false"
}

missing_mise_error() {
  missing_run error
  check_has "missing: mise error writes any=true" "${missing_dir}/out" "any=true"
  check_lacks "missing: mise error never writes any=false" "${missing_dir}/out" "any=false"
}

missing_mise_absent() {
  missing_run absent
  check_has "missing: absent mise writes any=true" "${missing_dir}/out" "any=true"
  check_lacks "missing: absent mise never writes any=false" "${missing_dir}/out" "any=false"
}

step_toolchain_cache_follows_missing() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
t = [s for s in d["runs"]["steps"] if str(s.get("uses", "")).startswith("jdx/mise-action")]
print("cache=" + (str(t[0]["with"].get("cache")) if t else "missing"))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  # assert
  want="cache=\${{ steps.local-cache.outputs.enabled != 'true' && steps.missing.outputs.any == 'true' }}"
  if [ "${got}" = "${want}" ]; then ok "step toolchain cache depends on missing tools"; else ko "step toolchain cache depends on missing tools: '${got}'"; fi
}

promote_e2e_runner() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
print("".join(d["jobs"]["e2e"]["runs-on"].split()))'
  # act
  got="$(yaml_eval "${expr}" "${PROMOTE_WORKFLOW}")"
  # assert
  if [ "${got}" = "\${{fromJSON(inputs.runners).e2e||fromJSON(inputs.runners)['*']||'ubuntu-24.04'}}" ]; then ok "promote e2e runs on the e2e key of runners, then *, then ubuntu-24.04"; else ko "promote e2e runs on the e2e key of runners, then *, then ubuntu-24.04: got '${got}'"; fi
}

promote_workflow_from_to() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d[True]["workflow_call"]["inputs"]
for k in ("from", "to"):
    print(k + "=" + repr((i.get(k) or {}).get("default", "MISSING")) + ":" + str((i.get(k) or {}).get("type")) + ":" + str((i.get(k) or {}).get("required")))
j = d["jobs"]
e2e = [s for s in j["e2e"]["steps"] if "ward" in str(s.get("uses", "")) or "step" in str(s.get("uses", ""))]
w = e2e[0]["with"] if e2e else {}
print("e2e_env=" + str(w.get("environment")))
p = [s for s in j["promote"]["steps"] if str(s.get("uses", "")).endswith("actions/promote@v6")]
print("promote_from=" + str((p[0].get("with") or {}).get("from") if p else "missing"))
print("promote_to=" + str((p[0].get("with") or {}).get("to") if p else "missing"))
n = [s for s in j["notify"]["steps"] if str(s.get("uses", "")).endswith("actions/step@v6")]
print("notify_env=" + str((n[0].get("with") or {}).get("environment") if n else "missing"))'
  # act
  got="$(yaml_eval "${expr}" "${PROMOTE_WORKFLOW}")"
  printf '%s\n' "${got}" > "${WORK}/promote-route"
  # assert
  check_has "promote workflow input from is an optional string defaulting to staging" "${WORK}/promote-route" "from='staging':string:False"
  check_has "promote workflow input to is an optional string defaulting to production" "${WORK}/promote-route" "to='production':string:False"
  check_has "promote e2e uses the from environment" "${WORK}/promote-route" 'e2e_env=${{ inputs.from }}'
  check_has "promote step receives from" "${WORK}/promote-route" 'promote_from=${{ inputs.from }}'
  check_has "promote step receives to" "${WORK}/promote-route" 'promote_to=${{ inputs.to }}'
  check_has "promote notify uses the from environment" "${WORK}/promote-route" 'notify_env=${{ inputs.from }}'
}

promote_workflow_has_no_fixed_staging_scopes() {
  # arrange
  # act
  # assert
  check_lacks "promote workflow has no fixed staging ward scope" "${PROMOTE_WORKFLOW}" "secrets.ci.staging"
  check_lacks "promote workflow has no fixed staging code scope" "${PROMOTE_WORKFLOW}" "code.staging"
  check_lacks "promote workflow has no fixed staging environment" "${PROMOTE_WORKFLOW}" "environment: staging"
}

promote_action_from_to() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d["inputs"]
print("from=" + repr((i.get("from") or {}).get("default", "MISSING")))
print("to=" + repr((i.get("to") or {}).get("default", "MISSING")))
s = d["runs"]["steps"][0]
print("from_env=" + str(s["env"].get("FROM_ENV")))
print("to_env=" + str(s["env"].get("TO_ENV")))
print("flags=" + str(str(s["run"]).count("--from \"${FROM_ENV}\" --to \"${TO_ENV}\"")))'
  # act
  got="$(yaml_eval "${expr}" "${ROOT}/actions/promote/action.yml")"
  # assert
  case "${got}" in *"from='staging'"*) ok "promote action from defaults to staging";; *) ko "promote action from defaults to staging: '${got}'";; esac
  case "${got}" in *"to='production'"*) ok "promote action to defaults to production";; *) ko "promote action to defaults to production: '${got}'";; esac
  case "${got}" in *'from_env=${{ inputs.from }}'*) ok "promote action exports FROM_ENV";; *) ko "promote action exports FROM_ENV: '${got}'";; esac
  case "${got}" in *'to_env=${{ inputs.to }}'*) ok "promote action exports TO_ENV";; *) ko "promote action exports TO_ENV: '${got}'";; esac
  case "${got}" in *"flags=2"*) ok "promote action passes --from and --to to both subcommands";; *) ko "promote action passes --from and --to to both subcommands: '${got}'";; esac
}

promote_job_graph() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
j = d["jobs"]
print("jobs=" + " ".join(sorted(j)))
print("promote_needs=" + ",".join(sorted(j["promote"]["needs"])))
print("notify_needs=" + ",".join(sorted(j["notify"]["needs"])))'
  # act
  got="$(yaml_eval "${expr}" "${PROMOTE_WORKFLOW}")"
  printf '%s\n' "${got}" > "${WORK}/promote-graph"
  # assert
  check_has "promote has exactly the regression, e2e, promote and notify jobs" "${WORK}/promote-graph" "jobs=e2e notify promote regression"
  check_has "promote job needs regression and e2e" "${WORK}/promote-graph" "promote_needs=e2e,regression"
  check_has "notify job needs regression, e2e and promote" "${WORK}/promote-graph" "notify_needs=e2e,promote,regression"
}

PACKAGES_PY="${ROOT}/actions/packages/packages.py"
PACKAGES_SH="${ROOT}/actions/packages/packages.sh"
PACKAGES_ACTION="${ROOT}/actions/packages/action.yml"

packages_fakebin() {
  b="${1}/bin"
  mkdir -p "${b}"
  cat > "${b}/dpkg-query" <<'FAKE'
#!/bin/sh
for last; do :; done
if grep -qx -- "${last}" "${FAKE_INSTALLED}" 2>/dev/null; then printf 'install ok installed'; exit 0; fi
exit 1
FAKE
  cat > "${b}/sudo" <<'FAKE'
#!/bin/sh
exec "$@"
FAKE
  cat > "${b}/apt-get" <<'FAKE'
#!/bin/sh
echo "$*" >> "${APT_LOG}"
case "$1" in
  install)
    n=0
    [ -f "${APT_LOG}.installs" ] && n="$(cat "${APT_LOG}.installs")"
    n=$(( n + 1 ))
    echo "${n}" > "${APT_LOG}.installs"
    if [ -n "${FAKE_FAIL_FIRST_INSTALL:-}" ] && [ "${n}" -eq 1 ]; then exit 100; fi
    ;;
esac
exit 0
FAKE
  chmod +x "${b}/dpkg-query" "${b}/sudo" "${b}/apt-get"
}

packages_registry() {
  printf '%s\n' "${2}" > "${1}/modules.json"
}

packages_py_run() {
  pstatus=0
  (cd "${1}" && env PATH="${1}/bin:${PATH}" FAKE_INSTALLED="${1}/installed" ImageOS="${PKG_OS-ubuntu24}" ImageVersion="${PKG_VER-20260101.1}" \
    python3 -I "${PACKAGES_PY}" --registry "${1}/modules.json" --module "${2}" --hooks "${3}") >"${1}/out" 2>"${1}/err" || pstatus=$?
}

packages_hash() {
  python3 -I -c 'import hashlib, sys
print(hashlib.sha256("\n".join(sorted(set(sys.argv[1:]))).encode()).hexdigest())' "$@"
}

packages_new() {
  t="$(new_dir "packages-${1}")"
  packages_fakebin "${t}"
  : > "${t}/installed"
  echo "${t}"
}

packages_py_missing_case() {
  # arrange
  t="$(packages_new "${1}")"
  packages_registry "${t}" "${2}"
  printf '%s\n' ${3} > "${t}/installed"
  # act
  packages_py_run "${t}" core "${4}"
  # assert
  got="$(sed -n 1p "${t}/out")"
  if [ "${pstatus}" -eq 0 ] && [ "${got}" = "missing=${5}" ]; then ok "packages.py ${1} prints missing=${5}"; else ko "packages.py ${1}: expected missing=${5}, got '${got}' status=${pstatus}"; fi
}

packages_py_missing() {
  reg='{"modules":{"core":{"code":{"packages":{"lint":["libpq-dev","curl"],"test":["curl","zlib1g-dev"],"e2e":["xvfb"]}}}}}'
  packages_py_missing_case none-installed "${reg}" "" lint "curl libpq-dev"
  packages_py_missing_case some-installed "${reg}" "curl" lint "libpq-dev"
  packages_py_missing_case all-installed "${reg}" "curl libpq-dev" lint ""
  packages_py_missing_case union-sorted-unique "${reg}" "" lint,test "curl libpq-dev zlib1g-dev"
  packages_py_missing_case union-partially-installed "${reg}" "libpq-dev" test,lint "curl zlib1g-dev"
  packages_py_missing_case hook-without-entry "${reg}" "" build ""
  packages_py_missing_case entry-and-no-entry "${reg}" "" lint,build "curl libpq-dev"
  packages_py_missing_case module-without-packages '{"modules":{"core":{"code":{}}}}' "" lint ""
  packages_py_missing_case module-without-code '{"modules":{"core":{}}}' "" lint ""
  packages_py_missing_case unknown-module '{"modules":{"other":{"code":{"packages":{"lint":["curl"]}}}}}' "" lint ""
}

packages_py_output_shape() {
  # arrange
  t="$(packages_new shape)"
  packages_registry "${t}" '{"modules":{"core":{"code":{"packages":{"lint":["curl"]}}}}}'
  # act
  packages_py_run "${t}" core lint
  # assert
  lines="$(wc -l < "${t}/out" | tr -d ' ')"
  if [ "${lines}" = "2" ]; then ok "packages.py prints exactly two lines"; else ko "packages.py prints exactly two lines: got ${lines}"; fi
  case "$(sed -n 1p "${t}/out")" in missing=*) ok "packages.py first line is missing=";; *) ko "packages.py first line is missing=";; esac
  case "$(sed -n 2p "${t}/out")" in key=system-packages-*) ok "packages.py second line is the key";; *) ko "packages.py second line is the key";; esac
}

packages_py_key() {
  # arrange
  t="$(packages_new key)"
  packages_registry "${t}" '{"modules":{"core":{"code":{"packages":{"lint":["curl","libpq-dev"],"test":["curl","zlib1g-dev"]}}}}}'
  # act
  packages_py_run "${t}" core lint,test
  # assert
  want="key=system-packages-ubuntu24-20260101.1-$(packages_hash curl libpq-dev zlib1g-dev)"
  got="$(sed -n 2p "${t}/out")"
  if [ "${got}" = "${want}" ]; then ok "packages.py key hashes the sorted unique union"; else ko "packages.py key: expected ${want}, got '${got}'"; fi

  # arrange
  packages_registry "${t}" '{"modules":{"core":{"code":{"packages":{"lint":["libpq-dev","curl"],"test":["zlib1g-dev","curl"]}}}}}'
  # act
  packages_py_run "${t}" core test,lint
  # assert
  got="$(sed -n 2p "${t}/out")"
  if [ "${got}" = "${want}" ]; then ok "packages.py key is stable under reordering"; else ko "packages.py key is stable under reordering: '${got}'"; fi

  # arrange
  packages_registry "${t}" '{"modules":{"core":{"code":{"packages":{"lint":["curl","libpq-dev"],"test":["curl","zlib1g-dev2"]}}}}}'
  # act
  packages_py_run "${t}" core lint,test
  # assert
  got="$(sed -n 2p "${t}/out")"
  if [ "${got}" != "${want}" ] && [ -n "${got}" ]; then ok "packages.py key changes when a package changes"; else ko "packages.py key changes when a package changes: '${got}'"; fi
}

packages_py_key_env() {
  # arrange
  t="$(packages_new keyenv)"
  packages_registry "${t}" '{"modules":{"core":{"code":{"packages":{"lint":["curl"]}}}}}'
  h="$(packages_hash curl)"
  # act
  pstatus=0
  (cd "${t}" && env -u ImageOS -u ImageVersion PATH="${t}/bin:${PATH}" FAKE_INSTALLED="${t}/installed" python3 -I "${PACKAGES_PY}" --registry "${t}/modules.json" --module core --hooks lint) >"${t}/out" 2>"${t}/err" || pstatus=$?
  # assert
  if [ "$(sed -n 2p "${t}/out")" = "key=system-packages-local-local-${h}" ]; then ok "packages.py key uses local when ImageOS and ImageVersion are unset"; else ko "packages.py key uses local when unset: '$(sed -n 2p "${t}/out")'"; fi
  # act
  PKG_OS=ubuntu22 PKG_VER=9 packages_py_run "${t}" core lint
  # assert
  if [ "$(sed -n 2p "${t}/out")" = "key=system-packages-ubuntu22-9-${h}" ]; then ok "packages.py key carries ImageOS and ImageVersion"; else ko "packages.py key carries ImageOS and ImageVersion: '$(sed -n 2p "${t}/out")'"; fi
}

packages_py_registry_missing() {
  # arrange
  t="$(packages_new nofile)"
  # act
  packages_py_run "${t}" core lint
  # assert
  check_status "packages.py with a missing registry exits 0" "${pstatus}" 0
  if [ "$(sed -n 1p "${t}/out")" = "missing=" ]; then ok "packages.py with a missing registry prints missing="; else ko "packages.py with a missing registry prints missing=: '$(sed -n 1p "${t}/out")'"; fi
  check_has "packages.py with a missing registry warns on stderr" "${t}/err" "::warning::"
}

packages_sh_run() {
  t="${1}"
  sstatus=0
  rm -f "${t}/apt.log" "${t}/apt.log.installs"
  (cd "${t}" && env PATH="${PKG_PATH:-${t}/bin:${PATH}}" APT_LOG="${t}/apt.log" FAKE_FAIL_FIRST_INSTALL="${PKG_FAIL:-}" \
    PACKAGES="${PKG_LIST-curl libpq-dev}" CACHE_DIR="${t}/cache" APT_LISTS_DIR="${t}/lists" sh "${PACKAGES_SH}") >"${t}/out" 2>"${t}/err" || sstatus=$?
}

packages_sh_new() {
  t="$(packages_new "sh-${1}")"
  mkdir -p "${t}/lists" "${t}/cache"
  : > "${t}/apt.log"
  echo "${t}"
}

packages_sh_empty() {
  # arrange
  t="$(packages_sh_new empty)"
  # act
  PKG_LIST="" packages_sh_run "${t}"
  # assert
  check_status "packages.sh with no PACKAGES exits 0" "${sstatus}" 0
  if [ ! -s "${t}/apt.log" ]; then ok "packages.sh with no PACKAGES never calls apt-get"; else ko "packages.sh with no PACKAGES never calls apt-get: $(cat "${t}/apt.log")"; fi
}

packages_sh_warm() {
  # arrange
  t="$(packages_sh_new warm)"
  mkdir -p "${t}/cache/archives" "${t}/cache/lists"
  : > "${t}/cache/archives/curl_1_amd64.deb"
  echo cached > "${t}/cache/lists/cachedlist"
  # act
  packages_sh_run "${t}"
  # assert
  check_status "packages.sh warm cache exits 0" "${sstatus}" 0
  check_has "packages.sh warm cache installs from the cached archives" "${t}/apt.log" "install --no-install-recommends -y -o Dir::Cache::Archives=${t}/cache/archives curl libpq-dev"
  check_lacks "packages.sh warm cache does not run apt-get update" "${t}/apt.log" "update"
  if [ -f "${t}/lists/cachedlist" ]; then ok "packages.sh warm cache restores the cached lists"; else ko "packages.sh warm cache restores the cached lists"; fi
}

packages_sh_warm_fallback() {
  # arrange
  t="$(packages_sh_new fallback)"
  mkdir -p "${t}/cache/archives" "${t}/cache/lists"
  : > "${t}/cache/archives/curl_1_amd64.deb"
  # act
  PKG_FAIL=1 packages_sh_run "${t}"
  # assert
  check_status "packages.sh falls back and exits 0 when the warm install fails" "${sstatus}" 0
  check_has "packages.sh fallback runs apt-get update -qq" "${t}/apt.log" "update -qq"
  n="$(grep -c '^install ' "${t}/apt.log")"
  if [ "${n}" -eq 2 ]; then ok "packages.sh fallback installs twice"; else ko "packages.sh fallback installs twice: ${n}"; fi
  order="$(sed -n '1p' "${t}/apt.log" | cut -d' ' -f1)/$(sed -n '2p' "${t}/apt.log" | cut -d' ' -f1)/$(sed -n '3p' "${t}/apt.log" | cut -d' ' -f1)"
  if [ "${order}" = "install/update/install" ]; then ok "packages.sh fallback order is install, update, install"; else ko "packages.sh fallback order: ${order}"; fi
}

packages_sh_cold() {
  # arrange
  t="$(packages_sh_new cold)"
  echo fresh > "${t}/lists/freshlist"
  # act
  packages_sh_run "${t}"
  # assert
  check_status "packages.sh cold cache exits 0" "${sstatus}" 0
  check_has "packages.sh cold cache runs apt-get update -qq" "${t}/apt.log" "update -qq"
  check_has "packages.sh cold cache installs with the archives option" "${t}/apt.log" "install --no-install-recommends -y -o Dir::Cache::Archives=${t}/cache/archives curl libpq-dev"
  first="$(sed -n 1p "${t}/apt.log" | cut -d' ' -f1)"
  if [ "${first}" = "update" ]; then ok "packages.sh cold cache updates before installing"; else ko "packages.sh cold cache updates before installing: ${first}"; fi
  if [ -f "${t}/cache/lists/freshlist" ]; then ok "packages.sh cold cache saves the lists to the cache dir"; else ko "packages.sh cold cache saves the lists to the cache dir"; fi
}

packages_sh_without_apt() {
  # arrange
  t="$(packages_sh_new noapt)"
  mkdir -p "${t}/minbin"
  for c in sh cp mkdir ls find rm cat grep sed awk tr sort dirname basename head wc cut id env test chmod mv touch; do
    p="$(command -v "${c}" 2>/dev/null || true)"
    case "${p}" in /*) ln -sf "${p}" "${t}/minbin/${c}";; esac
  done
  cp "${t}/bin/sudo" "${t}/minbin/sudo"
  # act
  PKG_PATH="${t}/minbin" packages_sh_run "${t}"
  # assert
  check_status "packages.sh without apt-get exits 1" "${sstatus}" 1
  check_has "packages.sh without apt-get reports ::error::" "${t}/err" "::error::"
}

packages_action_wiring() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
print("inputs=" + " ".join(sorted(d["inputs"])))
steps = d["runs"]["steps"]
print("names=" + "|".join(str(s.get("name")) for s in steps))
c = [s for s in steps if s.get("name") == "cache"]
print("cache_uses=" + (str(c[0].get("uses")) if c else "missing"))
print("cache_if=" + (str(c[0].get("if")) if c else "missing"))
s = [s for s in steps if s.get("name") == "save"]
print("save_uses=" + (str(s[0].get("uses")) if s else "missing"))
print("save_if=" + (str(s[0].get("if")) if s else "missing"))
print("save_path=" + (str((s[0].get("with") or {}).get("path")) if s else "missing"))
print("cache_path=" + (str((c[0].get("with") or {}).get("path")) if c else "missing"))
print("save_key=" + (str((s[0].get("with") or {}).get("key")) if s else "missing"))
print("cache_key=" + (str((c[0].get("with") or {}).get("key")) if c else "missing"))
print("save_default=" + str((d["inputs"].get("save") or {}).get("default")))'
  # act
  got="$(yaml_eval "${expr}" "${PACKAGES_ACTION}")"
  # assert
  case "${got}" in *"inputs=hooks module save"*) ok "packages action declares module, hooks and save";; *) ko "packages action declares module, hooks and save: '${got}'";; esac
  case "${got}" in *"names=resolve|cache|install|save"*) ok "packages action steps are resolve, cache, install, save";; *) ko "packages action steps are resolve, cache, install, save: '${got}'";; esac
  case "${got}" in *"cache_uses=actions/cache/restore@v5"*) ok "packages action cache uses actions/cache/restore@v5";; *) ko "packages action cache uses actions/cache/restore@v5: '${got}'";; esac
  case "${got}" in *"cache_if="*"missing != ''"*) ok "packages action cache runs only when something is missing";; *) ko "packages action cache runs only when something is missing: '${got}'";; esac
  case "${got}" in *"save_uses=actions/cache/save@v5"*) ok "packages action save uses actions/cache/save@v5";; *) ko "packages action save uses actions/cache/save@v5: '${got}'";; esac
  case "${got}" in *"save_if="*"missing != ''"*"inputs.save != 'false'"*"cache-hit != 'true'"*) ok "packages action save runs only when missing, save enabled and cache missed";; *) ko "packages action save condition: '${got}'";; esac
  cache_path="$(printf '%s\n' "${got}" | sed -n 's/^cache_path=//p')"
  save_path="$(printf '%s\n' "${got}" | sed -n 's/^save_path=//p')"
  cache_key="$(printf '%s\n' "${got}" | sed -n 's/^cache_key=//p')"
  save_key="$(printf '%s\n' "${got}" | sed -n 's/^save_key=//p')"
  if [ -n "${save_path}" ] && [ "${save_path}" != "missing" ] && [ "${save_path}" = "${cache_path}" ]; then ok "packages action save uses the same path as cache"; else ko "packages action save path '${save_path}' differs from cache '${cache_path}'"; fi
  if [ -n "${save_key}" ] && [ "${save_key}" != "missing" ] && [ "${save_key}" = "${cache_key}" ]; then ok "packages action save uses the same key as cache"; else ko "packages action save key '${save_key}' differs from cache '${cache_key}'"; fi
  case "${got}" in *"save_default=true"*) ok "packages action save input defaults to true";; *) ko "packages action save input defaults to true: '${got}'";; esac
}

step_wires_packages() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
steps = d["runs"]["steps"]
names = [s.get("name") for s in steps]
p = [s for s in steps if s.get("name") == "packages"]
print("uses=" + (str(p[0].get("uses")) if p else "missing"))
print("hooks=" + (str((p[0].get("with") or {}).get("hooks")) if p else "missing"))
ok = p and "cache" in names and "setup" in names and names.index("cache") < names.index("packages") < names.index("setup")
print("order=" + str(bool(ok)))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  # assert
  case "${got}" in *"uses=br4zz4/pipelines/actions/packages@v6"*) ok "step has a packages step using actions/packages@v6";; *) ko "step has a packages step using actions/packages@v5: '${got}'";; esac
  case "${got}" in *'hooks=${{ inputs.step }}'*) ok "step packages hooks reads inputs.step";; *) ko "step packages hooks reads inputs.step: '${got}'";; esac
  case "${got}" in *"order=True"*) ok "step packages runs after cache and before setup";; *) ko "step packages runs after cache and before setup: '${got}'";; esac
}

hook_step_unset
hook_run_executable_wins
hook_run_only
hook_promote_hooks_via_run
hook_promote_hooks_via_checks
hook_promote_hooks_missing
hook_receives_base_sha_and_target_url
hook_verify_writes_release_url
step_declares_promote_inputs_and_output
hook_run_non_executable
hook_legacy_checks_flow
hook_missing_run_and_checks
hook_build_ignores_run
hook_run_exports_cache_dir
hook_run_propagates_exit
hook_optional_missing_skips
hook_deps_runs_run_deps
hook_deps_falls_back_to_lint
hook_deps_missing_everything
hook_optional_present_runs
hook_optional_propagates_exit
hook_notify_without_script_skips
hook_notify_script_receives_deploy_env
hook_deploy_mandatory_still_fail
hook_rollback_is_unknown
promote_notify_runs_the_hook
promote_notify_env
promote_declares_infra_dir
record_success
record_production
record_failure_state
record_invalid_state
record_missing_state
record_promoted_with_release_url
record_without_release_url
record_invalid_environment
record_action_declares_release_url
deploy_declares_promote_inputs
deploy_restricted_key_comes_from_caller
build_image_hook_runs_the_code_side
deploy_three_jobs
deploy_secrets_by_job
deploy_prepare
deploy_older_release
deploy_ship
deploy_record_job
deploy_outcome
contract_documents_optional_hooks
step_passes_step_input
example_setup_declares_step
apply_needed_declares_previous_output
apply_needed_previous_is_optional
resolve_action_declares_optional
apply_needed_resolves_in_every_environment
step_declares_previous_tag_input
deploy_record_dispatches_promote_on_staging_success
deploy_promote_step_retries_dispatch
deploy_promote_step_first_attempt_has_no_wait
deploy_promote_step_fails_after_deadline
step_exports_previous_tag_to_hook
contract_documents_previous_tag
hook_receives_previous_tag
tag_build_local_reserves
tag_build_remote_reserves
tag_build_remote_loop_skips
tag_release_and_build_max
tag_release_only
tag_fresh_day
tag_other_prefix_ignored
tag_four_digits
tag_remote_override
tag_remote_override_ignores_origin
tag_remote_invalid_fails
target_declares_reuse_output
resolve_paginates
resolve_first_page_wins
stamp_publishes_the_commit_not_head
stamp_refuses_a_bad_commit
stamp_runs_no_local_hook
stamp_writes_no_token_to_the_config
stamp_action_requires_commit
stamp_deletes_build_tag
stamp_without_build_tag_keeps_it
stamp_empty_build_tag_keeps_it
stamp_delete_failure_warns
stamp_dispatches_deploy_once
stamp_forces_existing_release_tag
stamp_rerun_with_existing_deploy_run_skips_dispatch
stamp_rerun_with_only_cancelled_runs_dispatches
stamp_workflow_refusal_dispatches_heal
stamp_workflow_refusal_without_base_omits_it
stamp_other_push_refusal_fails
stamp_deploy_dispatch_failure_fails
stamp_missing_token_fails
stamp_action_reads_github_token
stamp_action_declares_build_tag
build_three_jobs
build_prepare_job
build_image_job
step_scrubs_the_toolchain_token
hook_declares_url_outputs
hook_declares_every_output_step_forwards
hook_test_diff_only_runs_test_diff
hook_test_diff_only_requires_test_diff
hook_test_diff_only_false_runs_test
hook_test_diff_only_unset_runs_test
hook_diff_only_ignored_by_regression_and_e2e
hook_output_log_for_step
hook_output_log_exit_zero
hook_output_log_via_checks
hook_output_log_absent_for_other_steps
hook_output_log_redacts
hook_output_log_redaction_failure
hook_output_log_redacts_more_names
hook_output_log_keeps_pwd
hook_diff_only_regression_without_test_diff
hook_test_diff_receives_base_sha
diff_only_input_declared
diff_only_forwarded_step_to_hook
code_workflow_declares_diff_only
code_workflow_test_step_passes_diff_only

packages_py_missing
packages_py_output_shape
packages_py_key
packages_py_key_env
packages_py_registry_missing
packages_sh_empty
packages_sh_warm
packages_sh_warm_fallback
packages_sh_cold
packages_sh_without_apt
packages_action_wiring
step_wires_packages
workers_values
workers_registry_missing
step_wires_workers
hook_cache_json_adds
hook_cache_json_overrides
hook_cache_json_null
hook_cache_json_environment_wins
hook_cache_json_invalid
hook_cache_json_partial_invalid
hook_cache_json_deploy_ignored
cache_env_script_values
cache_env_script_registry_missing
step_wires_cache_env
hook_action_wires_cache_env
deploy_timeout_inputs
missing_empty_object
missing_empty_list
missing_listed_tool
missing_mise_error
missing_mise_absent
step_toolchain_cache_follows_missing
promote_e2e_runner
promote_job_graph
promote_workflow_from_to
promote_workflow_has_no_fixed_staging_scopes
promote_action_from_to

WARD_SHAPE_PY='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
on = d.get("on", d.get(True))
c = on["workflow_call"]
sec = c.get("secrets") or {}
print("inputs_vault=" + str("vault" in (c.get("inputs") or {})))
print("secret_key_declared=" + str("WARD_KEY" in sec))
print("secret_key_required=" + str((sec.get("WARD_KEY") or {}).get("required")))
print("secret_restricted_declared=" + str("WARD_KEY_RESTRICTED" in sec))
print("secret_restricted_required=" + str((sec.get("WARD_KEY_RESTRICTED") or {}).get("required")))
for jid, j in d["jobs"].items():
    if "steps" not in j:
        continue
    env = j.get("env") or {}
    runs_step = any(str(x.get("uses", "")).startswith("br4zz4/pipelines/actions/step@") for x in j["steps"])
    print("job=" + jid + " step=" + str(runs_step) + " key=" + str(env.get("WARD_KEY")) + " restricted=" + str(env.get("WARD_KEY_RESTRICTED")))'

RESTRICTED_EXPR="\${{ inputs.environment == 'production' && secrets.WARD_KEY_RESTRICTED || '' }}"

workflow_ward_shape() {
  name="${1}"
  restricted="${2}"
  # arrange
  f="${ROOT}/.github/workflows/${name}.yml"
  out="${WORK}/ward-shape-${name}"
  # act
  yaml_eval "${WARD_SHAPE_PY}" "${f}" > "${out}" || true
  # assert
  check_has "${name}.yml declares no vault input" "${out}" "inputs_vault=False"
  check_has "${name}.yml still declares the optional WARD_KEY secret" "${out}" "secret_key_declared=True"
  check_has "${name}.yml WARD_KEY secret is optional" "${out}" "secret_key_required=False"
  check_lacks "${name}.yml has no setup-ward" "${f}" "setup-ward"
  check_lacks "${name}.yml has no inputs.vault" "${f}" "inputs.vault"
  jobs_seen="$(grep -c '^job=' "${out}" || true)"
  if [ "${jobs_seen}" -gt 0 ]; then ok "${name}.yml has jobs with steps to inspect"; else ko "${name}.yml has jobs with steps to inspect"; fi
  step_jobs="$(grep -c '^job=[^ ]* step=True ' "${out}" || true)"
  keyed="$(grep -c '^job=[^ ]* step=True key=\${{ secrets.WARD_KEY }} ' "${out}" || true)"
  if [ "${keyed}" -eq "${step_jobs}" ]; then ok "${name}.yml exposes WARD_KEY as env in every job that runs actions/step"; else ko "${name}.yml exposes WARD_KEY as env in every job that runs actions/step: ${keyed}/${step_jobs}"; fi
  if [ "${restricted}" = none ]; then
    leaked="$(grep '^job=[^ ]* step=False ' "${out}" | grep -vc 'key=None ' || true)"
    if [ "${leaked}" -eq 0 ]; then ok "${name}.yml keeps WARD_KEY out of jobs that do not run actions/step"; else ko "${name}.yml keeps WARD_KEY out of jobs that do not run actions/step: ${leaked}"; fi
  fi
  case "${restricted}" in
    every)
      check_has "${name}.yml declares the optional WARD_KEY_RESTRICTED secret" "${out}" "secret_restricted_required=False"
      guarded="$(grep -cF "restricted=${RESTRICTED_EXPR}" "${out}" || true)"
      if [ "${guarded}" -eq 1 ]; then ok "${name}.yml exposes WARD_KEY_RESTRICTED only in production, in the job with an environment"; else ko "${name}.yml exposes WARD_KEY_RESTRICTED only in production, in the job with an environment: ${guarded}/1"; fi
      unguarded="$(grep -cE 'restricted=(None)?$' "${out}" || true)"
      if [ "${unguarded}" -eq $(( jobs_seen - 1 )) ]; then ok "${name}.yml keeps WARD_KEY_RESTRICTED empty or absent in the other jobs"; else ko "${name}.yml keeps WARD_KEY_RESTRICTED empty or absent in the other jobs: ${unguarded}/$(( jobs_seen - 1 ))"; fi
      ;;
    none)
      none="$(grep -c 'restricted=None$' "${out}" || true)"
      if [ "${none}" -eq "${jobs_seen}" ]; then ok "${name}.yml has no WARD_KEY_RESTRICTED in any job"; else ko "${name}.yml has no WARD_KEY_RESTRICTED in any job: ${none}/${jobs_seen}"; fi
      ;;
    guarded)
      bad="$(grep '^job=' "${out}" | grep -v 'restricted=None$' | grep -vcF "restricted=${RESTRICTED_EXPR}" || true)"
      if [ "${bad}" -eq 0 ]; then ok "${name}.yml reads WARD_KEY_RESTRICTED only through the production guard"; else ko "${name}.yml reads WARD_KEY_RESTRICTED only through the production guard: ${bad} unguarded"; fi
      ;;
  esac
}

workflows_have_no_ward() {
  workflow_ward_shape build none
  workflow_ward_shape checks none
  workflow_ward_shape warm none
  workflow_ward_shape deploy every
  workflow_ward_shape promote guarded
  hits="$(grep -rnE 'setup-ward|br4zz4/ward|restricted-key|export-key|inputs\.vault|^ +vault:' "${ROOT}/.github/workflows" "${ROOT}/actions" 2>/dev/null | grep -v '/tests/' || true)"
  if [ -z "${hits}" ]; then ok "no workflow or action mentions setup-ward, vault, restricted-key or export-key"; else ko "no workflow or action mentions setup-ward, vault, restricted-key or export-key: $(printf '%s' "${hits}" | head -5 | tr '\n' '|')"; fi
}

step_has_no_ward_inputs() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
print("inputs=" + " ".join(sorted(d["inputs"])))
steps = d["runs"]["steps"]
print("names=" + "|".join(str(s.get("name")) for s in steps))
print("uses=" + " ".join(str(s.get("uses")) for s in steps))
st = [s for s in steps if s.get("uses") == "./.github/actions/setup"]
print("setup_with=" + (" ".join(k + "=" + str(v) for k, v in sorted((st[0].get("with") or {}).items())) if st else "missing"))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  printf '%s\n' "${got}" > "${WORK}/step-ward"
  inputs_line="$(grep '^inputs=' "${WORK}/step-ward" || true)"
  # assert
  for removed in vault key restricted-key scopes export-key; do
    case " ${inputs_line#inputs=} " in *" ${removed} "*) ko "step action no longer declares input ${removed}";; *) ok "step action no longer declares input ${removed}";; esac
  done
  check_lacks "step action has no setup-ward" "${STEP_ACTION}" "setup-ward"
  check_lacks "step action has no secrets step" "${WORK}/step-ward" "|secrets|"
  check_has "step action passes dir, environment, module, side and step to setup" "${WORK}/step-ward" 'setup_with=dir=${{ inputs.dir }} environment=${{ inputs.environment }} module=${{ inputs.module }} side=${{ inputs.side }} step=${{ inputs.step }}'
}

step_order_is_setup_before_hook() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
names = [s.get("name") for s in d["runs"]["steps"]]
want = ["local-cache", "missing", "toolchain", "cache", "packages", "setup", "workers", "cache-env"]
got = [n for n in names if n in want]
print("order=" + ",".join(got))
print("setup_before_hook=" + str(names.index("setup") < names.index("hook")))
print("first=" + str(names[0]))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  # assert
  case "${got}" in *"order=local-cache,missing,toolchain,cache,packages,setup,workers,cache-env"*) ok "step order is local-cache, missing, toolchain, cache, packages, setup";; *) ko "step order is local-cache, missing, toolchain, cache, packages, setup: '${got}'";; esac
  case "${got}" in *"setup_before_hook=True"*) ok "the project setup runs before the hook";; *) ko "the project setup runs before the hook: '${got}'";; esac
  case "${got}" in *"first=present"*) ok "step action starts at present, with no secrets step before it";; *) ko "step action starts at present, with no secrets step before it: '${got}'";; esac
}

step_gates_every_step_on_presence() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
q = chr(39)
steps = d["runs"]["steps"]
late = steps[1:]
print("ungated=" + ",".join(s["name"] for s in late if "steps.present.outputs.present == " + q + "true" + q not in str(s.get("if", ""))))
print("once=" + ",".join(s["name"] for s in steps if "steps.ready.outputs.first == " + q + "true" + q in str(s.get("if", ""))))
print("run_only=" + ",".join(s["name"] for s in steps if "inputs.mode == " + q + "run" + q in str(s.get("if", ""))))
print("setup_only=" + ",".join(s["name"] for s in steps if "inputs.mode == " + q + "setup" + q in str(s.get("if", ""))))
print("mode=" + str(d["inputs"]["mode"]["default"]))'
  # act
  yaml_eval "${expr}" "${STEP_ACTION}" > "${WORK}/step-gates"
  # assert
  for line in "ungated=" "once=missing,toolchain,cache,mark,cache-save" "run_only=rubocop-cache,hook,rubocop-cache-save,cache-save" "setup_only=save" "mode=run"; do
    if grep -qxF -- "${line}" "${WORK}/step-gates"; then ok "step action ${line}"; else ko "step action ${line}: $(cat "${WORK}/step-gates")"; fi
  done
}

step_marks_after_cache_before_packages() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
names = [s.get("name") for s in d["runs"]["steps"]]
print("mark_after_cache=" + str(names.index("mark") > names.index("cache")))
print("mark_before_packages=" + str(names.index("mark") < names.index("packages")))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  # assert
  case "${got}" in *"mark_after_cache=True"*) ok "mark runs after cache";; *) ko "mark runs after cache: '${got}'";; esac
  case "${got}" in *"mark_before_packages=True"*) ok "mark runs before packages";; *) ko "mark runs before packages: '${got}'";; esac
}

step_scripts_for_start() {
  # arrange
  m="$(mkmodule start-absent)"
  : > "${WORK}/present.out"
  # act
  status=0
  (cd "${m}" && env STEP=start MODE=run GITHUB_OUTPUT="${WORK}/present.out" sh "${ROOT}/actions/step/present.sh") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "present.sh start without script exits 0" "${status}" 0
  check_has "present.sh start without script is absent" "${WORK}/present.out" "present=false"
  # arrange
  m="$(mkmodule start-hook-absent)"
  # act
  status=0
  (cd "${m}" && env STEP=start sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook.sh start without script exits 0" "${status}" 0
  check_has "hook.sh start without script skips" "${WORK}/out" "skipping"
}

step_ready_only_reads_the_marker() {
  # arrange
  rt="$(new_dir ready-tmp)"
  : > "${WORK}/ready.out"
  # act
  env GITHUB_OUTPUT="${WORK}/ready.out" RUNNER_TEMP="${rt}" MODULE=core SIDE=infra sh "${ROOT}/actions/step/ready.sh"
  env GITHUB_OUTPUT="${WORK}/ready.out" RUNNER_TEMP="${rt}" MODULE=core SIDE=infra sh "${ROOT}/actions/step/ready.sh"
  # assert
  if [ "$(grep -c '^first=true$' "${WORK}/ready.out")" -eq 2 ]; then ok "ready.sh twice without mark says first=true both times"; else ko "ready.sh twice without mark says first=true both times: $(cat "${WORK}/ready.out")"; fi
  # arrange
  env RUNNER_TEMP="${rt}" MODULE=core SIDE=infra sh "${ROOT}/actions/step/mark.sh"
  : > "${WORK}/ready.out"
  # act
  env GITHUB_OUTPUT="${WORK}/ready.out" RUNNER_TEMP="${rt}" MODULE=core SIDE=infra sh "${ROOT}/actions/step/ready.sh"
  # assert
  check_has "ready.sh after mark.sh says first=false" "${WORK}/ready.out" "first=false"
}

hook_timeout_limits_the_script() {
  # arrange
  m="$(mkmodule hook-timeout)"
  printf '#!/bin/sh\nsleep 5\n' > "${m}/ci/deploy/start.sh"
  start="$(date +%s)"
  # act
  status=0
  (cd "${m}" && env STEP=start HOOK_TIMEOUT=1 sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  elapsed=$(( $(date +%s) - start ))
  # assert
  check_nonzero "hook with HOOK_TIMEOUT=1 kills a script that sleeps 5s" "${status}"
  if [ "${elapsed}" -lt 5 ]; then ok "hook with HOOK_TIMEOUT=1 returns in under 5s"; else ko "hook with HOOK_TIMEOUT=1 returns in under 5s: took ${elapsed}s"; fi
  # arrange
  m="$(mkmodule hook-no-timeout)"
  printf '#!/bin/sh\necho finished\n' > "${m}/ci/deploy/start.sh"
  # act
  status=0
  (cd "${m}" && env -u HOOK_TIMEOUT STEP=start sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook without HOOK_TIMEOUT runs the script" "${status}" 0
  check_has "hook without HOOK_TIMEOUT output" "${WORK}/out" "finished"
  # act
  status=0
  (cd "${m}" && env STEP=start HOOK_TIMEOUT=abc sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook with a non numeric HOOK_TIMEOUT exits 1" "${status}" 1
  check_has "hook with a non numeric HOOK_TIMEOUT says why" "${WORK}/out" "::error::HOOK_TIMEOUT"
}

hook_vocabulary_agrees() {
  # arrange
  expr='import sys, re
sys.path.insert(0, sys.argv[1] + "/actions/conform")
import conform, render
hook = open(sys.argv[1] + "/actions/hook/hook.sh").read()
present = open(sys.argv[1] + "/actions/step/present.sh").read()
def optional_of(text):
    m = re.search(r"^\s*([a-z|]+)\)\s+CONTEXT=deploy; OPTIONAL=1", text, re.M)
    return set(m.group(1).split("|"))
def present_of(text):
    m = re.search(r"^\s*((?:[a-z]+ \| )+[a-z]+)\)\n\s+if \[ ! -f", text, re.M)
    return set(m.group(1).split(" | "))
deploy = set(conform.HOOK_DIRS["infra"]["deploy"])
print("optional=" + str(set(conform.OPTIONAL_HOOKS) == optional_of(hook) == present_of(present)))
print("ship_keys=" + str(set(render.SHIP_KEYS) == (deploy - {"notify"})))
print("optional_in_deploy=" + str(set(conform.OPTIONAL_HOOKS) <= deploy))'
  # act
  got="$(python3 -I -c "${expr}" "${ROOT}" 2>&1)"
  # assert
  for line in "optional=True" "ship_keys=True" "optional_in_deploy=True"; do
    case "${got}" in *"${line}"*) ok "hook vocabulary agrees: ${line}";; *) ko "hook vocabulary agrees: ${line}: '${got}'";; esac
  done
}

callers_pass_only_known_step_inputs() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
allowed = {"mode", "module", "side", "dir", "step", "environment", "tag", "previous-tag", "base-sha", "diff-only", "target-url", "scrub-token", "context"}
bad = []
for jid, j in d["jobs"].items():
    for s in j.get("steps", []):
        if str(s.get("uses", "")).startswith("br4zz4/pipelines/actions/step@"):
            extra = sorted(set(s.get("with") or {}) - allowed)
            if extra:
                bad.append(jid + ":" + ",".join(extra))
print("bad=" + ";".join(bad))'
  for name in build checks warm deploy promote; do
    # act
    got="$(yaml_eval "${expr}" "${ROOT}/.github/workflows/${name}.yml")"
    # assert
    if [ "${got}" = "bad=" ]; then ok "${name}.yml passes only known inputs to actions/step"; else ko "${name}.yml passes only known inputs to actions/step: '${got}'"; fi
  done
}

generic_workflows_have_no_shared_or_sentry() {
  # arrange
  step_action="${ROOT}/actions/step/action.yml"
  # act
  hits="$(grep -nEi 'repository_owner|shared@v1|WARD_KEY_SHARED|shared key|sentry' "${BUILD_WORKFLOW}" "${DEPLOY_WORKFLOW}" "${step_action}" || true)"
  # assert
  if [ -z "${hits}" ]; then ok "build, deploy and step carry no shared block, owner guard or sentry"; else ko "build, deploy and step carry no shared block, owner guard or sentry: $(printf '%s' "${hits}" | head -5 | tr '\n' '|')"; fi
  if [ ! -e "${ROOT}/actions/sentry-release" ]; then ok "actions/sentry-release is gone"; else ko "actions/sentry-release is gone"; fi
  check_lacks "build declares no sentry_org input" "${BUILD_WORKFLOW}" "sentry_org"
  check_lacks "deploy declares no sentry_org input" "${DEPLOY_WORKFLOW}" "sentry_org"
  check_lacks "deploy declares no WARD_KEY_SHARED secret" "${DEPLOY_WORKFLOW}" "WARD_KEY_SHARED"
  check_lacks "build declares no WARD_KEY_SHARED secret" "${BUILD_WORKFLOW}" "WARD_KEY_SHARED"
}

generic_workflows_have_no_shared_or_sentry
workflows_have_no_ward
step_has_no_ward_inputs
step_order_is_setup_before_hook
callers_pass_only_known_step_inputs
step_gates_every_step_on_presence
step_marks_after_cache_before_packages
step_scripts_for_start
step_ready_only_reads_the_marker
hook_timeout_limits_the_script
hook_vocabulary_agrees

hook_receives_check_context() {
  for context in pr build; do
    # arrange
    m="$(mkrun hook-check-context-${context})"
    printf '#!/bin/sh\necho "context=${CHECK_CONTEXT} base=${BASE_SHA}"\n' > "${m}/run/test.diff"
    chmod 755 "${m}/run/test.diff"
    # act
    status=0
    (cd "${m}" && env STEP=test DIFF_ONLY=true CHECK_CONTEXT="${context}" BASE_SHA=rel123 sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
    # assert
    check_status "hook test.diff ${context} context run" "${status}" 0
    check_has "hook test.diff receives CHECK_CONTEXT=${context} and BASE_SHA" "${WORK}/out" "context=${context} base=rel123"
  done
  # arrange
  m="$(mkrun hook-check-context-unset)"
  printf '#!/bin/sh\necho "context=[${CHECK_CONTEXT:-}]"\n' > "${m}/run/test.diff"
  chmod 755 "${m}/run/test.diff"
  # act
  status=0
  (cd "${m}" && env -u CHECK_CONTEXT STEP=test DIFF_ONLY=true sh "${HOOK}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  # assert
  check_status "hook test.diff without context run" "${status}" 0
  check_has "hook test.diff without context sees it empty" "${WORK}/out" "context=[]"
}

step_exports_check_context() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d["inputs"].get("context")
print("context=" + ("MISSING" if i is None else repr(i.get("default"))))
for s in d["runs"]["steps"]:
    if s.get("name") in ("hook", "save"):
        print(s["name"] + "=" + str((s.get("env") or {}).get("CHECK_CONTEXT", "MISSING")))'
  # act
  got="$(yaml_eval "${expr}" "${STEP_ACTION}")"
  printf '%s\n' "${got}" > "${WORK}/step-context"
  # assert
  check_has "step declares context input defaulting to empty" "${WORK}/step-context" "context=''"
  check_has "step exports CHECK_CONTEXT to the hook" "${WORK}/step-context" 'hook=${{ inputs.context }}'
  check_has "step exports CHECK_CONTEXT when saving the environment" "${WORK}/step-context" 'save=${{ inputs.context }}'
}

checks_workflow_passes_context_to_step() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
on = d.get(True, d.get("on"))
i = on["workflow_call"]["inputs"]
print("context=" + repr(i["context"]["default"]) + " base=" + repr(i["base"]["default"]))
out = {}
for s in d["jobs"]["test"]["steps"]:
    if "actions/step@" in str(s.get("uses")):
        out[s["with"]["step"]] = (s["with"].get("context", "MISSING"), s["with"].get("base-sha", "MISSING"))
print(repr(out))'
  # act
  got="$(yaml_eval "${expr}" "${ROOT}/.github/workflows/checks.yml")"
  printf '%s\n' "${got}" > "${WORK}/checks-context"
  # assert
  check_has "checks defaults context to pr and base to empty" "${WORK}/checks-context" "context='pr' base=''"
  check_has "checks test step passes the context input and the base sha" "${WORK}/checks-context" "{'test': ('\${{ inputs.context }}', '\${{ steps.base.outputs.sha }}')}"
}

build_workflow_passes_base_and_context() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
w = d["jobs"]["checks"]["with"]
print("base=" + str(w.get("base", "MISSING")))
print("context=" + str(w.get("context", "MISSING")))'
  # act
  got="$(yaml_eval "${expr}" "${BUILD_WORKFLOW}")"
  printf '%s\n' "${got}" > "${WORK}/build-context"
  # assert
  check_has "build passes the release base to checks" "${WORK}/build-context" 'base=${{ needs.prepare.outputs.base }}'
  check_has "build runs checks in the build context" "${WORK}/build-context" "context=build"
}

checks_base_step_resolves_the_sha() {
  # arrange
  r="$(new_dir base-step)"
  cat > "${r}/extract.py" <<'PYX'
import json, sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
step = [s for s in d["jobs"]["test"]["steps"] if s.get("id") == "base"][0]
open(sys.argv[2], "w").write(step["run"])
roles = {}
for key, value in (step.get("env") or {}).items():
    value = str(value)
    if "github.event_name" in value:
        roles["event"] = key
    elif "pull_request.base.sha" in value:
        roles["pr"] = key
    elif "inputs.base" in value:
        roles["tag"] = key
json.dump(roles, open(sys.argv[3], "w"))
PYX
  PATH="/tmp/pyyaml-venv/bin:${PATH}" python3 -I "${r}/extract.py" "${ROOT}/.github/workflows/checks.yml" "${r}/step.sh" "${r}/roles.json"
  (
    cd "${r}" && git init -q repo && cd repo &&
    git config user.email t@example.com && git config user.name t &&
    git commit -q --allow-empty -m c1 && git commit -q --allow-empty -m c2 && git tag rel.1 &&
    git commit -q --allow-empty -m c3 && git commit -q --allow-empty -m c4
  )
  c2="$(git -C "${r}/repo" rev-parse rel.1)"
  c3="$(git -C "${r}/repo" rev-parse HEAD^)"
  run_base() {
    : > "${r}/gho"
    envs="$(python3 -I - "${r}/roles.json" "${1}" "${2}" "${3}" <<'PYX'
import json, shlex, sys
roles = json.load(open(sys.argv[1]))
values = {"event": sys.argv[2], "pr": sys.argv[3], "tag": sys.argv[4]}
print(" ".join(shlex.quote(roles[k] + "=" + values[k]) for k in roles))
PYX
)"
    (cd "${r}/repo" && eval "env GITHUB_OUTPUT='${r}/gho' ${envs} bash '${r}/step.sh'") >"${r}/out" 2>&1 || true
  }
  # act
  run_base pull_request "${c3}" ""
  # assert
  check_has "base step keeps the merge-base of a pull request" "${r}/gho" "sha=${c3}"
  # act
  run_base push "" "rel.1"
  # assert
  check_has "base step resolves the release tag to its commit" "${r}/gho" "sha=${c2}"
  # act
  run_base push "" "rel.404"
  # assert
  check_has "base step leaves the sha empty when the tag is missing" "${r}/gho" "sha="
  check_lacks "base step does not invent a sha for a missing tag" "${r}/gho" "sha=${c2}"
  check_has "base step warns that the tag was not found" "${r}/out" "::warning::base rel.404 not found"
  # act
  run_base push "" ""
  # assert
  check_has "base step without tag leaves the sha empty" "${r}/gho" "sha="
  check_lacks "base step without tag writes no commit" "${r}/gho" "sha=${c2}"
}

checks_checkout_fetches_tags() {
  # arrange
  expr='import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
c = [s for s in d["jobs"]["test"]["steps"] if "actions/checkout" in str(s.get("uses"))][0]["with"]
print("depth=" + str(c.get("fetch-depth")) + " tags=" + str(c.get("fetch-tags")))'
  # act
  got="$(yaml_eval "${expr}" "${ROOT}/.github/workflows/checks.yml")"
  # assert
  if [ "${got}" = "depth=0 tags=True" ]; then ok "checks test job fetches full history and tags"; else ko "checks test job fetches full history and tags: got '${got}'"; fi
}

hook_receives_check_context
step_exports_check_context
checks_workflow_passes_context_to_step
build_workflow_passes_base_and_context
checks_base_step_resolves_the_sha
checks_checkout_fetches_tags

echo "${PASSED} passed, ${FAILED} failed"
[ "${FAILED}" -eq 0 ]
