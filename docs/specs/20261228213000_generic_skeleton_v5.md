---
title: Pipeline como esqueleto 100% genérico (v5)
status: done
created: 2026-12-28
updated: 2026-12-29
owner: "@oporpino"
certainty: high
---

# Pipeline como esqueleto 100% genérico (v5)

> **TLDR**: o `br4zz4/pipelines` deixa de conhecer qualquer coisa fora de `br4zz4` (platform, Zot, Flux, crane, kubectl, `brazza-tech/shared`, Sentry e o próprio ward): fica só o esqueleto (ordem dos jobs, vocabulário e semântica de cada passo), os segredos passam como valores opacos e todo o conteúdo vive nos hooks e na `setup` do projeto; publicado como `v5`, com `v4` e `v5-beta` congeladas.

# what

Como mantenedor do `br4zz4/pipelines`, quero que o pipeline seja um esqueleto genérico, opinativo sobre o fluxo e nunca sobre o conteúdo dos hooks, para que um projeto de qualquer pessoa, em qualquer nuvem ou cluster, rode nele só escrevendo os próprios hooks.

## out of scope

- Mover o kit de platform (`platform-publish`, `platform-deploy`) para `brazza-tech/shared` e migrar o squadycode para `v5`: **Spec B**, no repo `brazza-tech/squadycode` (issue aberta pelo builder, ver `## Issues a abrir`).
- Migrar `brazza-tech/lunetamagica`, `brazza-tech/has_warranty` e `brazza-tech/site` de `@v4` para `@v5`: issue.
- Auditar acoplamento em `br4zz4/commons`, `br4zz4/ward`, `br4zz4/setup-ward` e `br4zz4/skills`: uma issue por repo.
- Apagar a tag `v5-beta`: só na Spec B, depois que o squadycode estiver na `v5`. A `v4` fica até o último consumidor migrar.
- `examples/` continuam usando gcloud, kubectl, terraform etc.: são conteúdo de hook, de propósito.
- O `record` (GitHub Deployments) e qualquer integração com o GitHub ficam: o pipeline é de GitHub Actions por definição.
- Autofix e fix-run: já removidos antes desta spec (sobram só `__pycache__` locais, fora do git).

## acceptance criteria

    Funcionalidade: esqueleto genérico

    Cenário: projeto mínimo renderiza sem nenhum acoplamento
      Dado um projeto com `.github/modules.json` mínimo, sem `.ward/` e sem a chave `secrets`
      Quando roda `python3 actions/conform/render.py --root <projeto>`
      Então os workflows gerados passam `WARD_KEY: ${{ secrets.WARD_KEY_DEFAULT }}` e `WARD_KEY_RESTRICTED: ${{ secrets.WARD_KEY_RESTRICTED }}`
      E nenhum arquivo gerado contém `brazza`, `shared`, `sentry`, `platform`, `tenant`, `vault` ou `setup-ward`

    Cenário: projeto declara os nomes dos próprios secrets
      Dado `"secrets": {"default": "WARD_KEY_SQUADYCODE", "restricted": "WARD_KEY_SQUADYCODE_RESTRICTED"}` no `modules.json`
      Quando o render roda
      Então os workflows passam `WARD_KEY: ${{ secrets.WARD_KEY_SQUADYCODE }}` e `WARD_KEY_RESTRICTED: ${{ secrets.WARD_KEY_SQUADYCODE_RESTRICTED }}`

    Cenário alternativo: chave `secrets` inválida
      Dado `"secrets": {"default": "x y"}` ou uma chave além de `default` e `restricted`
      Quando o render roda
      Então falha com erro começando por `secrets:`

    Cenário: segredo restrito só existe em produção
      Dado um Deploy (ou Promote) de um módulo
      Quando o ambiente é `staging`
      Então o env `WARD_KEY_RESTRICTED` de todo job é vazio
      E quando o ambiente é `production`, `WARD_KEY_RESTRICTED` é o secret declarado e `WARD_KEY` também está presente

    Cenário: a `setup` do projeto roda antes de todo hook
      Dado qualquer hook (checks, build, deploy, `notify`)
      Quando o `actions/step` roda
      Então `./.github/actions/setup` recebe `dir`, `module`, `side`, `environment` e `step`
      E vê `WARD_KEY` e `WARD_KEY_RESTRICTED` no env, sem o pipeline instalar ou chamar ward

    Cenário: deploy sem conhecer a stack
      Dado um módulo com `modules/<m>/platform/` e sem `runners.deployment`
      Quando o Deploy roda
      Então o job `deployment` roda no runner de `runners['*']` ou `ubuntu-24.04`
      E só o hook `ci/deploy/deployment.sh` roda nele, recebendo `TAG` (a release do Deploy, ou a anterior num Rollback)

    Cenário: notify é hook opcional
      Dado um módulo sem `ci/deploy/notify.sh`
      Quando o Deploy termina
      Então o job `notify` imprime `skipping (optional hook)` e passa
      E com o hook presente e o `verify` falhando, o hook recebe `DEPLOY_RESULT=failure`, `TAG`, `ENVIRONMENT`, `RUN_URL` e `RELEASE_URL`

    Cenário alternativo: chave removida no modules.json
      Dado `sentry` ou `tenant` no `modules.json`
      Quando o render roda
      Então falha com `'<chave>' was removed`, como já faz com `autofix` e `fix`

    Cenário: lint barra acoplamento
      Dado um workflow ou action do pipeline com `github.repository_owner`, um `uses:` fora da allowlist, um host que não seja `github.com` ou uma ferramenta de stack (`kubectl`, `crane`, `flux`, `gcloud`, `aws`, …)
      Quando roda `python3 tasks/check.py`
      Então falha nomeando arquivo, linha e regra
      E arquivos em `examples/` não são verificados

    Cenário alternativo: liberação congelada
      Dado o checkout da `main`
      Quando roda `sh tasks/release.sh v4` ou `sh tasks/release.sh v5-beta`
      Então sai com 1 e `release: <tag> is frozen; main is the v5 line`
      E `sh tasks/release.sh v5` marca o commit atual

    Cenário: macOS e Linux
      Dado o macOS (local) ou o Ubuntu (CI do `self.yml`)
      Quando rodam `python3 tasks/check.py`, `sh tasks/check_rendered.sh` e os `tests/*/run.sh` tocados
      Então passam nos dois, sem `sed -i`/`readlink -f`/`date -d` específicos de uma plataforma

# why

O `br4zz4/pipelines` é um esqueleto que qualquer projeto, de qualquer pessoa, deve poder usar: ele sugere um padrão de CI funcional e é opinativo sobre o fluxo, não sobre o conteúdo. Hoje ele carrega conhecimento de um consumidor específico:

- `actions/platform-publish` e `actions/platform-deploy` embutem Kubernetes, Flux, crane, kustomize, `registry.brazza.tech` e a convenção de tenant do `brazza-tech/platform`. Com elas o hook `deployment` do squadycode ficou vazio, rodando depois da action, e o run 52411931155 ficou 15 min parado nesse passo até o timeout.
- Nove blocos condicionam `brazza-tech/shared@v1` a `github.repository_owner == 'brazza-tech'`, e o default do runner de deploy é `brazza-deploy`.
- O `sentry-release` acopla o pipeline a um vendor; cada projeto declara o que precisa no próprio hook.
- O pipeline instala e chama o ward (`setup-ward` em todo hook) e o render lê `.ward/config.yaml`; a ferramenta de segredo é escolha do projeto.

A regra está em `AGENTS.md` (PR #140), na skill `br4zz4:ci` e no `AGENTS.md` global: tudo em `br4zz4` é genérico e não depende de nada fora dele.

# how

## seams

```
# .github/modules.json (chaves de topo)
"secrets": { "default": "<nome do secret no GitHub>", "restricted": "<nome do secret no GitHub>" }
    ausente ou parcial → default "WARD_KEY_DEFAULT", restricted "WARD_KEY_RESTRICTED"
    valor: [A-Za-z_][A-Za-z0-9_]*; outra chave ou valor inválido → RenderError "secrets: ..."
REMOVED_KEYS = ("autofix", "fix", "sentry", "tenant")   # render.py → "'<key>' was removed"

# workflows reutilizáveis (build, deploy, code, infra, warm, promote)
secrets:  WARD_KEY (opcional)            todos os jobs, como env WARD_KEY
          WARD_KEY_RESTRICTED (opcional) só jobs com environment == production, como env WARD_KEY_RESTRICTED;
                                         nos demais o env existe e é vazio
removidos: secret WARD_KEY_SHARED; inputs vault, tenant, sentry_org, sentry_project, sentry_url

# actions/step (inputs)
module, side, dir, step, environment, tag, previous-tag, diff-only
removidos: vault, key, restricted-key, scopes, export-key, sentry-release
ordem: local-cache → missing → toolchain → cache → packages → ./.github/actions/setup → hook

# ./.github/actions/setup do projeto (with:)
dir, module, side, environment, step

# hook opcional novo (infra, deploy)
ci/deploy/notify.sh   env: DEPLOY_RESULT (success|failure), TAG, ENVIRONMENT, RUN_URL, RELEASE_URL
                      ausente → "no ci/deploy/notify.sh in <dir>: skipping (optional hook)"
OPTIONAL_HOOKS = ("migrate", "rollout", "notify")   # conform.py e hook.sh

# tasks/check.py — regra de neutralidade (fora de examples/)
uses: permitido só br4zz4/pipelines/*, br4zz4/*, actions/*, ./.github/actions/setup e ALLOWED_VENDOR_ACTIONS
proibido: github.repository_owner; host literal fora de github.com; regex PLATFORM sem PLATFORM_EXEMPT
mensagem: "<arquivo>:<linha>: neutrality: <regra>"

# tasks/release.sh
release.sh v4 | v5-beta   → exit 1 "release: <tag> is frozen; main is the v5 line"
release.sh v5 [--push]    → marca o commit atual
```

Decisões fechadas na entrevista:

- **Esqueleto**: o pipeline define ordem, vocabulário e semântica de cada passo (`docs/CONTEXT.md`: **Skeleton**, **Deployment**). O `deployment` aponta o ambiente para `TAG`; como (tag OCI, revisão Cloud Run, update ECS) é do hook.
- **Segredos**: o pipeline não instala nem chama ward; repassa os dois secrets como env opaco. O projeto usa como quiser na `setup` (por exemplo `br4zz4/setup-ward@v1` com `key: ${{ env.WARD_KEY }}`). O nome padrão `WARD_KEY_DEFAULT` é só o nome do secret no GitHub; dentro do job o env é `WARD_KEY`, que o ward já aceita como fallback global.
- **Restrito opcional**: o pipeline não exige mais a chave restrita em produção (sai o `restricted vault` do preflight); só garante que ela não chega fora de produção.
- **Sem `shared`**: nada de `shared` no pipeline; quem quer o `shared` o traz na própria `setup`.
- **Sem Sentry**: sai `actions/sentry-release`, os inputs `sentry_*`, o `SENTRY_RELEASE` e a chave `sentry`.
- **Notify vira hook opcional**; a action `notify` sai. **Record fica.**
- **Versões**: a `main` passa a ser a linha `v5` (referências internas `@v5`); `v4` e `v5-beta` ficam congeladas.
- Feature flag: não se aplica. Nenhum consumidor usa a `main`: todos fixam tag (`@v4`, `@v5-beta`), e a `v5` só existe no fim do PR 6. Cada PR entra na `main` sem efeito em nenhum projeto.
- Telas: sem telas. Staging: `staging: none` (default global; o repo não declara).
- Worktrees em duas ondas (teto de 10 ativas, repo sem serviço com porta, slot só conta worktree ativa): **onda 1** = PRs 1–3 (slots 1–9); **onda 2** = PRs 4–6, abertas quando a onda 1 está na `main` (slots 1–10). A worktree do builder de cada PR ocupa o slot indicado em `### Stub (builder)`.

## PR 1 — main vira a linha v5 (branch: `feat/generic-v5-1`, base: `main`)

**Entrega:** toda referência interna `br4zz4/pipelines/...@v4` vira `@v5` (workflows, actions, render dos workflows do consumidor) e o `release.sh` recusa `v4` e `v5-beta`.
**Pronto para prod:** só troca referências e protege as tags congeladas; nenhum consumidor usa a `main`.

### Stub (builder, slot 1)
**Arquivos:** Modify `tasks/release.sh` (caso `v4|v5-beta` com `echo "release: ${TAG} is frozen; main is the v5 line" >&2; exit 1`, ainda sem efeito no resto)
**Commit:** `feat: release.sh recusa v4 e v5-beta`

### Worktree `generic-v5-1-red` (tester, slot 2)
**Cenários:** liberação congelada; projeto mínimo renderiza (parte `@v5` das referências).
**Arquivos:** `tests/release/run.sh`, `tests/render/run.sh` e os golden de `tests/render/` que contêm `@v4`, `tests/check/run.sh`
**Valida:** `sh tests/release/run.sh` falha porque `release.sh v4` ainda marca; os golden falham por `@v4`.

### Worktree `generic-v5-1-refs` (junior, slot 3)
**Arquivos:** `.github/workflows/{build,deploy,code,infra,warm,promote}.yml`, `actions/*/action.yml` com `@v4`, `actions/conform/render.py` (versão gerada nos workflows do consumidor), `tasks/check.py` (se verifica a versão das referências), `tasks/release.sh` (comentário do cabeçalho)
**Entrega:** troca mecânica `@v4` → `@v5` nas referências `br4zz4/pipelines/...`; nada de terceiros muda. Rename refactor: acima de 10 arquivos permitido.

### Ponto de encontro (builder)
**Valida:** `python3 tasks/check.py && sh tasks/check_rendered.sh && sh tests/release/run.sh && sh tests/render/run.sh && sh tests/check/run.sh`; `grep -rn "br4zz4/pipelines/[^ ]*@v4" .github actions tasks` vazio.

## PR 2 — fora `platform-publish` e `platform-deploy` (branch: `feat/generic-v5-2`, base: `feat/generic-v5-1`)

**Entrega:** removidas as duas actions, o job `platform` do `build.yml`, o step `platform` e a saída `platform` do preflight no `deploy.yml`, o default `brazza-deploy` (`deploy.yml:232`), `PLATFORM_EXEMPT` e `DEPLOY_RUNNER` do `tasks/check.py`, o passo `platform` do `self.yml` e o input/chave `tenant`.
**Pronto para prod:** a `main` sem as actions continua renderizando e passando no `self`; nenhum consumidor usa a `main`.

### Stub (builder, slot 4)
**Arquivos:** Modify `actions/conform/render.py` (`REMOVED_KEYS` ganha `tenant`)
**Commit:** `feat: tenant vira chave removida`

### Worktree `generic-v5-2-red` (tester, slot 5)
**Cenários:** deploy sem conhecer a stack; chave removida (`tenant`).
**Arquivos:** Delete `tests/platform/run.sh` (e fixtures); Modify `tests/actions/run.sh` (asserts de `platform-deploy`, L1319-1322), `tests/render/runners_by_job_props.py` (`PLATFORM_DEFAULT`), `tests/render/run.sh`, golden de `tests/render/`
**Valida:** falham porque o `deploy.yml` ainda usa `brazza-deploy` e `platform-deploy` e o render aceita `tenant`.

### Worktree `generic-v5-2-dev` (pleno, slot 6)
**Arquivos:** Delete `actions/platform-publish/*`, `actions/platform-deploy/*`; Modify `.github/workflows/build.yml`, `.github/workflows/deploy.yml`, `tasks/check.py`, `.github/workflows/self.yml`
**Entrega:** o job `deployment` roda `runs-on: fromJSON(inputs.runners).deployment || fromJSON(inputs.runners)['*'] || 'ubuntu-24.04'` e só o hook; o input `tenant` sai dos dois workflows.

### Ponto de encontro (builder)
**Valida:** `python3 tasks/check.py && sh tasks/check_rendered.sh && sh tests/actions/run.sh && sh tests/render/run.sh`; `grep -rn "platform-publish\|platform-deploy\|brazza-deploy\|registry.brazza.tech" .github actions tasks` vazio.

## PR 3 — fora `shared` por org e Sentry (branch: `feat/generic-v5-3`, base: `feat/generic-v5-2`)

**Entrega:** removidos os nove blocos `shared`/`shared key` (`build.yml` e `deploy.yml`), o secret `WARD_KEY_SHARED`, a action `sentry-release`, os inputs `sentry_*`, o input `sentry-release` e o `SENTRY_RELEASE` do `actions/step`, o passo `sentry-release` do `self.yml`; `sentry` entra em `REMOVED_KEYS`.
**Pronto para prod:** idem PR 2.

### Stub (builder, slot 7)
**Arquivos:** Modify `actions/conform/render.py` (`REMOVED_KEYS` ganha `sentry`)
**Commit:** `feat: sentry vira chave removida`

### Worktree `generic-v5-3-red` (tester, slot 8)
**Cenários:** projeto mínimo renderiza (sem `shared`/`sentry`); chave removida (`sentry`).
**Arquivos:** Delete `tests/sentry_release/run.sh`; Modify `tests/actions/run.sh` (L438-472), `tests/render/run.sh`, golden de `tests/render/`
**Valida:** falham porque ainda há `repository_owner`, `brazza-tech/shared@v1` e `sentry` no render.

### Worktree `generic-v5-3-dev` (pleno, slot 9)
**Arquivos:** Delete `actions/sentry-release/*`; Modify `.github/workflows/build.yml`, `.github/workflows/deploy.yml`, `actions/step/action.yml`, `actions/conform/render.py` (inputs `sentry_*` gerados), `.github/workflows/self.yml`
**Entrega:** nenhum `repository_owner`, `shared` ou `sentry` nos workflows e no render.

### Ponto de encontro (builder)
**Valida:** `python3 tasks/check.py && sh tasks/check_rendered.sh && sh tests/actions/run.sh && sh tests/render/run.sh`; `grep -rni "repository_owner\|brazza-tech/shared\|WARD_KEY_SHARED\|sentry" .github actions tasks` vazio.

## PR 4 — pipeline sem ward, segredos opacos (branch: `feat/generic-v5-4`, base: `feat/generic-v5-3`)

**Entrega:** o render para de ler `.ward/config.yaml`, ganha a chave `secrets` e gera `WARD_KEY`/`WARD_KEY_RESTRICTED` a partir dela; os workflows expõem os dois como env de job (restrito vazio fora de produção, inclusive no `promote.yml`); sai todo `br4zz4/setup-ward@v1` (`step`, `build`, `record`, `notify`), o input `vault` e o step `restricted vault` do preflight; o `actions/step` perde `vault`, `key`, `restricted-key`, `scopes`, `export-key` e passa `module` e `side` à `setup` do projeto.
**Pronto para prod:** idem PR 2.

### Stub (builder, slot 1)
**Arquivos:** Modify `actions/conform/render.py` (função `secret_names(registry) -> (default, restricted)` com os defaults `WARD_KEY_DEFAULT`/`WARD_KEY_RESTRICTED`, ainda não usada)
**Commit:** `feat: render lê a chave secrets`

### Worktree `generic-v5-4-red` (tester, slot 2)
**Cenários:** projeto mínimo renderiza; projeto declara os secrets; chave `secrets` inválida; restrito só em produção; `setup` roda antes de todo hook.
**Arquivos:** `tests/render/run.sh`, golden de `tests/render/`, `tests/conform/run.sh`, `tests/actions/run.sh`, `tests/promote/run.sh`
**Valida:** falham porque o render exige `.ward/config.yaml` e gera `WARD_KEY_<NS>`, e o `step` ainda usa `setup-ward`.

### Worktree `generic-v5-4-render` (pleno, slot 3)
**Arquivos:** `actions/conform/render.py`, `actions/conform/conform.py`
**Entrega:** `secrets` validada e usada em toda passagem de secret; nenhuma leitura de `.ward/`; o `conform` não exige `.ward/config.yaml`.

### Worktree `generic-v5-4-workflows` (senior, slot 4)
**Arquivos:** `actions/step/action.yml`, `.github/workflows/{build,deploy,code,infra,warm,promote}.yml`
**Entrega:** env de job `WARD_KEY: ${{ secrets.WARD_KEY }}` e `WARD_KEY_RESTRICTED: ${{ inputs.environment == 'production' && secrets.WARD_KEY_RESTRICTED || '' }}` (em `code`, `infra` e `warm`, sempre vazio); nenhum `setup-ward`; `setup` com `module` e `side`. Senior: é a fronteira que garante que o segredo restrito nunca chega fora de produção.

### Ponto de encontro (builder)
**Valida:** `python3 -m py_compile actions/*/*.py tasks/check.py && python3 tasks/check.py && sh tasks/check_rendered.sh && sh tests/render/run.sh && sh tests/conform/run.sh && sh tests/actions/run.sh && sh tests/promote/run.sh`; `grep -rn "setup-ward\|ward get\|\.ward/" .github actions tasks` vazio (fora de `detect.py`, que só protege `.ward/` de branches `agent/*`).

## PR 5 — notify vira hook opcional (branch: `feat/generic-v5-5`, base: `feat/generic-v5-4`)

**Entrega:** o job `notify` do `deploy.yml` (e do `promote.yml`, se tiver) roda `actions/step` com `step: notify`, `side: infra` e env `DEPLOY_RESULT`, `RUN_URL`, `RELEASE_URL`; `notify` entra em `OPTIONAL_HOOKS` (`conform.py`) e no caso opcional do `actions/hook/hook.sh`; sai `actions/notify/*`.
**Pronto para prod:** idem PR 2; projeto sem o hook só perde a notificação.

### Stub (builder, slot 5)
**Arquivos:** Modify `actions/conform/conform.py` (`OPTIONAL_HOOKS = ("migrate", "rollout", "notify")` e `notify` no vocabulário `infra.deploy`)
**Commit:** `feat: notify entra no vocabulário como hook opcional`

### Worktree `generic-v5-5-red` (tester, slot 6)
**Cenários:** notify é hook opcional.
**Arquivos:** `tests/conform/run.sh`, `tests/actions/run.sh`, golden de `tests/render/`
**Valida:** falham porque o `notify` ainda chama `actions/notify` com webhook.

### Worktree `generic-v5-5-dev` (pleno, slot 7)
**Arquivos:** Delete `actions/notify/*`; Modify `.github/workflows/deploy.yml`, `.github/workflows/promote.yml`, `actions/hook/hook.sh`
**Entrega:** `DEPLOY_RESULT` é `success` só com `verify` verde; o hook recebe também `TAG` e `ENVIRONMENT` como os demais.

### Ponto de encontro (builder)
**Valida:** `sh tests/conform/run.sh && sh tests/actions/run.sh && sh tests/render/run.sh && python3 tasks/check.py`; `shellcheck -S warning actions/hook/hook.sh`.

## PR 6 — lint de neutralidade, docs e tag v5 (branch: `feat/generic-v5-6`, base: `feat/generic-v5-5`)

**Entrega:** `tasks/check.py` com a regra de neutralidade por allowlist (seams), sem isenções; `docs/contract.md` reescrito como esqueleto (seção nova "Skeleton: flow, not content" com a semântica de cada passo, a passagem de segredos, a `setup` do projeto como único ponto de extensão e um exemplo de `setup` com `br4zz4/setup-ward@v1`; sai a seção "Platform — v5"; exemplos sem consumidor, `has_warranty` → `my-app`); `README.md` (labels `brazza-*` e `sentry` de exemplo trocados por genéricos, `@v4` → `@v5`); `examples/README.md` e `examples/*/setup-action.yml` mostrando a `setup` com segredos por env; depois do merge, `sh tasks/release.sh v5 --push`.
**Pronto para prod:** é o PR que publica a `v5`; os consumidores seguem nas tags congeladas até migrar.

### Stub (builder, slot 8)
**Arquivos:** Modify `tasks/check.py` (`ALLOWED_VENDOR_ACTIONS` com os vendors usados hoje — levantados com `grep -rhoE "uses: [^ ]+" .github actions | sort -u` — e a função `neutrality(path) -> list[str]`, ainda não chamada)
**Commit:** `feat: check.py ganha a regra de neutralidade`

### Worktree `generic-v5-6-red` (tester, slot 9)
**Cenários:** lint barra acoplamento; macOS e Linux.
**Arquivos:** `tests/check/run.sh` e fixtures em `tests/check/fixtures/` (workflow com `repository_owner`, `uses:` fora da allowlist, host `registry.example.com`, `kubectl` numa action, e um arquivo em `examples/` que não falha)
**Valida:** falham porque `neutrality` não é chamada.

### Worktree `generic-v5-6-dev` (pleno, slot 10)
**Arquivos:** `tasks/check.py`, `docs/contract.md`, `README.md`, `examples/README.md`, `examples/*/setup-action.yml`
**Entrega:** `neutrality` ligada no `main` do check, mensagem `<arquivo>:<linha>: neutrality: <regra>`; o texto da entrega acima nas docs, sem nenhum nome de consumidor (`grep -rni "brazza\|oporpino\|ocapitaliso\|has_warranty\|lunetamagica\|squadycode" docs/contract.md README.md examples` vazio).

### Ponto de encontro (builder)
**Valida:** `python3 tasks/check.py && sh tests/check/run.sh && sh tasks/check_rendered.sh`; depois do merge na `main` com o `self` verde: `sh tasks/release.sh v5 --push` e `git ls-remote --tags origin v5` aponta para o commit do merge.

## Issues a abrir (builder, `br4zz4:issue`, no PR 1)

1. `brazza-tech/squadycode`: "spec B: kit de platform no shared e squadycode na v5" — mover `actions/platform-{publish,deploy}` de `v5-beta` para `brazza-tech/shared` (`bin/platform-publish`, `bin/platform-deploy`), `setup` com `brazza-tech/shared@v1` e `br4zz4/setup-ward@v1`, hooks `build` e `deployment` chamando o kit, `notify.sh` e release do Sentry nos hooks, `modules.json` com `secrets` e `runners.deployment`, depois apagar a tag `v5-beta`.
2. `br4zz4/pipelines`: "migrar lunetamagica, has_warranty e site para a v5" — inclui conferir se a `v4` tem o bloco `shared` por org.
3. Uma por repo em `br4zz4/commons`, `br4zz4/ward`, `br4zz4/setup-ward`, `br4zz4/skills`: "auditoria: acoplamento fora de br4zz4".
4. Fechar `br4zz4/pipelines#141` apontando para esta spec.

## SEQUENCE

1. `feat/generic-v5-1` — main vira a linha v5
2. `feat/generic-v5-2` — fora platform-*
3. `feat/generic-v5-3` — fora shared por org e Sentry
4. `feat/generic-v5-4` — pipeline sem ward
5. `feat/generic-v5-5` — notify hook opcional
6. `feat/generic-v5-6` — lint, docs e tag v5

Merge in this order: PR 1 → PR 6 (números preenchidos pelo builder ao abrir).

# definition of done

- [x] Todo cenário de "acceptance criteria" foi validado (automatizado ou verificado com comando exato)
- [x] Testes automáticos passando — `test.diff` e lint locais verdes e CI do PR verde (a suíte completa roda só no CI, nunca local)
- [x] Toda task do "how" executada
- [x] Documentação atualizada (ou "no doc changes" declarado)
- [x] Staging: `staging: none` (default global; o repo não declara staging)
- [x] Banner `FINISHED` e linha de status como última saída (`Fechamento do turno` do `AGENTS.md` global), só com todos os itens acima marcados
- [x] Cada PR da sequência validado isoladamente (build e testes verdes sem os PRs seguintes)
- [x] Último PR liga a funcionalidade (tag `v5`) e remove código temporário (nenhuma isenção no `check.py`)
- [x] Projeto mínimo renderiza: teste em `tests/render/run.sh` sem `.ward/` e sem `secrets`, e grep dos workflows gerados sem `brazza|shared|sentry|platform|tenant|vault|setup-ward`
- [x] Projeto declara os secrets: teste em `tests/render/run.sh` com `WARD_KEY_SQUADYCODE`
- [x] Chave `secrets` inválida: teste em `tests/render/run.sh` com erro `secrets:`
- [x] Restrito só em produção: teste em `tests/actions/run.sh` e `tests/promote/run.sh` cobrindo `deploy`, `promote`, `code`, `infra` e `warm`
- [x] `setup` antes de todo hook: teste em `tests/actions/run.sh` com `module`, `side`, `WARD_KEY` e nenhum `setup-ward`
- [x] Deploy sem stack: teste em `tests/actions/run.sh` do runner padrão do `deployment` e grep `platform-publish|platform-deploy|brazza-deploy|registry.brazza.tech` vazio em `.github actions tasks`
- [x] Notify hook opcional: teste em `tests/conform/run.sh` e `tests/actions/run.sh` (ausente pula; presente recebe `DEPLOY_RESULT=failure`)
- [x] Chaves removidas: teste em `tests/render/run.sh` para `sentry` e `tenant`
- [x] Lint barra acoplamento: fixtures de `tests/check/run.sh` para `repository_owner`, `uses:` fora da allowlist, host e ferramenta de stack; `examples/` ignorado; `PLATFORM_EXEMPT` não existe
- [x] Liberação congelada: `tests/release/run.sh` cobre `v4` e `v5-beta` recusadas e `v5` aceita
- [x] macOS e Linux: `python3 tasks/check.py`, `sh tasks/check_rendered.sh` e os testes tocados passam local (macOS) e no `self` (Ubuntu)
- [x] `grep -rniE "repository_owner|brazza|oporpino|ocapitaliso|setup-ward|ward get|sentry|WARD_KEY_SHARED" .github actions tasks` vazio, exceto `REMOVED_KEYS` (`render.py:40`) e a própria regra de neutralidade em `tasks/check.py`
- [x] Tag `v5` publicada e apontando para o merge do PR 6; `v4` e `v5-beta` inalteradas (`git ls-remote --tags origin v4 v5-beta` igual ao de antes do PR 1)
- [x] PR #140 (`AGENTS.md`) mergeado
- [x] Skill `br4zz4:ci` atualizada pelo agente `skills` com o contrato final (segredos opacos, `setup` como ponto de extensão, `notify` opcional, sem ward/Sentry/platform no pipeline)
- [x] Issues de `## Issues a abrir` criadas e `#141` fechada


## evidence

- PRs na `main` de `br4zz4/pipelines`: #143, #145, #146, #147, #148, #149 (sequência), #150 (correções do review: [CRÍTICO] do `notify` sem `environment:` e [MAJOR]s), #152 (texto dos exemplos); AGENTS.md no #140.
- Review: reprovado com 1 [CRÍTICO] e [MAJOR]s, corrigido no #150, re-review APROVADO COM RESSALVAS (1 [MINOR] corrigido no #152; a sugestão sobre `environment:` do `preflight` é pré-existente e não regrediu).
- Tag `v5` → `e295655` (`git ls-remote origin 'refs/tags/v5^{}'`); `v4` = `0892412` e `v5-beta` = `f557f97`, inalteradas; `release.sh v4` e `release.sh v5-beta` saem 1 com `is frozen; main is the v5 line`.
- Na `main`: `python3 tasks/check.py` ok (7 workflows, 18 actions), `sh tasks/check_rendered.sh` ok, `shellcheck -S warning` ok, e as suítes render 291, conform 90, actions 983, promote 115, check 94, release 74, detect 38, apply_needed 23, gate 11, releases 36, resolve 39, split 68, target 78, reuse 28, warm 26, rollback 39, todas sem falha; CI do `self` verde em todos os PRs.
- Render de um projeto mínimo (só `{"modules":{"app":{}}}`, sem `.ward/`) gera `WARD_KEY: ${{ secrets.WARD_KEY_DEFAULT }}` e `WARD_KEY_RESTRICTED: ${{ secrets.WARD_KEY_RESTRICTED }}` e nenhum `brazza|shared|sentry|platform|tenant|vault|setup-ward`.
- Skill `br4zz4:ci` 3.7.0 (`66a3e5d` em `br4zz4/skills`); issues: squadycode#979 (spec B), pipelines#144 (migrar v4), commons#29, ward#56, setup-ward#3, skills#3 (auditorias), pipelines#151 (rubocop-cache e `services`); #141 e #142 fechadas.

## documentation

- `docs/CONTEXT.md`: **Skeleton** e **Deployment** adicionados e a seção Platform (Tenant, Platform manifests) removida com esta spec; no PR 4, **Default vault**, **Restricted vault** e **Ward scope** passam a descrever o projeto (o pipeline só repassa `WARD_KEY`/`WARD_KEY_RESTRICTED`); no PR 3, a seção Sentry sai.
- `docs/contract.md`, `README.md`, `examples/README.md`: PR 6.
- `AGENTS.md`: PR #140.
- Skill `br4zz4:ci` (repo `br4zz4/skills`): agente `skills`, depois do PR 6.
