#!/bin/sh
# local-cache.sh — tell the step whether a persistent runner cache replaces actions/cache.
#
# A self-hosted runner that mounts a writable CI_LOCAL_CACHE needs no GitHub cache:
# uploading gigabytes of gems per job was slower than the install itself.
set -eu

if [ -n "${CI_LOCAL_CACHE:-}" ] && [ -d "${CI_LOCAL_CACHE}" ] && [ -w "${CI_LOCAL_CACHE}" ]; then
  echo "enabled=true" >> "${GITHUB_OUTPUT}"
fi
