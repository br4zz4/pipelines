#!/bin/sh
# scrub.sh — the toolchain step exports the run token as MISE_GITHUB_TOKEN to every later
# step. Where that token can write, project code must not inherit it. A token the project
# set itself is kept.
set -eu
if [ -n "${TOKEN:-}" ] && [ "${MISE_GITHUB_TOKEN:-}" = "${TOKEN}" ]; then
  echo "MISE_GITHUB_TOKEN=" >> "${GITHUB_ENV:?GITHUB_ENV is not set}"
fi
