#!/bin/sh
# run.sh — fixture tests for actions/conform/render.py.
#
# Usage: sh tests/render/run.sh
set -eu

HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
ROOT="$(CDPATH='' cd -- "${HERE}/../.." && pwd)"
RENDER="${ROOT}/actions/conform/render.py"
FIXTURES="${HERE}/fixtures"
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

norm_date() {
  cat "$1"
}

props() {
  "${PY}" "${HERE}/props.py" "$@"
}

echo "# four modules: structure and properties"
if "${PY}" "${RENDER}" --root "${FIXTURES}/four-modules" --out "${WORK}/four"; then
  pass "four-modules renders with exit 0"
else
  fail "four-modules renders with exit 0"
fi
if props "${WORK}/four" has_warranty core:postgres engine: events:postgres,redis gateway: --code-dir events=services/events ; then
  pass "four-modules satisfies every generated-workflow property"
else
  fail "four-modules satisfies every generated-workflow property"
fi

echo "# build and deploy do not depend on the modules"
"${PY}" "${RENDER}" --root "${FIXTURES}/single-module" --out "${WORK}/single" >/dev/null 2>&1 || true
for f in build.yml deploy.yml; do
  if cmp -s "${WORK}/four/${f}" "${WORK}/single/${f}"; then
    pass "${f} is byte-identical across different module registries"
  else
    fail "${f} is byte-identical across different module registries"
  fi
done
if ! grep -q 'services/events' "${WORK}/four/deploy.yml" "${WORK}/four/build.yml"; then
  pass "custom code.dir never reaches build.yml and deploy.yml"
else
  fail "custom code.dir never reaches build.yml and deploy.yml"
fi
if grep -q '^  warm-events:$' "${WORK}/four/main.yml" && grep -q '^      code_dir: services/events$' "${WORK}/four/main.yml" && grep -q 'path: services/events/.ci-cache' "${WORK}/four/main.yml"; then
  pass "custom code.dir reaches the warm job and the cache lookup of main.yml"
else
  fail "custom code.dir reaches the warm job and the cache lookup of main.yml"
fi
if [ "$(grep -c 'uses: br4zz4/pipelines/.github/workflows/warm.yml@v4' "${WORK}/four/main.yml")" -eq 4 ] && ! grep -q '^  warm:$' "${WORK}/four/main.yml"; then
  pass "main.yml has one warm-<module> job per module and no single warm job"
else
  fail "main.yml has one warm-<module> job per module and no single warm job"
fi
if ! grep -q 'services:' "${WORK}/four/main.yml" && ! grep -q 'timeout_minutes' "${WORK}/four/main.yml"; then
  pass "main.yml warm jobs carry no services and, at the default timeout, no timeout_minutes"
else
  fail "main.yml warm jobs carry no services and, at the default timeout, no timeout_minutes"
fi
if awk '/^  build:$/{b=1} b&&/cancel-in-progress:/{print $2; getline; print $0; exit}' "${WORK}/four/build.yml" | tr '\n' ' ' | grep -qx 'false       queue: max '; then
  pass "build.yml build job has cancel-in-progress: false and queue: max"
else
  fail "build.yml build job has cancel-in-progress: false and queue: max"
fi
if grep -q 'code_dir: ${{ needs.release-start.outputs.code_dir }}' "${WORK}/four/deploy.yml"; then
  pass "deploy.yml gets code_dir from release-start"
else
  fail "deploy.yml gets code_dir from release-start"
fi

echo "# determinism"
"${PY}" "${RENDER}" --root "${FIXTURES}/four-modules" --out "${WORK}/four2" || true
same=1
for f in pr.yml main.yml build.yml deploy.yml; do
  cmp -s "${WORK}/four/${f}" "${WORK}/four2/${f}" || same=0
done
if [ "${same}" -eq 1 ] && [ -f "${WORK}/four/pr.yml" ]; then
  pass "two runs produce identical bytes"
else
  fail "two runs produce identical bytes"
fi

echo "# v4: no PAT, dispatch triggers and write permissions only where needed"
if ! grep -q 'GH_PIPELINES_TOKEN' "${WORK}/four/main.yml" "${WORK}/four/build.yml" \
  && ! grep -q 'setup-ward' "${WORK}/four/main.yml" \
  && grep -qF 'token: ${{ github.token }}' "${WORK}/four/main.yml" \
  && grep -qF 'base: ${{ github.event.before || inputs.base }}' "${WORK}/four/main.yml"; then
  pass "main.yml split uses github.token and the dispatch base, with no PAT or ward step"
else
  fail "main.yml split uses github.token and the dispatch base, with no PAT or ward step"
fi
if [ "$(grep -c 'contents: write' "${WORK}/four/main.yml")" -eq 1 ] \
  && awk '/^  split:$/{s=1} s&&/contents: write/{found=1} END{exit !found}' "${WORK}/four/main.yml" \
  && ! grep -q 'contents: write' "${WORK}/four/pr.yml" "${WORK}/four/deploy.yml"; then
  pass "contents: write appears only in the split job"
else
  fail "contents: write appears only in the split job"
fi
if grep -q '^  workflow_dispatch:$' "${WORK}/four/build.yml" \
  && [ "$(grep -c 'contents: write' "${WORK}/four/build.yml")" -eq 1 ] \
  && awk '/^  build:$/{s=1} s&&/contents: write/{found=1} END{exit !found}' "${WORK}/four/build.yml"; then
  pass "build.yml is dispatchable and only the build job writes contents"
else
  fail "build.yml is dispatchable and only the build job writes contents"
fi

echo "# restricted key is passed only by the deploy caller"
if grep -qF 'WARD_KEY_RESTRICTED: ${{ secrets.WARD_KEY_HAS_WARRANTY_RESTRICTED }}' "${WORK}/four/deploy.yml" 2>/dev/null; then
  pass "deploy.yml passes WARD_KEY_RESTRICTED with a restricted vault"
else
  fail "deploy.yml passes WARD_KEY_RESTRICTED with a restricted vault"
fi
if [ "$(grep -c '_RESTRICTED' "${WORK}/four/deploy.yml")" -eq 1 ]; then
  pass "deploy.yml mentions _RESTRICTED only in the secret pass-through line"
else
  fail "deploy.yml mentions _RESTRICTED only in the secret pass-through line"
fi
if ! grep -q '_RESTRICTED' "${WORK}/four/pr.yml" 2>/dev/null \
  && ! grep -q '_RESTRICTED' "${WORK}/four/main.yml" 2>/dev/null \
  && ! grep -q '_RESTRICTED' "${WORK}/four/build.yml" 2>/dev/null \
  && [ -f "${WORK}/four/pr.yml" ]; then
  pass "_RESTRICTED never rendered outside deploy.yml"
else
  fail "_RESTRICTED never rendered outside deploy.yml"
fi
if ! grep -q 'production_key_secret' "${WORK}/four/deploy.yml"; then
  pass "deploy.yml has no production_key_secret"
else
  fail "deploy.yml has no production_key_secret"
fi

echo "# restricted vault is optional"
if "${PY}" "${RENDER}" --root "${FIXTURES}/no-restricted" --out "${WORK}/norestr"; then
  pass "no-restricted renders with exit 0"
else
  fail "no-restricted renders with exit 0"
fi
if [ -f "${WORK}/norestr/deploy.yml" ] \
  && ! grep -q '_RESTRICTED' "${WORK}/norestr/pr.yml" "${WORK}/norestr/main.yml" "${WORK}/norestr/build.yml" "${WORK}/norestr/deploy.yml" \
  && ! grep -q 'WARD_KEY_RESTRICTED' "${WORK}/norestr/deploy.yml"; then
  pass "no _RESTRICTED in any generated file without a restricted vault"
else
  fail "no _RESTRICTED in any generated file without a restricted vault"
fi
if grep -q 'has_warranty' "${WORK}/norestr/deploy.yml" && grep -q 'WARD_KEY_HAS_WARRANTY' "${WORK}/norestr/deploy.yml"; then
  pass "no-restricted deploy.yml still carries the default key"
else
  fail "no-restricted deploy.yml still carries the default key"
fi

echo "# ref"
refs() {
  cat "${1}"/pr.yml "${1}"/main.yml "${1}"/build.yml "${1}"/deploy.yml | grep -o 'br4zz4/pipelines/[A-Za-z0-9_./-]*@[A-Za-z0-9_.-]*' || true
}
"${PY}" "${RENDER}" --root "${FIXTURES}/four-modules" --out "${WORK}/beta" --ref v1-beta || true
refs "${WORK}/beta" > "${WORK}/beta-refs"
refs "${WORK}/four" > "${WORK}/v4-refs"
if [ -s "${WORK}/beta-refs" ] && ! grep -v '@v1-beta$' "${WORK}/beta-refs" | grep -q . ; then
  pass "--ref v1-beta rewrites every br4zz4/pipelines reference"
else
  fail "--ref v1-beta rewrites every br4zz4/pipelines reference: $(sort -u "${WORK}/beta-refs" | tr '\n' ' ')"
fi
for part in actions/conform actions/detect actions/split actions/target actions/releases actions/gate .github/workflows/code.yml .github/workflows/infra.yml .github/workflows/build.yml .github/workflows/deploy.yml; do
  if grep -q "br4zz4/pipelines/${part}@v1-beta" "${WORK}/beta-refs"; then
    pass "--ref v1-beta reaches ${part}"
  else
    fail "--ref v1-beta reaches ${part}"
  fi
done
if [ -s "${WORK}/v4-refs" ] && ! grep -v '@v4$' "${WORK}/v4-refs" | grep -q . ; then
  pass "default ref is v4"
else
  fail "default ref is v4"
fi
if ! grep -rEq 'br4zz4/pipelines/[A-Za-z0-9_./-]*@v3' "${ROOT}/.github" "${ROOT}/actions"; then
  pass "no internal br4zz4/pipelines reference stays @v3"
else
  fail "no internal br4zz4/pipelines reference stays @v3: $(grep -rEho 'br4zz4/pipelines/[A-Za-z0-9_./-]*@v3' "${ROOT}/.github" "${ROOT}/actions" | sort -u | tr '\n' ' ')"
fi
if ! grep -rq 'br4zz4/setup-ward' "${WORK}/beta" "${WORK}/four" \
  || ! grep -rho 'br4zz4/setup-ward@[A-Za-z0-9_.-]*' "${WORK}/beta" "${WORK}/four" | grep -v '@v1$' | grep -q . ; then
  pass "rendered workflows reference no setup-ward; any reference stays @v1"
else
  fail "rendered workflows reference no setup-ward; any reference stays @v1"
fi

echo "# main: warm per module, split after warm, check/main"
CACHE_LOCAL="${FIXTURES}/cache-local"
cl_status=0
"${PY}" "${RENDER}" --root "${CACHE_LOCAL}" --out "${WORK}/cache-local" >/dev/null 2>"${WORK}/err-cache-local" || cl_status=$?
if [ "${cl_status}" -eq 0 ]; then
  pass "cache-local renders with exit 0"
else
  fail "cache-local renders with exit 0 (status=${cl_status})"
fi
if [ -f "${WORK}/cache-local/main.yml" ] && cmp -s "${WORK}/cache-local/main.yml" "${CACHE_LOCAL}/expected/main.yml"; then
  pass "cache-local main.yml matches the expected bytes"
else
  fail "cache-local main.yml matches the expected bytes"
  diff "${CACHE_LOCAL}/expected/main.yml" "${WORK}/cache-local/main.yml" 2>&1 | head -10 || true
fi
if [ -f "${WORK}/cache-local/main.yml" ] && ! grep -v 'paths-ignore' "${WORK}/cache-local/main.yml" | grep -q 'docs'; then
  pass "a module with cache local has no cache step, warm job or needs entry"
else
  fail "a module with cache local has no cache step, warm job or needs entry"
fi
if props "${WORK}/cache-local" has_warranty core: docs: events: --cache-local docs --code-dir events=services/events; then
  pass "cache-local satisfies every generated-workflow property"
else
  fail "cache-local satisfies every generated-workflow property"
fi
if [ -f "${WORK}/cache-local/pr.yml" ] && grep -q '^  docs-code:$' "${WORK}/cache-local/pr.yml"; then
  pass "cache local leaves the module lanes in pr.yml"
else
  fail "cache local leaves the module lanes in pr.yml"
fi
if [ -s "${WORK}/err-cache-local" ]; then
  fail "cache-local renders without stderr"
else
  pass "cache-local renders without stderr"
fi
status=0
"${PY}" "${RENDER}" --root "${FIXTURES}/invalid/cache-not-local" --out "${WORK}/inv-cache-value" >/dev/null 2>"${WORK}/err-cache-value" || status=$?
if [ "${status}" -eq 2 ] && head -n 1 "${WORK}/err-cache-value" | grep -q '^render: .*cache' && grep -q 'local' "${WORK}/err-cache-value" && [ ! -e "${WORK}/inv-cache-value/main.yml" ]; then
  pass "cache other than local exits 2 naming cache and local, writing nothing"
else
  fail "cache other than local exits 2 naming cache and local, writing nothing (status=${status})"
fi

echo "# invalid inputs"
for case in bad-module-name bad-service cache-not-local ward-two-defaults ward-no-default ward-many-defaults ward-two-namespaces; do
  status=0
  "${PY}" "${RENDER}" --root "${FIXTURES}/invalid/${case}" --out "${WORK}/inv-${case}" \
    >/dev/null 2>"${WORK}/err-${case}" || status=$?
  if [ "${status}" -eq 2 ] && [ -s "${WORK}/err-${case}" ]; then
    pass "invalid ${case} exits 2 with stderr"
  else
    fail "invalid ${case} exits 2 with stderr (status=${status})"
  fi
done

"${PY}" "${RENDER}" --root "${FIXTURES}/invalid/ward-many-defaults" --out "${WORK}/many" >/dev/null 2>"${WORK}/err-many" || true
if grep -q 'has_warranty' "${WORK}/err-many" && grep -q 'other' "${WORK}/err-many"; then
  pass "many defaults without pair names them on stderr"
else
  fail "many defaults without pair names them on stderr"
fi

echo "# promote: key writes promote.yml and the deploy force input"
PROMOTE="${FIXTURES}/promote"
status=0
"${PY}" "${RENDER}" --root "${PROMOTE}" --out "${WORK}/promote" >/dev/null 2>"${WORK}/err-promote" || status=$?
if [ "${status}" -eq 0 ]; then
  pass "promote fixture renders with exit 0"
else
  fail "promote fixture renders with exit 0 (status=${status})"
fi
for f in pr.yml main.yml build.yml deploy.yml promote.yml; do
  if [ -f "${WORK}/promote/${f}" ] && cmp -s "${WORK}/promote/${f}" "${PROMOTE}/expected/${f}"; then
    pass "promote fixture ${f} matches the expected bytes"
  else
    fail "promote fixture ${f} matches the expected bytes"
    diff "${PROMOTE}/expected/${f}" "${WORK}/promote/${f}" 2>&1 | head -10 || true
  fi
done
"${PY}" "${RENDER}" --root "${PROMOTE}" --out "${WORK}/promote2" >/dev/null 2>&1 || true
if [ -f "${WORK}/promote/promote.yml" ] && cmp -s "${WORK}/promote/promote.yml" "${WORK}/promote2/promote.yml"; then
  pass "promote.yml is deterministic"
else
  fail "promote.yml is deterministic"
fi
"${PY}" "${RENDER}" --root "${PROMOTE}" --out "${WORK}/promote-beta" --ref v1-beta >/dev/null 2>&1 || true
if [ -f "${WORK}/promote-beta/promote.yml" ] \
  && grep -o 'br4zz4/pipelines/[A-Za-z0-9_./-]*@[A-Za-z0-9_.-]*' "${WORK}/promote-beta/promote.yml" | grep -q . \
  && ! grep -o 'br4zz4/pipelines/[A-Za-z0-9_./-]*@[A-Za-z0-9_.-]*' "${WORK}/promote-beta/promote.yml" | grep -v '@v1-beta$' | grep -q . \
  && grep -q 'br4zz4/pipelines/actions/promote@v1-beta' "${WORK}/promote-beta/promote.yml" \
  && grep -q 'br4zz4/pipelines/.github/workflows/promote.yml@v1-beta' "${WORK}/promote-beta/promote.yml"; then
  pass "--ref v1-beta rewrites every reference in promote.yml"
else
  fail "--ref v1-beta rewrites every reference in promote.yml"
fi
if [ -f "${WORK}/promote/promote.yml" ] \
  && grep -q 'group: promote-${{ needs.target.outputs.module }}-${{ needs.target.outputs.tag }}' "${WORK}/promote/promote.yml" \
  && grep -q 'cancel-in-progress: false' "${WORK}/promote/promote.yml" \
  && grep -q '^  workflow_dispatch:$' "${WORK}/promote/promote.yml" \
  && grep -q '^run-name: promote · ${{ inputs.tag }}$' "${WORK}/promote/promote.yml" \
  && grep -q '^          tag: ${{ inputs.tag }}$' "${WORK}/promote/promote.yml" \
  && ! grep -q 'workflow_run' "${WORK}/promote/promote.yml" \
  && ! grep -q '^    if:' "${WORK}/promote/promote.yml"; then
  pass "promote.yml is dispatch-only and keeps the per-release concurrency"
else
  fail "promote.yml is dispatch-only and keeps the per-release concurrency"
fi
if awk '/^  promote:$/{b=1} b&&/group:/{print; exit}' "${WORK}/promote/promote.yml" | grep -q 'needs.target.outputs.tag' \
  && awk '/^  promote:$/{b=1} b&&/cancel-in-progress:/{print $2; exit}' "${WORK}/promote/promote.yml" | grep -qx false; then
  pass "promote.yml promote job groups by module and tag without cancelling"
else
  fail "promote.yml promote job groups by module and tag without cancelling"
fi
if grep -q 'require_promoted: ${{ !inputs.force }}' "${WORK}/promote/deploy.yml" \
  && grep -q 'promote_enabled: true' "${WORK}/promote/deploy.yml" \
  && grep -q '      force:' "${WORK}/promote/deploy.yml"; then
  pass "promote deploy.yml has the force input and passes require_promoted"
else
  fail "promote deploy.yml has the force input and passes require_promoted"
fi

echo "# max_per_day is 0 when promote has no limit"
mkdir -p "${WORK}/nolimit/.github" "${WORK}/nolimit/.ward"
cp "${PROMOTE}/.ward/config.yaml" "${WORK}/nolimit/.ward/config.yaml"
printf '{"modules": {"solo": {}}, "promote": {}}\n' > "${WORK}/nolimit/.github/modules.json"
"${PY}" "${RENDER}" --root "${WORK}/nolimit" --out "${WORK}/nolimit-out" >/dev/null 2>&1 || true
if [ -f "${WORK}/nolimit-out/promote.yml" ] && grep -q '^      max_per_day: 0$' "${WORK}/nolimit-out/promote.yml"; then
  pass "promote: {} renders max_per_day 0"
else
  fail "promote: {} renders max_per_day 0"
fi

echo "# promote.production"
render_production() {
  name="${1}"
  value="${2}"
  mkdir -p "${WORK}/${name}/.github"
  cp -R "${PROMOTE}/.ward" "${WORK}/${name}/.ward"
  printf '{"modules": {"core": {}}, "promote": {"max_per_day": 3%s}}\n' "${value}" > "${WORK}/${name}/.github/modules.json"
  "${PY}" "${RENDER}" --root "${WORK}/${name}" --out "${WORK}/${name}-out" >/dev/null 2>&1 || true
}
render_production prod-manual ', "production": "manual"'
render_production prod-auto ', "production": "auto"'
render_production prod-absent ''
if [ -f "${WORK}/prod-manual-out/promote.yml" ] && grep -q '^      production: manual$' "${WORK}/prod-manual-out/promote.yml"; then
  pass "promote.production manual passes production: manual to the promote workflow"
else
  fail "promote.production manual passes production: manual to the promote workflow"
fi
if [ -f "${WORK}/prod-manual-out/promote.yml" ] \
  && [ "$(diff "${WORK}/prod-manual-out/promote.yml" "${WORK}/prod-absent-out/promote.yml" | grep -c '^[<>]')" -eq 1 ]; then
  pass "promote.production manual changes only the production input line"
else
  fail "promote.production manual changes only the production input line"
fi
if [ -f "${WORK}/prod-auto-out/promote.yml" ] && [ -f "${WORK}/prod-absent-out/promote.yml" ] \
  && cmp -s "${WORK}/prod-auto-out/promote.yml" "${WORK}/prod-absent-out/promote.yml" \
  && ! grep -q 'production:' "${WORK}/prod-absent-out/promote.yml"; then
  pass "promote.production auto renders the same as absent, with no production input"
else
  fail "promote.production auto renders the same as absent, with no production input"
fi
for pair in 'sometimes:"sometimes"' 'number:1' 'empty:""' 'bool:true'; do
  name="prod-bad-${pair%%:*}"
  value="${pair#*:}"
  mkdir -p "${WORK}/${name}/.github"
  cp -R "${PROMOTE}/.ward" "${WORK}/${name}/.ward"
  printf '{"modules": {"core": {}}, "promote": {"production": %s}}\n' "${value}" > "${WORK}/${name}/.github/modules.json"
  status=0
  "${PY}" "${RENDER}" --root "${WORK}/${name}" --out "${WORK}/${name}-out" >/dev/null 2>"${WORK}/err-${name}" || status=$?
  if [ "${status}" -eq 2 ] && grep -q 'promote.production must be auto or manual' "${WORK}/err-${name}" && [ ! -e "${WORK}/${name}-out/promote.yml" ]; then
    pass "invalid promote.production ${pair%%:*} exits 2 with 'promote.production must be auto or manual'"
  else
    fail "invalid promote.production ${pair%%:*} exits 2 with 'promote.production must be auto or manual' (status=${status})"
  fi
done

echo "# without the promote key nothing changes"
for fx in four-modules single-module no-restricted; do
  "${PY}" "${RENDER}" --root "${FIXTURES}/${fx}" --out "${WORK}/nopromote-${fx}" >/dev/null 2>&1 || true
  if [ -f "${WORK}/nopromote-${fx}/deploy.yml" ] \
    && [ ! -e "${WORK}/nopromote-${fx}/promote.yml" ] \
    && [ "$(ls "${WORK}/nopromote-${fx}" | tr '\n' ' ')" = "build.yml deploy.yml main.yml pr.yml " ] \
    && ! grep -q 'force\|require_promoted\|promote_enabled' "${WORK}/nopromote-${fx}/deploy.yml"; then
    pass "${fx} writes no promote.yml and no force input"
  else
    fail "${fx} writes no promote.yml and no force input"
  fi
done
for pair in four-modules:four single-module:single; do
  fx="${pair%%:*}"
  ref="${WORK}/${pair##*:}"
  same=1
  for f in pr.yml main.yml build.yml deploy.yml; do
    cmp -s "${WORK}/nopromote-${fx}/${f}" "${ref}/${f}" || same=0
  done
  if [ "${same}" -eq 1 ] && [ -f "${ref}/pr.yml" ]; then
    pass "${fx} renders the same bytes as before promote"
  else
    fail "${fx} renders the same bytes as before promote"
  fi
done
for fx in four-modules single-module no-restricted; do
  snapshot="${HERE}/golden/${fx}.cksum"
  if [ -f "${WORK}/nopromote-${fx}/pr.yml" ] \
    && (cd "${WORK}/nopromote-${fx}" && cksum pr.yml main.yml build.yml deploy.yml) | cmp -s - "${snapshot}"; then
    pass "${fx} bytes match the golden checksums"
  else
    fail "${fx} bytes match the golden checksums"
  fi
done

echo "# invalid promote config"
for pair in promote-zero:max_per_day promote-unknown-key:bogus_key; do
  case="${pair%%:*}"
  key="${pair##*:}"
  status=0
  "${PY}" "${RENDER}" --root "${FIXTURES}/invalid/${case}" --out "${WORK}/inv-${case}" \
    >/dev/null 2>"${WORK}/err-${case}" || status=$?
  if [ "${status}" -eq 2 ] && grep -q "${key}" "${WORK}/err-${case}" && [ ! -e "${WORK}/inv-${case}/promote.yml" ]; then
    pass "invalid ${case} exits 2 citing ${key}"
  else
    fail "invalid ${case} exits 2 citing ${key} (status=${status})"
  fi
done

echo "# sentry: key adds the sentry inputs to build and deploy"
SENTRY="${FIXTURES}/sentry"
status=0
python3 "${RENDER}" --root "${SENTRY}" --out "${WORK}/sentry" >/dev/null 2>"${WORK}/err-sentry" || status=$?
if [ "${status}" -eq 0 ]; then
  pass "sentry fixture renders with exit 0"
else
  fail "sentry fixture renders with exit 0 (status=${status})"
fi
for f in pr.yml main.yml build.yml deploy.yml; do
  if [ -f "${WORK}/sentry/${f}" ] && cmp -s "${WORK}/sentry/${f}" "${SENTRY}/expected/${f}"; then
    pass "sentry fixture ${f} matches the expected bytes"
  else
    fail "sentry fixture ${f} matches the expected bytes"
    diff "${SENTRY}/expected/${f}" "${WORK}/sentry/${f}" 2>&1 | head -10 || true
  fi
done
if [ "$(ls "${WORK}/sentry" 2>/dev/null | tr '\n' ' ')" = "build.yml deploy.yml main.yml pr.yml " ]; then
  pass "sentry writes no extra workflow"
else
  fail "sentry writes no extra workflow"
fi
if grep -q '^      sentry_url: https://sentry.io$' "${WORK}/sentry/build.yml" "${WORK}/sentry/deploy.yml"; then
  pass "sentry.url defaults to https://sentry.io"
else
  fail "sentry.url defaults to https://sentry.io"
fi
SENTRY_URL="${FIXTURES}/sentry-url"
status=0
python3 "${RENDER}" --root "${SENTRY_URL}" --out "${WORK}/sentry-url" >/dev/null 2>&1 || status=$?
for f in pr.yml main.yml build.yml deploy.yml; do
  if [ "${status}" -eq 0 ] && [ -f "${WORK}/sentry-url/${f}" ] && cmp -s "${WORK}/sentry-url/${f}" "${SENTRY_URL}/expected/${f}"; then
    pass "sentry-url fixture ${f} matches the expected bytes"
  else
    fail "sentry-url fixture ${f} matches the expected bytes"
  fi
done
python3 "${RENDER}" --root "${SENTRY}" --out "${WORK}/sentry2" >/dev/null 2>&1 || true
same=1
for f in pr.yml main.yml build.yml deploy.yml; do
  cmp -s "${WORK}/sentry/${f}" "${WORK}/sentry2/${f}" || same=0
done
if [ "${same}" -eq 1 ] && [ -f "${WORK}/sentry/build.yml" ]; then
  pass "sentry render is deterministic"
else
  fail "sentry render is deterministic"
fi
python3 "${RENDER}" --root "${SENTRY}" --out "${WORK}/sentry-beta" --ref v1-beta >/dev/null 2>&1 || true
if [ -f "${WORK}/sentry-beta/build.yml" ] \
  && grep -q 'br4zz4/pipelines/.github/workflows/build.yml@v1-beta' "${WORK}/sentry-beta/build.yml" \
  && grep -q '^      sentry_org: brazza-tech$' "${WORK}/sentry-beta/build.yml"; then
  pass "sentry inputs survive --ref"
else
  fail "sentry inputs survive --ref"
fi
for f in pr.yml main.yml; do
  if [ -f "${WORK}/sentry/${f}" ] && ! grep -q 'sentry' "${WORK}/sentry/${f}"; then
    pass "sentry never reaches ${f}"
  else
    fail "sentry never reaches ${f}"
  fi
done

echo "# without the sentry key nothing changes"
for fx in four-modules single-module no-restricted promote; do
  python3 "${RENDER}" --root "${FIXTURES}/${fx}" --out "${WORK}/nosentry-${fx}" >/dev/null 2>&1 || true
  if [ -f "${WORK}/nosentry-${fx}/deploy.yml" ] && ! grep -rqi 'sentry' "${WORK}/nosentry-${fx}"; then
    pass "${fx} renders no sentry input"
  else
    fail "${fx} renders no sentry input"
  fi
done

echo "# invalid sentry config"
for pair in sentry-no-org:org sentry-empty-project:project sentry-http-url:url sentry-unknown-key:bogus_key; do
  case="${pair%%:*}"
  key="${pair##*:}"
  status=0
  python3 "${RENDER}" --root "${FIXTURES}/invalid/${case}" --out "${WORK}/inv-${case}" \
    >/dev/null 2>"${WORK}/err-${case}" || status=$?
  if [ "${status}" -eq 2 ] && grep -q "sentry" "${WORK}/err-${case}" && grep -q "${key}" "${WORK}/err-${case}" && [ ! -e "${WORK}/inv-${case}/build.yml" ]; then
    pass "invalid ${case} exits 2 citing ${key}"
  else
    fail "invalid ${case} exits 2 citing ${key} (status=${status})"
  fi
done

echo "# autofix and fix keys were removed in v3"
for key in autofix fix; do
  mkdir -p "${WORK}/removed-${key}/.github"
  cp -R "${FIXTURES}/single-module/.ward" "${WORK}/removed-${key}/.ward"
  printf '{"modules": {"solo": {}}, "%s": {}}\n' "${key}" > "${WORK}/removed-${key}/.github/modules.json"
  status=0
  "${PY}" "${RENDER}" --root "${WORK}/removed-${key}" --out "${WORK}/removed-${key}-out" \
    >/dev/null 2>"${WORK}/err-removed-${key}" || status=$?
  if [ "${status}" -eq 2 ] && grep -q "'${key}' was removed in v3" "${WORK}/err-removed-${key}"; then
    pass "${key} key exits 2 with 'removed in v3'"
  else
    fail "${key} key exits 2 with 'removed in v3' (status=${status})"
  fi
  if [ -z "$(ls "${WORK}/removed-${key}-out" 2>/dev/null)" ]; then
    pass "${key} key writes no files"
  else
    fail "${key} key writes no files"
  fi
done

echo "# code.test_workers validation"
mk_workers() {
  d="${WORK}/workers-${1}"
  mkdir -p "${d}/.github"
  cp -R "${FIXTURES}/single-module/.ward" "${d}/.ward"
  printf '{"shared": [".github/"], "modules": {"solo": {"code": {"test_workers": %s}}}}\n' "${2}" > "${d}/.github/modules.json"
}
for pair in zero:0 negative:-1 string:'"4"' float:1.5 bool:true; do
  name="${pair%%:*}"
  value="${pair#*:}"
  mk_workers "${name}" "${value}"
  status=0
  "${PY}" "${RENDER}" --root "${WORK}/workers-${name}" --out "${WORK}/workers-${name}-out" \
    >/dev/null 2>"${WORK}/workers-${name}-err" || status=$?
  if [ "${status}" -eq 2 ] && grep -qF 'modules.solo.code.test_workers: must be an integer >= 1' "${WORK}/workers-${name}-err"; then
    pass "test_workers ${value} is rejected with the exact message"
  else
    fail "test_workers ${value} is rejected with the exact message (status=${status})"
  fi
done
for value in 1 8; do
  mk_workers "ok${value}" "${value}"
  status=0
  "${PY}" "${RENDER}" --root "${WORK}/workers-ok${value}" --out "${WORK}/workers-ok${value}-out" \
    >/dev/null 2>"${WORK}/workers-ok${value}-err" || status=$?
  if [ "${status}" -eq 0 ] && [ -f "${WORK}/workers-ok${value}-out/pr.yml" ]; then
    pass "test_workers ${value} renders"
  else
    fail "test_workers ${value} renders (status=${status})"
  fi
done

echo "# test_workers does not change the rendered workflows"
mk_workers same 8
"${PY}" "${RENDER}" --root "${FIXTURES}/single-module" --out "${WORK}/workers-base-out" >/dev/null 2>&1 || true
"${PY}" "${RENDER}" --root "${WORK}/workers-same" --out "${WORK}/workers-same-out" >/dev/null 2>&1 || true
if [ -f "${WORK}/workers-same-out/pr.yml" ] && diff -r "${WORK}/workers-base-out" "${WORK}/workers-same-out" >/dev/null; then
  pass "registry with test_workers renders the same workflows as without"
else
  fail "registry with test_workers renders the same workflows as without"
fi

echo "# code.packages validation"
mk_packages() {
  d="${WORK}/packages-${1}"
  mkdir -p "${d}/.github"
  cp -R "${FIXTURES}/single-module/.ward" "${d}/.ward"
  printf '{"shared": [".github/"], "modules": {"solo": {"code": {"packages": %s}}}}\n' "${2}" > "${d}/.github/modules.json"
}
for pair in 'not-object:"curl"' 'list:["curl"]' 'unknown-hook:{"deploy":["curl"]}' 'empty-list:{"lint":[]}' 'not-a-list:{"lint":"curl"}' 'uppercase:{"lint":["Curl"]}' 'bad-char:{"lint":["libpq_dev"]}' 'leading-dash:{"lint":["-y"]}' 'space:{"lint":["a b"]}' 'non-string:{"lint":[1]}'; do
  name="${pair%%:*}"
  value="${pair#*:}"
  mk_packages "${name}" "${value}"
  status=0
  "${PY}" "${RENDER}" --root "${WORK}/packages-${name}" --out "${WORK}/packages-${name}-out" \
    >/dev/null 2>"${WORK}/packages-${name}-err" || status=$?
  if [ "${status}" -eq 2 ] && grep -qF 'modules.solo.code.packages' "${WORK}/packages-${name}-err" && [ ! -e "${WORK}/packages-${name}-out/pr.yml" ]; then
    pass "packages ${name} is rejected citing modules.solo.code.packages"
  else
    fail "packages ${name} is rejected citing modules.solo.code.packages (status=${status})"
  fi
done
for hook in lint audit test regression e2e build; do
  mk_packages "ok-${hook}" "{\"${hook}\": [\"libpq-dev\", \"g++\", \"libstdc++6\"]}"
  status=0
  "${PY}" "${RENDER}" --root "${WORK}/packages-ok-${hook}" --out "${WORK}/packages-ok-${hook}-out" \
    >/dev/null 2>"${WORK}/packages-ok-${hook}-err" || status=$?
  if [ "${status}" -eq 0 ] && [ -f "${WORK}/packages-ok-${hook}-out/pr.yml" ]; then
    pass "packages for ${hook} renders"
  else
    fail "packages for ${hook} renders (status=${status})"
  fi
done

echo "# packages do not change the rendered workflows"
mk_packages same '{"lint":["libpq-dev"],"test":["libpq-dev","zlib1g-dev"],"e2e":["xvfb"]}'
"${PY}" "${RENDER}" --root "${FIXTURES}/single-module" --out "${WORK}/packages-base-out" >/dev/null 2>&1 || true
"${PY}" "${RENDER}" --root "${WORK}/packages-same" --out "${WORK}/packages-same-out" >/dev/null 2>&1 || true
if [ -f "${WORK}/packages-same-out/pr.yml" ] && diff -r "${WORK}/packages-base-out" "${WORK}/packages-same-out" >/dev/null; then
  pass "registry with packages renders the same workflows as without"
else
  fail "registry with packages renders the same workflows as without"
fi

echo "# cache_env validation"
mk_cache_env() {
  d="${WORK}/cenv-${1}"
  mkdir -p "${d}/.github"
  cp -R "${FIXTURES}/single-module/.ward" "${d}/.ward"
  printf '{"shared": [".github/"], "modules": {"solo": {"cache_env": %s}}}\n' "${2}" > "${d}/.github/modules.json"
}
for pair in 'not-object:"bundle"' 'list:["a"]' 'bad-name-dash:{"MY-VAR":"x"}' 'bad-name-digit:{"1VAR":"x"}' 'bad-name-empty:{"":"x"}' 'bad-name-space:{"A B":"x"}' 'absolute:{"MY_VAR":"/abs"}' 'dotdot:{"MY_VAR":"../x"}' 'dotdot-mid:{"MY_VAR":"a/../b"}' 'non-string:{"MY_VAR":1}' 'empty-subdir:{"MY_VAR":""}'; do
  name="${pair%%:*}"
  value="${pair#*:}"
  mk_cache_env "${name}" "${value}"
  status=0
  "${PY}" "${RENDER}" --root "${WORK}/cenv-${name}" --out "${WORK}/cenv-${name}-out" \
    >/dev/null 2>"${WORK}/cenv-${name}-err" || status=$?
  if [ "${status}" -eq 2 ] && head -n 1 "${WORK}/cenv-${name}-err" | grep -q '^render: cache_env:' && [ ! -e "${WORK}/cenv-${name}-out/pr.yml" ]; then
    pass "cache_env ${name} exits 2 with 'render: cache_env:'"
  else
    fail "cache_env ${name} exits 2 with 'render: cache_env:' (status=${status}: $(head -n 1 "${WORK}/cenv-${name}-err"))"
  fi
done

echo "# cache_env does not change the rendered workflows"
mk_cache_env same '{"MY_VAR":"mine","GOCACHE":null,"BUNDLE_PATH":"gems"}'
"${PY}" "${RENDER}" --root "${FIXTURES}/single-module" --out "${WORK}/cenv-base-out" >/dev/null 2>&1 || true
"${PY}" "${RENDER}" --root "${WORK}/cenv-same" --out "${WORK}/cenv-same-out" >/dev/null 2>&1 || true
if [ -f "${WORK}/cenv-same-out/pr.yml" ] && diff -r "${WORK}/cenv-base-out" "${WORK}/cenv-same-out" >/dev/null; then
  pass "registry with cache_env renders the same workflows as without"
else
  fail "registry with cache_env renders the same workflows as without"
fi

echo "# code.timeout_minutes"
mk_timeout() {
  d="${WORK}/timeout-${1}"
  mkdir -p "${d}/.github"
  cp -R "${FIXTURES}/single-module/.ward" "${d}/.ward"
  printf '{"shared": [".github/"], "modules": {"solo": {"code": {"timeout_minutes": %s}}}}\n' "${2}" > "${d}/.github/modules.json"
}
for pair in bool:true string:'"10"' decimal:2.5 zero:0 sixtyone:61 negative:-3 null:null; do
  name="${pair%%:*}"
  value="${pair#*:}"
  mk_timeout "bad-${name}" "${value}"
  status=0
  "${PY}" "${RENDER}" --root "${WORK}/timeout-bad-${name}" --out "${WORK}/timeout-bad-${name}-out" \
    >/dev/null 2>"${WORK}/timeout-bad-${name}-err" || status=$?
  want='render: timeout_minutes: modules.solo.code.timeout_minutes must be an integer from 1 to 60'
  if [ "${status}" -eq 2 ] && [ "$(head -n 1 "${WORK}/timeout-bad-${name}-err")" = "${want}" ] && [ ! -e "${WORK}/timeout-bad-${name}-out/pr.yml" ]; then
    pass "timeout_minutes ${value} exits 2 with the exact message"
  else
    fail "timeout_minutes ${value} exits 2 with the exact message (status=${status}: $(head -n 1 "${WORK}/timeout-bad-${name}-err"))"
  fi
done
for value in 1 5 10 60; do
  mk_timeout "ok${value}" "${value}"
  status=0
  "${PY}" "${RENDER}" --root "${WORK}/timeout-ok${value}" --out "${WORK}/timeout-ok${value}-out" \
    >/dev/null 2>&1 || status=$?
  if [ "${status}" -eq 0 ] && [ -f "${WORK}/timeout-ok${value}-out/pr.yml" ]; then
    pass "timeout_minutes ${value} renders"
  else
    fail "timeout_minutes ${value} renders (status=${status})"
  fi
done

echo "# timeout_minutes: absent and 5 leave the output untouched"
"${PY}" "${RENDER}" --root "${FIXTURES}/single-module" --out "${WORK}/timeout-base-out" >/dev/null 2>&1 || true
if [ -f "${WORK}/timeout-ok5-out/pr.yml" ] && diff -r "${WORK}/timeout-base-out" "${WORK}/timeout-ok5-out" >/dev/null; then
  pass "timeout_minutes 5 renders the same workflows as without the key"
else
  fail "timeout_minutes 5 renders the same workflows as without the key"
fi
if ! grep -rq 'timeout_minutes' "${WORK}/timeout-base-out" 2>/dev/null && [ -f "${WORK}/timeout-base-out/pr.yml" ]; then
  pass "workflows without the key never mention timeout_minutes"
else
  fail "workflows without the key never mention timeout_minutes"
fi

echo "# timeout_minutes: 10 reaches the code job and the build call"
if [ -f "${WORK}/timeout-ok10-out/pr.yml" ] && "${PY}" -c '
import sys
lines = open(sys.argv[1]).read().split("\n")
i = lines.index("  solo-code:")
job = []
for line in lines[i + 1:]:
    if line.startswith("  ") and not line.startswith("   "):
        break
    job.append(line)
s = [n for n, l in enumerate(job) if l.startswith("      services:")]
t = [n for n, l in enumerate(job) if l == "      timeout_minutes: 10"]
sys.exit(0 if s and len(t) == 1 and t[0] == s[0] + 1 else 1)' "${WORK}/timeout-ok10-out/pr.yml"; then
  pass "pr.yml solo-code job gets '      timeout_minutes: 10' right after services:"
else
  fail "pr.yml solo-code job gets '      timeout_minutes: 10' right after services:"
fi
if [ -f "${WORK}/timeout-ok10-out/main.yml" ] && ! grep -q 'timeout_minutes' "${WORK}/timeout-ok10-out/deploy.yml"; then
  pass "deploy.yml carries no timeout_minutes"
else
  fail "deploy.yml carries no timeout_minutes"
fi
if [ -f "${WORK}/timeout-ok10-out/main.yml" ] && [ "$(grep -c 'timeout_minutes' "${WORK}/timeout-ok10-out/main.yml")" -eq 1 ] && grep -q '^      timeout_minutes: 10$' "${WORK}/timeout-ok10-out/main.yml"; then
  pass "main.yml warm job carries the module timeout_minutes: 10"
else
  fail "main.yml warm job carries the module timeout_minutes: 10"
fi
if [ -f "${WORK}/timeout-ok10-out/build.yml" ] && "${PY}" -c '
import sys
lines = open(sys.argv[1]).read().split("\n")
want = "      timeout_minutes: ${{ fromJSON('"'"'{\"solo\":10}'"'"')[needs.target.outputs.module] || 5 }}"
r = [n for n, l in enumerate(lines) if l.startswith("      base:") and "needs.target" in l]
sys.exit(0 if r and lines[r[0] + 1] == want and lines.count(want) == 1 else 1)' "${WORK}/timeout-ok10-out/build.yml"; then
  pass "build.yml passes the timeout map right after base:"
else
  fail "build.yml passes the timeout map right after base:"
fi

echo "# timeout_minutes: the build map lists only modules other than 5, sorted"
d="${WORK}/timeout-map"
mkdir -p "${d}/.github"
cp -R "${FIXTURES}/single-module/.ward" "${d}/.ward"
printf '{"shared": [".github/"], "modules": {"zeta": {"code": {"timeout_minutes": 7}}, "alpha": {"code": {"timeout_minutes": 30}}, "mid": {"code": {"timeout_minutes": 5}}, "plain": {}}}\n' > "${d}/.github/modules.json"
status=0
"${PY}" "${RENDER}" --root "${d}" --out "${WORK}/timeout-map-out" >/dev/null 2>&1 || status=$?
want="      timeout_minutes: \${{ fromJSON('{\"alpha\":30,\"zeta\":7}')[needs.target.outputs.module] || 5 }}"
if [ "${status}" -eq 0 ] && grep -qxF -- "${want}" "${WORK}/timeout-map-out/build.yml"; then
  pass "build.yml map has only alpha and zeta, in alphabetical order"
else
  fail "build.yml map has only alpha and zeta, in alphabetical order (status=${status})"
fi
if grep -c 'timeout_minutes' "${WORK}/timeout-map-out/pr.yml" | grep -qx 2; then
  pass "pr.yml sets timeout_minutes only on the two modules that declare other than 5"
else
  fail "pr.yml sets timeout_minutes only on the two modules that declare other than 5"
fi

echo "# timeout_minutes: the reusable build.yml takes it and forwards it"
if "${PY}" -c '
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d[True]["workflow_call"]["inputs"]["timeout_minutes"]
ok = i.get("type") == "number" and i.get("default") == 5 and not i.get("required")
fwd = [j for j in d["jobs"].values() if str(j.get("uses", "")).endswith("/code.yml@v4") and (j.get("with") or {}).get("timeout_minutes") == "${{ inputs.timeout_minutes }}"]
sys.exit(0 if ok and fwd else 1)' "${ROOT}/.github/workflows/build.yml"; then
  pass "build.yml has input timeout_minutes (number, default 5) forwarded to code.yml"
else
  fail "build.yml has input timeout_minutes (number, default 5) forwarded to code.yml"
fi

echo "# code.test_shards"
mk_shards() {
  d="${WORK}/shards-${1}"
  mkdir -p "${d}/.github"
  cp -R "${FIXTURES}/single-module/.ward" "${d}/.ward"
  printf '{"shared": [".github/"], "modules": {"solo": {"code": {"test_shards": %s}}}}\n' "${2}" > "${d}/.github/modules.json"
}
for pair in zero:0 nine:9 bool:true string:'"2"' decimal:1.5 negative:-1 null:null; do
  name="${pair%%:*}"
  value="${pair#*:}"
  mk_shards "bad-${name}" "${value}"
  status=0
  "${PY}" "${RENDER}" --root "${WORK}/shards-bad-${name}" --out "${WORK}/shards-bad-${name}-out" \
    >/dev/null 2>"${WORK}/shards-bad-${name}-err" || status=$?
  want='render: test_shards: modules.solo.code.test_shards must be an integer from 1 to 8'
  if [ "${status}" -eq 2 ] && [ "$(head -n 1 "${WORK}/shards-bad-${name}-err")" = "${want}" ] && [ ! -e "${WORK}/shards-bad-${name}-out/pr.yml" ]; then
    pass "test_shards ${value} exits 2 with the exact message"
  else
    fail "test_shards ${value} exits 2 with the exact message (status=${status}: $(head -n 1 "${WORK}/shards-bad-${name}-err"))"
  fi
done
for value in 1 2 8; do
  mk_shards "ok${value}" "${value}"
  status=0
  "${PY}" "${RENDER}" --root "${WORK}/shards-ok${value}" --out "${WORK}/shards-ok${value}-out" \
    >/dev/null 2>&1 || status=$?
  if [ "${status}" -eq 0 ] && [ -f "${WORK}/shards-ok${value}-out/pr.yml" ]; then
    pass "test_shards ${value} renders"
  else
    fail "test_shards ${value} renders (status=${status})"
  fi
done

echo "# test_shards: absent and 1 leave the output untouched"
"${PY}" "${RENDER}" --root "${FIXTURES}/single-module" --out "${WORK}/shards-base-out" >/dev/null 2>&1 || true
if [ -f "${WORK}/shards-ok1-out/pr.yml" ] && diff -r "${WORK}/shards-base-out" "${WORK}/shards-ok1-out" >/dev/null; then
  pass "test_shards 1 renders the same workflows as without the key"
else
  fail "test_shards 1 renders the same workflows as without the key"
fi
if [ -f "${WORK}/shards-base-out/pr.yml" ] && ! grep -rq 'test_shards' "${WORK}/shards-base-out"; then
  pass "workflows without the key never mention test_shards"
else
  fail "workflows without the key never mention test_shards"
fi
for fx in four-modules single-module no-restricted promote sentry; do
  "${PY}" "${RENDER}" --root "${FIXTURES}/${fx}" --out "${WORK}/noshards-${fx}" >/dev/null 2>&1 || true
  if [ -f "${WORK}/noshards-${fx}/pr.yml" ] && ! grep -rq 'test_shards' "${WORK}/noshards-${fx}"; then
    pass "${fx} renders no test_shards"
  else
    fail "${fx} renders no test_shards"
  fi
done
for fx in four-modules single-module no-restricted; do
  if (cd "${WORK}/noshards-${fx}" && cksum pr.yml main.yml build.yml deploy.yml) | cmp -s - "${HERE}/golden/${fx}.cksum"; then
    pass "${fx} without test_shards still matches the golden checksums"
  else
    fail "${fx} without test_shards still matches the golden checksums"
  fi
done

echo "# test_shards: fixture with 4 shards matches the golden"
"${PY}" "${RENDER}" --root "${FIXTURES}/test-shards" --out "${WORK}/shards-fx" >/dev/null 2>&1 || true
if [ -f "${WORK}/shards-fx/pr.yml" ] && (cd "${WORK}/shards-fx" && cksum pr.yml build.yml) | cmp -s - "${HERE}/golden/test-shards.cksum"; then
  pass "test-shards pr.yml and build.yml match the golden checksums"
else
  fail "test-shards pr.yml and build.yml match the golden checksums"
fi
if [ -f "${WORK}/shards-fx/pr.yml" ] && [ "$(grep -c 'test_shards' "${WORK}/shards-fx/pr.yml")" -eq 1 ] && grep -qx '      test_shards: 4' "${WORK}/shards-fx/pr.yml"; then
  pass "pr.yml passes test_shards: 4 only to the module that declares it"
else
  fail "pr.yml passes test_shards: 4 only to the module that declares it"
fi
if "${PY}" -c '
import sys
lines = open(sys.argv[1]).read().split("\n")
core = next(n for n, l in enumerate(lines) if l == "  core-code:")
end = next((n for n in range(core + 1, len(lines)) if lines[n].startswith("  ") and not lines[n].startswith("   ")), len(lines))
sys.exit(0 if "      test_shards: 4" in lines[core:end] else 1)' "${WORK}/shards-fx/pr.yml"; then
  pass "test_shards: 4 sits in the core-code job of pr.yml"
else
  fail "test_shards: 4 sits in the core-code job of pr.yml"
fi
want="      test_shards: \${{ fromJSON('{\"core\":4}')[needs.target.outputs.module] || 1 }}"
if [ -f "${WORK}/shards-fx/build.yml" ] && grep -cxF -- "${want}" "${WORK}/shards-fx/build.yml" | grep -qx 1; then
  pass "build.yml passes the test_shards map listing only core"
else
  fail "build.yml passes the test_shards map listing only core"
fi
if [ -f "${WORK}/shards-fx/main.yml" ] && ! grep -q 'test_shards' "${WORK}/shards-fx/main.yml" "${WORK}/shards-fx/deploy.yml"; then
  pass "main.yml and deploy.yml carry no test_shards"
else
  fail "main.yml and deploy.yml carry no test_shards"
fi

echo "# test_shards: the reusable build.yml and code.yml take it"
if "${PY}" -c '
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d[True]["workflow_call"]["inputs"]["test_shards"]
ok = i.get("type") == "number" and i.get("default") == 1 and not i.get("required")
fwd = [j for j in d["jobs"].values() if str(j.get("uses", "")).endswith("/code.yml@v4") and (j.get("with") or {}).get("test_shards") == "${{ inputs.test_shards }}"]
sys.exit(0 if ok and fwd else 1)' "${ROOT}/.github/workflows/build.yml"; then
  pass "build.yml has input test_shards (number, default 1) forwarded to code.yml"
else
  fail "build.yml has input test_shards (number, default 1) forwarded to code.yml"
fi
if "${PY}" -c '
import json, sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
i = d[True]["workflow_call"]["inputs"]["test_shards"]
ok = i.get("type") == "number" and i.get("default") == 1 and not i.get("required")
j = d["jobs"]["test"]
name = j["name"]
table = j["strategy"]["matrix"]["shard"]
env = j["env"]
checks = [
    ok,
    j["strategy"].get("fail-fast") is False,
    "inputs.test_shards > 1" in name and "format(" in name and "matrix.shard" in name and "|| '"'"'test'"'"'" in name,
    table.endswith(")[format('"'"'{0}'"'"', inputs.test_shards)] }}") and "inputs.test_shards - 1" not in table,
    json.loads(table.split("fromJSON('"'"'", 1)[1].split("'"'"')", 1)[0]) == {str(n): list(range(1, n + 1)) for n in range(1, 9)},
    env.get("SHARD_INDEX") == "${{ matrix.shard }}",
    env.get("SHARD_TOTAL") == "${{ inputs.test_shards }}",
]
sys.exit(0 if all(checks) else 1)' "${ROOT}/.github/workflows/code.yml"; then
  pass "code.yml has input test_shards, the shard matrix table, the job name expression and SHARD_INDEX/SHARD_TOTAL"
else
  fail "code.yml has input test_shards, the shard matrix table, the job name expression and SHARD_INDEX/SHARD_TOTAL"
fi
if "${PY}" -c '
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
others = [k for k, j in d["jobs"].items() if k != "test" and ("strategy" in j or "${{" in str(j.get("name")))]
sys.exit(0 if not others else 1)' "${ROOT}/.github/workflows/code.yml"; then
  pass "code.yml keeps strategy and name expressions only in the test job"
else
  fail "code.yml keeps strategy and name expressions only in the test job"
fi

echo "# runners: without the key nothing changes"
for fx in four-modules single-module no-restricted promote sentry; do
  "${PY}" "${RENDER}" --root "${FIXTURES}/${fx}" --out "${WORK}/norunners-${fx}" >/dev/null 2>&1 || true
  if [ -f "${WORK}/norunners-${fx}/pr.yml" ] && ! grep -rqE 'runner_|runners:' "${WORK}/norunners-${fx}"; then
    pass "${fx} renders no runner_ and no runners input"
  else
    fail "${fx} renders no runner_ and no runners input"
  fi
done
if [ -f "${WORK}/norunners-promote/pr.yml" ]; then
  for f in pr.yml main.yml build.yml deploy.yml promote.yml; do
    if cmp -s "${WORK}/norunners-promote/${f}" "${FIXTURES}/promote/expected/${f}"; then
      pass "promote ${f} without runners keeps the expected bytes"
    else
      fail "promote ${f} without runners keeps the expected bytes"
    fi
  done
fi
for fx in four-modules single-module no-restricted; do
  if [ -f "${WORK}/norunners-${fx}/pr.yml" ] \
    && (cd "${WORK}/norunners-${fx}" && cksum pr.yml main.yml build.yml deploy.yml) | cmp -s - "${HERE}/golden/${fx}.cksum"; then
    pass "${fx} without runners matches the golden checksums"
  else
    fail "${fx} without runners matches the golden checksums"
  fi
done

echo "# agent: the key is accepted and ignored"
check() {
  scenario="${1}"
  shift
  if "$@"; then
    pass "${scenario}"
  else
    fail "${scenario}"
  fi
}
mkdir -p "${WORK}/agent-ignored/.github"
cp -R "${FIXTURES}/single-module/.ward" "${WORK}/agent-ignored/.ward"
"${PY}" - "${FIXTURES}/single-module/.github/modules.json" "${WORK}/agent-ignored/.github/modules.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    data = json.load(handle)
names = list(data["modules"])
data["modules"][names[0]]["agent"] = {}
if len(names) > 1:
    data["modules"][names[1]]["agent"] = {"anything": 1}
with open(sys.argv[2], "w", encoding="utf-8") as handle:
    json.dump(data, handle)
PY
STATUS=0
"${PY}" "${RENDER}" --root "${WORK}/agent-ignored" --out "${WORK}/agent-ignored-out" >/dev/null 2>"${WORK}/err-agent-ignored" || STATUS=$?
check "a modules.json with the agent key renders without error" test "${STATUS}" -eq 0
check "the agent key never generates agent-image.yml" \
  sh -c '[ -f "$1/pr.yml" ] && [ ! -e "$1/agent-image.yml" ]' sh "${WORK}/agent-ignored-out"
check "the agent key leaves every workflow identical to the render without it" \
  diff -rq "${WORK}/single" "${WORK}/agent-ignored-out"
check "the reusable agent-image workflow no longer exists" \
  sh -c '[ ! -e "$1/.github/workflows/agent-image.yml" ]' sh "${ROOT}"
check "render.py has no agent-image code left" \
  sh -c '! grep -qiE "agent_image|AGENT_FILE|agent_config|render_agent" "$1"' sh "${RENDER}"

echo "# environments: the default list changes nothing"
mkdir -p "${WORK}/env-default/.github"
cp -R "${FIXTURES}/promote/.ward" "${WORK}/env-default/.ward"
printf '{"modules": {"core": {}, "gateway": {}}, "promote": {}, "environments": ["staging", "production"]}\n' > "${WORK}/env-default/.github/modules.json"
mkdir -p "${WORK}/env-absent/.github"
cp -R "${FIXTURES}/promote/.ward" "${WORK}/env-absent/.ward"
printf '{"modules": {"core": {}, "gateway": {}}, "promote": {}}\n' > "${WORK}/env-absent/.github/modules.json"
"${PY}" "${RENDER}" --root "${WORK}/env-default" --out "${WORK}/env-default-out" >/dev/null 2>&1 || true
"${PY}" "${RENDER}" --root "${WORK}/env-absent" --out "${WORK}/env-absent-out" >/dev/null 2>&1 || true
check "explicit staging,production renders the same bytes as without the key" \
  sh -c '[ -f "$1/deploy.yml" ] && [ -f "$1/promote.yml" ] && diff -r "$1" "$2" >/dev/null' sh "${WORK}/env-default-out" "${WORK}/env-absent-out"
check "the default list keeps staging in deploy.yml and promote.yml generated" \
  sh -c 'grep -q "staging" "$1/deploy.yml" && [ -f "$1/promote.yml" ]' sh "${WORK}/env-default-out"

echo "# environments: production only"
PRODONLY="${FIXTURES}/prod-only"
status=0
"${PY}" "${RENDER}" --root "${PRODONLY}" --out "${WORK}/prod-only" >/dev/null 2>"${WORK}/err-prod-only" || status=$?
check "prod-only renders pr, main, build and deploy with exit 0" \
  sh -c '[ "$1" -eq 0 ] && [ "$(ls "$2" | tr "\n" " ")" = "build.yml deploy.yml main.yml pr.yml " ]' sh "${status}" "${WORK}/prod-only"
check "prod-only generates no promote.yml" sh -c '[ -f "$1/deploy.yml" ] && [ ! -e "$1/promote.yml" ]' sh "${WORK}/prod-only"
check "prod-only never mentions staging in any generated workflow" \
  sh -c '[ -f "$1/deploy.yml" ] && ! grep -rqi staging "$1"' sh "${WORK}/prod-only"
check "prod-only deploy.yml dispatch offers only production, defaulting to it" \
  "${PY}" "${HERE}/environments_props.py" dispatch "${WORK}/prod-only" production
check "prod-only deploy.yml has no promote_enabled, require_promoted or force" \
  sh -c '[ -f "$1/deploy.yml" ] && ! grep -qE "promote_enabled|require_promoted|force" "$1/deploy.yml"' sh "${WORK}/prod-only"
check "prod-only deploy.yml calls the reusable deploy with a single deploy job and no staging gate" \
  "${PY}" "${HERE}/environments_props.py" deploy-job "${WORK}/prod-only"
check "prod-only deploy.yml run-name never falls back to staging" \
  sh -c '[ -f "$1/deploy.yml" ] && grep "^run-name:" "$1/deploy.yml" | grep -vq staging' sh "${WORK}/prod-only"
"${PY}" "${RENDER}" --root "${PRODONLY}" --out "${WORK}/prod-only2" >/dev/null 2>&1 || true
check "prod-only render is deterministic" sh -c '[ -f "$1/pr.yml" ] && diff -r "$1" "$2" >/dev/null' sh "${WORK}/prod-only" "${WORK}/prod-only2"
"${PY}" "${RENDER}" --root "${PRODONLY}" --out "${WORK}/prod-only-beta" --ref v1-beta >/dev/null 2>&1 || true
check "prod-only keeps --ref" \
  sh -c '[ -f "$1/deploy.yml" ] && grep -q "workflows/deploy.yml@v1-beta" "$1/deploy.yml"' sh "${WORK}/prod-only-beta"
mkdir -p "${WORK}/prod-only-base-root/.github"
cp -R "${PRODONLY}/.ward" "${WORK}/prod-only-base-root/.ward"
printf '{"shared": [".github/"], "modules": {"core": {}, "gateway": {}}}\n' > "${WORK}/prod-only-base-root/.github/modules.json"
"${PY}" "${RENDER}" --root "${WORK}/prod-only-base-root" --out "${WORK}/prod-only-base" >/dev/null 2>&1 || true
for f in pr.yml main.yml build.yml; do
  check "prod-only ${f} equals the render of the same registry without environments" \
    sh -c '[ -f "$1/$3" ] && cmp -s "$1/$3" "$2/$3"' sh "${WORK}/prod-only" "${WORK}/prod-only-base" "${f}"
done

echo "# invalid environments config"
for case in environments-empty environments-duplicate environments-unknown environments-reversed environments-staging-only environments-not-list environments-bad-name environments-three environments-non-string environments-promote-prod-only; do
  status=0
  "${PY}" "${RENDER}" --root "${FIXTURES}/invalid/${case}" --out "${WORK}/inv-${case}" \
    >/dev/null 2>"${WORK}/err-${case}" || status=$?
  check "invalid ${case} exits 2 with 'render: environments:' and writes nothing" \
    sh -c '[ "$1" -eq 2 ] && head -n 1 "$2" | grep -q "^render: environments:" && [ ! -e "$3/pr.yml" ]' sh "${status}" "${WORK}/err-${case}" "${WORK}/inv-${case}"
done
for case in environments-empty environments-duplicate environments-unknown environments-reversed environments-staging-only environments-not-list environments-bad-name environments-three environments-non-string; do
  check "${case} error names the accepted lists" \
    sh -c 'grep -q "\[staging, production\]" "$1" && grep -q "\[production\]" "$1"' sh "${WORK}/err-${case}"
done
check "duplicate environments error says duplicate" sh -c 'grep -qi duplicate "$1"' sh "${WORK}/err-environments-duplicate"
check "unknown environments error names the offending value" sh -c 'grep -q "dev" "$1"' sh "${WORK}/err-environments-unknown"
check "promote with [production] error names promote and environments" \
  sh -c 'grep -qi promote "$1" && grep -qi environments "$1"' sh "${WORK}/err-environments-promote-prod-only"


echo "# promote.from and promote.to"
mk_route() {
  d="${WORK}/route-${1}"
  mkdir -p "${d}/.github"
  cp -R "${PROMOTE}/.ward" "${d}/.ward"
  printf '{"modules": {"core": {}}, "promote": %s%s}\n' "${2}" "${3:-}" > "${d}/.github/modules.json"
}
route_render() {
  route_status=0
  "${PY}" "${RENDER}" --root "${WORK}/route-${1}" --out "${WORK}/route-${1}-out" >/dev/null 2>"${WORK}/route-${1}-err" || route_status=$?
}

d="${WORK}/route-explicit"
mkdir -p "${d}/.github"
cp -R "${PROMOTE}/.ward" "${d}/.ward"
sed 's/"max_per_day": 10/"max_per_day": 10, "from": "staging", "to": "production"/' "${PROMOTE}/.github/modules.json" > "${d}/.github/modules.json"
route_render explicit
if [ "${route_status}" -eq 0 ] && cmp -s "${WORK}/route-explicit-out/promote.yml" "${PROMOTE}/expected/promote.yml"; then
  pass "from staging and to production render the expected promote.yml"
else
  fail "from staging and to production render the expected promote.yml (status=${route_status})"
fi
for f in pr.yml main.yml build.yml deploy.yml; do
  if cmp -s "${WORK}/route-explicit-out/${f}" "${PROMOTE}/expected/${f}"; then
    pass "from and to defaults keep ${f} byte-identical"
  else
    fail "from and to defaults keep ${f} byte-identical"
  fi
done

for pair in \
  'from-unknown:{"from":"qa"}:render: promote: from "qa" is not an environment of this project ([staging, production])' \
  'to-unknown:{"to":"qa"}:render: promote: to "qa" is not an environment of this project ([staging, production])' \
  'from-number:{"from":1}:render: promote: from 1 is not an environment of this project ([staging, production])' \
  'to-number:{"to":1}:render: promote: to 1 is not an environment of this project ([staging, production])' \
  'from-null:{"from":null}:render: promote: from null is not an environment of this project ([staging, production])' \
  'reversed:{"from":"production","to":"staging"}:render: promote: from '"'"'production'"'"' must come before to '"'"'staging'"'"' in environments [staging, production]' \
  'same-staging:{"from":"staging","to":"staging"}:render: promote: from '"'"'staging'"'"' must come before to '"'"'staging'"'"' in environments [staging, production]' \
  'same-production:{"from":"production","to":"production"}:render: promote: from '"'"'production'"'"' must come before to '"'"'production'"'"' in environments [staging, production]' \
  'from-production-only:{"from":"production"}:render: promote: from '"'"'production'"'"' must come before to '"'"'production'"'"' in environments [staging, production]'; do
  name="${pair%%:*}"
  rest="${pair#*:}"
  value="${rest%%:render:*}"
  want="render:${rest#*:render:}"
  mk_route "bad-${name}" "${value}"
  route_render "bad-${name}"
  check "promote ${value} exits 2 with the exact message and writes nothing" \
    sh -c '[ "$1" -eq 2 ] && [ "$(head -n 1 "$2")" = "$3" ] && [ ! -e "$4/promote.yml" ] && [ ! -e "$4/pr.yml" ]' sh "${route_status}" "${WORK}/route-bad-${name}-err" "${want}" "${WORK}/route-bad-${name}-out"
done

d="${WORK}/route-prod-only"
mkdir -p "${d}/.github"
cp -R "${PROMOTE}/.ward" "${d}/.ward"
printf '{"modules": {"core": {}}, "environments": ["production"], "promote": {"from": "qa"}}\n' > "${d}/.github/modules.json"
route_render prod-only
check "environments [production] with promote keeps the old message before from/to" \
  sh -c '[ "$1" -eq 2 ] && head -n 1 "$2" | grep -q "^render: environments: promote needs staging" && ! grep -q "promote: from" "$2"' sh "${route_status}" "${WORK}/route-prod-only-err"

check "unknown promote key lists the allowed keys" \
  sh -c 'grep -qF "(allowed: max_per_day, production, from, to)" "$1"' sh "${WORK}/err-promote-unknown-key"

echo "# promote_route_inputs"
expect_inputs() {
  scenario="${1}"
  want="${2}"
  shift 2
  got="$("${PY}" -I -c '
import json, sys
sys.path.insert(0, sys.argv[1])
import render
project = {"environments": json.loads(sys.argv[2]), "promote": {"from": sys.argv[3], "to": sys.argv[4]}}
keys = tuple(sys.argv[6].split(",")) if len(sys.argv) > 6 else ("from", "to")
print(json.dumps(render.promote_route_inputs(project, sys.argv[5], keys)))' "${ROOT}/actions/conform" "$@" 2>&1)"
  if [ "${got}" = "${want}" ]; then pass "${scenario}"; else fail "${scenario}: want ${want} got ${got}"; fi
}
expect_inputs "from off the first environment emits only from" '["      from: staging"]' '["a","staging","production"]' staging production '      '
expect_inputs "to off the last environment emits only to" '["      to: staging"]' '["a","staging","production"]' a staging '      '
expect_inputs "from and to off the defaults emit both, from first" '["      from: staging", "      to: production"]' '["a","staging","production","z"]' staging production '      '
expect_inputs "defaults emit nothing" '[]' '["staging","production"]' staging production '      '
expect_inputs "the target step uses ten spaces and only from" '["          from: staging"]' '["a","staging","production"]' staging production '          ' from
expect_inputs "the target step emits nothing for the default from" '[]' '["staging","production"]' staging production '          ' from

echo "# promote_route validation on lists the registry cannot declare yet"
expect_route() {
  scenario="${1}"
  want="${2}"
  shift 2
  got="$("${PY}" -I -c '
import json, sys
sys.path.insert(0, sys.argv[1])
import render
try:
    print(json.dumps(render.promote_route(json.loads(sys.argv[3]), json.loads(sys.argv[2]))))
except render.RenderError as error:
    print(error)' "${ROOT}/actions/conform" "$@" 2>&1)"
  if [ "${got}" = "${want}" ]; then pass "${scenario}"; else fail "${scenario}: want ${want} got ${got}"; fi
}
expect_route "route defaults to the first and last environments" '["a", "c"]' '["a","b","c"]' '{}'
expect_route "route accepts a middle environment" '["b", "c"]' '["a","b","c"]' '{"from":"b"}'
expect_route "route rejects an inverted order" "promote: from 'c' must come before to 'a' in environments [a, b, c]" '["a","b","c"]' '{"from":"c","to":"a"}'
expect_route "route rejects an unknown environment" 'promote: to "z" is not an environment of this project ([a, b, c])' '["a","b","c"]' '{"to":"z"}'


echo "# runners by job: without runners every job is ubuntu-24.04"
rbj() {
  "${PY}" "${HERE}/runners_by_job_props.py" "$@"
}
WORKFLOWS="${ROOT}/.github/workflows"
check "promote without runners puts ubuntu-24.04 in every generated runs-on" \
  rbj generated "${WORK}/norunners-promote" "${FIXTURES}/promote"
check "promote without runners passes no runners and no runner_ in any reusable call" \
  rbj calls "${WORK}/norunners-promote" "${FIXTURES}/promote"
check "the reusables with the default '{}' evaluate every job to ubuntu-24.04" \
  rbj reusables "${WORKFLOWS}" "${FIXTURES}/promote"

echo "# runners by job: declared map"
RBJ="${FIXTURES}/runners-by-job"
status=0
"${PY}" "${RENDER}" --root "${RBJ}" --out "${WORK}/rbj" >/dev/null 2>"${WORK}/err-rbj" || status=$?
check "runners-by-job renders the five workflows with exit 0" \
  sh -c '[ "$1" -eq 0 ] && [ "$(ls "$2" | tr "\n" " ")" = "build.yml deploy.yml main.yml pr.yml promote.yml " ]' sh "${status}" "${WORK}/rbj"
check "conform, detect, changes, gate, split, target and release/start run in brazza-nano" \
  rbj generated "${WORK}/rbj" "${RBJ}"
check "every reusable call ends its with: in runners: '<json>' and passes no runner_ input" \
  rbj calls "${WORK}/rbj" "${RBJ}"
check "the call carries the sorted compact json of the declared map" \
  sh -c 'grep -qF "      runners: '"'"'{\"*\":\"brazza-nano\",\"audit\":\"brazza-small\",\"build\":\"brazza-large\",\"lint\":\"brazza-small\",\"test\":\"brazza-xlarge\"}'"'"'" "$1/pr.yml"' sh "${WORK}/rbj"
check "no runner_ input is left in any generated workflow" \
  sh -c '! grep -rq "runner_" "$1"' sh "${WORK}/rbj"
check "the reusables evaluate lint to brazza-small, audit to brazza-small, test to brazza-xlarge, the rest to brazza-nano" \
  rbj reusables "${WORKFLOWS}" "${RBJ}"
"${PY}" "${RENDER}" --root "${RBJ}" --out "${WORK}/rbj2" >/dev/null 2>&1 || true
check "runners-by-job render is deterministic" sh -c '[ -f "$1/pr.yml" ] && diff -r "$1" "$2" >/dev/null' sh "${WORK}/rbj" "${WORK}/rbj2"
"${PY}" "${RENDER}" --root "${RBJ}" --out "${WORK}/rbj-beta" --ref v1-beta >/dev/null 2>&1 || true
check "runners survive --ref" \
  sh -c '[ -f "$1/build.yml" ] && grep -q "^      runners: " "$1/build.yml" && grep -q "workflows/build.yml@v1-beta" "$1/build.yml"' sh "${WORK}/rbj-beta"
check "the declared map changes only runs-on and the runners line against the render without it" \
  sh -c '[ -f "$1/pr.yml" ] && [ -f "$2/pr.yml" ] && for f in pr.yml main.yml build.yml deploy.yml promote.yml; do [ "$(grep -vE "^      runners: |^    runs-on: " "$1/$f" | cksum)" = "$(grep -vE "^    runs-on: " "$2/$f" | cksum)" ] || exit 1; done' sh "${WORK}/rbj" "${WORK}/norunners-promote"
for f in code infra warm build deploy promote; do
  check "${f}.yml declares no runner_ input and one runners input" \
    sh -c '[ "$(grep -c "runner_" "$1")" -eq 0 ] && [ "$(grep -c "^      runners:$" "$1")" -eq 1 ]' sh "${WORKFLOWS}/${f}.yml"
done

echo "# runners by job: only test declared"
ONLY="${FIXTURES}/runners-by-job-only-test"
"${PY}" "${RENDER}" --root "${ONLY}" --out "${WORK}/rbj-only" >/dev/null 2>&1 || true
check "without * the generated jobs use ubuntu-24.04" rbj generated "${WORK}/rbj-only" "${ONLY}"
check "the call carries only the test key" rbj calls "${WORK}/rbj-only" "${ONLY}"
check "the reusables evaluate test to brazza-xlarge and every other job to ubuntu-24.04" \
  rbj reusables "${WORKFLOWS}" "${ONLY}"

echo "# runners by job: production uses the same keys"
APPLY="${FIXTURES}/runners-by-job-apply"
"${PY}" "${RENDER}" --root "${APPLY}" --out "${WORK}/rbj-apply" >/dev/null 2>&1 || true
check "the deploy call carries the map" rbj calls "${WORK}/rbj-apply" "${APPLY}"
check "apply evaluates to brazza-small in staging and in production, the rest to brazza-nano" \
  rbj production "${WORKFLOWS}" "${APPLY}"
check "deploy.yml has no runner_production and no environment term in runs-on" \
  sh -c '[ "$(grep -c "runner_production" "$1")" -eq 0 ] && [ "$(grep "runs-on:" "$1" | grep -c "inputs.environment")" -eq 0 ]' sh "${WORKFLOWS}/deploy.yml"

echo "# runners by job: removed, unknown and invalid keys"
ALLOWED="*, conform, detect, changes, gate, split, target, warm, reuse, lint, audit, test, validate, plan, build, release, preflight, apply, deployment, migrate, rollout, verify, record, notify, regression, e2e, promote"
for key in small mid large nano production fallback; do
  status=0
  "${PY}" "${RENDER}" --root "${FIXTURES}/invalid/runners-removed-${key}" --out "${WORK}/inv-removed-${key}" >/dev/null 2>"${WORK}/err-removed-${key}" || status=$?
  check "removed key ${key} exits 2 with the removal message and writes nothing" \
    sh -c '[ "$1" -eq 2 ] && [ "$(head -n 1 "$2")" = "render: runners: '"'"'$4'"'"' was removed: use '"'"'*'"'"' for every job and job keys to override (allowed: $5)" ] && [ ! -e "$3/pr.yml" ]' sh "${status}" "${WORK}/err-removed-${key}" "${WORK}/inv-removed-${key}" "${key}" "${ALLOWED}"
done
status=0
"${PY}" "${RENDER}" --root "${FIXTURES}/invalid/runners-xpto" --out "${WORK}/inv-xpto" >/dev/null 2>"${WORK}/err-xpto" || status=$?
check "unknown key xpto exits 2 with the unknown key message and writes nothing" \
  sh -c '[ "$1" -eq 2 ] && [ "$(head -n 1 "$2")" = "render: runners: unknown key '"'"'xpto'"'"' (allowed: $4)" ] && [ ! -e "$3/pr.yml" ]' sh "${status}" "${WORK}/err-xpto" "${WORK}/inv-xpto" "${ALLOWED}"
status=0
"${PY}" "${RENDER}" --root "${FIXTURES}/invalid/runners-bad-label" --out "${WORK}/inv-bad-label" >/dev/null 2>"${WORK}/err-bad-label" || status=$?
check "label with a space exits 2 naming the key and writes nothing" \
  sh -c '[ "$1" -eq 2 ] && head -n 1 "$2" | grep -q "^render: runners: test must be a runner label matching \[A-Za-z0-9\]\[A-Za-z0-9._-\]\*" && [ ! -e "$3/pr.yml" ]' sh "${status}" "${WORK}/err-bad-label" "${WORK}/inv-bad-label"
status=0
"${PY}" "${RENDER}" --root "${FIXTURES}/invalid/runners-not-object" --out "${WORK}/inv-not-object" >/dev/null 2>"${WORK}/err-not-object" || status=$?
check "runners that is not an object exits 2 and writes nothing" \
  sh -c '[ "$1" -eq 2 ] && [ "$(head -n 1 "$2")" = "render: runners: must be an object of job -> runner label" ] && [ ! -e "$3/pr.yml" ]' sh "${status}" "${WORK}/err-not-object" "${WORK}/inv-not-object"

echo "# cancel: build, deploy and promote queue by default, cancel only when listed"
conc() {
  awk -v job="  ${2}:" '$0==job{b=1} b&&/cancel-in-progress:/{print $2; getline; print ($1=="queue:" ? $2 : "none"); exit}' "${WORK}/${1}"
}
for pair in four:build.yml:build four:deploy.yml:deploy promote:promote.yml:promote; do
  dir="${pair%%:*}"; rest="${pair#*:}"; file="${rest%%:*}"; job="${rest##*:}"
  if [ "$(conc "${dir}/${file}" "${job}" | tr '\n' ' ')" = "false max " ]; then
    pass "default ${file} ${job} job renders cancel-in-progress: false then queue: max"
  else
    fail "default ${file} ${job} job renders cancel-in-progress: false then queue: max"
  fi
done
if ! grep -q 'queue:' "${WORK}/four/pr.yml" && grep -q 'cancel-in-progress: true' "${WORK}/four/pr.yml"; then
  pass "pr.yml keeps cancel-in-progress: true without queue"
else
  fail "pr.yml keeps cancel-in-progress: true without queue"
fi
for case in cancel-build:build cancel-deploy-promote:deploy,promote; do
  fx="${case%%:*}"; list="${case##*:}"
  status=0
  "${PY}" "${RENDER}" --root "${FIXTURES}/${fx}" --out "${WORK}/${fx}" >/dev/null 2>&1 || status=$?
  if [ "${status}" -eq 0 ] && props "${WORK}/${fx}" has_warranty core:postgres engine: events:postgres,redis gateway: --code-dir events=services/events --cancel "${list}"; then
    pass "${fx} satisfies every property with cancel ${list}"
  else
    fail "${fx} satisfies every property with cancel ${list} (status=${status})"
  fi
  for kind in build deploy promote; do
    file="${kind}.yml"
    want="false max "
    case ",${list}," in *",${kind},"*) want="true none " ;; esac
    if [ "$(conc "${fx}/${file}" "${kind}" | tr '\n' ' ')" = "${want}" ]; then
      pass "${fx} ${file} ${kind} job concurrency is: ${want}"
    else
      fail "${fx} ${file} ${kind} job concurrency is: ${want}"
    fi
  done
done

echo "# invalid cancel config"
for case in cancel-not-list cancel-unknown cancel-duplicate; do
  status=0
  "${PY}" "${RENDER}" --root "${FIXTURES}/invalid/${case}" --out "${WORK}/inv-${case}" \
    >/dev/null 2>"${WORK}/err-${case}" || status=$?
  if [ "${status}" -eq 2 ] && head -n 1 "${WORK}/err-${case}" | grep -q '^render: cancel: ' && [ ! -e "${WORK}/inv-${case}/pr.yml" ]; then
    pass "invalid ${case} exits 2 with 'render: cancel:' and writes nothing"
  else
    fail "invalid ${case} exits 2 with 'render: cancel:' and writes nothing (status=${status})"
  fi
done

echo
echo "passed=${PASSED} failed=${FAILED}"
[ "${FAILED}" -eq 0 ] || exit 1
