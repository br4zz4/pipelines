#!/bin/sh
# mark.sh — records that the toolchain and the cache of this module side are in place, so
# the next hook of the job skips them (ready.sh reads the marker). It runs after both,
# which keeps the invariant: marker exists => toolchain installed.
#
# Environment: MODULE, SIDE, RUNNER_TEMP.
set -eu

marker="${RUNNER_TEMP:?RUNNER_TEMP is not set}/pipelines-ready-${MODULE:?MODULE is not set}-${SIDE:?SIDE is not set}"

: > "${marker}"
