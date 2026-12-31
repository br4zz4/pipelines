#!/bin/sh
# run.sh — fixture tests for actions/conform/conform.py.
#
# Usage: sh tests/conform/run.sh
set -eu

HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
ROOT="$(CDPATH='' cd -- "${HERE}/../.." && pwd)"
RENDER="${ROOT}/actions/conform/render.py"
CONFORM="${ROOT}/actions/conform/conform.py"
FIXTURE="${ROOT}/tests/render/fixtures/four-modules"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

GIT_AUTHOR_NAME=t
GIT_AUTHOR_EMAIL=t@t
GIT_COMMITTER_NAME=t
GIT_COMMITTER_EMAIL=t@t
export GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL

PASSED=0
FAILED=0
STATUS=0
OUT="${WORK}/out"

pass() {
  echo "PASS ${1}"
  PASSED=$(( PASSED + 1 ))
}

fail() {
  echo "FAIL ${1}"
  FAILED=$(( FAILED + 1 ))
}

CODE_CHECKS="lint audit test build"
INFRA_CHECKS="validate plan"
INFRA_DEPLOY="apply deployment verify"

module_dirs() {
  echo "core modules/core/code modules/core/infra"
  echo "engine modules/engine/code modules/engine/infra"
  echo "events services/events modules/events/infra"
  echo "gateway modules/gateway/code modules/gateway/infra"
}

build_project() {
  proj="${1}"
  rm -rf "${proj}"
  mkdir -p "${proj}"
  cp -R "${FIXTURE}/." "${proj}/"
  module_dirs | while read -r _ code infra; do
    mkdir -p "${proj}/${code}/ci/checks" "${proj}/${code}/run" "${proj}/${infra}/ci/checks" "${proj}/${infra}/ci/deploy"
    printf '#!/bin/sh\nset -eu\n' > "${proj}/${code}/run/test.diff"
    for hook in ${CODE_CHECKS}; do
      printf '#!/bin/sh\nset -eu\n' > "${proj}/${code}/ci/checks/${hook}.sh"
    done
    for hook in ${INFRA_CHECKS}; do
      printf '#!/bin/sh\nset -eu\n' > "${proj}/${infra}/ci/checks/${hook}.sh"
    done
    for hook in ${INFRA_DEPLOY}; do
      printf '#!/bin/sh\nset -eu\n' > "${proj}/${infra}/ci/deploy/${hook}.sh"
    done
    printf '[tools]\n' > "${proj}/${code}/mise.toml"
    printf '[tools]\n' > "${proj}/${infra}/mise.toml"
  done
  mkdir -p "${proj}/.github/actions/setup"
  printf 'name: setup\nruns:\n  using: composite\n  steps: []\n' > "${proj}/.github/actions/setup/action.yml"
  python3 "${RENDER}" --root "${proj}" >/dev/null 2>&1 || fail "render.py produces the fixture workflows"
}

conform() {
  mode="${1}"
  proj="${2}"
  STATUS=0
  python3 "${CONFORM}" --root "${proj}" --mode "${mode}" >"${OUT}" 2>"${WORK}/err" || STATUS=$?
}

expect_violation() {
  scenario="${1}"
  proj="${2}"
  needle="${3}"
  conform check "${proj}"
  if [ "${STATUS}" -eq 1 ] && grep '^::error::' "${OUT}" | grep -qi -- "${needle}"; then
    pass "${scenario}"
  else
    fail "${scenario}: status=${STATUS} needle=${needle} out=$(tr '\n' ' ' < "${OUT}")"
  fi
}

new_case() {
  CASE="${WORK}/case-${1}"
  cp -R "${WORK}/good" "${CASE}"
}

build_project "${WORK}/good"

echo "# green: fully conformant project"
conform check "${WORK}/good"
if [ "${STATUS}" -eq 0 ]; then
  pass "conformant project exits 0"
else
  fail "conformant project exits 0: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

new_case diff
rm "${CASE}/modules/core/code/run/test.diff"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ] && grep -q '^::warning::module core: modules/core/code/run/test.diff is missing' "${OUT}" \
  && [ "$(grep -c '^::warning::' "${OUT}")" -eq 1 ]; then
  pass "a module without run/test.diff passes with one warning"
else
  fail "a module without run/test.diff passes with one warning: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

echo "# a: committed workflow differs from render"
new_case a1
printf '# drift\n' >> "${CASE}/.github/workflows/pr.yml"
expect_violation "pr.yml drift is reported" "${CASE}" "pr.yml"
new_case a2
rm "${CASE}/.github/workflows/deploy.yml"
expect_violation "missing deploy.yml is reported" "${CASE}" "deploy.yml"

new_case a3
rm "${CASE}/.github/workflows/build.yml"
expect_violation "missing build.yml is reported" "${CASE}" "build.yml differs from the render (missing)"
new_case a4
printf '# drift\n' >> "${CASE}/.github/workflows/build.yml"
expect_violation "divergent build.yml is reported" "${CASE}" "build.yml differs from the render"
conform check "${WORK}/good"
if [ "${STATUS}" -eq 0 ] && ! grep -q 'build.yml' "${OUT}"; then
  pass "build.yml is not an undeclared extra workflow"
else
  fail "build.yml is not an undeclared extra workflow: status=${STATUS}"
fi

echo "# b: no extra workflow takes the name of the required check"
extra_job() {
  new_case "${1}"
  printf 'name: extra\non: pull_request\njobs:\n%b' "${2}" > "${CASE}/.github/workflows/extra.yml"
  python3 - "${CASE}/.github/modules.json" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    data = json.load(handle)
data["extra_workflows"] = ["extra.yml"]
with open(path, "w", encoding="utf-8") as handle:
    json.dump(data, handle)
PY
}
RESERVED="extra.yml: job name 'check' is reserved for the pr workflow"
extra_job check-id '  check:\n    runs-on: ubuntu-24.04\n'
expect_violation "an extra job with id check and no name is refused" "${CASE}" "${RESERVED}"
extra_job check-name '  other:\n    name: check\n    runs-on: ubuntu-24.04\n'
expect_violation "an extra job named check is refused" "${CASE}" "${RESERVED}"
extra_job check-quoted '# c\n  other:\n    runs-on: ubuntu-24.04\n    name: "check" # gate\n'
expect_violation "a quoted name check with a comment is refused" "${CASE}" "${RESERVED}"
extra_job check-renamed '  check:\n    name: check / docs\n    runs-on: ubuntu-24.04\n    steps:\n      - name: check\n        run: true\n'
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "a job id check with another name and a step named check are accepted"
else
  fail "a job id check with another name and a step named check are accepted: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

echo "# b: undeclared workflow file"
new_case b1
printf 'name: extra\n' > "${CASE}/.github/workflows/extra.yml"
expect_violation "undeclared extra.yml is reported" "${CASE}" "extra.yml"
new_case b2
printf 'name: extra\n' > "${CASE}/.github/workflows/extra.yml"
python3 - "${CASE}/.github/modules.json" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    data = json.load(handle)
data["extra_workflows"] = ["extra.yml"]
with open(path, "w", encoding="utf-8") as handle:
    json.dump(data, handle)
PY
python3 "${RENDER}" --root "${CASE}" >/dev/null 2>&1 || true
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "declared extra_workflows file is accepted"
else
  fail "declared extra_workflows file is accepted: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

echo "# c: _RESTRICTED outside deploy.yml"
new_case c
printf '# WARD_KEY_RESTRICTED\n' >> "${CASE}/.github/workflows/main.yml"
expect_violation "_RESTRICTED in main.yml is reported" "${CASE}" "restricted"

echo "# d: missing hooks"
new_case d1
printf '#!/bin/sh\n' > "${CASE}/modules/core/infra/ci/deploy/rollback.sh"
expect_violation "rollback.sh is not a hook" "${CASE}" "rollback.sh is not a hook: dispatch the deploy of an older release by hand"
new_case d2
rm "${CASE}/services/events/ci/checks/lint.sh"
expect_violation "missing code hook in custom dir is reported" "${CASE}" "lint.sh"
new_case d3
rm "${CASE}/modules/gateway/code/ci/checks/audit.sh"
expect_violation "missing audit.sh names the module" "${CASE}" "gateway"

echo "# e: hook outside the vocabulary"
new_case e1
printf '#!/bin/sh\n' > "${CASE}/modules/core/code/ci/checks/bogus.sh"
expect_violation "unknown code hook bogus.sh is reported" "${CASE}" "bogus.sh"
new_case e2
printf '#!/bin/sh\n' > "${CASE}/modules/engine/infra/ci/checks/lint.sh"
expect_violation "code hook inside infra dir is reported" "${CASE}" "lint.sh"

echo "# optional deploy hooks: migrate and rollout"
new_case opt1
printf '#!/bin/sh\n' > "${CASE}/modules/core/infra/ci/deploy/migrate.sh"
printf '#!/bin/sh\n' > "${CASE}/modules/core/infra/ci/deploy/rollout.sh"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "infra migrate.sh and rollout.sh are accepted"
else
  fail "infra migrate.sh and rollout.sh are accepted: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi
new_case opt7
printf '#!/bin/sh\n' > "${CASE}/modules/core/infra/ci/deploy/start.sh"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "infra start.sh is accepted"
else
  fail "infra start.sh is accepted: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi
new_case opt8
rm -f "${CASE}/modules/core/infra/ci/deploy/start.sh"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "infra without start.sh is accepted"
else
  fail "infra without start.sh is accepted: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi
new_case opt9
printf '#!/bin/sh\n' > "${CASE}/modules/core/code/ci/checks/start.sh"
expect_violation "start.sh in a code dir is rejected" "${CASE}" "start.sh"
new_case opt10
printf '#!/bin/sh\n' > "${CASE}/modules/core/infra/ci/deploy/begin.sh"
expect_violation "begin.sh in a deploy dir is still rejected" "${CASE}" "begin.sh"
new_case opt4
rm -f "${CASE}/modules/core/infra/ci/deploy/notify.sh"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "infra without notify.sh is accepted"
else
  fail "infra without notify.sh is accepted: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi
new_case opt5
printf '#!/bin/sh\n' > "${CASE}/modules/core/infra/ci/deploy/notify.sh"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "infra notify.sh is accepted"
else
  fail "infra notify.sh is accepted: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi
new_case opt6
printf '#!/bin/sh\n' > "${CASE}/modules/core/code/ci/checks/notify.sh"
expect_violation "notify.sh in a code dir is rejected" "${CASE}" "notify.sh"
new_case opt2
printf '#!/bin/sh\n' > "${CASE}/modules/core/infra/ci/deploy/outro.sh"
expect_violation "unknown deploy hook outro.sh is still rejected" "${CASE}" "outro.sh"
new_case opt3
printf '#!/bin/sh\n' > "${CASE}/modules/core/code/ci/checks/migrate.sh"
expect_violation "migrate.sh in a code dir is rejected" "${CASE}" "migrate.sh"

echo "# run: run/<step> satisfies lint, audit and test"
new_case run1
CODE="${CASE}/modules/core/code"
mkdir -p "${CODE}/run"
for hook in lint audit test; do
  printf '#!/bin/sh\n' > "${CODE}/run/${hook}"
  rm "${CODE}/ci/checks/${hook}.sh"
done
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "run/lint, run/audit, run/test with only build.sh conform"
else
  fail "run/lint, run/audit, run/test with only build.sh conform: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

new_case run3
CODE="${CASE}/modules/core/code"
mkdir -p "${CODE}/run"
printf '#!/bin/sh\n' > "${CODE}/run/lint"
rm "${CODE}/ci/checks/lint.sh" "${CODE}/ci/checks/audit.sh" "${CODE}/ci/checks/test.sh"
conform check "${CASE}"
if [ "${STATUS}" -eq 1 ] \
  && grep '^::error::' "${OUT}" | grep -q 'ci/checks/audit.sh is missing' \
  && grep '^::error::' "${OUT}" | grep -q 'ci/checks/test.sh is missing' \
  && ! grep '^::error::' "${OUT}" | grep -q 'ci/checks/lint.sh is missing'; then
  pass "run/lint alone leaves audit and test reported missing"
else
  fail "run/lint alone leaves audit and test reported missing: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

new_case run4
CODE="${CASE}/modules/core/code"
mkdir -p "${CODE}/run"
printf '#!/bin/sh\n' > "${CODE}/run/build"
rm "${CODE}/ci/checks/build.sh"
expect_violation "run/build does not satisfy build.sh" "${CASE}" "ci/checks/build.sh is missing"

new_case run5
CODE="${CASE}/modules/core/code"
mkdir -p "${CODE}/run"
printf '#!/bin/sh\n' > "${CODE}/run/lint"
rm "${CODE}/ci/checks/lint.sh" "${CODE}/ci/checks/audit.sh"
conform check "${CASE}"
if [ "${STATUS}" -eq 1 ] \
  && grep '^::error::' "${OUT}" | grep -q 'ci/checks/audit.sh is missing' \
  && ! grep '^::error::' "${OUT}" | grep -q 'ci/checks/lint.sh is missing'; then
  pass "run/lint satisfies only lint, not audit"
else
  fail "run/lint satisfies only lint, not audit: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

new_case run6
CODE="${CASE}/modules/core/code"
mkdir -p "${CODE}/run"
printf '#!/bin/sh\n' > "${CODE}/run/lint"
printf '#!/bin/sh\n' > "${CODE}/ci/checks/bogus.sh"
expect_violation "unknown ci/checks file still fails next to run/lint" "${CASE}" "bogus.sh"

echo "# f: missing mise.toml"
new_case f1
rm "${CASE}/modules/gateway/infra/mise.toml"
expect_violation "missing infra mise.toml is reported" "${CASE}" "mise.toml"
new_case f2
rm "${CASE}/services/events/mise.toml"
expect_violation "missing custom code dir mise.toml is reported" "${CASE}" "mise.toml"

echo "# g: missing setup action"
new_case g
rm "${CASE}/.github/actions/setup/action.yml"
expect_violation "missing setup action is reported" "${CASE}" "setup"

echo "# h: conform does not need .ward"
new_case h1
rm -rf "${CASE}/.ward"
python3 "${RENDER}" --root "${CASE}" >/dev/null 2>&1 || true
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ] && [ ! -e "${CASE}/.ward" ]; then
  pass "a project without .ward is conformant"
else
  fail "a project without .ward is conformant: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi
new_case h2
mkdir -p "${CASE}/.ward"
printf 'vaults:\n  - name: has_warranty\n    path: a\n  - name: has_warranty::default\n    path: b\n  - name: has_warranty::restricted\n    path: c\n' > "${CASE}/.ward/config.yaml"
python3 "${RENDER}" --root "${CASE}" >/dev/null 2>&1 || true
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "an inconsistent .ward/config.yaml is ignored by conform"
else
  fail "an inconsistent .ward/config.yaml is ignored by conform: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

echo "# h: secrets"
new_case h3
rm -rf "${CASE}/.ward"
python3 - "${CASE}/.github/modules.json" <<'PY'
import json
import sys
path = sys.argv[1]
registry = json.load(open(path))
registry["secrets"] = {"default": "WARD_KEY_SQUADYCODE", "restricted": "WARD_KEY_SQUADYCODE_RESTRICTED"}
json.dump(registry, open(path, "w"), indent=2)
PY
python3 "${RENDER}" --root "${CASE}" >/dev/null 2>&1 || true
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ] && grep -qF 'secrets.WARD_KEY_SQUADYCODE_RESTRICTED' "${CASE}/.github/workflows/deploy.yml"; then
  pass "a project with custom secrets renders and conforms"
else
  fail "a project with custom secrets renders and conforms: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi
printf '# stale\n' >> "${CASE}/.github/workflows/deploy.yml"
expect_violation "deploy.yml edited by hand under custom secrets is reported" "${CASE}" "deploy.yml"
new_case h4
python3 - "${CASE}/.github/modules.json" <<'PY'
import json
import sys
path = sys.argv[1]
registry = json.load(open(path))
registry["secrets"] = {"default": "WARD KEY"}
json.dump(registry, open(path, "w"), indent=2)
PY
conform check "${CASE}"
if [ "${STATUS}" -eq 1 ] && grep -q '^::error::secrets:' "${OUT}"; then
  pass "conform prints the secrets error for an invalid secrets key"
else
  fail "conform prints the secrets error for an invalid secrets key: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

echo "# ref"
new_case r
python3 "${RENDER}" --root "${CASE}" --ref v1-beta >/dev/null 2>&1 || fail "render.py --ref v1-beta"
STATUS=0
python3 "${CONFORM}" --root "${CASE}" --mode check --ref v1-beta >"${OUT}" 2>&1 || STATUS=$?
if [ "${STATUS}" -eq 0 ]; then
  pass "project rendered with --ref v1-beta conforms with --ref v1-beta"
else
  fail "project rendered with --ref v1-beta conforms with --ref v1-beta: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi
expect_violation "project rendered with --ref v1-beta fails without --ref" "${CASE}" "pr.yml"

echo "# i: service outside the catalog"
new_case i
python3 - "${CASE}/.github/modules.json" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    data = json.load(handle)
data["modules"]["core"]["services"] = ["mysql"]
with open(path, "w", encoding="utf-8") as handle:
    json.dump(data, handle)
PY
expect_violation "unknown service mysql is reported" "${CASE}" "mysql"
new_case workers
python3 - "${CASE}/.github/modules.json" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    data = json.load(handle)
data["modules"]["core"].setdefault("code", {})["test_workers"] = 0
with open(path, "w", encoding="utf-8") as handle:
    json.dump(data, handle)
PY
expect_violation "invalid test_workers is reported" "${CASE}" "core.code.test_workers: must be an integer >= 1"

echo "# promote: key makes promote.yml, regression and e2e part of the standard"
build_promote_project() {
  proj="${1}"
  cp -R "${WORK}/good" "${proj}"
  python3 - "${proj}/.github/modules.json" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    data = json.load(handle)
data["promote"] = {"max_per_day": 10}
with open(path, "w", encoding="utf-8") as handle:
    json.dump(data, handle)
PY
  module_dirs | while read -r _ code _; do
    mkdir -p "${proj}/${code}/run"
    printf '#!/bin/sh\n' > "${proj}/${code}/run/regression"
    printf '#!/bin/sh\n' > "${proj}/${code}/run/e2e"
  done
  python3 "${RENDER}" --root "${proj}" >/dev/null 2>&1 || fail "render.py produces the promote fixture workflows"
}

build_promote_project "${WORK}/promote-good"
conform check "${WORK}/promote-good"
if [ "${STATUS}" -eq 0 ] && [ -f "${WORK}/promote-good/.github/workflows/promote.yml" ]; then
  pass "conformant promote project exits 0 and has promote.yml"
else
  fail "conformant promote project exits 0 and has promote.yml: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

promote_case() {
  CASE="${WORK}/case-${1}"
  cp -R "${WORK}/promote-good" "${CASE}"
}

promote_case p1
printf '# drift\n' >> "${CASE}/.github/workflows/promote.yml"
expect_violation "divergent promote.yml is reported" "${CASE}" "promote.yml differs from the render"

promote_case p2
rm -f "${CASE}/.github/workflows/promote.yml"
expect_violation "missing promote.yml with the key is reported" "${CASE}" "promote.yml differs from the render (missing)"

promote_case p3
rm "${CASE}/modules/core/code/run/e2e"
expect_violation "missing e2e hook with the key is reported" "${CASE}" "e2e"
if grep '^::error::' "${OUT}" | grep -qi 'core'; then
  pass "missing e2e hook names the module"
else
  fail "missing e2e hook names the module: out=$(tr '\n' ' ' < "${OUT}")"
fi

promote_case p4
rm "${CASE}/services/events/run/regression"
expect_violation "missing regression hook with the key is reported" "${CASE}" "regression"

promote_case p5
rm "${CASE}/modules/gateway/code/run/e2e"
printf '#!/bin/sh\n' > "${CASE}/modules/gateway/code/ci/checks/e2e.sh"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "ci/checks/e2e.sh satisfies the e2e hook"
else
  fail "ci/checks/e2e.sh satisfies the e2e hook: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

promote_case p6
rm "${CASE}/modules/engine/code/run/regression"
printf '#!/bin/sh\n' > "${CASE}/modules/engine/code/ci/checks/regression.sh"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "ci/checks/regression.sh satisfies the regression hook"
else
  fail "ci/checks/regression.sh satisfies the regression hook: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

promote_case p7
python3 "${RENDER}" --root "${CASE}" --ref v1-beta >/dev/null 2>&1 || true
expect_violation "promote.yml rendered with another ref is reported" "${CASE}" "promote.yml"

new_case n1
rm -f "${CASE}/modules/core/code/run/e2e" "${CASE}/modules/core/code/run/regression"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ] && ! grep -qi 'e2e\|regression' "${OUT}"; then
  pass "without the promote key absent e2e and regression do not fail"
else
  fail "without the promote key absent e2e and regression do not fail: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

new_case n2
printf '#!/bin/sh\n' > "${CASE}/modules/core/code/ci/checks/e2e.sh"
printf '#!/bin/sh\n' > "${CASE}/modules/core/code/ci/checks/regression.sh"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "without the promote key e2e.sh and regression.sh are still in the vocabulary"
else
  fail "without the promote key e2e.sh and regression.sh are still in the vocabulary: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

new_case n3
printf 'name: promote\n' > "${CASE}/.github/workflows/promote.yml"
expect_violation "promote.yml without the key is an undeclared workflow" "${CASE}" "promote.yml"

promote_case p8
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ] && ! grep -q 'promote.yml is not part of the standard' "${OUT}"; then
  pass "promote.yml with the key is not an undeclared extra workflow"
else
  fail "promote.yml with the key is not an undeclared extra workflow: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

echo "# sentry: key was removed"
CASE="${WORK}/removed-sentry"
cp -R "${WORK}/good" "${CASE}"
python3 - "${CASE}/.github/modules.json" <<'PY2'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    data = json.load(handle)
data["sentry"] = {"org": "brazza-tech", "project": "has_warranty"}
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(data, handle)
PY2
expect_violation "sentry key is reported as removed" "${CASE}" "'sentry' was removed: delete it from .github/modules.json"

new_case sn
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ] && ! grep -rqi 'sentry' "${CASE}/.github/workflows" "${OUT}"; then
  pass "without the sentry key nothing changes"
else
  fail "without the sentry key nothing changes: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

echo "# autofix and fix keys were removed"
for key in autofix fix; do
  CASE="${WORK}/removed-${key}"
  cp -R "${WORK}/good" "${CASE}"
  python3 - "${CASE}/.github/modules.json" "${key}" <<'PY3'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    data = json.load(handle)
data[sys.argv[2]] = {}
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(data, handle)
PY3
  expect_violation "${key} key is reported as removed" "${CASE}" "'${key}' was removed: delete it from .github/modules.json"
done

for wf in autofix.yml fix.yml sentry-intake.yml; do
  new_case "gone-${wf%.yml}"
  printf 'name: gone\n' > "${CASE}/.github/workflows/${wf}"
  expect_violation "${wf} is an undeclared workflow" "${CASE}" "${wf} is not part of the standard"
done

echo "# step summary on divergence"
new_case s
printf '# drift\n' >> "${CASE}/.github/workflows/pr.yml"
SUMMARY="${WORK}/summary.md"
: > "${SUMMARY}"
STATUS=0
GITHUB_STEP_SUMMARY="${SUMMARY}" python3 "${CONFORM}" --root "${CASE}" --mode check >/dev/null 2>&1 || STATUS=$?
if [ "${STATUS}" -eq 1 ] && [ -s "${SUMMARY}" ]; then
  pass "divergence writes the expected diff to GITHUB_STEP_SUMMARY"
else
  fail "divergence writes the expected diff to GITHUB_STEP_SUMMARY: status=${STATUS}"
fi

echo "# fix mode was removed in v4"
new_case fx1
printf '# drift\n' >> "${CASE}/.github/workflows/pr.yml"
before="$(cksum < "${CASE}/.github/workflows/pr.yml")"
STATUS=0
GH_PIPELINES_TOKEN=token python3 "${CONFORM}" --root "${CASE}" --mode fix >"${OUT}" 2>&1 || STATUS=$?
after="$(cksum < "${CASE}/.github/workflows/pr.yml")"
if [ "${STATUS}" -eq 2 ] && grep -qxF '::error::the fix mode was removed in v4' "${OUT}" && [ "${before}" = "${after}" ]; then
  pass "fix mode exits 2 with the removal message and writes nothing"
else
  fail "fix mode exits 2 with the removal message and writes nothing: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

new_case fx2
rm -rf "${CASE}/.git"
STATUS=0
env -u GH_PIPELINES_TOKEN python3 "${CONFORM}" --root "${CASE}" --mode fix >"${OUT}" 2>&1 || STATUS=$?
if [ "${STATUS}" -eq 2 ] && grep -qxF '::error::the fix mode was removed in v4' "${OUT}"; then
  pass "fix mode without token and without git exits 2 with the removal message"
else
  fail "fix mode without token and without git exits 2 with the removal message: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

echo "# write regenerates the workflows in the working tree"
new_case wr1
printf '# drift\n' >> "${CASE}/.github/workflows/pr.yml"
printf '# drift\n' >> "${CASE}/.github/workflows/deploy.yml"
STATUS=0
env -u GH_PIPELINES_TOKEN python3 "${CONFORM}" --root "${CASE}" --mode write >"${OUT}" 2>"${WORK}/err" || STATUS=$?
if [ "${STATUS}" -eq 0 ] \
  && cmp -s "${CASE}/.github/workflows/pr.yml" "${WORK}/good/.github/workflows/pr.yml" \
  && cmp -s "${CASE}/.github/workflows/deploy.yml" "${WORK}/good/.github/workflows/deploy.yml" \
  && grep -q 'pr.yml' "${OUT}" && grep -q 'deploy.yml' "${OUT}" \
  && ! grep -q 'main.yml' "${OUT}"; then
  pass "write regenerates the drifted workflows, lists them and exits 0 outside git and without token"
else
  fail "write regenerates the drifted workflows, lists them and exits 0 outside git and without token: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ]; then
  pass "check passes after write"
else
  fail "check passes after write: status=${STATUS}"
fi

echo "# write does not commit nor push"
BARE="${WORK}/origin.git"
git init -q --bare "${BARE}"
new_case wr2
printf '# drift\n' >> "${CASE}/.github/workflows/pr.yml"
(
  cd "${CASE}"
  git init -q
  git checkout -q -b main
  git add -A
  git commit -qm base
  git remote add origin "${BARE}"
  git push -q origin main
)
base_head="$(git -C "${CASE}" rev-parse HEAD)"
STATUS=0
env -u GITHUB_HEAD_REF GH_PIPELINES_TOKEN=token CONFORM_PUSH_URL="${BARE}" \
  python3 "${CONFORM}" --root "${CASE}" --mode write >"${OUT}" 2>"${WORK}/err" || STATUS=$?
if [ "${STATUS}" -eq 0 ] \
  && [ "$(git -C "${CASE}" rev-parse HEAD)" = "${base_head}" ] \
  && [ "$(git -C "${BARE}" rev-parse main)" = "${base_head}" ] \
  && [ "$(git -C "${CASE}" rev-list --count HEAD)" = "1" ] \
  && cmp -s "${CASE}/.github/workflows/pr.yml" "${WORK}/good/.github/workflows/pr.yml" \
  && [ -n "$(git -C "${CASE}" status --porcelain)" ]; then
  pass "write leaves the change uncommitted and pushes nothing"
else
  fail "write leaves the change uncommitted and pushes nothing: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

echo "# write when already conformant"
new_case wr3
before="$(cd "${CASE}/.github/workflows" && cksum *.yml)"
STATUS=0
python3 "${CONFORM}" --root "${CASE}" --mode write >"${OUT}" 2>&1 || STATUS=$?
after="$(cd "${CASE}/.github/workflows" && cksum *.yml)"
if [ "${STATUS}" -eq 0 ] && [ "${before}" = "${after}" ]; then
  pass "write on a conformant project exits 0 and changes no byte"
else
  fail "write on a conformant project exits 0 and changes no byte: status=${STATUS}"
fi

echo "# check prints the local regeneration command"
new_case ck1
printf '# drift\n' >> "${CASE}/.github/workflows/pr.yml"
before="$(cksum < "${CASE}/.github/workflows/pr.yml")"
conform check "${CASE}"
after="$(cksum < "${CASE}/.github/workflows/pr.yml")"
if [ "${STATUS}" -eq 1 ] && grep '^::error::' "${OUT}" | grep -q -- '--mode write' && [ "${before}" = "${after}" ]; then
  pass "check with drift exits 1 and prints the --mode write command on stdout"
else
  fail "check with drift exits 1 and prints the --mode write command on stdout: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

echo "# GH_PIPELINES_TOKEN changes nothing in check"
STATUS=0
GH_PIPELINES_TOKEN=token python3 "${CONFORM}" --root "${CASE}" --mode check >"${WORK}/out-token" 2>&1 || STATUS=$?
after_token="$(cksum < "${CASE}/.github/workflows/pr.yml")"
if [ "${STATUS}" -eq 1 ] && [ "${before}" = "${after_token}" ] && cmp -s "${OUT}" "${WORK}/out-token"; then
  pass "check output and exit code ignore GH_PIPELINES_TOKEN"
else
  fail "check output and exit code ignore GH_PIPELINES_TOKEN: status=${STATUS}"
fi
STATUS=0
GH_PIPELINES_TOKEN=token python3 "${CONFORM}" --root "${WORK}/good" --mode check >"${OUT}" 2>&1 || STATUS=$?
if [ "${STATUS}" -eq 0 ]; then
  pass "conformant check with GH_PIPELINES_TOKEN exits 0"
else
  fail "conformant check with GH_PIPELINES_TOKEN exits 0: status=${STATUS}"
fi

echo "# agent: the key is ignored and agent-image.yml is not part of the standard"
cp -R "${WORK}/good" "${WORK}/agent-good"
python3 - "${WORK}/agent-good/.github/modules.json" <<'PY4'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    data = json.load(handle)
data["modules"]["core"]["agent"] = {}
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(data, handle)
PY4
python3 "${RENDER}" --root "${WORK}/agent-good" >/dev/null 2>&1 || fail "render.py renders a project with the agent key"
conform check "${WORK}/agent-good"
if [ "${STATUS}" -eq 0 ] && [ ! -e "${WORK}/agent-good/.github/workflows/agent-image.yml" ]; then
  pass "project with the agent key exits 0 and has no agent-image.yml"
else
  fail "project with the agent key exits 0 and has no agent-image.yml: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

CASE="${WORK}/case-ag-stale"
cp -R "${WORK}/agent-good" "${CASE}"
printf 'name: agent-image\n' > "${CASE}/.github/workflows/agent-image.yml"
expect_violation "stale agent-image.yml is an undeclared workflow even with the key" "${CASE}" "agent-image.yml is not part of the standard"
new_case ag-stale-nokey
printf 'name: agent-image\n' > "${CASE}/.github/workflows/agent-image.yml"
expect_violation "stale agent-image.yml without the key is an undeclared workflow" "${CASE}" "agent-image.yml is not part of the standard"

echo "# timeout_minutes: conform shows the render message"
for pair in bool:true string:'"10"' decimal:2.5 zero:0 sixtyone:61; do
  name="${pair%%:*}"
  value="${pair#*:}"
  CASE="${WORK}/case-timeout-${name}"
  rm -rf "${CASE}"
  mkdir -p "${CASE}/.github"
  printf '{"shared": [".github/"], "modules": {"solo": {"code": {"timeout_minutes": %s}}}}\n' "${value}" > "${CASE}/.github/modules.json"
  conform check "${CASE}"
  want='::error::timeout_minutes: modules.solo.code.timeout_minutes must be an integer from 1 to 60'
  if [ "${STATUS}" -eq 1 ] && grep -qxF -- "${want}" "${OUT}"; then
    pass "conform timeout_minutes ${value} prints the exact error"
  else
    fail "conform timeout_minutes ${value} prints the exact error: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
  fi
done

echo "# environments: production only is part of the standard"
set_registry() {
  python3 - "${1}/.github/modules.json" "${2}" "${3}" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    data = json.load(handle)
data[sys.argv[2]] = json.loads(sys.argv[3])
with open(path, "w", encoding="utf-8") as handle:
    json.dump(data, handle)
PY
}

cp -R "${WORK}/good" "${WORK}/env-prod"
set_registry "${WORK}/env-prod" environments '["production"]'
python3 "${RENDER}" --root "${WORK}/env-prod" >/dev/null 2>&1 || fail "render.py produces the production-only workflows"
conform check "${WORK}/env-prod"
if [ "${STATUS}" -eq 0 ] && [ -f "${WORK}/env-prod/.github/workflows/deploy.yml" ] && ! grep -qi staging "${WORK}/env-prod/.github/workflows/deploy.yml"; then
  pass "conformant production-only project exits 0 with a deploy.yml without staging"
else
  fail "conformant production-only project exits 0 with a deploy.yml without staging: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

CASE="${WORK}/case-env-drift"
cp -R "${WORK}/env-prod" "${CASE}"
cp "${WORK}/good/.github/workflows/deploy.yml" "${CASE}/.github/workflows/deploy.yml"
expect_violation "a staging deploy.yml in a production-only registry is reported" "${CASE}" "deploy.yml differs from the render"

CASE="${WORK}/case-env-promote-stale"
cp -R "${WORK}/env-prod" "${CASE}"
printf 'name: promote\n' > "${CASE}/.github/workflows/promote.yml"
expect_violation "promote.yml in a production-only registry is an undeclared workflow" "${CASE}" "promote.yml"

CASE="${WORK}/case-env-switch"
cp -R "${WORK}/good" "${CASE}"
set_registry "${CASE}" environments '["production"]'
expect_violation "switching the registry to production only without re-rendering is reported" "${CASE}" "deploy.yml differs from the render"

for pair in empty:'[]' duplicate:'["production","production"]' unknown:'["dev"]' reversed:'["production","staging"]'; do
  name="${pair%%:*}"
  cp -R "${WORK}/good" "${WORK}/env-bad-${name}"
  set_registry "${WORK}/env-bad-${name}" environments "${pair#*:}"
  expect_violation "environments ${name} is reported by conform" "${WORK}/env-bad-${name}" "environments"
done

cp -R "${WORK}/good" "${WORK}/env-promote-prod"
set_registry "${WORK}/env-promote-prod" environments '["production"]'
set_registry "${WORK}/env-promote-prod" promote '{}'
expect_violation "promote with environments [production] is reported by conform" "${WORK}/env-promote-prod" "environments"

echo "# no-seed: seeds never run in production"
conform check "${WORK}/good"
if [ "${STATUS}" -eq 0 ] && ! grep -qi 'seed' "${OUT}"; then
  pass "a clean project is not reported by the no-seed check"
else
  fail "a clean project is not reported by the no-seed check: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

new_case seed1
mkdir -p "${CASE}/modules/core/code/run"
printf '#!/bin/sh\nbin/rails db:seed\nexec bin/rails server\n' > "${CASE}/modules/core/code/run/server"
expect_violation "db:seed in run/server is reported" "${CASE}" "module core: modules/core/code/run/server runs db:seed; seeds never run in production"

new_case seed2
printf '#!/bin/sh\nset -eu\nrails db:setup\n' > "${CASE}/modules/core/infra/ci/deploy/deployment.sh"
expect_violation "db:setup in ci/deploy/deployment.sh is reported" "${CASE}" "module core: modules/core/infra/ci/deploy/deployment.sh runs db:setup; seeds never run in production"

new_case seed3
printf 'FROM ruby:3.4\nRUN bin/rails db:reset\n' > "${CASE}/modules/core/code/Dockerfile"
expect_violation "db:reset in a Dockerfile is reported" "${CASE}" "module core: modules/core/code/Dockerfile runs db:reset; seeds never run in production"

new_case seed4
mkdir -p "${CASE}/modules/core/code/run"
printf '#!/bin/sh\nbin/rails db:prepare\nbin/rails db:migrate\n' > "${CASE}/modules/core/code/run/server"
printf 'FROM ruby:3.4\nRUN bin/rails db:migrate\n' > "${CASE}/modules/core/code/Dockerfile"
printf '#!/bin/sh\nset -eu\nrails db:prepare\n' > "${CASE}/modules/core/infra/ci/deploy/deployment.sh"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ] && ! grep -qi 'seed' "${OUT}"; then
  pass "db:prepare and db:migrate are not reported"
else
  fail "db:prepare and db:migrate are not reported: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

new_case seed5
mkdir -p "${CASE}/modules/core/code/run" "${CASE}/modules/core/code/bin"
printf '#!/bin/sh\nbin/rails db:seed\n' > "${CASE}/modules/core/code/run/db.seed"
printf '#!/bin/sh\nbin/rails db:setup\n' > "${CASE}/modules/core/code/bin/setup"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ] && ! grep -qi 'seed' "${OUT}"; then
  pass "seeds in run/db.seed and bin/setup are not reported"
else
  fail "seeds in run/db.seed and bin/setup are not reported: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi

echo "# the previous format of pr.yml passes with a warning, so moving the tag breaks no project"
new_case previous
(cd "${ROOT}/actions/conform" && python3 -c '
import sys, render
project = render.load_project(sys.argv[1])
open(sys.argv[1] + "/.github/workflows/pr.yml", "w", newline="\n").write(render.previous_formats(project)["pr.yml"])
' "${CASE}")
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ] && grep -q '^::warning::.github/workflows/pr.yml is in the previous format' "${OUT}" \
  && grep -q '^    if: \${{ fromJSON(needs.prepare.outputs.changes).core.any }}$' "${CASE}/.github/workflows/pr.yml"; then
  pass "the previous pr.yml passes with a warning"
else
  fail "the previous pr.yml passes with a warning: status=${STATUS} out=$(tr '\n' ' ' < "${OUT}")"
fi
printf '# drift\n' >> "${CASE}/.github/workflows/pr.yml"
expect_violation "an edited previous pr.yml is still drift" "${CASE}" "pr.yml"
conform write "${CASE}"
conform check "${CASE}"
if [ "${STATUS}" -eq 0 ] && ! grep -q '^::warning::' "${OUT}" && grep -q 'module: \[ core \]' "${CASE}/.github/workflows/pr.yml"; then
  pass "write moves the previous pr.yml to the current format"
else
  fail "write moves the previous pr.yml to the current format: status=${STATUS}"
fi

echo
echo "passed=${PASSED} failed=${FAILED}"
[ "${FAILED}" -eq 0 ] || exit 1
