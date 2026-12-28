#!/bin/sh
# tools.sh — reports which of the tools the action needs are missing from the runner.
#
# Environment: GITHUB_OUTPUT.
set -eu

for tool in kubectl crane kustomize; do
  if command -v "${tool}" >/dev/null 2>&1; then
    echo "${tool}=present" >> "${GITHUB_OUTPUT:?GITHUB_OUTPUT is not set}"
  else
    echo "${tool}=missing" >> "${GITHUB_OUTPUT}"
  fi
done
