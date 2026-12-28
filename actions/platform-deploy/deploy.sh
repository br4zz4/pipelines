#!/bin/sh
# deploy.sh — one release of one module in one environment, on the platform cluster.
#
#   kubeconfig  PLATFORM_TOKEN, PLATFORM_CA and PLATFORM_SERVER of <ns>::restricted:ci.platform,
#               in a 0600 file that is removed when the script ends
#   secrets     modules/<module>/platform/secrets.yaml, applied by apply_secrets.py
#   tags        crane tag moves <env> on the image and on the manifests artifact to RELEASE
#   wait        Kustomization <module>-<env> in tenant-<tenant> Ready on the digest of the artifact
#
# Environment: TENANT, MODULE, RELEASE, ENVIRONMENT, VAULT, IMAGE (optional), REGISTRY,
# TIMEOUT, POLL_INTERVAL (default 5), REGISTRY_USER and REGISTRY_PASSWORD or REGISTRY_TOKEN (optional).
set -eu

TENANT="${TENANT:?TENANT is not set}"
MODULE="${MODULE:?MODULE is not set}"
RELEASE="${RELEASE:?RELEASE is not set}"
ENV_NAME="${ENVIRONMENT:?ENVIRONMENT is not set}"
VAULT="${VAULT:-${TENANT}}"
REGISTRY="${REGISTRY:-registry.brazza.tech}"
IMAGE="${IMAGE:-}"
TIMEOUT="${TIMEOUT:-600}"
POLL="${POLL_INTERVAL:-5}"
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
PLATFORM_DIR="modules/${MODULE}/platform"
ARTIFACT="${REGISTRY}/${TENANT}/${MODULE}/manifests"
TENANT_NS="tenant-${TENANT}"
KUSTOMIZATION="${MODULE}-${ENV_NAME}"

[ -d "${PLATFORM_DIR}" ] || { echo "::error::missing ${PLATFORM_DIR}"; exit 1; }

umask 077
KUBE_DIR="$(mktemp -d)"
trap 'rm -rf "${KUBE_DIR}"' EXIT
export KUBECONFIG="${KUBE_DIR}/config"

ci_value() {
  ward get "${VAULT}::restricted:ci.platform.$1"
}

TOKEN="$(ci_value PLATFORM_TOKEN)"
CA="$(ci_value PLATFORM_CA)"
SERVER="$(ci_value PLATFORM_SERVER)"
[ -n "${TOKEN}" ] && [ -n "${CA}" ] && [ -n "${SERVER}" ] || { echo "::error::ci.platform.* is incomplete in ${VAULT}::restricted"; exit 1; }
case "${CA}" in
  -----BEGIN*) CA="$(printf '%s' "${CA}" | base64 | tr -d '\n')" ;;
esac

{
  printf 'apiVersion: v1\nkind: Config\ncurrent-context: platform\n'
  printf 'clusters:\n- name: platform\n  cluster:\n    server: %s\n    certificate-authority-data: %s\n' "${SERVER}" "${CA}"
  printf 'users:\n- name: deployer\n  user:\n    token: %s\n' "${TOKEN}"
  printf 'contexts:\n- name: platform\n  context:\n    cluster: platform\n    user: deployer\n'
} > "${KUBECONFIG}"
unset TOKEN CA SERVER

REGISTRY_SECRET="${REGISTRY_PASSWORD:-${REGISTRY_TOKEN:-}}"
if [ -n "${REGISTRY_USER:-}" ] && [ -n "${REGISTRY_SECRET}" ]; then
  printf '%s' "${REGISTRY_SECRET}" | crane auth login "${REGISTRY}" -u "${REGISTRY_USER}" --password-stdin
fi

TARGET_NS="$(kubectl -n "${TENANT_NS}" get kustomization "${KUSTOMIZATION}" -o jsonpath='{.spec.targetNamespace}')"
[ -n "${TARGET_NS}" ] || { echo "::error::kustomization ${KUSTOMIZATION} has no targetNamespace in ${TENANT_NS}"; exit 1; }

if [ -f "${PLATFORM_DIR}/secrets.yaml" ]; then
  python3 "${HERE}/apply_secrets.py" "${PLATFORM_DIR}/secrets.yaml" "${ENV_NAME}" "${TARGET_NS}" "${VAULT}"
fi

if [ -n "${IMAGE}" ]; then
  NAMES="${IMAGE}"
else
  NAMES="$(sh "${HERE}/../platform-publish/images.sh" "${PLATFORM_DIR}/${ENV_NAME}" "${REGISTRY}")"
fi

printf '%s\n' "${NAMES}" | while IFS= read -r name; do
  [ -n "${name}" ] || continue
  crane tag "${name}:${RELEASE}" "${ENV_NAME}"
done
crane tag "${ARTIFACT}:${RELEASE}" "${ENV_NAME}"

DIGEST="$(crane digest "${ARTIFACT}:${RELEASE}")"
[ -n "${DIGEST}" ] || { echo "::error::no digest for ${ARTIFACT}:${RELEASE}"; exit 1; }

DEADLINE=$(( $(date +%s) + TIMEOUT ))
while :; do
  STATE="$(kubectl -n "${TENANT_NS}" get kustomization "${KUSTOMIZATION}" \
    -o jsonpath='{.status.lastAppliedRevision}|{.status.conditions[?(@.type=="Ready")].status}|{.status.conditions[?(@.type=="Ready")].message}')"
  REVISION="${STATE%%|*}"
  REST="${STATE#*|}"
  READY="${REST%%|*}"
  MESSAGE="${REST#*|}"
  case "${REVISION}" in
    *"${DIGEST}"*)
      if [ "${READY}" = "True" ]; then
        echo "${KUSTOMIZATION} is Ready on ${RELEASE} (${DIGEST})"
        exit 0
      fi
      ;;
  esac
  if [ "$(date +%s)" -ge "${DEADLINE}" ]; then
    echo "::error::${KUSTOMIZATION} not Ready on ${RELEASE} (${DIGEST}) after ${TIMEOUT}s: revision=${REVISION} ready=${READY} ${MESSAGE}"
    exit 1
  fi
  sleep "${POLL}"
done
