#!/bin/sh
set -u

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
SCRIPT="${ROOT}/actions/promote/promote.py"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASSED=0
FAILED=0
OUT="${WORK}/output"
LOG="${WORK}/log"
CALLS="${WORK}/calls"
SUMMARY="${WORK}/summary"
STATUS=0
TAG=core.2026-11-21.010
MODULES='{"core":{"code":"modules/core/code","services":"postgres"}}'

mkdir -p "${WORK}/bin"
cat > "${WORK}/bin/gh" <<'GH'
#!/bin/sh
printf '%s\n' "$*" >> "${GH_CALLS}"
case "$*" in *"--input -"*) cat >> "${GH_CALLS}.stdin" ;; esac
case "$*" in
  *"POST"*"repos/o/r/deployments/"*"/statuses"*) echo '{"id":501}' ;;
  *"POST"*"repos/o/r/deployments"*) echo '{"id":500}' ;;
  *"api repos/o/r/deployments/"*"/statuses"*) echo '[{"state":"success"}]' ;;
  *"environment=staging"*) cat "${GH_STAGING}" ;;
  *"environment=production"*) cat "${GH_PRODUCTION}" ;;
  *"environment=qa"*) cat "${GH_QA}" ;;
  *"environment=live"*) cat "${GH_LIVE}" ;;
  *"environment=promoted"*) cat "${GH_PROMOTED}" ;;
esac
exit 0
GH
chmod 755 "${WORK}/bin/gh"

pass() {
  echo "PASS ${1}"
  PASSED=$(( PASSED + 1 ))
}

fail() {
  echo "FAIL ${1}"
  FAILED=$(( FAILED + 1 ))
}

dep() {
  printf '{"id":%s,"payload":{"module":"core","tag":"%s"%s}}' "${1}" "${2}" "${3:-}"
}

setup() {
  : > "${OUT}"
  : > "${LOG}"
  : > "${CALLS}"
  : > "${CALLS}.stdin"
  : > "${SUMMARY}"
  STAGING="${WORK}/staging.json"
  PRODUCTION="${WORK}/production.json"
  PROMOTED="${WORK}/promoted.json"
  echo "[$(dep 20 "${TAG}" ',"release_url":"https://r.example.com/10"')]" > "${STAGING}"
  echo "[$(dep 10 core.2026-11-20.001)]" > "${PRODUCTION}"
  echo '[]' > "${PROMOTED}"
}

run() {
  STATUS=0
  env ${PROD_MODE:+PRODUCTION="${PROD_MODE}"} PATH="${WORK}/bin:${PATH}" GH_CALLS="${CALLS}" GH_STAGING="${STAGING}" \
    GH_PRODUCTION="${PRODUCTION}" GH_QA="${QA:-${STAGING}}" GH_LIVE="${LIVE:-${PRODUCTION}}" GH_PROMOTED="${PROMOTED}" \
    GITHUB_REPOSITORY=o/r GH_TOKEN=tok GITHUB_OUTPUT="${OUT}" GITHUB_STEP_SUMMARY="${SUMMARY}" \
    python3 "${SCRIPT}" "$@" > "${LOG}" 2>&1 || STATUS=$?
}

run_target() {
  run target --tag "${1}" --event "${2:-workflow_run}" --modules "${3:-${MODULES}}"
}

run_decide() {
  run decide --tag "${TAG}" --module core --max-per-day "${1:-0}"
}

expect_ok() {
  if [ "${STATUS}" -ne 0 ]; then
    fail "${1}: exit ${STATUS}: $(cat "${LOG}")"
    return 1
  fi
  return 0
}

expect_fail() {
  if [ "${STATUS}" -eq 0 ]; then
    fail "${1}: expected non-zero exit"
    return 1
  fi
  return 0
}

log_have() {
  grep -qF -- "${2}" "${LOG}" && pass "${1}" || fail "${1}: '${2}' not in: $(cat "${LOG}")"
}

out_have() {
  grep -qxF -- "${2}" "${OUT}" && pass "${1}" || fail "${1}: '${2}' not in output: $(cat "${OUT}")"
}

summary_have() {
  grep -qF -- "${2}" "${SUMMARY}" "${LOG}" && pass "${1}" || fail "${1}: '${2}' not in summary: $(cat "${SUMMARY}") / log: $(cat "${LOG}")"
}

calls_have() {
  grep -qF -- "${2}" "${CALLS}" && pass "${1}" || fail "${1}: missing '${2}' in: $(cat "${CALLS}")"
}

stdin_have() {
  if tr -d ' \n' < "${CALLS}.stdin" | grep -qF -- "$(printf '%s' "${2}" | tr -d ' ')"; then
    pass "${1}"
  else
    fail "${1}: missing '${2}' in: $(cat "${CALLS}.stdin")"
  fi
}

calls_lack() {
  if grep -qF -- "${2}" "${CALLS}"; then
    fail "${1}: unexpected '${2}' in: $(cat "${CALLS}")"
  else
    pass "${1}"
  fi
}

# target

setup
run_target "${TAG}"
if expect_ok "target ok"; then
  out_have "target: module" "module=core"
  out_have "target: tag" "tag=${TAG}"
  out_have "target: code_dir" "code_dir=modules/core/code"
  out_have "target: services" "services=postgres"
  out_have "target: release_url" "release_url=https://r.example.com/10"
  calls_have "target: reads staging record" "environment=staging"
fi

setup
run_target "${TAG}"
if expect_ok "target infra_dir default"; then
  out_have "target: infra_dir defaults to the module infra dir" "infra_dir=modules/core/infra"
fi

setup
run_target "${TAG}" workflow_run '{"core":{"code":"modules/core/code","infra":"deploy/core","services":"postgres"}}'
if expect_ok "target infra_dir declared"; then
  out_have "target: infra_dir comes from the module infra" "infra_dir=deploy/core"
fi

setup
run_target "${TAG}" workflow_dispatch
if expect_ok "target dispatch"; then
  out_have "target dispatch: tag" "tag=${TAG}"
  out_have "target dispatch: release_url" "release_url=https://r.example.com/10"
fi

setup
run_target "main"
if expect_fail "invalid tag: branch name"; then
  log_have "invalid tag: branch name message" "invalid release tag"
fi

setup
run_target "core.2026-11-21.01"
if expect_fail "invalid tag: short NNN"; then
  log_have "invalid tag: short NNN message" "invalid release tag"
fi

setup
run_target "core.21-11-2026.001"
if expect_fail "invalid tag: bad date"; then
  log_have "invalid tag: bad date message" "invalid release tag"
fi

setup
run_target ""
if expect_fail "invalid tag: empty"; then
  log_have "invalid tag: empty message" "invalid release tag"
fi

setup
echo "[$(dep 21 core.2026-11-21.1000 ',"release_url":"https://r.example.com/1000"')]" > "${STAGING}"
run_target core.2026-11-21.1000
if expect_ok "target four-digit NNN"; then
  out_have "target four-digit NNN: tag" "tag=core.2026-11-21.1000"
fi

setup
run_target "api.2026-11-21.001"
if expect_fail "unknown module"; then
  log_have "unknown module message" "unknown module"
fi

setup
echo "[$(dep 20 "${TAG}")]" > "${STAGING}"
run_target "${TAG}"
if expect_fail "no release_url"; then
  log_have "no release_url message" "verify wrote no release_url for ${TAG}"
fi

setup
echo '[]' > "${STAGING}"
run_target "${TAG}"
expect_fail "no staging record" && pass "no staging record: rejected"

# decide

setup
echo "[$(dep 22 core.2026-11-21.011)]" > "${STAGING}"
run_decide
if expect_ok "superseded staging"; then
  out_have "superseded staging: outcome" "outcome=superseded"
  calls_lack "superseded staging: no workflow run" "workflow run"
  calls_lack "superseded staging: no record" "POST"
fi

setup
echo '[]' > "${STAGING}"
run_decide
if expect_ok "superseded staging: nothing green in staging"; then
  out_have "superseded staging nothing green: outcome" "outcome=superseded"
  calls_lack "superseded staging nothing green: no workflow run" "workflow run"
fi

setup
echo "[$(dep 20 "${TAG}")]" > "${STAGING}"
echo "[$(dep 11 core.2026-11-21.011)]" > "${PRODUCTION}"
run_decide
if expect_ok "superseded production: NNN 011 > 010"; then
  out_have "superseded production: outcome" "outcome=superseded"
  calls_lack "superseded production: no workflow run" "workflow run"
  calls_lack "superseded production: no record" "POST"
fi

setup
TAG=core.2026-11-21.009
echo "[$(dep 20 "${TAG}")]" > "${STAGING}"
echo "[$(dep 11 core.2026-11-21.010)]" > "${PRODUCTION}"
run_decide
if expect_ok "superseded production: 010 > 009"; then
  out_have "superseded production 010>009: outcome" "outcome=superseded"
  calls_lack "superseded production 010>009: no workflow run" "workflow run"
fi
TAG=core.2026-11-21.010

setup
TAG=core.2026-11-21.999
echo "[$(dep 20 "${TAG}")]" > "${STAGING}"
echo "[$(dep 11 core.2026-11-21.1000)]" > "${PRODUCTION}"
run_decide
if expect_ok "superseded production: 1000 > 999"; then
  out_have "superseded production 1000>999: outcome" "outcome=superseded"
  calls_lack "superseded production 1000>999: no workflow run" "workflow run"
fi
TAG=core.2026-11-21.010

setup
echo "[$(dep 11 core.2026-11-20.999)]" > "${PRODUCTION}"
run_decide
if expect_ok "older production by date"; then
  out_have "older production by date: promoted" "outcome=promoted"
fi

setup
echo "[$(dep 11 core.2026-11-22.001)]" > "${PRODUCTION}"
run_decide
if expect_ok "superseded production: newer date"; then
  out_have "superseded production newer date: outcome" "outcome=superseded"
fi

setup
echo '[]' > "${PRODUCTION}"
run_decide
if expect_ok "no production record"; then
  out_have "no production record: promoted" "outcome=promoted"
fi

setup
RECENT="$(python3 -c "import datetime as d; print((d.datetime.now(d.timezone.utc) - d.timedelta(hours=2)).strftime('%Y-%m-%dT%H:%M:%SZ'))")"
OLD="$(python3 -c "import datetime as d; print((d.datetime.now(d.timezone.utc) - d.timedelta(hours=30)).strftime('%Y-%m-%dT%H:%M:%SZ'))")"
echo "[{\"id\":31,\"created_at\":\"${RECENT}\",\"payload\":{\"module\":\"core\",\"tag\":\"core.2026-11-21.005\"}},{\"id\":32,\"created_at\":\"${RECENT}\",\"payload\":{\"module\":\"api\",\"tag\":\"api.2026-11-21.001\"}},{\"id\":33,\"created_at\":\"${OLD}\",\"payload\":{\"module\":\"core\",\"tag\":\"core.2026-11-20.001\"}}]" > "${PROMOTED}"
run_decide 2
if expect_ok "capped"; then
  out_have "capped: outcome" "outcome=capped"
  summary_have "capped: summary" "promote capped (2/2)"
  calls_lack "capped: no workflow run" "workflow run"
  calls_lack "capped: no record" "POST"
fi

setup
echo "[{\"id\":31,\"created_at\":\"${RECENT}\",\"payload\":{\"module\":\"core\",\"tag\":\"core.2026-11-21.005\"}},{\"id\":33,\"created_at\":\"${OLD}\",\"payload\":{\"module\":\"core\",\"tag\":\"core.2026-11-20.001\"}}]" > "${PROMOTED}"
run_decide 2
if expect_ok "under cap: old record ignored"; then
  out_have "under cap: promoted" "outcome=promoted"
  calls_have "under cap: workflow run" "workflow run"
fi

setup
echo "[{\"id\":31,\"created_at\":\"${RECENT}\",\"payload\":{\"module\":\"core\",\"tag\":\"core.2026-11-21.005\"}},{\"id\":32,\"created_at\":\"${RECENT}\",\"payload\":{\"module\":\"api\",\"tag\":\"api.2026-11-21.001\"}},{\"id\":34,\"created_at\":\"${RECENT}\",\"payload\":{\"module\":\"core\",\"tag\":\"core.2026-11-21.006\"}}]" > "${PROMOTED}"
run_decide 0
if expect_ok "no cap"; then
  out_have "no cap: promoted" "outcome=promoted"
fi

setup
run_decide 3
if expect_ok "promoted"; then
  out_have "promoted: outcome" "outcome=promoted"
  calls_have "promoted: creates record" "repos/o/r/deployments"
  calls_have "promoted: record environment" "environment=promoted"
  calls_have "promoted: record tag" "${TAG}"
  calls_have "promoted: record module" "core"
  calls_have "promoted: record status" "state=success"
  calls_have "promoted: record goes by --input" "api -X POST repos/o/r/deployments --input -"
  calls_lack "promoted: record is not sent with -f" "-f ref="
  stdin_have "promoted: record ref" '"ref":"'"${TAG}"'"'
  stdin_have "promoted: record environment promoted" '"environment":"promoted"'
  stdin_have "promoted: record required_contexts empty" '"required_contexts":[]'
  stdin_have "promoted: record auto_merge false" '"auto_merge":false'
  stdin_have "promoted: record not transient" '"transient_environment":false'
  stdin_have "promoted: record not production" '"production_environment":false'
  stdin_have "promoted: record description" '"description":"core '"${TAG}"'"'
  stdin_have "promoted: record payload is a JSON string" '"payload":"{\"module\":\"core\",\"tag\":\"'"${TAG}"'\"}"'
  calls_have "promoted: status endpoint uses created id" "repos/o/r/deployments/500/statuses"
  calls_have "promoted: workflow run" "workflow run deploy.yml"
  calls_have "promoted: ref" "--ref ${TAG}"
  calls_have "promoted: environment production" "environment=production"
fi

setup
run_decide 3
if expect_ok "promoted order"; then
  rec="$(grep -n 'POST' "${CALLS}" | head -1 | cut -d: -f1)"
  run_line="$(grep -n 'workflow run' "${CALLS}" | head -1 | cut -d: -f1)"
  if [ -n "${rec}" ] && [ -n "${run_line}" ] && [ "${rec}" -lt "${run_line}" ]; then
    pass "promoted: record written before dispatch"
  else
    fail "promoted: record (${rec}) not before dispatch (${run_line})"
  fi
fi

for mode in manual auto ""; do
  setup
  PROD_MODE="${mode}"
  run_decide 3
  PROD_MODE=""
  label="${mode:-unset}"
  if expect_ok "production ${label}"; then
    out_have "production ${label}: outcome promoted" "outcome=promoted"
    calls_have "production ${label}: record environment promoted" "environment=promoted"
    calls_have "production ${label}: record status" "state=success"
    if [ "${mode}" = "manual" ]; then
      calls_lack "production manual: no deploy dispatch" "workflow run"
      calls_lack "production manual: no production deploy" "-f environment=production"
    else
      calls_have "production ${label}: deploy dispatch" "workflow run deploy.yml"
      calls_have "production ${label}: deploy environment" "-f environment=production"
    fi
  fi
done

setup
PROD_MODE=sometimes
run_decide 3
PROD_MODE=""
if expect_fail "production invalid value"; then
  log_have "production invalid value message" "production must be auto or manual"
  calls_lack "production invalid value: no dispatch" "workflow run"
fi

# from and to

setup
QA="${WORK}/qa.json"
echo "[$(dep 40 "${TAG}" ',"release_url":"https://qa.example.com/10"')]" > "${QA}"
echo '[]' > "${STAGING}"
run target --tag "${TAG}" --modules "${MODULES}" --from qa
if expect_ok "target --from qa"; then
  out_have "target --from qa: tag" "tag=${TAG}"
  out_have "target --from qa: release_url" "release_url=https://qa.example.com/10"
  calls_have "target --from qa: reads the qa record" "environment=qa"
  calls_lack "target --from qa: does not read staging" "environment=staging"
fi

setup
QA="${WORK}/qa.json"
echo '[]' > "${QA}"
run target --tag "${TAG}" --modules "${MODULES}" --from qa
if expect_fail "target --from qa without a record"; then
  log_have "target --from qa without a record: message" "${TAG} is not recorded green in qa"
fi

setup
run target --tag "${TAG}" --modules "${MODULES}" --from "" --to ""
if expect_ok "target with empty from and to falls back to the defaults"; then
  calls_have "target empty from: reads staging" "environment=staging"
fi

setup
run target --tag "${TAG}" --modules "${MODULES}" --from staging --to staging
if expect_fail "target with from equal to to"; then
  log_have "target from equal to: message" "::error::promote: from and to must be different environments, got 'staging' for both"
  calls_lack "target from equal to: no gh call" "api"
fi

setup
run decide --tag "${TAG}" --module core --from qa --to qa
if expect_fail "decide with from equal to to"; then
  log_have "decide from equal to: message" "::error::promote: from and to must be different environments, got 'qa' for both"
fi

setup
run target --tag "${TAG}" --modules "${MODULES}" --to 'Prod;x'
if expect_fail "target with an invalid to"; then
  log_have "target invalid to: message" "::error::promote: invalid to environment 'Prod;x'"
fi

setup
run decide --tag "${TAG}" --module core --from 'Qa Env'
if expect_fail "decide with an invalid from"; then
  log_have "decide invalid from: message" "::error::promote: invalid from environment 'Qa Env'"
  calls_lack "decide invalid from: no gh call" "api"
fi

for bad in '1x' '-a' '_a' 'A'; do
  setup
  run decide --tag "${TAG}" --module core "--to=${bad}"
  if expect_fail "decide rejects to '${bad}'"; then
    log_have "decide to '${bad}' message" "::error::promote: invalid to environment '${bad}'"
  fi
done

setup
QA="${WORK}/qa.json"
LIVE="${WORK}/live.json"
echo "[$(dep 40 "${TAG}")]" > "${QA}"
echo '[]' > "${LIVE}"
run decide --tag "${TAG}" --module core --from qa --to live
if expect_ok "decide qa to live"; then
  out_have "decide qa to live: outcome" "outcome=promoted"
  calls_have "decide qa to live: reads qa" "environment=qa"
  calls_have "decide qa to live: reads live" "environment=live"
  calls_have "decide qa to live: dispatches to live" "-f environment=live"
  calls_lack "decide qa to live: no production dispatch" "-f environment=production"
  summary_have "decide qa to live: summary" "promoted: ${TAG} dispatched to live"
fi

setup
QA="${WORK}/qa.json"
LIVE="${WORK}/live.json"
echo "[$(dep 40 core.2026-11-21.011)]" > "${QA}"
echo '[]' > "${LIVE}"
run decide --tag "${TAG}" --module core --from qa --to live
if expect_ok "decide superseded in qa"; then
  out_have "decide superseded in qa: outcome" "outcome=superseded"
  summary_have "decide superseded in qa: summary" "superseded: ${TAG} is no longer the newest release green in qa"
  calls_lack "decide superseded in qa: no dispatch" "workflow run"
fi

setup
QA="${WORK}/qa.json"
LIVE="${WORK}/live.json"
echo "[$(dep 40 "${TAG}")]" > "${QA}"
echo "[$(dep 41 core.2026-11-21.020)]" > "${LIVE}"
run decide --tag "${TAG}" --module core --from qa --to live
if expect_ok "decide superseded in live"; then
  out_have "decide superseded in live: outcome" "outcome=superseded"
  summary_have "decide superseded in live: summary" "superseded: live already runs core.2026-11-21.020, newer than ${TAG}"
  calls_lack "decide superseded in live: no dispatch" "workflow run"
fi

setup
QA="${WORK}/qa.json"
LIVE="${WORK}/live.json"
echo "[$(dep 40 "${TAG}")]" > "${QA}"
echo '[]' > "${LIVE}"
PROD_MODE=manual
run decide --tag "${TAG}" --module core --from qa --to live
PROD_MODE=""
if expect_ok "decide manual to live"; then
  out_have "decide manual to live: outcome" "outcome=promoted"
  summary_have "decide manual to live: summary" "promoted: ${TAG} recorded; live deploy is manual"
  calls_lack "decide manual to live: no dispatch" "workflow run"
  calls_have "decide manual to live: still records promoted" "environment=promoted"
fi

setup
run decide --tag "${TAG}" --module core --from staging --to production
if expect_ok "decide with the explicit defaults"; then
  summary_have "decide explicit defaults: same summary" "promoted: ${TAG} dispatched to production"
  calls_have "decide explicit defaults: dispatches to production" "-f environment=production"
fi

if grep -q 'FROM_ENV: ${{ inputs.from }}' "${ROOT}/actions/promote/action.yml" && grep -q 'TO_ENV: ${{ inputs.to }}' "${ROOT}/actions/promote/action.yml"; then
  pass "action.yml exports FROM_ENV and TO_ENV from the from and to inputs"
else
  fail "action.yml exports FROM_ENV and TO_ENV from the from and to inputs"
fi
if grep -q -- '--from "${FROM_ENV}" --to "${TO_ENV}"' "${ROOT}/actions/promote/action.yml" \
  && [ "$(grep -c -- '--from "${FROM_ENV}" --to "${TO_ENV}"' "${ROOT}/actions/promote/action.yml")" -eq 2 ]; then
  pass "action.yml passes --from and --to to both subcommands"
else
  fail "action.yml passes --from and --to to both subcommands"
fi

if grep -q 'PRODUCTION: ${{ inputs.production }}' "${ROOT}/actions/promote/action.yml" \
  && grep -q '^  production:$' "${ROOT}/actions/promote/action.yml"; then
  pass "action.yml takes the production input and exports PRODUCTION"
else
  fail "action.yml takes the production input and exports PRODUCTION"
fi

echo "${PASSED} passed, ${FAILED} failed"
[ "${FAILED}" -eq 0 ]
