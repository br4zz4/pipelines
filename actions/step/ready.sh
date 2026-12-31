#!/bin/sh
# ready.sh — a job may run several hooks of the same module side; the toolchain and the
# cache only need the first one. The marker lives in RUNNER_TEMP, which the runner
# empties for every job. This only reads it: mark.sh writes it once the toolchain and the
# cache are in place, so a hook that fails earlier leaves the next one to install them.
#
# Environment: MODULE, SIDE, RUNNER_TEMP, GITHUB_OUTPUT.
set -eu

marker="${RUNNER_TEMP:?RUNNER_TEMP is not set}/pipelines-ready-${MODULE:?MODULE is not set}-${SIDE:?SIDE is not set}"

if [ -e "${marker}" ]; then
  echo "first=false" >> "${GITHUB_OUTPUT}"
else
  echo "first=true" >> "${GITHUB_OUTPUT}"
fi
