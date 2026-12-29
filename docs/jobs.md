# Jobs, actions and hooks

What runs, what each piece does and what a project writes. The rules and edge cases are in
[contract.md](contract.md); this page is the map.

- [Jobs](#jobs)
- [Actions](#actions)
- [Filling the hooks](#filling-the-hooks)

## Jobs

The "runner key" is the key of `runners` in `.github/modules.json` that picks the label of the job.

### `pr.yml` — pull request

| job (GitHub UI) | what it does | runner key | timeout |
|---|---|---|---|
| `prepare` | `conform` (workflows and hooks match the standard), then `detect` (which modules and sides changed) | `prepare` | 5 min |
| `<m> / lint` | hook `lint` | `lint` | 5 min ¹ |
| `<m> / audit` | hook `audit` | `audit` | 5 min ¹ |
| `<m> / test` | hook `test` (`run/test.diff`), with the module's `services` and `BASE_SHA` | `test` | 5 min ¹ |
| `<m> / plan` | hook `validate`, then hook `plan` (no `plan` on a pull request from a fork) | `plan` | 50 min |
| `check` | the gate: fails when any job failed or was cancelled, skipped passes. The only check a ruleset requires | `check` | 5 min |

`lint`, `audit` and `test` run when the code side changed, `plan` when the infra side did, all in parallel.

¹ `modules.<m>.code.timeout_minutes`, from 1 to 60.

### `main.yml` — push to `main`

| job | what it does | runner key | timeout |
|---|---|---|---|
| `split` | `conform`, `detect`, then one build tag `build/<m>.YYYY-MM-DD.NNN` per changed module, each starting `build.yml`; last, it looks up each module's cache | `split` | 10 min |
| `<m> / warm` | only when the code side changed and the cache key is missing: hook `deps`, so the dependency cache lands on the default branch | `warm` | 5 min |

### `build.yml` — one run per build tag

| job | what it does | runner key | timeout |
|---|---|---|---|
| `build / prepare` | `conform`, `target` (what the tag asks to build), `reuse` (which checks the merged pull request already proved) | `prepare` | 10 min |
| `build / checks / …` | `lint`, `audit`, `test`, `plan`: only the ones without proof; skipped as a whole when everything is proved | as in `pr` | as in `pr` |
| `build / image` | hook `build` under the release name (`TAG`), then publishes the release tag, starts the staging deploy and deletes the build tag | `image` | 40 min (hook 30) |

### `deploy.yml` — one release, one environment

| job | what it does | runner key | timeout |
|---|---|---|---|
| `deploy / prepare` | `conform`; checks the release tag; in production waits for the green record of staging; decides whether `apply` runs | `prepare` | 15 min |
| `deploy / ship` | hooks `apply` → `deployment` ∥ `migrate` → `rollout` → `verify`, all in one job. The only job with `environment:` | `ship` | 60 min |
| `deploy / record` | writes `success` or `failure` in GitHub Deployments, dispatches the promote after a green staging deploy, runs the hook `notify` | `record` | 10 min |

### `promote.yml` — only with the `promote` key

| job | what it does | runner key | timeout |
|---|---|---|---|
| `prepare` | `conform`; reads the release from the green record of `from` | `prepare` | 5 min |
| `promote / regression` | hook `regression`: the whole suite, on the commit of the tag | `regression` | 60 min |
| `promote / e2e` | hook `e2e` against `TARGET_URL` | `e2e` | 30 min |
| `promote / promote` | both green: records `promoted` and dispatches the deploy of `to`; otherwise `superseded` or `capped` | `promote` | 10 min |
| `promote / notify` | hook `notify` with the outcome | `record` | 5 min |

## Actions

The reusable workflows call these (`br4zz4/pipelines/actions/<name>@v6`). A project never calls
them: the generated workflows do. Inputs and outputs are in each `action.yml`.

| action | used by | what it does |
|---|---|---|
| `conform` | every `prepare`, `split` | renders the workflows from the registry and fails on any drift or missing hook |
| `detect` | `pr` `prepare`, `split` | turns the change set into `{module: {any, code, infra}}`; documentation never counts |
| `split` | `split` | pushes one build tag per changed module and starts its build |
| `tag` | `split` (through its script) | computes the next `<module>.YYYY-MM-DD.NNN` |
| `target` | `build / prepare` | reads module, directories, services, timeout and commit from the build tag, and the sides changed since the last release |
| `reuse` | `build / prepare` | `true` per check only when a merged pull request proved it for the same content; any doubt is `false` |
| `stamp` | `build / image` | publishes the annotated release tag, starts `deploy.yml` on it, deletes the build tag |
| `step` | every job that runs a hook | toolchain (mise) → cache → system packages → project `setup` → the hook |
| `packages` | `step` | installs, with cache, the apt packages of `modules.<m>.code.packages` |
| `hook` | `step` | finds the script of the step, points the tool caches at `CI_CACHE_DIR` (check hooks) and runs it |
| `together` | `deploy / ship` | sets up `deployment` and `migrate`, then runs both at once; `report` shows the migrate log and its result |
| `releases` | `deploy / prepare` | module, tag, directories and environment of the run; a dispatch on a branch fails |
| `requirements` | `deploy / prepare` | the tag has the release shape, exists and points at the commit of the run |
| `resolve` | `deploy / prepare`, `apply-needed` | the release recorded green in an environment (and waits for it) |
| `apply-needed` | `deploy / prepare` | whether `apply` must run: not on an older release, and in staging only when infra changed |
| `record` | `deploy / record` | writes the outcome of the release in GitHub Deployments |
| `promote` | `promote.yml` | `target` reads the release to promote; `decide` records `promoted` and dispatches the next deploy |
| `gate` | `check` | sums up the results of the other jobs |

## Filling the hooks

A hook is a script of the project. The pipeline decides when it runs; the script decides how.
Make targets, language, cloud and tools are all the project's choice.

### Where each file goes

```
.github/modules.json               the modules
.github/actions/setup/action.yml   runs before every hook
modules/<m>/code/mise.toml         toolchain of the code side
modules/<m>/code/run/lint · audit · test · test.diff  (deps, regression, e2e when used)
modules/<m>/code/ci/checks/build.sh
modules/<m>/infra/mise.toml        toolchain of the infra side
modules/<m>/infra/ci/checks/validate.sh · plan.sh
modules/<m>/infra/ci/deploy/apply.sh · deployment.sh · verify.sh
modules/<m>/infra/ci/deploy/migrate.sh · rollout.sh · notify.sh      (optional)
```

`lint`, `audit`, `test`, `regression` and `e2e` may also be `ci/checks/<step>.sh`; `run/<step>`
wins when both exist. `test.diff` lives only in `run/`.

### Rules for every script

- It runs with its side directory (`code/` or `infra/`) as the working directory.
- Exit 0 is green, anything else is red.
- Every hook is mandatory except `migrate`, `rollout` and `notify` (and `regression`/`e2e` without
  `promote`). With nothing to do, print why and exit 0.
- Any other `.sh` in `ci/checks/` or `ci/deploy/` fails `conform`. Helpers go outside `ci/` (`lib/`).
- It must run on macOS and Linux if the project also runs it locally.

```sh
#!/bin/sh
set -eu
echo "nothing to validate: this module has no infrastructure"
```

### Variables a hook receives

| variable | value |
|---|---|
| `MODULE` | module name |
| `ENVIRONMENT` | `test`, `staging` or `production` |
| `CI_CACHE_DIR` | folder kept between runs; check hooks also get `BUNDLE_PATH`, `npm_config_cache`, `GOCACHE` and the rest of `actions/hook/cache-env.tsv` pointing inside it |
| `TEST_WORKERS` | how many processes the tests may use (default 4) |
| `TAG` | release name (`build`, deploy hooks, `regression`, `e2e`, `notify`) |
| `PREVIOUS_TAG` | last green release of the environment, deploy hooks; may be empty, or newer than `TAG` |
| `BASE_SHA` | `test` in a pull request: the merge-base. Empty means run everything |
| `TARGET_URL` | `e2e`: the release URL |
| `WARD_KEY`, `WARD_KEY_RESTRICTED` | the two opaque secrets; the restricted one only in `ship` of production |

Anything else the hook needs is exported by the project's `setup`.

### Hook by hook

| hook | must do | notes |
|---|---|---|
| `lint` | style and static checks | read-only |
| `audit` | security and dependency audit | read-only |
| `test` | the tests the change touches | needs two files: `run/test.diff` is what `pr` and `build` run; `conform` also requires `run/test`, the whole suite, which the generated workflows do not run (it is for running locally); unit and integration only, no browser |
| `deps` | install dependencies | optional; without `run/deps` the `warm` job runs `lint` |
| `validate` | format and validate the infrastructure | no credentials; also runs on forks |
| `plan` | show what the release would change | never changes anything |
| `build` | build and publish the artifact of `TAG` | runs again with the same `TAG` on a re-run: if it exists, exit 0 |
| `apply` | make the infrastructure match the release | "nothing to apply" is success |
| `deployment` | point the environment at `TAG` | must accept older releases; does not move traffic when there is a `rollout` |
| `migrate` | bring the schema up to `TAG` | runs beside `deployment`: not the same files or lock; does nothing when the database is ahead |
| `rollout` | move traffic to `TAG` | only after `deployment` and `migrate` passed |
| `verify` | prove the environment serves `TAG` | writes `url=` (and `release_url=` with `promote`) |
| `notify` | tell whoever must know | runs after success and failure; never reverts |
| `regression` | the whole suite and the slow tests | `promote` only |
| `e2e` | real tests against `TARGET_URL` | `promote` only; tests live in `<code>/e2e/` |

`notify` also receives `DEPLOY_RESULT`, `NOTIFY_KIND`, `NOTIFY_STATUS`, `NOTIFY_DETAIL`, `RUN_URL` and
`RELEASE_URL`.

`regression` and `e2e` may write `<code>/tmp/artifacts/failures.md` (test, assertion, stack, no
secret); it is uploaded with the run.

### Examples

`run/test.diff`: `<runner>` and `tests-for` stand for the project's own tools.

```sh
#!/bin/sh
set -eu
if [ -z "${BASE_SHA:-}" ]; then
  exec <runner> --workers "${TEST_WORKERS}"
fi
changed="$(git diff --name-only --relative "${BASE_SHA}" HEAD)"
exec <runner> --workers "${TEST_WORKERS}" $(./lib/tests-for ${changed})
```

`ci/checks/build.sh`:

```sh
#!/bin/sh
set -eu
if <artifact-exists> "${TAG}"; then
  echo "${TAG} already built"
  exit 0
fi
<build-and-publish> "${TAG}"
```

`ci/deploy/verify.sh`:

```sh
#!/bin/sh
set -eu
curl -fsS --retry 30 --retry-delay 5 --retry-all-errors "${APP_URL}/health" | grep -q "${TAG}"
echo "url=${APP_URL}" >> "${GITHUB_OUTPUT}"
echo "release_url=${APP_URL}" >> "${GITHUB_OUTPUT}"
```

`APP_URL` here is exported by the project's `setup`. Complete scripts for four platforms are in
[examples/](../examples/README.md).

### The `setup` action

The only extension point: authentication, a secret client, variables for the hooks (write them to
`$GITHUB_ENV`). It receives `dir`, `module`, `side`, `environment` and `step`, and runs before every
hook, so several times in the same job: it must accept that. System packages are not its job: declare
them in `modules.<m>.code.packages`.

```yaml
name: setup
description: Project setup
inputs:
  dir:         { required: true }
  module:      { required: false, default: '' }
  side:        { required: false, default: '' }
  environment: { required: true }
  step:        { required: false, default: '' }
runs:
  using: composite
  steps:
    - name: variables
      shell: bash
      env:
        TARGET: ${{ inputs.environment }}
      run: echo "APP_URL=https://${TARGET}.example.com" >> "${GITHUB_ENV}"
```
