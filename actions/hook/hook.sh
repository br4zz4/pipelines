#!/bin/sh
# For lint|audit|test|regression|e2e runs run/<step> when present, else ci/checks/<step>.sh.
# Otherwise runs ci/<context>/<step>.sh, relative to the module side directory.
# Context is derived from the step name: checks for quality steps, deploy for
# deployment steps. Every hook is mandatory — a step with nothing to do keeps a
# script that says why and exits 0 — except migrate, rollout, notify and start, which are
# optional and skipped when the script is missing. When HOOK_TIMEOUT (seconds) is set, the
# script is killed after that long.
set -eu

STEP="${STEP:?STEP is not set}"
OPTIONAL=""

# CI_CACHE_DIR: a persistent runner cache (CI_LOCAL_CACHE, e.g. a hostPath on a
# self-hosted runner) wins over the workspace one that actions/cache restores.
# Scoped per module side so repos and modules never share a directory.
if [ -n "${CI_LOCAL_CACHE:-}" ] && [ -d "$CI_LOCAL_CACHE" ] && [ -w "$CI_LOCAL_CACHE" ]; then
  CI_CACHE_DIR="${CI_LOCAL_CACHE}/${MODULE:-module}-$(basename "$(pwd)")"
  mkdir -p "$CI_CACHE_DIR"
else
  CI_CACHE_DIR="$(pwd)/.ci-cache"
fi
export CI_CACHE_DIR

case "$STEP" in
  lint|audit|test|regression|e2e|build|validate|plan|deps) CONTEXT=checks ;;
  apply|deployment|verify)                 CONTEXT=deploy ;;
  migrate|rollout|notify|start)         CONTEXT=deploy; OPTIONAL=1 ;;
  *) echo "::error::unknown step '$STEP' — not in any hook vocabulary"; exit 1 ;;
esac

HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"

if [ "$CONTEXT" = "checks" ]; then
  TAB="$(printf '\t')"
  if ! CACHE_PATHS="$(python3 "${HERE}/cache_paths.py" "${HERE}/cache-env.tsv" "$CI_CACHE_DIR")"; then
    echo "::warning::cache_env: could not resolve the tool cache variables; the hook runs without them"
    CACHE_PATHS=""
  fi
  while IFS="$TAB" read -r name path; do
    [ -n "$name" ] || continue
    mkdir -p "$path"
    export "$name=$path"
  done <<EOF
$CACHE_PATHS
EOF
fi

if [ "$STEP" = "deps" ]; then
  for candidate in run/deps run/lint ci/checks/lint.sh; do
    if [ -f "$candidate" ]; then
      DEPS_SCRIPT="$candidate"
      break
    fi
  done
  if [ -z "${DEPS_SCRIPT:-}" ]; then
    echo "::error::missing run/deps, run/lint or ci/checks/lint.sh in $(pwd) — the deps step needs one of them" >&2
    exit 1
  fi
  echo "== ${DEPS_SCRIPT}"
  if [ -x "$DEPS_SCRIPT" ]; then
    "./${DEPS_SCRIPT}"
  else
    sh "$DEPS_SCRIPT"
  fi
  exit 0
fi

if [ "$STEP" = "test" ] && [ "${DIFF_ONLY:-false}" = "true" ]; then
  if [ ! -f "run/test.diff" ]; then
    echo "::error::missing run/test.diff in $(pwd) — diff_only is true, so the test step needs run/test.diff (set diff_only: false to run run/test)"
    exit 1
  fi
  echo "== run/test.diff"
  if [ -x "run/test.diff" ]; then
    ./run/test.diff
  else
    sh run/test.diff
  fi
  exit 0
fi

RUN_SCRIPT=""
case "$STEP" in
  lint|audit|test|regression|e2e) [ -f "run/${STEP}" ] && RUN_SCRIPT="run/${STEP}" ;;
esac

if [ -z "$RUN_SCRIPT" ] && [ ! -f "ci/${CONTEXT}/${STEP}.sh" ]; then
  if [ -n "$OPTIONAL" ]; then
    echo "no ci/${CONTEXT}/${STEP}.sh in $(pwd): skipping (optional hook)"
    exit 0
  fi
  case "$STEP" in
    lint|audit|test|regression|e2e) echo "::error::missing run/${STEP} or ci/checks/${STEP}.sh in $(pwd) — every hook is mandatory; a step with nothing to do prints why and exits 0" ;;
    *) echo "::error::missing ci/${CONTEXT}/${STEP}.sh in $(pwd) — every hook is mandatory; a step with nothing to do prints why and exits 0" ;;
  esac
  exit 1
fi

OUTPUT_LOG="tmp/artifacts/output.log"

LIMIT=""
if [ -n "${HOOK_TIMEOUT:-}" ]; then
  case "${HOOK_TIMEOUT}" in
    *[!0-9]* | 0*) echo "::error::HOOK_TIMEOUT must be a positive number of seconds, got '${HOOK_TIMEOUT}'"; exit 1 ;;
  esac
  if command -v timeout >/dev/null 2>&1; then
    LIMIT="${HOOK_TIMEOUT}"
  else
    echo "::warning::timeout is not available on this runner: the hook runs without the ${HOOK_TIMEOUT}s limit"
  fi
fi

launch() {
  if [ -n "$LIMIT" ]; then
    if [ -x "$1" ]; then
      timeout -k 10 "$LIMIT" "./$1"
    else
      timeout -k 10 "$LIMIT" sh "$1"
    fi
  elif [ -x "$1" ]; then
    "./$1"
  else
    sh "$1"
  fi
}

run_hook() {
  case "$STEP" in
    regression|e2e)
      scratch="$(mktemp -d)"
      mkdir -p tmp/artifacts
      { if launch "$1"; then rc=0; else rc=$?; fi; echo "$rc" > "${scratch}/rc"; } 2>&1 | tee "${scratch}/raw"
      code="$(cat "${scratch}/rc" 2>/dev/null || echo 1)"
      python3 "${HERE}/redact.py" "${scratch}/raw" "${OUTPUT_LOG}" || echo "::warning::could not record ${OUTPUT_LOG}"
      rm -rf "${scratch}"
      return "$code"
      ;;
    *) launch "$1" ;;
  esac
}

if [ -n "$RUN_SCRIPT" ]; then
  echo "== ${RUN_SCRIPT}"
  run_hook "$RUN_SCRIPT"
  exit 0
fi

echo "== ci/${CONTEXT}/${STEP}.sh"
run_hook "ci/${CONTEXT}/${STEP}.sh"
