#!/bin/sh
# images.sh — the unpinned registry images a kustomize overlay renders, one per line.
#
# Usage: images.sh <overlay-dir> <registry>
set -eu

DIR="${1:?overlay directory is not set}"
REGISTRY="${2:?registry is not set}"

kustomize build "${DIR}" \
  | grep -Eo "image: *[\"']?${REGISTRY}/[^\"'@: ]+" \
  | sed -E "s#.*(${REGISTRY}/.*)#\\1#" \
  | sort -u
