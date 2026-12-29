#!/bin/sh
# run.sh — fixture tests for actions/apply-needed/needed.py.
#
# Usage: sh tests/apply_needed/run.sh
set -eu

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
NEEDED="${ROOT}/actions/apply-needed/needed.py"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASSED=0
FAILED=0

needed() {
  environment="${1}"
  module="${2}"
  tag="${3}"
  previous="${4}"
  out="${WORK}/output"
  : > "${out}"
  GITHUB_OUTPUT="${out}" ENVIRONMENT="${environment}" MODULE="${module}" TAG="${tag}" PREVIOUS="${previous}" OLDER="${OLDER:-}" \
    python3 "${NEEDED}" >/dev/null 2>&1 || true
  cat "${out}"
}

expect() {
  scenario="${1}"
  expected="${2}"
  got="$(needed "${3}" "${4}" "${5}" "${6}" | tr -d '\n')"
  if [ "${got}" = "needed=${expected}" ]; then
    echo "PASS ${scenario}"
    PASSED=$(( PASSED + 1 ))
  else
    echo "FAIL ${scenario}: expected needed=${expected}, got '${got}'"
    FAILED=$(( FAILED + 1 ))
  fi
}

commit_tag() {
  git add -A
  git commit -qm "${1}"
  git tag "${2}"
}

mkdir -p "${WORK}/repo/.github" "${WORK}/repo/docs" "${WORK}/repo/.ward"
mkdir -p "${WORK}/repo/modules/core/code" "${WORK}/repo/modules/core/infra"
mkdir -p "${WORK}/repo/modules/gateway/code" "${WORK}/repo/modules/gateway/infra"
cd "${WORK}/repo" || exit 1

cat > .github/modules.json <<'JSON'
{
  "shared": [".github/", ".ward/", "Makefile"],
  "modules": {
    "core": {
      "code": { "dir": "modules/core/code" },
      "infra": { "dir": "modules/core/infra" }
    },
    "gateway": {
      "code": { "dir": "modules/gateway/code" },
      "infra": { "dir": "modules/gateway/infra" }
    }
  }
}
JSON
printf 'x\n' > modules/core/code/app.txt
printf 'x\n' > modules/core/infra/main.txt
printf 'x\n' > modules/gateway/code/app.txt
printf 'x\n' > modules/gateway/infra/main.txt
printf 'x\n' > .ward/x
printf '# a\n' > docs/a.md
printf '# readme\n' > README.md

git init -q
git config user.email "fixture@example.com"
git config user.name "apply-needed fixture"
commit_tag base v1

echo "# environment and previous"
printf 'code\n' > modules/core/code/app.txt
commit_tag code v2
expect "production is always needed" true production core v2 v1
expect "empty previous is needed" true staging core v2 ""
expect "previous equal to tag is needed" true staging core v2 v2
expect "only code changed is not needed" false staging core v2 v1

echo "# infra"
printf 'infra\n' > modules/core/infra/main.txt
commit_tag infra v3
expect "infra changed is needed" true staging core v3 v2

echo "# shared"
printf 'shared\n' > .ward/x
commit_tag shared v4
expect "shared changed is needed" true staging core v4 v3
expect "shared changed is needed for another module" true staging gateway v4 v3

echo "# docs"
printf 'more\n' >> docs/a.md
printf 'more\n' >> README.md
commit_tag docs v5
expect "only docs changed is not needed" false staging core v5 v4

echo "# errors"
expect "missing tag is needed" true staging core v9 v1
expect "missing previous is needed" true staging core v5 v9

echo "# other module"
printf 'infra\n' > modules/gateway/infra/main.txt
commit_tag gateway v6
expect "another module infra changed is not needed" false staging core v6 v5
expect "own module infra changed is needed" true staging gateway v6 v5

echo "# intermediate steps"
printf 'tmp\n' > modules/core/infra/main.txt
git add -A
git commit -qm "infra change"
printf 'infra\n' > modules/core/infra/main.txt
commit_tag "infra revert" v7
expect "infra changed then reverted is needed" true staging core v7 v6
if git diff --quiet v6 v7 -- modules/core/infra; then
  echo "PASS net diff of the reverted infra is empty"
  PASSED=$(( PASSED + 1 ))
else
  echo "FAIL net diff of the reverted infra is empty"
  FAILED=$(( FAILED + 1 ))
fi

printf 'one\n' >> docs/a.md
git add -A
git commit -qm "docs one"
printf 'two\n' >> docs/a.md
commit_tag "docs two" v8
expect "several docs-only commits are not needed" false staging core v8 v7

printf 'one\n' > modules/core/code/app.txt
git add -A
git commit -qm "code one"
printf 'two\n' > modules/core/code/app.txt
commit_tag "code two" v9a
expect "several commits without infra change are not needed" false staging core v9a v8

count=0
while [ "${count}" -lt 41 ]; do
  count=$(( count + 1 ))
  printf '%s\n' "${count}" >> docs/a.md
  git add -A
  git commit -qm "docs ${count}"
done
git tag v10
expect "more than 40 commits is needed" true staging core v10 v9a

echo "# older"
OLDER=true expect "older is not needed in staging with an infra change" false staging core v3 v2
OLDER=true expect "older is not needed in production" false production core v2 v1
OLDER=true expect "older is not needed without a previous" false staging core v2 ""
OLDER=true expect "older is not needed when previous equals tag" false staging core v2 v2
OLDER=false expect "older false keeps production needed" true production core v2 v1
OLDER="" expect "empty older keeps the comparison" false staging core v2 v1

echo "# newest release recorded in the environment"
NEWEST="${ROOT}/actions/apply-needed/newest.py"
mkdir -p "${WORK}/bin"
cat > "${WORK}/bin/gh" <<'GH'
#!/bin/sh
page="${2##*&page=}"
echo "$2" >> "${GH_DIR}/calls"
if [ -f "${GH_DIR}/fail" ]; then
  left="$(cat "${GH_DIR}/fail")"
  if [ "${left}" -gt 0 ]; then
    echo $(( left - 1 )) > "${GH_DIR}/fail"
    echo "HTTP 500" >&2
    exit 1
  fi
fi
if [ -f "${GH_DIR}/page${page}" ]; then cat "${GH_DIR}/page${page}"; else echo '[]'; fi
GH
chmod 755 "${WORK}/bin/gh"

deployments() {
  python3 - "$@" <<'PY'
import json
import sys

out = []
for index, spec in enumerate(sys.argv[1:]):
    if spec == "bare":
        out.append({"id": index, "payload": {}})
    elif spec == "string":
        out.append({"id": index, "payload": "github-pages"})
    else:
        module, tag = spec.split(":", 1)
        out.append({"id": index, "payload": {"module": module, "tag": tag}})
print(json.dumps(out))
PY
}

ok() { echo "PASS ${1}"; PASSED=$(( PASSED + 1 )); }
ko() { echo "FAIL ${1}"; FAILED=$(( FAILED + 1 )); }

api() {
  GH_DIR="${WORK}/api-${1}"
  rm -rf "${GH_DIR}"
  mkdir -p "${GH_DIR}"
}

newest() {
  : > "${WORK}/newest.out"
  NEWEST_STATUS=0
  GH_DIR="${GH_DIR}" PATH="${WORK}/bin:${PATH}" GITHUB_REPOSITORY=acme/app GH_TOKEN=x RETRY_SECONDS=0 \
    GITHUB_OUTPUT="${WORK}/newest.out" INPUT_ENVIRONMENT=staging INPUT_MODULE=core INPUT_TAG="${1}" \
    python3 "${NEWEST}" >"${WORK}/newest.log" 2>&1 || NEWEST_STATUS=$?
}

expect_newest() {
  newest "${2}"
  got="$(tr '\n' ' ' < "${WORK}/newest.out")"
  if [ "${NEWEST_STATUS}" -eq 0 ] && [ "${got}" = "newest=${3} older=${4} " ]; then
    ok "${1}"
  else
    ko "${1}: status=${NEWEST_STATUS} got '${got}' $(cat "${WORK}/newest.log")"
  fi
}

a=core.2026-01-02.001
b=core.2026-01-02.002
c=core.2026-01-02.003
d=core.2026-01-02.004

api empty
expect_newest "first release of the environment" "${a}" "" false
api new
deployments "core:${b}" "core:${a}" > "${GH_DIR}/page1"
expect_newest "a new release is not older" "${c}" "${b}" false
expect_newest "a re-run of the newest recorded release is not older" "${b}" "${b}" false
expect_newest "lower than the last green release is older" "${a}" "${b}" true
api failed
deployments "core:${d}" "core:${c}" > "${GH_DIR}/page1"
expect_newest "the last green release under a newer failed one is older" "${c}" "${d}" true
api back
deployments "core:${a}" "core:${c}" "core:${b}" > "${GH_DIR}/page1"
expect_newest "after going back to 001, 002 is still older than 003" "${b}" "${c}" true
api integer
deployments "core:core.2026-01-02.999" > "${GH_DIR}/page1"
expect_newest "NNN compares as an integer" "core.2026-01-02.1000" "core.2026-01-02.999" false
deployments "core:core.2026-01-03.001" "core:core.2026-01-02.999" > "${GH_DIR}/page1"
expect_newest "the date wins over NNN" "core.2026-01-02.1000" "core.2026-01-03.001" true
api ignored
deployments bare string "gateway:gateway.2026-05-01.001" "core:not-a-release" "core:gateway.2026-05-01.001" "core:${a}" > "${GH_DIR}/page1"
expect_newest "other modules and deployments without the payload are ignored" "${b}" "${a}" false
api pages
python3 - > "${GH_DIR}/page1" <<'PY'
import json

print(json.dumps([{"id": n, "payload": {"module": "core", "tag": "core.2026-01-02.001"}} for n in range(100)]))
PY
deployments "core:${d}" > "${GH_DIR}/page2"
expect_newest "every page is read" "${c}" "${d}" true
if grep -qF 'repos/acme/app/deployments?environment=staging&per_page=100&page=2' "${GH_DIR}/calls"; then ok "the second page is asked for"; else ko "the second page is asked for: $(cat "${GH_DIR}/calls")"; fi

echo "# the API fails closed"
api retry
deployments "core:${b}" > "${GH_DIR}/page1"
echo 2 > "${GH_DIR}/fail"
expect_newest "the third attempt answers" "${a}" "${b}" true
api down
echo 99 > "${GH_DIR}/fail"
newest "${a}"
if [ "${NEWEST_STATUS}" -ne 0 ] && [ ! -s "${WORK}/newest.out" ]; then ok "an API that does not answer fails the step with no output"; else ko "an API that does not answer fails the step with no output: status=${NEWEST_STATUS} $(cat "${WORK}/newest.out")"; fi
if [ "$(wc -l < "${GH_DIR}/calls" | tr -d ' ')" = 3 ]; then ok "three attempts per page"; else ko "three attempts per page: $(wc -l < "${GH_DIR}/calls")"; fi
api garbage
echo 'not json' > "${GH_DIR}/page1"
newest "${a}"
if [ "${NEWEST_STATUS}" -ne 0 ] && [ ! -s "${WORK}/newest.out" ]; then ok "an unreadable answer fails the step"; else ko "an unreadable answer fails the step: status=${NEWEST_STATUS}"; fi

echo "# action"
if python3 -I -c 'import sys, yaml
a = yaml.safe_load(open(sys.argv[1]))
steps = a["runs"]["steps"]
ids = [s.get("id") for s in steps]
newest = next(s for s in steps if s.get("id") == "newest")
needed = next(s for s in steps if s.get("id") == "needed")
ok = ("force" not in a["inputs"] and ids.index("newest") < ids.index("needed")
      and "newest.py" in newest["run"] and not newest.get("continue-on-error")
      and needed["env"]["OLDER"] == "${{ steps.newest.outputs.older }}"
      and a["outputs"]["newest"]["value"] == "${{ steps.newest.outputs.newest }}"
      and a["outputs"]["older"]["value"] == "${{ steps.newest.outputs.older }}")
sys.exit(0 if ok else 1)' "${ROOT}/actions/apply-needed/action.yml"; then
  ok "action wires newest into needed and has no force input"
else
  ko "action wires newest into needed and has no force input"
fi

echo
echo "passed=${PASSED} failed=${FAILED}"
[ "${FAILED}" -eq 0 ] || exit 1
