#!/bin/sh
# run.sh — fixture tests for actions/together and the steps of actions/step that
# serve it: present.sh, ready.sh and save.py.
#
# Usage: sh tests/together/run.sh
set -eu

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
TOGETHER="${ROOT}/actions/together/together.py"
SAVE="${ROOT}/actions/step/save.py"
PRESENT="${ROOT}/actions/step/present.sh"
READY="${ROOT}/actions/step/ready.sh"
MARK="${ROOT}/actions/step/mark.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASSED=0
FAILED=0
STATUS=0

ok() {
  echo "PASS ${1}"
  PASSED=$(( PASSED + 1 ))
}

ko() {
  echo "FAIL ${1}"
  FAILED=$(( FAILED + 1 ))
}

is() {
  if [ "${2}" = "${3}" ]; then ok "${1}"; else ko "${1}: want '${3}', got '${2}'"; fi
}

has() {
  if grep -qF -- "${3}" "${2}" 2>/dev/null; then ok "${1}"; else ko "${1}: '${3}' not in $(cat "${2}" 2>/dev/null)"; fi
}

lacks() {
  if grep -qF -- "${3}" "${2}" 2>/dev/null; then ko "${1}: '${3}' in ${2##*/}"; else ok "${1}"; fi
}

mode_of() {
  python3 -c 'import os, stat, sys; print(oct(stat.S_IMODE(os.stat(sys.argv[1]).st_mode)))' "${1}"
}

alive() {
  state="$(ps -o stat= -p "${1}" 2>/dev/null | tr -d ' ')"
  case "${state}" in ''|Z*) return 1 ;; *) return 0 ;; esac
}

new_case() {
  CASE="${WORK}/${1}"
  SIDE="${CASE}/side"
  RT="${CASE}/runner"
  HOOKS="${RT}/pipelines-hooks"
  mkdir -p "${SIDE}/ci/deploy" "${RT}"
  : > "${CASE}/summary"
}

hook() {
  printf '#!/bin/sh\n%s\n' "${2}" > "${SIDE}/ci/deploy/${1}.sh"
}

# save <step> [VARIABLE=value...]: what actions/step does in setup mode
save() {
  step="${1}"
  shift
  env RUNNER_TEMP="${RT}" STEP="${step}" "$@" python3 "${SAVE}" > "${CASE}/save.log" 2>&1
}

together() {
  STATUS=0
  (cd "${SIDE}" && env RUNNER_TEMP="${RT}" GITHUB_STEP_SUMMARY="${CASE}/summary" python3 "${TOGETHER}" "$@") \
    > "${CASE}/${1}.log" 2>&1 || STATUS=$?
}

WAIT_FOR='n=0; while [ ! -e "../$1" ]; do n=$((n + 1)); [ "$n" -lt 100 ] || exit 9; sleep 0.1; done'

echo "# both hooks run at the same time"
new_case parallel
hook deployment "set -- migrate.up; touch ../deployment.up; ${WAIT_FOR}; echo deployment-done"
hook migrate "set -- deployment.up; touch ../migrate.up; ${WAIT_FOR}; echo migrate-done"
save deployment
save migrate
together run
is "each hook sees the other one running" "${STATUS}" 0
has "the deployment output goes to the log" "${CASE}/run.log" deployment-done
lacks "the migrate output is kept for the report" "${CASE}/run.log" migrate-done
is "the migrate log is private" "$(mode_of "${HOOKS}/migrate.log")" 0o600
together report
is "report of a green migrate exits 0" "${STATUS}" 0
has "report prints the migrate log" "${CASE}/report.log" migrate-done
if [ -e "${HOOKS}/migrate.log" ] || [ -e "${HOOKS}/migrate.result" ]; then ko "report removes the log and the result"; else ok "report removes the log and the result"; fi

echo "# failures"
new_case migrate-fails
hook deployment 'sleep 0.3; echo deployment-done'
hook migrate 'echo "::error::boom"; exit 3'
save deployment
save migrate
together run
is "a failed migrate does not fail the deployment step" "${STATUS}" 0
has "the deployment finishes" "${CASE}/run.log" deployment-done
together report
is "report exits with the migrate code" "${STATUS}" 3
has "report keeps the workflow commands at the start of the line" "${CASE}/report.log" "::error::boom"
is "workflow commands are not prefixed" "$(grep -c '^::error::boom$' "${CASE}/report.log")" 1
has "report names the failure" "${CASE}/report.log" "::error::migrate failed (exit 3)"

new_case deployment-fails
hook deployment 'exit 4'
hook migrate 'sleep 0.5; echo migrate-done'
save deployment
save migrate
together run
is "a failed deployment fails the step with its code" "${STATUS}" 4
has "the deployment failure is named" "${CASE}/run.log" "::error::deployment failed (exit 4)"
together report
is "the migrate still finishes" "${STATUS}" 0
has "the migrate log survives a failed deployment" "${CASE}/report.log" migrate-done

new_case both-fail
hook deployment 'exit 4'
hook migrate 'exit 5'
save deployment
save migrate
together run
is "both failing exits with the deployment code" "${STATUS}" 4
together report
is "both failing reports the migrate code" "${STATUS}" 5

echo "# optional migrate and missing snapshots"
new_case no-migrate
hook deployment 'echo deployment-done'
save deployment
together run
is "a module without migrate deploys" "${STATUS}" 0
together report
is "report of a missing migrate exits 0" "${STATUS}" 0
has "report says the hook was skipped" "${CASE}/report.log" "skipping (optional hook)"

new_case no-deployment
hook deployment 'echo never'
together run
is "without the deployment snapshot the step fails" "${STATUS}" 1
lacks "the deployment never ran" "${CASE}/run.log" never
together report
is "report without a result fails" "${STATUS}" 1
has "report says migrate did not finish" "${CASE}/report.log" "::error::migrate did not finish"

together bogus
if [ "${STATUS}" -ne 0 ]; then ok "an unknown command fails"; else ko "an unknown command fails"; fi

echo "# each hook has its own environment"
new_case environment
SHOW='echo "$STEP who=${WHO:-} leak=${LEAK:-} mine=${GITHUB_MINE:-} old=${GITHUB_OLD:-}" > "../$STEP.env"
echo "out=1" >> "$GITHUB_OUTPUT"
echo "LEAKED=1" >> "$GITHUB_ENV"
echo /nowhere >> "$GITHUB_PATH"
echo "summary of $STEP" >> "$GITHUB_STEP_SUMMARY"'
hook deployment "sleep 0.3; ${SHOW}"
hook migrate "${SHOW}"
save deployment WHO=deployment GITHUB_OLD=snapshot SECRET_VALUE=zzz-secret-value
save migrate WHO=migrate GITHUB_OLD=snapshot SECRET_VALUE=zzz-secret-value
is "the snapshot is private" "$(mode_of "${HOOKS}/deployment.json")" 0o600
is "the snapshot folder is private" "$(mode_of "${HOOKS}")" 0o700
lacks "saving prints no value" "${CASE}/save.log" zzz-secret-value
: > "${CASE}/output"
: > "${CASE}/env"
: > "${CASE}/path"
export LEAK=other-setup GITHUB_MINE=now GITHUB_OUTPUT="${CASE}/output" GITHUB_ENV="${CASE}/env" GITHUB_PATH="${CASE}/path"
together run
unset LEAK GITHUB_MINE GITHUB_OUTPUT GITHUB_ENV GITHUB_PATH
is "the environment run exits 0" "${STATUS}" 0
is "deployment sees its own snapshot and the current runner variables" "$(cat "${CASE}/deployment.env")" "deployment who=deployment leak= mine=now old="
is "migrate sees its own snapshot and the current runner variables" "$(cat "${CASE}/migrate.env")" "migrate who=migrate leak= mine=now old="
is "hook outputs do not leave the step" "$(cat "${CASE}/output" "${CASE}/env" "${CASE}/path")" ""
is "summaries are appended, deployment first" "$(tr '\n' '|' < "${CASE}/summary")" "summary of deployment|summary of migrate|"
if ls "${HOOKS}"/*.json >/dev/null 2>&1; then ko "snapshots are removed"; else ok "snapshots are removed"; fi
together report
lacks "no snapshot value in the run log" "${CASE}/run.log" zzz-secret-value
lacks "no snapshot value in the report log" "${CASE}/report.log" zzz-secret-value

echo "# cancellation leaves no process alive"
new_case cancel
LINGER='sleep 60 & echo "$$ $!" > "../$STEP.pids"; wait'
hook deployment "${LINGER}"
hook migrate "trap '' TERM; ${LINGER}"
save deployment
save migrate
(cd "${SIDE}" && exec env RUNNER_TEMP="${RT}" python3 "${TOGETHER}" run > "${CASE}/run.log" 2>&1) &
runner=$!
n=0
while [ ! -s "${CASE}/deployment.pids" ] || [ ! -s "${CASE}/migrate.pids" ]; do
  n=$(( n + 1 ))
  [ "${n}" -lt 100 ] || break
  sleep 0.1
done
kill -TERM "${runner}"
STATUS=0
wait "${runner}" || STATUS=$?
is "SIGTERM exits 143" "${STATUS}" 143
left=""
for pid in $(cat "${CASE}/deployment.pids" "${CASE}/migrate.pids"); do
  if alive "${pid}"; then left="${left} ${pid}"; fi
done
is "no hook process survives SIGTERM" "${left}" ""
if [ -s "${HOOKS}/migrate.result" ]; then ok "a cancelled migrate has a result"; else ko "a cancelled migrate has a result"; fi
if ls "${HOOKS}"/*.json >/dev/null 2>&1; then ko "snapshots are removed on cancel"; else ok "snapshots are removed on cancel"; fi

new_case background
hook deployment 'sleep 60 >/dev/null 2>&1 & echo $! > ../background.pid'
save deployment
together run
is "a hook that leaves a background process still ends" "${STATUS}" 0
if alive "$(cat "${CASE}/background.pid")"; then ko "a background process does not survive the step"; else ok "a background process does not survive the step"; fi

echo "# present.sh: an absent optional hook is not set up"
new_case present
present() {
  : > "${CASE}/present.out"
  STATUS=0
  (cd "${SIDE}" && env GITHUB_OUTPUT="${CASE}/present.out" STEP="${1}" MODE="${2:-run}" sh "${PRESENT}") > "${CASE}/present.log" 2>&1 || STATUS=$?
}
for step in migrate rollout notify start; do
  present "${step}"
  is "${step} without script is absent" "$(cat "${CASE}/present.out")" "present=false"
  has "${step} without script says why" "${CASE}/present.log" "no ci/deploy/${step}.sh in ${SIDE}: skipping (optional hook)"
  hook "${step}" 'echo x'
  present "${step}"
  is "${step} with script is present" "$(cat "${CASE}/present.out")" "present=true"
done
for step in apply deployment verify lint; do
  present "${step}"
  is "${step} without script still runs and fails in the hook" "$(cat "${CASE}/present.out")" "present=true"
done
present deployment setup
is "mode setup is accepted" "${STATUS}" 0
present deployment other
is "another mode is an error" "${STATUS}" 1

echo "# ready.sh: toolchain and cache once per job and side"
new_case ready
ready() {
  : > "${CASE}/ready.out"
  env GITHUB_OUTPUT="${CASE}/ready.out" RUNNER_TEMP="${RT}" MODULE="${1}" SIDE="${2}" sh "${READY}"
  cat "${CASE}/ready.out"
}
mark() {
  env RUNNER_TEMP="${RT}" MODULE="${1}" SIDE="${2}" sh "${MARK}"
}
is "the first hook of a side prepares" "$(ready core infra)" "first=true"
is "reading twice without mark still prepares" "$(ready core infra)" "first=true"
mark core infra
is "after mark the next one does not" "$(ready core infra)" "first=false"
is "the other side prepares" "$(ready core code)" "first=true"
is "another module prepares" "$(ready gateway infra)" "first=true"

echo
echo "passed=${PASSED} failed=${FAILED}"
[ "${FAILED}" -eq 0 ] || exit 1
