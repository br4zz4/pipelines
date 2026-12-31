# Pipelines

Shared GitHub Actions pipelines that every br4zz4 project runs the same way: a
project declares its modules, and the pipelines check, build, tag and deploy each
one on its own track.

## Language

### Structure

**Skeleton**:
What the pipeline imposes on every project: the order of the jobs, the closed vocabulary of steps and what each step must achieve; never how. It knows no cloud, orchestrator, registry, cluster, organization or tool outside br4zz4, so a project of anyone, anywhere, runs on it by writing its own hooks.
_Avoid_: framework, platform, template

**Module**:
A deployable unit of a project, with a code side and an infra side, declared in `.github/modules.json`.
_Avoid_: service, app, component

**Track**:
The independent line of one module: a group of jobs inside the `pr` run, and a run of its own in build and deploy; a failure in one track never stops another.
_Avoid_: lane, subtrack, leg

**Step**:
One unit of work of a track, named by a fixed word from the closed vocabulary and backed by one script; some are a job of their own, others share a job.
_Avoid_: stage, task

**Hook**:
The script `ci/<checks|deploy>/<step>.sh` inside a module side directory (`code/` or `infra/`) that a step runs; every hook in the vocabulary is mandatory, and a module that has nothing to do prints why and exits 0. Context (`checks` or `deploy`) is derived from the step name — never passed explicitly.
_Avoid_: script step, action

**Test workers**:
How many processes or threads a module's test hooks (`test`, `regression`, `e2e`) may use at once, given to every hook as `TEST_WORKERS`; the project's own script turns it into its test runner's option, and `1` means serial. Default 4, set per module in `.github/modules.json`.
_Avoid_: `PARALLEL_WORKERS`, parallelism, threads, concurrency

**System packages**:
The operating-system packages a hook needs on the runner and the runner image lacks, declared per hook in `.github/modules.json` and installed by the pipeline before the hook runs; never installed by the hook itself.
_Avoid_: apt packages, dependencies, native libs

**Job runner**:
The runner label one job runs on, chosen by the project in `.github/modules.json` (`runners`) by the job's name; the same job takes the same label in every workflow and environment it runs in (a production Deploy included), and the `*` key covers every job the project did not name. The pipeline knows jobs, never machine sizes: the size lives in the label the project picks.
_Avoid_: runner size, runner profile, production runner, fallback runner, runner tier

### Workflows

**Check**:
The group of read-only gates of a module: `lint`, `audit`, `test`, `validate` and `plan`.
_Avoid_: CI, verify, subtrack

**Release**:
A built image of one module identified by its release tag; it exists only after the build succeeded.
_Avoid_: version, build

**Release tag**:
`<module>.YYYY-MM-DD.NNN`, named by the Split of `main` and published by the `release` step of the Build after the image was built; pushing it deploys to staging.
_Avoid_: version tag, `v...` tag

**Split**:
The only job `main` runs before warming caches; it turns every module the push changed into a Build tag; `main` has no track of its own.
_Avoid_: build (the job), fan-out, dispatch

**Build tag**:
`build/<release tag>`, pushed by the Split; it starts the Build of that module and is deleted once the release tag is published, so one left behind marks a Build that did not succeed.
_Avoid_: pre-release tag, `build.` prefix

**Build**:
The run, one per module, started by a Build tag: `prepare`, then the checks of the sides changed since the module's last release that the merged pull request did not prove, then `image`, which builds the image and publishes the release tag.
_Avoid_: CI, main track, pipeline

**Deploy**:
The same track for staging and production: `prepare`, `ship` (`start`, `apply`, `deployment` with `migrate`, `rollout`, `verify`) and `record` (which also notifies). A failure dispatches nothing; staging is triggered by the tag push, production by a dispatch on a release tag (default `staging`, choosable `production`).
_Avoid_: promote

**Deployment**:
The Deploy step that points an environment to the release `TAG`, so that from then on the environment serves it; the hook decides how (moving an image tag, a new revision, a service update), the pipeline only that it happened before `verify`.
_Avoid_: rollout (a later, optional step), publish, ship (the job)

**Older release**:
A release with a greater release of the same module recorded, green or failed, in the environment. Deploying it, which is how one goes back, never runs `apply` and never reverts the database.
_Avoid_: rollback, revert, rollback hook

**Record**:
Marking a release green in an environment (GitHub Deployments); production only deploys what staging recorded.
_Avoid_: land

### Secrets

**Default secret**:
The opaque `WARD_KEY` the pipeline passes as env to every job that runs a hook (test, staging and the pipeline itself); what it unlocks is the project's business, handled in its `./.github/actions/setup`.
_Avoid_: default vault, shared key, open key

**Restricted secret**:
The opaque `WARD_KEY_RESTRICTED` the pipeline passes as env only to the `ship` job of `deploy.yml` and only in production; empty everywhere else, and what it unlocks is the project's business, handled in its `./.github/actions/setup`.
_Avoid_: restricted vault, production key, sealed key

**Ward scope**:
The path a project's own `setup` uses to read a hook's values; the pipeline never interprets it.
_Avoid_: runtime config

### Enforcement

**Render**:
Generating a project's `pr`, `main`, `build` and `deploy` workflows from its `modules.json`; nobody writes them by hand.
_Avoid_: scaffold, template copy

**Gate**:
The always-running job `check` of the `pr` workflow that sums up every other job; it is the only status check a project's `main` ruleset requires.
_Avoid_: required check, status job

**Conform**:
The first check of every run, which fails when a project's workflows differ from the render or its modules miss a hook.
_Avoid_: lint, policy check

### Commons

**Commons**:
The `br4zz4/commons` repository, mounted in every project as the `.commons/` submodule, that gives every module the same local commands, compose services and secret handling; it knows no project, language or provider.
_Avoid_: shared lib, toolkit, `.project`

**Context file**:
`commons.ctx` at the project root: the only place where a project tells the commons its name, environments, vaults and scope template; make and every commons script read it, and a missing key fails instead of falling back to a guess.
_Avoid_: config, `.env`, settings

**Ops hook**:
A project script under `<infra>/ops/` (`remote.sh`, `secrets.sh`) that the commons runs for actions only the project's provider knows how to do; never run by the pipeline's own steps.
_Avoid_: task, ci hook

**Frame**:
Everything around a module's own code: Makefile, compose, secret loading and wiring to the pipeline; the commons owns it, the module only owns its core ("miolo").
_Avoid_: shell (reserved for the interactive command), casca, boilerplate, scaffold

**Canonical variable**:
An environment variable whose name and meaning are fixed for every module of every project (`DATABASE_URL`, `REDIS_URL`, `<MODULE>_URL`); a module never invents a synonym for it.
_Avoid_: `DB_*`, `<MODULE>_DATABASE_URL`, `NEON_*`

**Own key / Peer key**:
A module names its own variables without a prefix (`SHARED_SECRET` in checkout); a variable that belongs to another module's contract carries that module's prefix (`CHECKOUT_SHARED_SECRET` in core), even when both hold the same value, because they mean different things.
_Avoid_: shared scope, one name for both sides

**Secret push**:
Copying every key of a module's ward scope for one environment into the provider's secret store; it fails on a missing or `CHANGE_ME` value and always runs in the `apply` of a deploy, locally only by the same hook.
_Avoid_: secrets sync, upload, `app_secrets_push`

### Promote

**Promote**:
The run that follows a green staging deploy of one release tag: it runs the module's `regression` and `e2e` hooks and, when both pass, deploys that same release to production; otherwise the failed run is the signal.
_Avoid_: gate (reserved for `check`), release, ship

**Regression**:
The module's whole test suite plus its slow tests, run on a CI runner against the commit of a release tag; the pull request runs only the tests the change touches, so regression is what proves everything before production.
_Avoid_: full test, nightly, smoke

**E2E**:
Real tests against the live staging release, reached through its Release URL.
_Avoid_: smoke, acceptance, integration

**Release URL**:
The address that serves one release and nothing else, written by the `verify` hook; it keeps answering for that release even after a newer one takes the traffic.
_Avoid_: preview URL, staging URL, revision URL

### Diagnostics

**Hook output**:
The stdout and stderr of a failed `regression` or `e2e` hook, kept with secrets redacted; the failed run keeps it as an artifact.
_Avoid_: log, run log, failures (alone)
