#!/bin/sh
# present.sh — whether the step has a hook to run. Only the optional deploy hooks can be
# absent; then nothing else of the step runs, so it pays no toolchain nor setup. A missing
# mandatory hook still fails in hook.sh. Runs in the module side directory.
#
# Environment: STEP, MODE (run | setup), GITHUB_OUTPUT.
set -eu

STEP="${STEP:?STEP is not set}"
MODE="${MODE:-run}"

case "${MODE}" in
  run | setup) ;;
  *) echo "::error::unknown mode '${MODE}' (run | setup)"; exit 1 ;;
esac

case "${STEP}" in
  migrate | rollout | notify | start)
    if [ ! -f "ci/deploy/${STEP}.sh" ]; then
      echo "no ci/deploy/${STEP}.sh in $(pwd): skipping (optional hook)"
      echo "present=false" >> "${GITHUB_OUTPUT}"
      exit 0
    fi
    ;;
esac

echo "present=true" >> "${GITHUB_OUTPUT}"
