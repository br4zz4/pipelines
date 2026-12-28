#!/bin/sh
# run.sh — tests for actions/platform-publish and actions/platform-deploy.
#
# Usage: sh tests/platform/run.sh
#
# Runs the scripts against a project tree with fake ward, crane, kubectl,
# kustomize and flux on PATH that record their arguments; no network, no cluster.
set -u

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
PUBLISH="${ROOT}/actions/platform-publish/publish.sh"
DEPLOY="${ROOT}/actions/platform-deploy/deploy.sh"
DEPLOY_WORKFLOW="${ROOT}/.github/workflows/deploy.yml"
BUILD_WORKFLOW="${ROOT}/.github/workflows/build.yml"
RUNNERS_PROPS="${ROOT}/tests/render"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

. "${ROOT}/tests/lib/python.sh"
ensure_python "${ROOT}" "${WORK}" || { echo "FAIL python with yaml is unavailable"; exit 1; }

PASSED=0
FAILED=0

ok() {
  echo "PASS ${1}"
  PASSED=$(( PASSED + 1 ))
}

ko() {
  echo "FAIL ${1}"
  FAILED=$(( FAILED + 1 ))
}

check_status() {
  if [ "${2}" -eq "${3}" ]; then ok "${1}"; else ko "${1}: expected exit ${3}, got ${2}"; fi
}

check_has() {
  if grep -qF -- "${3}" "${2}" 2>/dev/null; then ok "${1}"; else ko "${1}: '${3}' not found in ${2##*/}"; fi
}

check_lacks() {
  if grep -qF -- "${3}" "${2}" 2>/dev/null; then ko "${1}: '${3}' unexpectedly in ${2##*/}"; else ok "${1}"; fi
}

check_count() {
  got="$(grep -cF -- "${3}" "${2}" 2>/dev/null || true)"
  if [ "${got}" -eq "${4}" ]; then ok "${1}"; else ko "${1}: '${3}' appears ${got} times in ${2##*/}, expected ${4}"; fi
}

BIN="${WORK}/bin"
mkdir -p "${BIN}"

cat > "${BIN}/ward" <<'FAKE'
#!/bin/sh
printf 'ward %s\n' "$*" >> "${CALLS}/ward"
[ "${1:-}" = "get" ] || exit 2
case "${2:-}" in
  acme::restricted:ci.platform.PLATFORM_TOKEN) printf '%s\n' "tok-VALUE-0001" ;;
  acme::restricted:ci.platform.PLATFORM_CA) printf '%s\n' "Y2EtZGF0YQ==" ;;
  acme::restricted:ci.platform.PLATFORM_SERVER) printf '%s\n' "https://platform.example:6443" ;;
  acme:secrets.web.db.staging.password) printf '%s\n' "db-VALUE-0002" ;;
  acme:secrets.web.db.production.password) printf '%s\n' "dbprod-VALUE-0003" ;;
  shared:vendor.api.key) printf '%s\n' "api-VALUE-0004" ;;
  acme::restricted:admin.token) printf '%s\n' "adm-VALUE-0005" ;;
  *) exit 1 ;;
esac
FAKE

cat > "${BIN}/crane" <<'FAKE'
#!/bin/sh
printf 'crane %s\n' "$*" >> "${CALLS}/crane"
case "${1:-}" in
  digest)
    case "${2:-}" in
      */manifests:*) printf '%s\n' "sha256:${ARTIFACT_DIGEST:-aaaa}" ;;
      *) printf '%s\n' "sha256:bbbb" ;;
    esac
    ;;
  auth) cat > "${CALLS}/crane-stdin" ;;
esac
FAKE

cat > "${BIN}/kustomize" <<'FAKE'
#!/bin/sh
case "${1:-}" in
  build)
    [ -f "${2}/rendered" ] && cat "${2}/rendered"
    printf 'kustomize build %s\n' "$2" >> "${CALLS}/kustomize"
    ;;
  edit)
    printf 'kustomize %s in %s\n' "$*" "$(basename "$(pwd)")" >> "${CALLS}/kustomize"
    printf 'pin %s\n' "${4}" >> kustomization.yaml
    ;;
esac
FAKE

cat > "${BIN}/flux" <<'FAKE'
#!/bin/sh
printf 'flux %s\n' "$*" >> "${CALLS}/flux"
for arg in "$@"; do
  case "${arg}" in
    --path=*) rm -rf "${CALLS}/artifact"; cp -R "${arg#--path=}" "${CALLS}/artifact" ;;
  esac
done
FAKE

cat > "${BIN}/kubectl" <<'FAKE'
#!/bin/sh
printf 'kubectl %s\n' "$*" >> "${CALLS}/kubectl"
printf '%s\n' "${KUBECONFIG}" > "${CALLS}/kubeconfig-path"
ls -l "${KUBECONFIG}" | cut -c1-10 > "${CALLS}/kubeconfig-mode"
cp "${KUBECONFIG}" "${CALLS}/kubeconfig-copy"
case "$*" in
  *"apply -f -"*)
    n="$(ls "${CALLS}" | grep -c '^applied-')"
    cat > "${CALLS}/applied-${n}"
    ;;
  *targetNamespace*) printf '%s' "web-staging" ;;
  *lastAppliedRevision*)
    n="$(cat "${CALLS}/polls" 2>/dev/null || echo 0)"
    n=$(( n + 1 ))
    printf '%s' "${n}" > "${CALLS}/polls"
    if [ "${STUCK:-}" = "1" ] || [ "${n}" -lt 2 ]; then
      printf '%s' "main@sha256:old|True|applied"
    else
      printf '%s' "main@sha256:${ARTIFACT_DIGEST:-aaaa}|True|applied"
    fi
    ;;
esac
FAKE

chmod 755 "${BIN}"/*

mkproject() {
  p="$(mktemp -d "${WORK}/project.XXXXXX")"
  mkdir -p "${p}/modules/web/platform/base" "${p}/modules/web/platform/staging" "${p}/modules/web/platform/production"
  for dir in base staging production; do
    printf 'resources: []\n' > "${p}/modules/web/platform/${dir}/kustomization.yaml"
  done
  printf 'image: registry.brazza.tech/acme/web:latest\n' > "${p}/modules/web/platform/staging/rendered"
  printf 'image: registry.brazza.tech/acme/web:latest\n' > "${p}/modules/web/platform/production/rendered"
  cat > "${p}/modules/web/platform/secrets.yaml" <<'YAML'
secrets:
  - name: web-env
    keys:
      DB_PASSWORD: secrets.web.db.{env}.password
      API_KEY: shared:vendor.api.key
      ADMIN_TOKEN: acme::restricted:admin.token
YAML
  echo "${p}"
}

newcalls() {
  CALLS="$(mktemp -d "${WORK}/calls.XXXXXX")"
  export CALLS
}

run_publish() {
  proj="${1}"
  shift
  status=0
  (cd "${proj}" && env -u WARD_SHARED_DIR PATH="${BIN}:${PATH}" CALLS="${CALLS}" \
    TENANT=acme MODULE=web RELEASE=web.2026-12-27.001 REGISTRY=registry.brazza.tech \
    SOURCE=https://github.com/acme/web REVISION=deadbeef "$@" sh "${PUBLISH}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
}

run_deploy() {
  proj="${1}"
  shift
  status=0
  (cd "${proj}" && env -u WARD_SHARED_DIR PATH="${BIN}:${PATH}" CALLS="${CALLS}" \
    TENANT=acme MODULE=web RELEASE=web.2026-12-27.001 ENVIRONMENT=staging VAULT=acme \
    REGISTRY=registry.brazza.tech TIMEOUT=30 POLL_INTERVAL=0 "$@" sh "${DEPLOY}") >"${WORK}/out" 2>"${WORK}/err" || status=$?
  cat "${WORK}/out" "${WORK}/err" > "${WORK}/both"
}

publish_pins_and_pushes() {
  # arrange
  p="$(mkproject)"
  newcalls
  cp -R "${p}" "${WORK}/before"
  # act
  run_publish "${p}"
  # assert
  check_status "publish exits 0" "${status}" 0
  check_has "publish reads the digest of the image at the release tag" "${CALLS}/crane" "crane digest registry.brazza.tech/acme/web:web.2026-12-27.001"
  check_has "publish pins the digest in staging" "${CALLS}/kustomize" "kustomize edit set image registry.brazza.tech/acme/web=registry.brazza.tech/acme/web@sha256:bbbb in staging"
  check_has "publish pins the digest in production" "${CALLS}/kustomize" "kustomize edit set image registry.brazza.tech/acme/web=registry.brazza.tech/acme/web@sha256:bbbb in production"
  check_lacks "publish never edits base" "${CALLS}/kustomize" "in base"
  check_has "publish pushes the artifact to the tenant registry path" "${CALLS}/flux" "flux push artifact oci://registry.brazza.tech/acme/web/manifests:web.2026-12-27.001"
  check_has "publish passes the source" "${CALLS}/flux" "--source=https://github.com/acme/web"
  check_has "publish passes the release and sha as revision" "${CALLS}/flux" "--revision=web.2026-12-27.001@sha1:deadbeef"
  check_has "published artifact carries the pin in staging" "${CALLS}/artifact/staging/kustomization.yaml" "@sha256:bbbb"
  check_has "published artifact carries the pin in production" "${CALLS}/artifact/production/kustomization.yaml" "@sha256:bbbb"
  check_lacks "published artifact leaves base unpinned" "${CALLS}/artifact/base/kustomization.yaml" "pin"
  if diff -r "${WORK}/before" "${p}" >/dev/null 2>&1; then ok "publish leaves the working tree intact"; else ko "publish leaves the working tree intact"; fi
  rm -rf "${WORK}/before"
}

publish_explicit_images() {
  # arrange
  p="$(mkproject)"
  newcalls
  # act
  run_publish "${p}" IMAGE="registry.brazza.tech/acme/web
registry.brazza.tech/acme/worker@sha256:cccc"
  # assert
  check_status "publish with explicit images exits 0" "${status}" 0
  check_has "explicit image by tag reads its digest" "${CALLS}/crane" "crane digest registry.brazza.tech/acme/web:web.2026-12-27.001"
  check_lacks "explicit digest is not looked up" "${CALLS}/crane" "worker"
  check_has "explicit digest is pinned as given" "${CALLS}/kustomize" "registry.brazza.tech/acme/worker=registry.brazza.tech/acme/worker@sha256:cccc in staging"
  check_lacks "explicit images skip the render" "${CALLS}/kustomize" "kustomize build"
}

publish_failures() {
  # arrange
  p="$(mkproject)"
  newcalls
  rm -rf "${p}/modules/web/platform"
  # act
  run_publish "${p}"
  # assert
  check_status "publish without platform directory exits 1" "${status}" 1
  check_has "publish names the missing directory" "${WORK}/both" "missing modules/web/platform"
  if [ ! -f "${CALLS}/flux" ]; then ok "publish pushes nothing without the directory"; else ko "publish pushes nothing without the directory"; fi
}

deploy_staging_ready() {
  # arrange
  p="$(mkproject)"
  newcalls
  # act
  run_deploy "${p}"
  # assert
  check_status "deploy exits 0 when the Kustomization is Ready on the digest" "${status}" 0
  check_has "deploy reads the token from the restricted vault" "${CALLS}/ward" "ward get acme::restricted:ci.platform.PLATFORM_TOKEN"
  check_has "deploy reads the ca from the restricted vault" "${CALLS}/ward" "ward get acme::restricted:ci.platform.PLATFORM_CA"
  check_has "deploy reads the server from the restricted vault" "${CALLS}/ward" "ward get acme::restricted:ci.platform.PLATFORM_SERVER"
  check_has "kubeconfig is 0600" "${CALLS}/kubeconfig-mode" "-rw-------"
  check_has "kubeconfig carries the token" "${CALLS}/kubeconfig-copy" "token: tok-VALUE-0001"
  check_has "kubeconfig carries the server" "${CALLS}/kubeconfig-copy" "server: https://platform.example:6443"
  if [ ! -e "$(cat "${CALLS}/kubeconfig-path")" ]; then ok "kubeconfig is removed when the script ends"; else ko "kubeconfig is removed when the script ends"; fi
  check_has "deploy reads the target namespace of the Kustomization" "${CALLS}/kubectl" "-n tenant-acme get kustomization web-staging"
  check_count "deploy moves exactly two tags" "${CALLS}/crane" "crane tag" 2
  check_has "deploy moves the environment tag of the image" "${CALLS}/crane" "crane tag registry.brazza.tech/acme/web:web.2026-12-27.001 staging"
  check_has "deploy moves the environment tag of the manifests" "${CALLS}/crane" "crane tag registry.brazza.tech/acme/web/manifests:web.2026-12-27.001 staging"
  check_has "deploy reads the digest of the manifests" "${CALLS}/crane" "crane digest registry.brazza.tech/acme/web/manifests:web.2026-12-27.001"
  check_has "deploy reports Ready with the digest" "${WORK}/both" "web-staging is Ready on web.2026-12-27.001 (sha256:aaaa)"
  polls="$(cat "${CALLS}/polls")"
  if [ "${polls}" -ge 2 ]; then ok "deploy keeps polling while the revision is the old one"; else ko "deploy keeps polling while the revision is the old one: ${polls}"; fi
}

deploy_secrets() {
  # arrange
  p="$(mkproject)"
  newcalls
  # act
  run_deploy "${p}"
  # assert
  check_has "secret value comes from the default vault with {env} replaced" "${CALLS}/ward" "ward get acme:secrets.web.db.staging.password"
  check_has "secret value comes from the shared vault" "${CALLS}/ward" "ward get shared:vendor.api.key"
  check_has "secret value comes from the restricted vault" "${CALLS}/ward" "ward get acme::restricted:admin.token"
  check_has "secrets reach kubectl through stdin" "${CALLS}/kubectl" "kubectl apply -f -"
  check_has "secret manifest is a Secret" "${CALLS}/applied-0" '"kind": "Secret"'
  check_has "secret manifest is named after the entry" "${CALLS}/applied-0" '"name": "web-env"'
  check_has "secret manifest goes to the target namespace" "${CALLS}/applied-0" '"namespace": "web-staging"'
  check_has "secret manifest carries the default vault value" "${CALLS}/applied-0" '"DB_PASSWORD": "db-VALUE-0002"'
  check_has "secret manifest carries the shared value" "${CALLS}/applied-0" '"API_KEY": "api-VALUE-0004"'
  check_has "secret manifest carries the restricted value" "${CALLS}/applied-0" '"ADMIN_TOKEN": "adm-VALUE-0005"'
  for value in tok-VALUE-0001 db-VALUE-0002 api-VALUE-0004 adm-VALUE-0005; do
    check_lacks "no argv carries ${value}" "${CALLS}/kubectl" "${value}"
    check_lacks "no argv to ward carries ${value}" "${CALLS}/ward" "${value}"
    check_lacks "no argv to crane carries ${value}" "${CALLS}/crane" "${value}"
    check_lacks "the log never prints ${value}" "${WORK}/both" "${value}"
  done
  check_has "deploy counts the keys without printing them" "${WORK}/both" "applied secret web-env (3 keys) in web-staging"
}

deploy_production_env() {
  # arrange
  p="$(mkproject)"
  newcalls
  # act
  run_deploy "${p}" ENVIRONMENT=production
  # assert
  check_status "deploy to production exits 0" "${status}" 0
  check_has "production replaces {env} with production" "${CALLS}/ward" "ward get acme:secrets.web.db.production.password"
  check_has "production moves the production tag" "${CALLS}/crane" "crane tag registry.brazza.tech/acme/web/manifests:web.2026-12-27.001 production"
  check_has "production waits for web-production" "${CALLS}/kubectl" "get kustomization web-production"
}

deploy_without_secrets_file() {
  # arrange
  p="$(mkproject)"
  newcalls
  rm "${p}/modules/web/platform/secrets.yaml"
  # act
  run_deploy "${p}"
  # assert
  check_status "deploy without secrets.yaml exits 0" "${status}" 0
  if ! grep -q "apply -f -" "${CALLS}/kubectl"; then ok "deploy without secrets.yaml applies nothing"; else ko "deploy without secrets.yaml applies nothing"; fi
  check_count "deploy without secrets.yaml reads only ci.platform from ward" "${CALLS}/ward" "ward get" 3
}

deploy_other_org_without_shared() {
  # arrange
  p="$(mkproject)"
  newcalls
  printf 'secrets:\n  - name: web-env\n    keys:\n      DB_PASSWORD: secrets.web.db.{env}.password\n' > "${p}/modules/web/platform/secrets.yaml"
  # act
  run_deploy "${p}"
  # assert
  check_status "an app of another org without WARD_SHARED_DIR deploys" "${status}" 0
  check_lacks "an app without shared references never reads the shared vault" "${CALLS}/ward" "shared:"
}

deploy_timeout() {
  # arrange
  p="$(mkproject)"
  newcalls
  # act
  run_deploy "${p}" STUCK=1 TIMEOUT=0
  # assert
  check_status "deploy exits 1 when the Kustomization never gets Ready on the digest" "${status}" 1
  check_has "deploy names the Kustomization and the release on timeout" "${WORK}/both" "web-staging not Ready on web.2026-12-27.001 (sha256:aaaa) after 0s"
  check_has "deploy reports the revision it saw" "${WORK}/both" "revision=main@sha256:old"
  if [ ! -e "$(cat "${CALLS}/kubeconfig-path")" ]; then ok "kubeconfig is removed after a timeout"; else ko "kubeconfig is removed after a timeout"; fi
}

deploy_incomplete_credentials() {
  # arrange
  p="$(mkproject)"
  newcalls
  # act
  run_deploy "${p}" VAULT=other
  # assert
  check_status "deploy exits 1 when ci.platform.* is incomplete" "${status}" 1
  if [ ! -f "${CALLS}/kubectl" ]; then ok "deploy never reaches the cluster without credentials"; else ko "deploy never reaches the cluster without credentials"; fi
}

deploy_rollback() {
  # arrange
  p="$(mkproject)"
  newcalls
  previous="web.2026-12-20.003"
  # act
  run_deploy "${p}" RELEASE="${previous}"
  # assert
  check_status "rollback to the earlier release exits 0" "${status}" 0
  check_count "rollback moves exactly two tags" "${CALLS}/crane" "crane tag" 2
  check_has "rollback moves the image tag to the earlier release" "${CALLS}/crane" "crane tag registry.brazza.tech/acme/web:${previous} staging"
  check_has "rollback moves the manifests tag to the earlier release" "${CALLS}/crane" "crane tag registry.brazza.tech/acme/web/manifests:${previous} staging"
  check_lacks "rollback never touches the failed release" "${CALLS}/crane" "web.2026-12-27.001"
}

deploy_explicit_image() {
  # arrange
  p="$(mkproject)"
  newcalls
  # act
  run_deploy "${p}" IMAGE="registry.brazza.tech/acme/api"
  # assert
  check_status "deploy with explicit images exits 0" "${status}" 0
  check_has "explicit image has its tag moved" "${CALLS}/crane" "crane tag registry.brazza.tech/acme/api:web.2026-12-27.001 staging"
  check_lacks "explicit images skip the render" "${CALLS}/kustomize" "kustomize build"
}

registry_login() {
  # arrange
  for script in publish deploy; do
    p="$(mkproject)"
    newcalls
    # act
    run_${script} "${p}" REGISTRY_USER=robot REGISTRY_TOKEN=tok-REGISTRY-0006
    # assert
    check_status "${script} with REGISTRY_TOKEN exits 0" "${status}" 0
    check_has "${script} logs in with the user and the token from stdin" "${CALLS}/crane" "crane auth login registry.brazza.tech -u robot --password-stdin"
    check_has "${script} sends the token through stdin" "${CALLS}/crane-stdin" "tok-REGISTRY-0006"
    check_lacks "${script} never puts the token in argv" "${CALLS}/crane" "tok-REGISTRY-0006"
    check_lacks "${script} never logs the token" "${WORK}/both" "tok-REGISTRY-0006"

    # arrange
    p="$(mkproject)"
    newcalls
    # act
    run_${script} "${p}" REGISTRY_USER=robot REGISTRY_PASSWORD=pw-REGISTRY-0007
    # assert
    check_status "${script} with REGISTRY_PASSWORD exits 0" "${status}" 0
    check_has "${script} logs in with REGISTRY_PASSWORD" "${CALLS}/crane" "crane auth login registry.brazza.tech -u robot --password-stdin"
    check_has "${script} sends the password through stdin" "${CALLS}/crane-stdin" "pw-REGISTRY-0007"
    check_lacks "${script} never puts the password in argv" "${CALLS}/crane" "pw-REGISTRY-0007"

    # arrange
    p="$(mkproject)"
    newcalls
    # act
    run_${script} "${p}" REGISTRY_USER=robot REGISTRY_PASSWORD=pw-REGISTRY-0007 REGISTRY_TOKEN=tok-REGISTRY-0006
    # assert
    check_status "${script} with both credentials exits 0" "${status}" 0
    check_has "${script} prefers REGISTRY_PASSWORD" "${CALLS}/crane-stdin" "pw-REGISTRY-0007"
    check_lacks "${script} ignores REGISTRY_TOKEN when REGISTRY_PASSWORD is set" "${CALLS}/crane-stdin" "tok-REGISTRY-0006"
    check_count "${script} logs in exactly once" "${CALLS}/crane" "crane auth login" 1

    # arrange
    p="$(mkproject)"
    newcalls
    # act
    run_${script} "${p}"
    # assert
    check_status "${script} without credentials exits 0" "${status}" 0
    check_lacks "${script} without credentials never logs in" "${CALLS}/crane" "crane auth"

    # arrange
    p="$(mkproject)"
    newcalls
    # act
    run_${script} "${p}" REGISTRY_TOKEN=tok-REGISTRY-0006
    # assert
    check_status "${script} with a token and no user exits 0" "${status}" 0
    check_lacks "${script} with a token and no user never logs in" "${CALLS}/crane" "crane auth"
  done
}

workflow_dump() {
  "${PY}" -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
on = d.get("on", d.get(True))
secrets = on["workflow_call"].get("secrets", {})
print("shared_secret=" + str("WARD_KEY_SHARED" in secrets))
print("shared_required=" + str((secrets.get("WARD_KEY_SHARED") or {}).get("required")))
for job_id, job in d["jobs"].items():
    steps = job.get("steps") or []
    for s in steps:
        name = s.get("name")
        if name in ("shared", "shared key"):
            cond = str(s.get("if"))
            print("owner_guard " + job_id + " " + name + " " + str("github.repository_owner == '"'"'brazza-tech'"'"'" in cond))
            if name == "shared":
                print("shared_uses " + job_id + " " + str(s.get("uses")))
            else:
                print("shared_key_env " + job_id + " " + str((s.get("env") or {}).get("SHARED_KEY")))
                print("shared_key_run " + job_id + " " + str("-n \"${SHARED_KEY}\"" in s.get("run", "")))
    names = [s.get("name") for s in steps]
    if "shared" in names:
        print("shared_before_use " + job_id + " " + str(names.index("shared") < names.index("shared key")))
' "${1}"
}

workflows_shared() {
  # arrange
  workflow_dump "${DEPLOY_WORKFLOW}" > "${WORK}/deploy-dump" 2>"${WORK}/err" || true
  workflow_dump "${BUILD_WORKFLOW}" > "${WORK}/build-dump" 2>>"${WORK}/err" || true
  # assert
  for w in deploy build; do
    d="${WORK}/${w}-dump"
    check_has "${w} declares the WARD_KEY_SHARED secret" "${d}" "shared_secret=True"
    check_has "${w} WARD_KEY_SHARED is optional" "${d}" "shared_required=False"
    if grep -q '^owner_guard .* False$' "${d}"; then ko "${w} never runs the shared steps without the org guard"; else ok "${w} never runs the shared steps without the org guard"; fi
    if grep '^shared_uses ' "${d}" | grep -qv ' brazza-tech/shared@v1$'; then ko "${w} shared action is always brazza-tech/shared"; else ok "${w} shared action is always brazza-tech/shared"; fi
    if grep '^shared_key_env ' "${d}" | grep -qv ' ${{ secrets.WARD_KEY_SHARED }}$'; then ko "${w} shared key reads the optional secret through env"; else ok "${w} shared key reads the optional secret through env"; fi
    if grep -q '^shared_key_run .* False$' "${d}"; then ko "${w} shared key is exported only when non-empty"; else ok "${w} shared key is exported only when non-empty"; fi
    if grep -q '^shared_before_use .* False$' "${d}"; then ko "${w} loads shared before the shared key"; else ok "${w} loads shared before the shared key"; fi
  done
  deploy_guards="$(grep -c '^owner_guard .* True$' "${WORK}/deploy-dump")"
  if [ "${deploy_guards}" -ge 14 ]; then ok "deploy guards the shared steps of every job with the org"; else ko "deploy guards the shared steps of every job with the org: ${deploy_guards}"; fi
  check_has "build guards the shared steps of the platform job" "${WORK}/build-dump" "owner_guard platform shared True"
  check_has "build guards the shared key of the platform job" "${WORK}/build-dump" "owner_guard platform shared key True"
  check_has "deploy guards the shared steps of the deployment job" "${WORK}/deploy-dump" "owner_guard deployment shared True"
  check_has "deploy guards the shared steps of the notify job" "${WORK}/deploy-dump" "owner_guard notify shared True"
}

runner_for() {
  PYTHONPATH="${RUNNERS_PROPS}" "${PY}" -I -c 'import sys, json
sys.path.insert(0, sys.argv[1])
import runners_by_job_props as r
text = r.strip(r.load(sys.argv[2])["jobs"]["deployment"]["runs-on"])
env = {"runners": sys.argv[3], "needs.preflight.outputs.platform": sys.argv[4]}
print(r.evaluate(text, env))' "${RUNNERS_PROPS}" "${DEPLOY_WORKFLOW}" "${1}" "${2}" 2>"${WORK}/err"
}

deployment_runner() {
  # arrange
  : > "${WORK}/runner-cases"
  # act
  {
    echo "platform default=$(runner_for '{}' true)"
    echo "no platform default=$(runner_for '{}' false)"
    echo "deployment key wins=$(runner_for '{"deployment":"brazza-big"}' true)"
    echo "star wins over platform=$(runner_for '{"*":"brazza-nano"}' true)"
    echo "deployment over star=$(runner_for '{"*":"brazza-nano","deployment":"brazza-big"}' true)"
    echo "star without platform=$(runner_for '{"*":"brazza-nano"}' false)"
  } > "${WORK}/runner-cases"
  # assert
  check_has "a platform module deploys on brazza-deploy by default" "${WORK}/runner-cases" "platform default=brazza-deploy"
  check_has "a module without platform deploys on ubuntu-24.04 by default" "${WORK}/runner-cases" "no platform default=ubuntu-24.04"
  check_has "the deployment key of runners wins over brazza-deploy" "${WORK}/runner-cases" "deployment key wins=brazza-big"
  check_has "the * key of runners wins over brazza-deploy" "${WORK}/runner-cases" "star wins over platform=brazza-nano"
  check_has "the deployment key wins over *" "${WORK}/runner-cases" "deployment over star=brazza-big"
  check_has "the * key applies without platform" "${WORK}/runner-cases" "star without platform=brazza-nano"
}

action_wiring() {
  # arrange
  publish="${ROOT}/actions/platform-publish/action.yml"
  deploy="${ROOT}/actions/platform-deploy/action.yml"
  # assert
  check_has "publish action runs publish.sh" "${publish}" 'publish.sh'
  check_has "publish action installs missing flux" "${publish}" 'fluxcd/flux2/action@v2.10.2'
  check_has "publish action passes the release" "${publish}" 'RELEASE: ${{ inputs.release }}'
  check_has "deploy action runs deploy.sh" "${deploy}" 'deploy.sh'
  check_has "deploy action opens the restricted vault" "${deploy}" 'restricted-key: ${{ inputs.restricted-key }}'
  check_has "deploy action passes the timeout" "${deploy}" 'TIMEOUT: ${{ inputs.timeout }}'
  check_has "deploy action defaults the vault to the tenant" "${deploy}" "inputs.vault != '' && inputs.vault || inputs.tenant"
}

publish_pins_and_pushes
publish_explicit_images
publish_failures
deploy_staging_ready
deploy_secrets
deploy_production_env
deploy_without_secrets_file
deploy_other_org_without_shared
deploy_timeout
deploy_incomplete_credentials
deploy_rollback
deploy_explicit_image
registry_login
workflows_shared
deployment_runner
action_wiring

echo "${PASSED} passed, ${FAILED} failed"
[ "${FAILED}" -eq 0 ]
