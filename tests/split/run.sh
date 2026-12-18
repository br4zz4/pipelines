#!/bin/sh
# run.sh — fixture tests for actions/split/split.sh.
#
# Usage: sh tests/split/run.sh
#
# Runs the script in a throwaway clone whose origin and push URL are a local
# bare repository (no network) and a fake `gh` on PATH that records its
# arguments, and asserts the build tags pushed, the workflow dispatches, the
# `builds` output, the summary and the failure modes. Exits 1 when any
# assertion fails.
set -eu

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
SCRIPT="${ROOT}/actions/split/split.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

mkdir -p "${WORK}/bin"
cat > "${WORK}/bin/gh" <<'GH'
#!/bin/sh
printf '%s\n' "$*" >> "${GH_CALLS}"
case "${1:-} ${2:-}" in
  "workflow run")
    all="$*"
    ref=""
    while [ "$#" -gt 0 ]; do
      if [ "$1" = "--ref" ]; then ref="$2"; fi
      shift
    done
    if [ -n "${GH_REMOTE:-}" ] && [ -n "${ref}" ]; then
      if git --git-dir="${GH_REMOTE}" rev-parse -q --verify "refs/tags/${ref}" >/dev/null 2>&1; then
        echo "${ref} tag-on-remote" >> "${GH_CALLS}.order"
      else
        echo "${ref} tag-missing" >> "${GH_CALLS}.order"
      fi
    fi
    if [ -n "${GH_FAIL_ON:-}" ]; then
      case "${all}" in *"${GH_FAIL_ON}"*) echo "gh: dispatch failed" >&2; exit 1 ;; esac
    fi
    ;;
esac
exit 0
GH
chmod +x "${WORK}/bin/gh"

ZONE="America/Sao_Paulo"
DAY="$(TZ="${ZONE}" date +%Y-%m-%d)"
PASSED=0
FAILED=0
STATUS=0
CASE=""

pass() {
  echo "PASS ${1}"
  PASSED=$(( PASSED + 1 ))
}

fail() {
  echo "FAIL ${1}"
  FAILED=$(( FAILED + 1 ))
}

setup() {
  CASE="${WORK}/${1}"
  rm -rf "${CASE}"
  mkdir -p "${CASE}"
  git init -q --bare "${CASE}/origin.git"
  git init -q "${CASE}/work"
  (
    cd "${CASE}/work"
    git config user.email "fixture@example.com"
    git config user.name "split fixture"
    git config commit.gpgsign false
    git config tag.gpgsign false
    git commit -q --allow-empty -m base
    git remote add origin "${CASE}/origin.git"
  )
}

remote_tags() {
  git -C "${CASE}/origin.git" tag -l | sort | tr '\n' ' ' | sed 's/ $//'
}

push_remote_tag() {
  (
    cd "${CASE}/work"
    git tag "${1}"
    git push -q origin "refs/tags/${1}"
    git tag -d "${1}" > /dev/null
  )
}

run_split() {
  changes="${1}"
  : > "${CASE}/gh"
  : > "${CASE}/summary"
  : > "${CASE}/ghcalls"
  : > "${CASE}/ghcalls.order"
  STATUS=0
  (
    cd "${CASE}/work"
    env CHANGES="${changes}" GH_TOKEN="${TOKEN-token}" ${LEGACY:+GH_PIPELINES_TOKEN=${LEGACY}} \
      PATH="${WORK}/bin:${PATH}" GH_CALLS="${CASE}/ghcalls" GH_REMOTE="${CASE}/origin.git" \
      ${FAIL_ON:+GH_FAIL_ON=${FAIL_ON}} ${HEAL:+HEAL_BASE=${HEAL}} \
      REMOTE_URL="${CASE}/origin.git" ZONE="${ZONE}" GITHUB_REPOSITORY="owner/repo" \
      GITHUB_OUTPUT="${CASE}/gh" GITHUB_STEP_SUMMARY="${CASE}/summary" \
      sh "${SCRIPT}"
  ) > "${CASE}/log" 2>&1 || STATUS=$?
}

output_value() {
  sed -n "s/^${1}=//p" "${CASE}/gh" | tail -n 1
}

expect_tags() {
  scenario="${1}"
  expected="${2}"
  got="$(remote_tags)"
  if [ "${got}" = "${expected}" ]; then
    pass "${scenario}"
  else
    fail "${scenario}: expected '${expected}', got '${got}'"
  fi
}

expect_success() {
  if [ "${STATUS}" -eq 0 ]; then
    pass "${1}"
  else
    fail "${1}: exit ${STATUS}: $(cat "${CASE}/log")"
  fi
}

expect_failure() {
  if [ "${STATUS}" -ne 0 ]; then
    pass "${1}"
  else
    fail "${1}: expected failure, exit 0"
  fi
}

expect_log() {
  if grep -qF -- "${2}" "${CASE}/log"; then
    pass "${1}"
  else
    fail "${1}: '${2}' not in log: $(cat "${CASE}/log")"
  fi
}

expect_log_line() {
  if grep -F -- "${2}" "${CASE}/log" | grep -qF -- "${3}"; then
    pass "${1}"
  else
    fail "${1}: no '${2}' line citing '${3}': $(cat "${CASE}/log")"
  fi
}

expect_gh_calls() {
  got="$(tr '\n' '|' < "${CASE}/ghcalls" | sed 's/|$//')"
  if [ "${got}" = "${2}" ]; then
    pass "${1}"
  else
    fail "${1}: expected gh calls '${2}', got '${got}'"
  fi
}

expect_dispatch_after_push() {
  if [ -s "${CASE}/ghcalls.order" ] && ! grep -q 'tag-missing' "${CASE}/ghcalls.order"; then
    pass "${1}"
  else
    fail "${1}: $(cat "${CASE}/ghcalls.order")"
  fi
}

expect_summary() {
  if grep -qF -- "${2}" "${CASE}/summary"; then
    pass "${1}"
  else
    fail "${1}: '${2}' not in summary: $(cat "${CASE}/summary")"
  fi
}

setup_workflow_race() {
  setup "${1}"
  (
    cd "${CASE}/work"
    mkdir -p .github/workflows
    printf 'name: a\n' > .github/workflows/a.yml
    git add -A
    git commit -q -m workflows
    git push -q origin HEAD:refs/heads/main
    printf 'name: a2\n' > .github/workflows/a.yml
    git commit -q -am "workflow change on main"
    git push -q origin HEAD:refs/heads/main
    git reset -q --hard HEAD^
  )
  cat > "${CASE}/origin.git/hooks/pre-receive" <<'HOOK'
#!/bin/sh
while read old new ref; do
  case "${ref}" in
    refs/tags/*)
      want="$(git rev-parse "refs/heads/main:.github/workflows")"
      got="$(git rev-parse "${new}:.github/workflows" 2>/dev/null || true)"
      if [ "${want}" != "${got}" ]; then
        echo "refusing to allow a GitHub App to create or update workflow \`.github/workflows/a.yml\` without \`workflows\` permission" >&2
        exit 1
      fi ;;
  esac
done
exit 0
HOOK
  chmod +x "${CASE}/origin.git/hooks/pre-receive"
}

expect_output() {
  got="$(output_value "${2}")"
  if [ "${got}" = "${3}" ]; then
    pass "${1}"
  else
    fail "${1}: expected ${2}='${3}', got '${got}'"
  fi
}

CORE_GATEWAY='{"core":{"any":true,"code":true,"infra":false},"events":{"any":false,"code":false,"infra":false},"gateway":{"any":true,"code":false,"infra":true}}'
NONE='{"core":{"any":false,"code":false,"infra":false},"events":{"any":false,"code":false,"infra":false},"gateway":{"any":false,"code":false,"infra":false}}'
ONLY_CORE='{"core":{"any":true,"code":true,"infra":false},"events":{"any":false,"code":false,"infra":false}}'

echo "# a: two changed modules get one build tag each, in order"
setup two-modules
run_split "${CORE_GATEWAY}"
expect_success "two modules exit 0"
expect_tags "two modules push build tags" "build/core.${DAY}.001 build/gateway.${DAY}.001"
expect_output "two modules builds output" builds "core.${DAY}.001,gateway.${DAY}.001"
expect_gh_calls "two modules dispatch build.yml once per tag" "workflow run build.yml --ref build/core.${DAY}.001|workflow run build.yml --ref build/gateway.${DAY}.001"
expect_dispatch_after_push "two modules dispatch only after the tag is on the remote"
core_line="$(grep -nF "core.${DAY}.001" "${CASE}/log" | head -n 1 | cut -d: -f1 || true)"
gateway_line="$(grep -nF "gateway.${DAY}.001" "${CASE}/log" | head -n 1 | cut -d: -f1 || true)"
if [ -n "${core_line}" ] && [ -n "${gateway_line}" ] && [ "${core_line}" -lt "${gateway_line}" ]; then
  pass "two modules processed alphabetically"
else
  fail "two modules processed alphabetically: core line '${core_line}', gateway line '${gateway_line}'"
fi
head_sha="$(git -C "${CASE}/work" rev-parse HEAD)"
tag_target="$(git -C "${CASE}/origin.git" rev-parse "build/core.${DAY}.001^{commit}" 2>/dev/null || true)"
if [ "${tag_target}" = "${head_sha}" ]; then pass "build tag points at HEAD"; else fail "build tag points at HEAD: ${tag_target} != ${head_sha}"; fi
tag_type="$(git -C "${CASE}/origin.git" cat-file -t "build/core.${DAY}.001" 2>/dev/null || true)"
if [ "${tag_type}" = "tag" ]; then pass "build tag is annotated"; else fail "build tag is annotated: got '${tag_type}'"; fi
subject="$(git -C "${CASE}/origin.git" tag -l --format='%(contents:subject)' "build/core.${DAY}.001" 2>/dev/null || true)"
if [ "${subject}" = "build core.${DAY}.001" ]; then pass "build tag message"; else fail "build tag message: got '${subject}'"; fi

echo "# b: nothing changed"
setup nothing
run_split "${NONE}"
expect_success "nothing to build exit 0"
expect_tags "nothing to build pushes nothing" ""
expect_gh_calls "nothing to build dispatches nothing" ""
expect_log "nothing to build message" "nothing to build"
if grep -qF "nothing to build" "${CASE}/summary"; then pass "nothing to build summary"; else fail "nothing to build summary: $(cat "${CASE}/summary")"; fi

echo "# c: build tag already on the remote reserves the number"
setup remote-build-tag
push_remote_tag "build/core.${DAY}.001"
before="$(git -C "${CASE}/origin.git" rev-parse "build/core.${DAY}.001")"
run_split "${ONLY_CORE}"
expect_success "reserved build tag exit 0"
expect_tags "reserved build tag pushes .002" "build/core.${DAY}.001 build/core.${DAY}.002"
expect_output "reserved build tag builds output" builds "core.${DAY}.002"
expect_gh_calls "reserved build tag dispatches the .002 tag only" "workflow run build.yml --ref build/core.${DAY}.002"
after="$(git -C "${CASE}/origin.git" rev-parse "build/core.${DAY}.001")"
if [ "${before}" = "${after}" ]; then pass "existing build tag is not overwritten"; else fail "existing build tag is not overwritten: ${before} -> ${after}"; fi

echo "# d: release tag without build tag reserves the number"
setup release-only
(cd "${CASE}/work" && git tag "core.${DAY}.001")
run_split "${ONLY_CORE}"
expect_success "release tag exit 0"
expect_tags "release tag pushes .002" "build/core.${DAY}.002"
expect_output "release tag builds output" builds "core.${DAY}.002"
expect_gh_calls "release tag dispatches the .002 tag only" "workflow run build.yml --ref build/core.${DAY}.002"

echo "# e: rejected push fails the module, other modules still go"
setup rejected
cat > "${CASE}/origin.git/hooks/pre-receive" <<'HOOK'
#!/bin/sh
while read old new ref; do
  case "${ref}" in
    refs/tags/build/core.*) echo "rejected ${ref}" >&2; exit 1 ;;
  esac
done
exit 0
HOOK
chmod +x "${CASE}/origin.git/hooks/pre-receive"
run_split "${CORE_GATEWAY}"
expect_failure "rejected core exits non-zero"
expect_tags "rejected core still pushes gateway" "build/gateway.${DAY}.001"
expect_log_line "rejected core error cites core" "::error::" "core"
expect_output "rejected core builds output lists only gateway" builds "gateway.${DAY}.001"
expect_gh_calls "rejected core dispatches only gateway and never heals" "workflow run build.yml --ref build/gateway.${DAY}.001"
if grep -F "::error::" "${CASE}/log" | grep -qF "gateway"; then
  fail "rejected core error does not cite gateway: $(cat "${CASE}/log")"
else
  pass "rejected core error does not cite gateway"
fi

echo "# f: existing remote tag is never force-overwritten"
setup no-force
push_remote_tag "build/core.${DAY}.001"
(cd "${CASE}/work" && git commit -q --allow-empty -m second)
before="$(git -C "${CASE}/origin.git" rev-parse "build/core.${DAY}.001")"
run_split "${ONLY_CORE}"
after="$(git -C "${CASE}/origin.git" rev-parse "build/core.${DAY}.001")"
if [ "${before}" = "${after}" ]; then pass "tag stays on its original object"; else fail "tag stays on its original object: ${before} -> ${after}"; fi
expect_tags "no-force pushes next number" "build/core.${DAY}.001 build/core.${DAY}.002"

echo "# g: missing token"
setup no-token
TOKEN="" run_split "${ONLY_CORE}"
unset TOKEN
expect_failure "missing token exits non-zero"
expect_log "missing token message" "::error::missing token: GH_TOKEN is not set"
expect_tags "missing token pushes nothing" ""
expect_gh_calls "missing token dispatches nothing" ""

echo "# g2: the legacy PAT variable is not a token"
setup legacy-token
TOKEN="" LEGACY="pat" run_split "${ONLY_CORE}"
unset TOKEN LEGACY
expect_failure "GH_PIPELINES_TOKEN alone exits non-zero"
expect_log "GH_PIPELINES_TOKEN alone reports GH_TOKEN" "::error::missing token: GH_TOKEN is not set"
expect_tags "GH_PIPELINES_TOKEN alone pushes nothing" ""

echo "# h: a lost race is retried and names are read from REMOTE_URL, not origin"
setup race
git init -q --bare "${CASE}/elsewhere.git"
(
  cd "${CASE}/work"
  git remote set-url origin "${CASE}/elsewhere.git"
  git branch seed
  git push -q "${CASE}/origin.git" seed
)
cat > "${CASE}/origin.git/hooks/pre-receive" <<'HOOK'
#!/bin/sh
while read old new ref; do
  case "${ref}" in
    refs/tags/build/core.*.001)
      env -u GIT_QUARANTINE_PATH -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
        git update-ref "${ref}" "$(git rev-parse refs/heads/seed)"
      echo "rejected ${ref}" >&2
      exit 1 ;;
  esac
done
exit 0
HOOK
chmod +x "${CASE}/origin.git/hooks/pre-receive"
run_split "${ONLY_CORE}"
expect_success "lost race exit 0"
got_tags="$(git -C "${CASE}/origin.git" tag -l | sort | tr '\n' ' ' | sed 's/ $//')"
if [ "${got_tags}" = "build/core.${DAY}.001 build/core.${DAY}.002" ]; then pass "lost race pushes .002 after .001 was taken"; else fail "lost race pushes .002 after .001 was taken: '${got_tags}'"; fi
expect_output "lost race builds output" builds "core.${DAY}.002"
expect_gh_calls "lost race dispatches only the accepted tag" "workflow run build.yml --ref build/core.${DAY}.002"
expect_log "lost race reports the rejected attempt" "was not accepted"
if [ -z "$(git -C "${CASE}/elsewhere.git" tag -l)" ]; then pass "origin remote is untouched"; else fail "origin remote is untouched"; fi
if [ "$(git -C "${CASE}/work" tag -l)" = "build/core.${DAY}.002" ]; then pass "rejected local tag is removed"; else fail "rejected local tag is removed: $(git -C "${CASE}/work" tag -l)"; fi

echo "# i: a tag that cannot be created fails that module only"
setup tag-conflict
(cd "${CASE}/work" && git tag "build/gateway.${DAY}.001/blocker")
run_split "${CORE_GATEWAY}"
expect_failure "uncreatable tag exits non-zero"
expect_tags "uncreatable gateway tag still pushes core" "build/core.${DAY}.001"
expect_output "uncreatable gateway tag builds output lists only core" builds "core.${DAY}.001"
expect_gh_calls "uncreatable gateway tag dispatches only core" "workflow run build.yml --ref build/core.${DAY}.001"
expect_log_line "uncreatable gateway tag error cites gateway" "::error::" "gateway"
expect_log "uncreatable gateway tag is reported" "could not create build/gateway.${DAY}.001"
if grep -F "::error::" "${CASE}/log" | grep -qF "core"; then
  fail "uncreatable gateway tag error does not cite core: $(cat "${CASE}/log")"
else
  pass "uncreatable gateway tag error does not cite core"
fi

echo "# j: a workflow change on main refuses the tag and heals once"
HEAL_SHA="1111111111111111111111111111111111111111"
setup_workflow_race workflow-race
HEAL="${HEAL_SHA}" run_split "${CORE_GATEWAY}"
unset HEAL
expect_success "workflow refusal exits 0"
expect_tags "workflow refusal creates no build tag" ""
expect_gh_calls "workflow refusal dispatches main.yml once with the base" "workflow run main.yml --ref main -f base=${HEAL_SHA}"
expect_summary "workflow refusal is reported as superseded" "superseded"
expect_log "workflow refusal names the superseded module" "superseded"
got_builds="$(output_value builds)"
case "${got_builds}" in
  *core*|*gateway*) fail "workflow refusal builds output lists no module: '${got_builds}'" ;;
  *) pass "workflow refusal builds output lists no module" ;;
esac
if [ -z "$(git -C "${CASE}/work" tag -l)" ]; then pass "workflow refusal leaves no local tag"; else fail "workflow refusal leaves no local tag: $(git -C "${CASE}/work" tag -l)"; fi

echo "# k: heal without a base omits the input"
setup_workflow_race workflow-race-no-base
run_split "${ONLY_CORE}"
expect_success "workflow refusal without base exits 0"
expect_gh_calls "workflow refusal without base dispatches main.yml with no -f base" "workflow run main.yml --ref main"
expect_tags "workflow refusal without base creates no build tag" ""

echo "# l: the workflow refusal is not retried"
setup_workflow_race workflow-race-once
HEAL="${HEAL_SHA}" run_split "${ONLY_CORE}"
unset HEAL
if [ "$(grep -c 'main.yml' "${CASE}/ghcalls")" -eq 1 ]; then pass "heal is dispatched exactly once"; else fail "heal is dispatched exactly once: $(cat "${CASE}/ghcalls")"; fi
if [ "$(grep -c 'workflow run build.yml' "${CASE}/ghcalls")" -eq 0 ]; then pass "no build is dispatched on a workflow refusal"; else fail "no build is dispatched on a workflow refusal: $(cat "${CASE}/ghcalls")"; fi

echo "# m: a failed build dispatch fails the module"
setup dispatch-fails
FAIL_ON="build/core" run_split "${CORE_GATEWAY}"
unset FAIL_ON
expect_failure "failed dispatch exits non-zero"
expect_log "failed dispatch is reported" "::error::could not start build.yml for build/core.${DAY}.001"
expect_gh_calls "failed dispatch does not stop the other module" "workflow run build.yml --ref build/core.${DAY}.001|workflow run build.yml --ref build/gateway.${DAY}.001"
if grep -F "::error::" "${CASE}/log" | grep -qF "gateway"; then
  fail "failed dispatch error does not cite gateway: $(cat "${CASE}/log")"
else
  pass "failed dispatch error does not cite gateway"
fi

echo
echo "passed=${PASSED} failed=${FAILED}"
[ "${FAILED}" -eq 0 ] || exit 1
