#!/bin/sh
# publish.sh — modules/<module>/platform/ becomes the OCI artifact
# <registry>/<tenant>/<module>/manifests:<release>. Every overlay (each directory next to
# base/ with a kustomization.yaml) gets the digest of the images it renders pinned by
# `kustomize edit set image` on a copy, so the working tree stays clean.
#
# Environment: TENANT, MODULE, RELEASE, IMAGE (optional), REGISTRY, SOURCE, REVISION,
# REGISTRY_USER and REGISTRY_PASSWORD or REGISTRY_TOKEN (optional, read from the ward scope of the job).
set -eu

TENANT="${TENANT:?TENANT is not set}"
MODULE="${MODULE:?MODULE is not set}"
RELEASE="${RELEASE:?RELEASE is not set}"
REGISTRY="${REGISTRY:-registry.brazza.tech}"
IMAGE="${IMAGE:-}"
SOURCE="${SOURCE:-}"
REVISION="${REVISION:-}"
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
PLATFORM_DIR="modules/${MODULE}/platform"
ARTIFACT="${REGISTRY}/${TENANT}/${MODULE}/manifests"

[ -d "${PLATFORM_DIR}" ] || { echo "::error::missing ${PLATFORM_DIR}"; exit 1; }

REGISTRY_SECRET="${REGISTRY_PASSWORD:-${REGISTRY_TOKEN:-}}"
if [ -n "${REGISTRY_USER:-}" ] && [ -n "${REGISTRY_SECRET}" ]; then
  printf '%s' "${REGISTRY_SECRET}" | crane auth login "${REGISTRY}" -u "${REGISTRY_USER}" --password-stdin
fi

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
cp -R "${PLATFORM_DIR}/." "${WORK}/"

for overlay in "${WORK}"/*/; do
  overlay="${overlay%/}"
  [ "$(basename "${overlay}")" = "base" ] && continue
  [ -f "${overlay}/kustomization.yaml" ] || continue

  if [ -n "${IMAGE}" ]; then
    NAMES="${IMAGE}"
  else
    NAMES="$(sh "${HERE}/images.sh" "${overlay}" "${REGISTRY}")"
  fi

  printf '%s\n' "${NAMES}" | while IFS= read -r name; do
    [ -n "${name}" ] || continue
    case "${name}" in
      *@sha256:*) pinned="${name}"; name="${name%%@*}" ;;
      *)
        digest="$(crane digest "${name}:${RELEASE}")"
        [ -n "${digest}" ] || { echo "::error::no digest for ${name}:${RELEASE}"; exit 1; }
        pinned="${name}@${digest}"
        ;;
    esac
    (cd "${overlay}" && kustomize edit set image "${name}=${pinned}")
    echo "pinned ${pinned} in $(basename "${overlay}")"
  done
done

flux push artifact "oci://${ARTIFACT}:${RELEASE}" \
  --path="${WORK}" \
  --source="${SOURCE}" \
  --revision="${RELEASE}@sha1:${REVISION}"

echo "published ${ARTIFACT}:${RELEASE}"
