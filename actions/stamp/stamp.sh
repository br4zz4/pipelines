#!/bin/sh
# stamp.sh — publish the release tag of a module, start its deploy and drop the
# build tag that asked for it. Everything runs on the GITHUB_TOKEN of the run.
#
# Environment: TAG_INPUT, COMMIT, BUILD_TAG, GH_TOKEN (contents: write, actions: write),
# GITHUB_REPOSITORY, GITHUB_OUTPUT, GITHUB_STEP_SUMMARY, DEPLOY_WORKFLOW=deploy.yml,
# HEAL_WORKFLOW=main.yml, HEAL_BASE, DEFAULT_BRANCH=main,
# REMOTE_URL (optional override of the push URL).
#
# The job ran project code before this script, so git runs no local hook and the
# token never reaches .git/config.
#
# Order and contract:
#   1. Annotated TAG_INPUT on COMMIT, pushed with --force. A remote tag that already
#      points at COMMIT is kept as is, so a re-run never rewrites a published release.
#   2. `gh workflow run DEPLOY_WORKFLOW --ref TAG_INPUT`, skipped when a run of that
#      workflow that was not cancelled already exists for the tag (re-run safe).
#   3. BUILD_TAG is deleted from the remote; a failed delete only warns.
#   Output released=true.
#
# GitHub refuses the tag ("refusing to allow a GitHub App to create or update
# workflow") when .github/workflows changed on the default branch since COMMIT:
#   HEAL_WORKFLOW is started on DEFAULT_BRANCH (with base=HEAL_BASE when set),
#   BUILD_TAG is deleted, the run is reported as superseded, released=false, exit 0.
#   The deploy is not started.
#
# Failures:
#   missing GH_TOKEN or COMMIT, any other push refusal, or a recovery that cannot start:
#     exit 1, nothing published, BUILD_TAG kept.
#   the deploy cannot start: exit 1 with the release tag published and BUILD_TAG
#     kept; re-running the job starts the deploy once.
#   released=true|false is written to GITHUB_OUTPUT on every exit.
set -eu

RELEASED=false
PUSH_ERR=""

finish() {
  if [ -n "${PUSH_ERR}" ]; then
    rm -f "${PUSH_ERR}"
  fi
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    echo "released=${RELEASED}" >> "${GITHUB_OUTPUT}"
  fi
}
trap finish EXIT

TAG="${TAG_INPUT:?TAG_INPUT is not set}"
BUILD_TAG="${BUILD_TAG:-}"
DEPLOY_WORKFLOW="${DEPLOY_WORKFLOW:-deploy.yml}"
HEAL_WORKFLOW="${HEAL_WORKFLOW:-main.yml}"
HEAL_BASE="${HEAL_BASE:-}"
DEFAULT_BRANCH="${DEFAULT_BRANCH:-main}"
WORKFLOW_REFUSAL="refusing to allow a GitHub App to create or update workflow"

if [ -z "${GH_TOKEN:-}" ]; then
  echo "::error::missing token: GH_TOKEN is not set"
  exit 1
fi

git() {
  command git -c core.hooksPath=/dev/null "$@"
}

SHA="${COMMIT:-}"
if ! printf '%s' "${SHA}" | grep -qxE '[0-9a-f]{40}'; then
  echo "::error::COMMIT must be a commit of 40 hex digits, got '${SHA}'"
  exit 1
fi
PUSH_ERR="$(mktemp)"

REMOTE="${REMOTE_URL:-https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}.git}"
export GH_REPO="${GITHUB_REPOSITORY}"

git config --local --get-regexp '^http\..*\.extraheader$' 2>/dev/null | while read -r KEY _; do
  git config --local --unset-all "${KEY}" || true
done

summary() {
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "$1" >> "${GITHUB_STEP_SUMMARY}"
  fi
}

delete_build_tag() {
  if [ -z "${BUILD_TAG}" ]; then
    return 0
  fi
  if git push "${REMOTE}" ":refs/tags/${BUILD_TAG}"; then
    echo "deleted ${BUILD_TAG}"
  else
    echo "::warning::could not delete ${BUILD_TAG}; it is safe to delete by hand"
  fi
}

remote_commit() {
  git ls-remote "${REMOTE}" "refs/tags/${TAG}" "refs/tags/${TAG}^{}" 2>/dev/null | awk -v ref="refs/tags/${TAG}" '
    $2 == ref "^{}" { peeled = $1 }
    $2 == ref { plain = $1 }
    END { if (peeled != "") print peeled; else print plain }'
}

deploy_started() {
  if ! RUNS="$(gh run list --workflow "${DEPLOY_WORKFLOW}" --branch "${TAG}" --json status,conclusion 2>/dev/null)"; then
    echo "::warning::could not list ${DEPLOY_WORKFLOW} runs for ${TAG}; starting it"
    return 1
  fi
  if ! COUNT="$(printf '%s' "${RUNS}" | python3 -I -c 'import json, sys
text = sys.stdin.read().strip()
runs = json.loads(text) if text else []
print(sum(1 for run in runs if run.get("conclusion") != "cancelled"))' 2>/dev/null)"; then
    echo "::warning::could not read ${DEPLOY_WORKFLOW} runs for ${TAG}; starting it"
    return 1
  fi
  [ "${COUNT}" -gt 0 ]
}

heal() {
  if [ -n "${HEAL_BASE}" ]; then
    set -- -f base="${HEAL_BASE}"
  else
    set --
  fi
  if ! gh workflow run "${HEAL_WORKFLOW}" --ref "${DEFAULT_BRANCH}" "$@"; then
    echo "::error::could not start ${HEAL_WORKFLOW} on ${DEFAULT_BRANCH} after GitHub refused ${TAG} for a workflow change"
    exit 1
  fi
  delete_build_tag
  echo "::notice::superseded: GitHub refused ${TAG} because .github/workflows changed on ${DEFAULT_BRANCH}; ${HEAL_WORKFLOW} was started on ${DEFAULT_BRANCH}${HEAL_BASE:+ from ${HEAL_BASE}}"
  summary "superseded: ${TAG} was not released; ${HEAL_WORKFLOW} rebuilds ${DEFAULT_BRANCH}${HEAL_BASE:+ from ${HEAL_BASE}}"
  RELEASED=false
  exit 0
}

MESSAGE="release ${TAG}"

if [ "$(remote_commit)" = "${SHA}" ]; then
  echo "${TAG} is already published at ${SHA}"
else
  git -c user.name="github-actions[bot]" \
      -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
      tag -fa "${TAG}" -m "${MESSAGE}" "${SHA}"

  if ! git push "${REMOTE}" "refs/tags/${TAG}" --force 2>"${PUSH_ERR}"; then
    cat "${PUSH_ERR}" >&2
    if grep -q "${WORKFLOW_REFUSAL}" "${PUSH_ERR}"; then
      heal
    fi
    echo "::error::could not push ${TAG}"
    exit 1
  fi
  cat "${PUSH_ERR}" >&2
fi

if deploy_started; then
  echo "::notice::${DEPLOY_WORKFLOW} already started for ${TAG}; not starting it again"
elif ! gh workflow run "${DEPLOY_WORKFLOW}" --ref "${TAG}"; then
  echo "::error::could not start ${DEPLOY_WORKFLOW} for ${TAG}"
  exit 1
fi

delete_build_tag

RELEASED=true
echo "tag ${TAG} -> ${SHA}"
echo "${MESSAGE}"
summary "released ${TAG}"
