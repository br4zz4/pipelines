# Examples

Static examples of what a project provides. Nothing here is executed by the
pipelines: copy the pieces you need into your repository and own them. All four
use the same vocabulary of hooks; only what the scripts call differs.

| directory | stack |
|---|---|
| `gcp-cloudrun/` | terraform + Cloud Run services, image promotion by digest, migration job |
| `k8s/` | kustomize overlays, `kubectl diff`, `rollout status` |
| `heroku/` | container registry, `pipelines:promote` to production |
| `aws-ecs/` | ECR + ECS Fargate, task definition per release, `wait services-stable` |

## What to copy

1. `modules.json` into `.github/modules.json` — the registry:

```json
{
  "shared": [".github/", "Makefile"],
  "modules": {
    "<module>": { "services": ["postgres"] }
  }
}
```

`services` is optional and a subset of `postgres` and `redis`. The default
directories are `modules/<module>/code` and `modules/<module>/infra`; a module
that keeps them elsewhere declares `code.dir` / `infra.dir`. Module names match
`[a-z][a-z0-9_]*`; `prepare`, `check` and `split` are reserved. The workflows are **not** copied: generate them from
this file with `python3 conform.py --root . --mode write`.

2. `code/ci/checks/*.sh` into `modules/<module>/code/ci/checks/`,
   `infra/ci/checks/*.sh` into `modules/<module>/infra/ci/checks/`, and
   `infra/ci/deploy/*.sh` into `modules/<module>/infra/ci/deploy/`.
   The vocabulary is closed and every hook is mandatory except `start`, `migrate`, `rollout` and `notify`; a module with nothing
   to do keeps a script that prints why and exits 0:

| side | context | hook | job (GitHub UI) | what it does |
|---|---|---|---|---|
| code | `checks` | `lint`, `audit`, `test` | `<module> / lint`, `… / audit`, `… / test` | read-only gates; run in the `test` environment |
| code | `checks` | `build` | `build / image` | the image of the release; only a release builds, and it must accept running again with the same `TAG` |
| infra | `checks` | `validate` | step of `<module> / plan` | format and validate, no credentials |
| infra | `checks` | `plan` | step of `<module> / plan` | what the release would change in the real environment; read-only |
| infra | `deploy` | `apply` | step of `deploy / ship` | make the infrastructure match the release; "nothing to apply" is valid |
| infra | `deploy` | `deployment` | step of `deploy / ship` | release the image; never touches infrastructure |
| infra | `deploy` | `verify` | step of `deploy / ship` | check the environment as it runs; writes `url=<url>` |
| infra | `deploy` | `migrate` | step of `deploy / ship` | optional; run migrations alongside `deployment`, `skipping` without the script |
| infra | `deploy` | `start` | step of `deploy / ship` | optional; tell that the deploy started, `skipping` without the script |
| infra | `deploy` | `rollout` | step of `deploy / ship` | optional; shift traffic, `skipping` without the script |
| infra | `deploy` | `notify` | step of `deploy / record` | optional; tell whoever must know, `skipping` without the script |

   These examples cover the platform side (infra hooks and `build`). The language
   hooks (`lint`, `audit`, `test`) live with the language: see `examples/polyglot` in
   `br4zz4/commons` for ruby, go and elixir, and use `make <module>.<step>` from there to run them locally.

   Anything else in `ci/checks/` or `ci/deploy/` is rejected by conform. A helper
   a hook needs belongs next to it, outside `ci/` (for example `lib/`).

3. `code/mise.toml` and `infra/mise.toml` into the same directories: the
   toolchain of each side. The pipeline runs `mise` there, so it never knows a
   language.

4. `setup-action.yml` into `.github/actions/setup/action.yml` — the project's one extension
   point. It runs before every hook with `dir`, `module`, `side`, `environment` and `step`, and
   receives the env `WARD_KEY` and, only in production, `WARD_KEY_RESTRICTED` (the two GitHub
   secrets the registry's `secrets` key names). Each example authenticates to its own provider
   from them; the pipeline reads neither.

## Scripts

Every script runs with its own side directory as the working directory and is
parametrized by environment variables. The pipeline sets `MODULE`,
`ENVIRONMENT` and (in deploy) `TAG`; the rest is whatever the project's `setup`
action exported to the job (credentials, endpoints) from `WARD_KEY` and, in
production, `WARD_KEY_RESTRICTED`.

| variable | used by | meaning |
|---|---|---|
| `MODULE`, `ENVIRONMENT`, `TAG`, `CI_CACHE_DIR` | all | set by the pipeline |
| `PREFIX`, `SOURCE_IMAGE`, `TF_DIR`, `TF_BUCKET`, `TF_STATE_PREFIX`, `TF_VARS` | gcp-cloudrun | service prefix, image to promote, terraform root, state backend and variables |
| `WIF_PROVIDER`, `DEPLOY_SA` | gcp-cloudrun setup | workload identity |
| `WARD_KEY`, `WARD_KEY_RESTRICTED` | every `setup` | opaque secrets; the restricted one only in production |
| `OVERLAY`, `NAMESPACE`, `DEPLOYMENT`, `KUBE_CONFIG` | k8s | kustomize overlay, rollout target, base64 kubeconfig |
| `HEROKU_APP`, `SOURCE_APP`, `HEROKU_CONFIG`, `HEROKU_API_KEY` | heroku | app, staging app to promote from, config vars (JSON), credential |
| `CLUSTER`, `SERVICE`, `CONTAINER`, `IMAGE`, `TF_STATE_KEY`, `ROLE_ARN`, `AWS_REGION` | aws-ecs | ECS target, image, state key, role and region |
| `URL`, `HEALTH`, `RETRIES`, `DELAY` | all `verify` | environment URL, health path, retry budget |

## Caching

The pipeline restores `<dir>/.ci-cache` before the hook and saves it after, keyed
by `mise.toml` and all lockfiles of the side. The scope is the module side
(`<module>-code-…` or `<module>-infra-…`), so `lint`, `audit` and `test` share the
same cache. A `restore-keys` fallback allows partial hits when lockfiles change.

**Self-hosted runners** — when the runner exports `CI_LOCAL_CACHE` (a writable,
persistent directory such as a hostPath), the `cache` step is skipped and
`CI_CACHE_DIR` becomes `$CI_LOCAL_CACHE/<module>-<side dir>`. Nothing is uploaded
to GitHub; hooks keep using `$CI_CACHE_DIR` unchanged.

**Dependency managers** — point the manager's install path at `$CI_CACHE_DIR`:
```sh
# Ruby
export BUNDLE_PATH="${CI_CACHE_DIR}/bundle"
exec bundle exec rake test

# Node (npm)
export NPM_CONFIG_CACHE="${CI_CACHE_DIR}/npm"
exec npm test
```

**Docker builds** — use the GitHub Actions BuildKit cache backend so layers
survive across runs without a registry-side cache mount:
```sh
docker buildx build \
  --tag "${IMAGE}:${TAG}" \
  --cache-from "type=gha,scope=${MODULE}" \
  --cache-to   "type=gha,scope=${MODULE},mode=max" \
  --push \
  .
```

`scope` isolates each module's layer cache. `mode=max` exports all layers, not
just the final stage. `--mount=type=cache` in the Dockerfile is a local daemon
cache: effective on a laptop, useless on ephemeral GitHub Actions runners.

One output crosses the pipeline boundary through `$GITHUB_OUTPUT`: `verify` writes
`url=<url>`; `record` stores it and the optional `notify` hook receives `DEPLOY_RESULT` (`success` or `failure`) and `NOTIFY_STATUS` (`ok` or `failed`). There is no rollback hook and no automatic
rollback: going back is deploying an older release by hand, which runs the same hooks except `apply`, so `deployment`
has to be able to raise any release and migrations must stay compatible with the previous one.

`apply` may print "nothing to apply" and exit 0. `plan` never mutates: it only
shows what the deploy would change, and it is a pull-request gate.
