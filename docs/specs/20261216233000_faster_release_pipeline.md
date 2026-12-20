---
title: Pipeline de release mais rápido (reuse por faixa, warm enxuto, buildkit e zot)
status: done
created: 2026-12-16
updated: 2026-12-20
owner: "@oporpino"
certainty: high
---

# Pipeline de release mais rápido

> **TLDR**: cortar o caminho merge → produção de ~35 min para ~12 min. O reuse passa a valer para releases com commits de docs, o warm vira um job por módulo que só roda quando a chave do cache falta (com `check/main` no fim), a imagem é construída num `buildkitd` persistente e publicada no zot do cluster, e o deploy dispara o Flux na hora em vez de esperar o polling.

# what

Como mantenedor de um projeto que usa `br4zz4/pipelines` (hoje o `lucid-team-intelligence`), quero que um merge chegue a produção em poucos minutos, sem rodar de novo o que o PR já provou e sem refazer imagem e cache do zero a cada job, para ter feedback rápido e releases baratos.

## out of scope

- Acelerar a suíte de testes do `lucid` (issues brazza-tech/lucid-team-intelligence#282 e #283).
- Avisos do precompile de assets do `lucid` (#285).
- O `lucid` ganhar um hook `run/deps` próprio para o warm. Sem ele, o warm usa o lint como hoje. O builder abre uma issue no `lucid`.
- Renovate no `platform`. As versões do `images/ci-runner/mise.toml` são atualizadas à mão.
- TLS mútuo no `buildkitd`. O acesso fica restrito por NetworkPolicy ao namespace dos runners.
- Cópia das imagens de release no GHCR. O zot passa a ser o único registry de release do `lucid` (decisão do dono). Se o cluster for recriado, as imagens se perdem e o próximo release reconstrói a partir da tag.
- Mudar o `pr.yml`, o `build.yml` e o `promote.yml` além do que está descrito abaixo.

## acceptance criteria

    Cenário: release com um PR e commits de docs reaproveita o PR
      Dado que entre a release core.N e a tag build/core.N+1 há o merge do PR #10 (verde em lint, audit e test, com o mesmo conteúdo) e um commit direto na main que só muda docs/
      Quando o build da tag roda
      Então o target emite reuse=true
      E o job "build / reuse / code" diz que o PR #10 provou lint, audit e test
      E "build / code / lint", "audit" e "test" ficam skipped

    Cenário: release com dois PRs verdes reaproveita os dois
      Dado que a faixa da release tem os merges dos PRs #10 e #11, ambos verdes e com o mesmo conteúdo
      Quando o build da tag roda
      Então lint, audit e test ficam skipped

    Cenário alternativo: commit que toca o código do módulo sem PR
      Dado que a faixa tem um commit direto na main que muda modules/core/code/
      Quando o build da tag roda
      Então reuse do lado code é false e a razão cita esse commit
      E lint, audit e test rodam

    Cenário alternativo: PR vermelho ou com outro conteúdo
      Dado que um dos PRs da faixa não está verde em test, ou testou conteúdo diferente do que entrou
      Quando o build da tag roda
      Então test roda

    Cenário alternativo: erro na API do GitHub
      Dado que a API falha durante o reuse
      Quando o build da tag roda
      Então reuse é false e todas as verificações rodam

    Cenário alternativo: lado infra
      Dado que a faixa só tem commits que não tocam modules/core/infra/
      Quando o build da tag roda
      Então validate e plan ficam skipped pelo mesmo critério

    Cenário: merge sem mudança de lock não ocupa runner com warm
      Dado que o cache "core-code-<hash>" já existe no escopo da main
      Quando um merge entra na main
      Então o job "warm / core" fica skipped sem pegar runner
      E "build / split" roda logo depois do detect
      E "check/main" fica verde

    Cenário: merge que muda o Gemfile.lock aquece antes da tag
      Dado que o merge muda modules/core/code/Gemfile.lock
      Quando a main roda
      Então "warm / core" roda e grava o cache no escopo da main
      E "build / split" só começa depois que "warm / core" termina
      E o build da tag restaura o cache com cache-hit

    Cenário alternativo: warm falha
      Dado que "warm / core" falha
      Quando a main roda
      Então "build / split" roda mesmo assim
      E "check/main" fica vermelho apontando o warm

    Cenário alternativo: projeto com cache local
      Dado um modules.json com "cache": "local" no módulo
      Quando o render gera o main.yml
      Então não existe job "warm / <módulo>" para esse módulo

    Cenário: grafo do main legível
      Dado o main.yml gerado
      Então os jobs aparecem como "conform", "detect", "warm / core", "build / split" e "check/main"
      E não há matriz nem jobs skipped de audit e test dentro do warm
      E "check/main" depende de todos os outros e falha se algum falhou ou foi cancelado

    Cenário: timeouts do deploy
      Dado o deploy.yml
      Então verify tem timeout de 15 min e preflight, apply, deployment, migrate e rollout têm 10 min
      E um projeto pode subir cada limite por input

    Cenário: toolchain já presente na imagem do runner
      Dado que o runner tem ruby 3.4.13 e node 24 instalados pelo mise da imagem
      Quando um job roda actions/step em modules/core/code
      Então o restore do cache do mise é pulado e o passo toolchain leva menos de 3 s

    Cenário alternativo: ferramenta ausente na imagem
      Dado que o mise.toml do projeto pede uma versão que a imagem não tem
      Quando o job roda
      Então o mise restaura o cache e instala, como hoje

    Cenário: imagem no buildkitd persistente
      Dado BUILDKIT_HOST definido e o buildkitd respondendo
      Quando o commons build-image roda com --cache-ref
      Então usa um builder com driver remote apontando para BUILDKIT_HOST
      E não passa --cache-from nem --cache-to de registry
      E não cria builder docker-container

    Cenário alternativo: buildkitd fora do ar
      Dado BUILDKIT_HOST definido e o buildkitd sem resposta em 10 s
      Quando o build-image roda
      Então imprime um aviso e usa o caminho atual (docker-container com cache de registry)

    Cenário alternativo: sem BUILDKIT_HOST (máquina local, macOS ou Linux)
      Dado BUILDKIT_HOST vazio
      Quando o build-image roda
      Então o comportamento é idêntico ao de hoje

    Cenário: runners enxergam o buildkitd
      Dado os pods dos scale sets brazza-small, brazza-medium e brazza-large
      Então todos têm BUILDKIT_HOST=tcp://buildkitd.ci-buildkit.svc.cluster.local:1234
      E a NetworkPolicy do buildkitd só aceita tráfego do namespace dos runners

    Cenário: retenção do zot protege produção
      Dado o repositório lucid-team-intelligence no zot
      Então as tags production e staging nunca são apagadas
      E as 20 tags de release mais recentes são mantidas
      E os demais repositórios (previews) seguem com 5

    Cenário: produção lê do zot
      Dado o cutover feito
      Então o ImageRepository do Flux aponta para registry.brazza.tech/lucid-team-intelligence
      E o pod de produção puxa de registry.brazza.tech com o usuário pull

    Cenário: deploy dispara o Flux
      Dado um deploy de produção do lucid
      Quando o deployment marca a tag production no zot e chama o Receiver
      Então o verify vê a release nova em até 120 s

    Cenário alternativo: token inválido no Receiver
      Dado uma chamada ao Receiver com token errado
      Então o Flux responde erro e não reconcilia nada

    Cenário alternativo: Receiver indisponível
      Dado que a chamada ao Receiver falha
      Quando o deployment roda
      Então imprime um aviso e não falha; o verify espera o polling como hoje

    Cenário: cutover sem derrubar produção
      Dado a imagem atual de production no GHCR
      Quando o cutover roda
      Então a mesma imagem (mesmo digest) existe no zot com a tag production antes do Flux trocar de registry
      E team.brazza.tech/release continua respondendo durante a troca

# why

Medido em 2026-12-17 (runs 49948801242 e 49951960256 do lucid): um merge leva ~35 min até produção.

- O build da tag rodou a suíte inteira de novo (545 s) mesmo com o PR #277 verde. O `actions/target/target.py:110` só libera o reuse quando a release anterior está exatamente um commit first-parent atrás, e um commit de docs direto na main (`b719056`) derrubou isso. Qualquer commit de docs ou de spec na main desliga o reuse.
- O job de imagem gastou 15 s subindo BuildKit, 96 s recomprimindo layers e 44 s exportando cache e imagem para o GHCR pela internet.
- O verify esperou 2 a 4 min porque o Flux só percebe a tag nova por polling (ImageRepository 1 min, automação 1 min, git 1 min, Kustomization 5 min).
- O warm atual roda lint numa matriz (`build / warm / lint (core, modules/core/code, 10) / lint`), mostra audit e test como jobs skipped, roda em todo merge mesmo quando a chave do cache já existe e corre em paralelo com o split, então o build da tag não aproveita o que ele grava.
- Cada job restaura o cache do mise (~21 s) porque a imagem do runner tem ruby 3.4.7 e o lucid usa 3.4.13.

# how

## seams

```text
# pipelines — actions/target (saídas, env REF_NAME)
target.py → GITHUB_OUTPUT: module, tag, code_dir, infra_dir, services, code, infra, reuse, base
  reuse = "true" quando existe release anterior ancestral de HEAD (antes: só com 1 commit first-parent)
  base  = nome da release anterior ("" sem release)

# pipelines — actions/reuse (inputs novos: base, side_dir)
reuse.py env: TOKEN REPOSITORY SHA MODULE STEPS CHECK_PREFIX BASE SIDE_DIR
  decide() -> ({step: bool}, reason)
  Para cada commit first-parent em BASE..SHA (via GET /repos/{r}/compare/{BASE}...{SHA}):
    - commit que não toca SIDE_DIR/            → ignorado
    - commit que toca SIDE_DIR/ e veio de PR mergeado verde em todos os STEPS
      com o mesmo conteúdo (blobs do commit == blobs do PR)  → provado
    - qualquer outro caso                       → todos os steps false, reason cita o sha
  BASE vazio → comportamento atual (só o commit SHA)
  Erro de API → todos false

# pipelines — actions/conform/render.py
render_main(project, ref) gera, nesta ordem:
  conform, detect (+ um step "cache-<m>" por módulo com warm), warm-<m> (name: "warm / <m>"),
  split (needs: conform, detect, warm-*; if: !cancelled() && conform e detect com success),
  check-main (name: "check/main", if: !cancelled(), needs: todos, uses actions/gate)
  step "cache-<m>": actions/cache/restore@v5 lookup-only, key igual à do actions/step:
    <m>-code-${{ hashFiles('<dir>/mise.toml', '<dir>/**/*.lock', '<dir>/**/go.sum') }}
  detect.outputs.warm_<m> = steps.cache-<m>.outputs.cache-hit != 'true' && changes.<m>.code
  modules.json: módulo com "cache": "local" não gera step cache-<m> nem job warm-<m>

# pipelines — .github/workflows/warm.yml (reescrito; um módulo por chamada)
inputs: module, code_dir, vault, timeout_minutes, runner_small, runner_mid, runner_large, runner_production
jobs: um único job "deps" que roda actions/step com step: deps

# pipelines — actions/hook/hook.sh
STEP=deps (contexto checks, opcional): roda run/deps se existir; senão run/lint; senão ci/checks/lint.sh

# pipelines — .github/workflows/deploy.yml (inputs novos, number)
timeout_verify (default 15), timeout_steps (default 10) → preflight, apply, deployment, migrate, rollout

# pipelines — actions/step/action.yml
toolchain: cache do mise só quando `mise ls --missing` (no inputs.dir) lista algo

# commons — lib/image.sh
BUILDKIT_HOST definido e `docker buildx inspect --bootstrap` do builder remoto ok em ≤10 s
  → docker buildx build --builder commons-remote (sem --cache-from/--cache-to)
BUILDKIT_HOST vazio ou sem resposta → caminho atual; sem resposta imprime "[commons] buildkitd indisponível em $BUILDKIT_HOST; usando builder local"

# platform
gitops/apps/ci-buildkit/: Namespace ci-buildkit, StatefulSet buildkitd (porta 1234, PVC 50Gi hcloud-volumes, pool apps),
  Service buildkitd, NetworkPolicy (ingress só do namespace dos runners)
runners: env BUILDKIT_HOST=tcp://buildkitd.ci-buildkit.svc.cluster.local:1234 nos três scale sets
images/ci-runner/mise.toml: ferramentas pré-instaladas (ruby 3.4.13, ruby 3.4.7, node 24, terraform 1.14.7, crane 0.22.1)
zot: retention com keepTags { patterns: ["^production$", "^staging$"] } e mostRecentlyPushedCount 20 para lucid-team-intelligence; 5 para o resto; PVC 30Gi
flux: ImageRepository lucid → registry.brazza.tech/lucid-team-intelligence (secret zot-pull)
  Receiver "lucid-deploy" (type generic, token em Secret) → ImageRepository lucid
  Receiver "platform-push" (type github, push) → GitRepository platform
  Ingress público flux-webhook.brazza.tech → notification-controller

# lucid
modules/core/code/ci/checks/build.sh: IMAGE default registry.brazza.tech/lucid-team-intelligence, login com REGISTRY_USER/REGISTRY_TOKEN
modules/core/infra/ci/deploy/deployment.sh: crane tag no zot e POST no Receiver (FLUX_RECEIVER_URL, FLUX_RECEIVER_TOKEN); falha no POST só avisa
```

Feature flag: não. O reuse e o warm são mudanças de CI sem tela. O buildkitd e o zot têm fallback automático (sem `BUILDKIT_HOST` ou com o builder fora o caminho é o atual). O cutover do registry é coordenado (PR 7 e PR 8).

Telas: sem telas. `pipelines`, `commons` e `platform` declaram staging próprio ou nenhum; o `lucid` tem `staging: none`. A validação de produção é o verify do deploy e o tempo medido no DoD.

Execução em ondas (teto de 10 worktrees ativas). Nenhum repo tem serviço com porta nos testes destes PRs, então os slots são n/a e o teto conta worktrees:

- Onda 1: PRs 1, 2 e 3 (pipelines), 9 worktrees.
- Onda 2: PRs 4, 5 (platform) e 6 (commons), 9 worktrees.
- Onda 3: PRs 7 (platform) e 8 (lucid), 6 worktrees. O builder mergeia o 7 e o 8 em sequência no mesmo turno, com deploys do lucid congelados entre os dois.

## PR 1 — reuse pela faixa da release (repo: br4zz4/pipelines, branch: `perf/release-1-reuse`, base: `main`)

**Entrega:** o target libera o reuse sempre que há release anterior e passa a base; o reuse avalia cada commit first-parent da faixa.
**Pronto para prod:** com `base` vazio o reuse se comporta como hoje; qualquer dúvida responde false e as verificações rodam.

### Stub (builder)
**Arquivos:** Modify `actions/target/target.py` (saída `base`), `actions/reuse/action.yml` (inputs `base`, `side_dir`), `actions/reuse/reuse.py` (assinatura de `decide()` lendo `BASE`/`SIDE_DIR`), `.github/workflows/build.yml` (passa `base: ${{ inputs.base }}` e `side_dir`; input `base` novo), `actions/conform/render.py` (o build.yml gerado passa `base: ${{ needs.target.outputs.base }}`)
**Commit:** `chore: stub do reuse por faixa`

### Worktree `release-1-red` (tester)
**Cenários:** release com PR e docs; dois PRs verdes; commit no código sem PR; PR vermelho ou com outro conteúdo; erro de API; lado infra.
**Arquivos:** `tests/target/run.sh` (reuse=true com faixa de 2+ commits, `base` emitido), `tests/reuse/run.sh` (novo: `reuse.py` contra um servidor HTTP fake em python que responde compare, commits/{sha}/pulls, pulls/{n}/files e check-runs), `tests/render/props.py` (build.yml passa `base`), `tests/render/fixtures/**/expected/build.yml` (fixtures esperadas com `base`)
**Valida:** `sh tests/target/run.sh && sh tests/reuse/run.sh && sh tests/render/run.sh` falham pelos comportamentos ausentes.

### Worktree `release-1-reuse` (pleno)
**Arquivos:** `actions/reuse/reuse.py`, `actions/reuse/action.yml`
**Entrega:** `decide()` com a regra da faixa (seams). Usa `API` vindo de env `GITHUB_API_URL` (default `https://api.github.com`) para o teste apontar o fake.

### Worktree `release-1-target` (junior)
**Arquivos:** `actions/target/target.py`, `.github/workflows/build.yml`, `actions/conform/render.py`
**Entrega:** remove `single_step`, emite `base`, o build.yml repassa `base` e `side_dir` (`code_dir`/`infra_dir`) para cada `reuse`.

### Ponto de encontro (builder)
Adiciona `sh tests/reuse/run.sh` ao `.github/workflows/self.yml`. Atualiza `docs/contract.md` (regra do reuse).
**Valida:** `sh tests/target/run.sh && sh tests/reuse/run.sh && sh tests/render/run.sh && sh tests/actions/run.sh`

## PR 2 — main com warm por módulo e check/main (repo: br4zz4/pipelines, branch: `perf/release-2-main`, base: `perf/release-1-reuse`)

**Entrega:** o main.yml gerado ganha lookup da chave no detect, um job `warm / <módulo>` normal, split depois do warm e `check/main` no fim. A matriz e o `actions/warm` saem.
**Pronto para prod:** projetos re-renderizam pelo `conform`; sem mudança de lock o warm é skipped e o split roda como hoje.

### Stub (builder)
**Arquivos:** Modify `actions/conform/render.py` (funções `cache_lookup_steps`, `warm_jobs`, `check_main_job` vazias ligadas em `render_main`), `.github/workflows/warm.yml` (inputs novos, job `deps`), `actions/hook/hook.sh` (STEP=deps reconhecido, sai 0)
**Commit:** `chore: stub do warm por módulo`

### Worktree `release-2-red` (tester)
**Cenários:** merge sem mudança de lock; merge que muda o Gemfile.lock (ordem split após warm); warm falha (split roda, check/main vermelho); cache local; grafo legível.
**Arquivos:** `tests/render/props.py` (jobs, nomes, needs, ifs, ausência de matriz, `check/main`), `tests/render/fixtures/**` (caso com `"cache": "local"`), `tests/warm/run.sh` (reescrito: hook com STEP=deps usa run/deps, cai para run/lint, depois ci/checks/lint.sh), `tests/actions/run.sh` (STEP=deps no vocabulário)
**Valida:** `sh tests/render/run.sh && sh tests/warm/run.sh && sh tests/actions/run.sh` falham.

### Worktree `release-2-render` (pleno)
**Arquivos:** `actions/conform/render.py`, `tasks/check.py` (aceita `cache: local` e o nome `check/main`)
**Entrega:** render do main conforme os seams; a chave do lookup é montada pela mesma expressão do `actions/step/action.yml:92`.

### Worktree `release-2-warm` (junior)
**Arquivos:** `.github/workflows/warm.yml`, `actions/hook/hook.sh`, delete `actions/warm/action.yml` e `actions/warm/plan.py`
**Entrega:** warm.yml com um job `deps` (name `deps`) chamando `actions/step` com `step: deps`; hook com STEP=deps opcional e fallback para lint.

### Ponto de encontro (builder)
Atualiza `README.md` e `docs/contract.md` (o que é o warm, `deps`, `cache: local`, `check/main`). Abre issue no lucid: "chore: add run/deps for the warm job".
**Valida:** `sh tests/render/run.sh && sh tests/warm/run.sh && sh tests/actions/run.sh && sh tests/check/run.sh`

## PR 3 — timeouts do deploy e toolchain sem restore inútil (repo: br4zz4/pipelines, branch: `perf/release-3-deploy`, base: `perf/release-2-main`)

**Entrega:** timeouts menores e configuráveis no deploy; o `actions/step` só restaura o cache do mise quando falta ferramenta.
**Pronto para prod:** defaults dentro do que os deploys medidos usam (verify 266 s no pior caso); runner sem as ferramentas continua com o cache.

### Stub (builder)
**Arquivos:** Modify `.github/workflows/deploy.yml` (inputs `timeout_verify`, `timeout_steps`), `actions/step/action.yml` (step `missing` antes do toolchain, saída `any`)
**Commit:** `chore: stub de timeouts e toolchain`

### Worktree `release-3-red` (tester)
**Cenários:** timeouts do deploy; toolchain presente; ferramenta ausente.
**Arquivos:** `tests/render/props.py` (deploy.yml: timeouts por input com defaults 15/10), `tests/actions/run.sh` (script do step `missing` com mise fake no PATH: lista vazia → any=false; com item → any=true)
**Valida:** `sh tests/render/run.sh && sh tests/actions/run.sh` falham.

### Worktree `release-3-deploy` (junior)
**Arquivos:** `.github/workflows/deploy.yml`
**Entrega:** `timeout-minutes: ${{ inputs.timeout_verify }}` no verify e `${{ inputs.timeout_steps }}` em preflight, apply, deployment, migrate e rollout.

### Worktree `release-3-toolchain` (pleno)
**Arquivos:** `actions/step/action.yml`, `actions/step/missing.sh` (novo)
**Entrega:** `missing.sh` roda `mise ls --missing --json` em `inputs.dir` e escreve `any=true|false`; o `jdx/mise-action` recebe `cache: ${{ local-cache != 'true' && missing.any == 'true' }}`.

### Ponto de encontro (builder)
**Valida:** `sh tests/render/run.sh && sh tests/actions/run.sh`. Depois do merge dos PRs 1 a 3: move a tag `v3` (fluxo de release do repo) e re-renderiza o lucid (`conform` em modo fix) num PR do lucid junto com o PR 8, ou antes dele se a onda 3 atrasar.

## PR 4 — toolchain na imagem do runner (repo: brazza-tech/platform, branch: `perf/release-4-toolchain`, base: `main`)

**Entrega:** a imagem `ci-runner` pré-instala as versões do `images/ci-runner/mise.toml`.
**Pronto para prod:** só adiciona ferramentas; nada muda para quem não usa essas versões.

### Stub (builder)
**Arquivos:** Create `images/ci-runner/mise.toml` (ruby 3.4.7)
**Commit:** `chore: mise.toml da imagem ci-runner`

### Worktree `release-4-red` (tester)
**Cenários:** toolchain presente.
**Arquivos:** `test/ci_runner_image.bats` (novo: o Dockerfile copia `mise.toml` e roda `mise install`; o `mise.toml` tem ruby 3.4.13, ruby 3.4.7, node 24, terraform 1.14.7, crane 0.22.1)
**Valida:** `bats test/ci_runner_image.bats` falha.

### Worktree `release-4-image` (junior)
**Arquivos:** `images/ci-runner/Dockerfile`, `images/ci-runner/mise.toml`
**Entrega:** troca o `mise use -g ruby@3.4.7 terraform@1.14.7` por `COPY mise.toml` + `mise install` + `mise reshim`, mantendo `MISE_DATA_DIR=/opt/mise`.

### Ponto de encontro (builder)
**Valida:** `bats test/ci_runner_image.bats && make check.shell`; após merge, o workflow `ci-runner-image.yml` publica `ci-runner:latest` verde.

## PR 5 — buildkitd persistente (repo: brazza-tech/platform, branch: `perf/release-5-buildkitd`, base: `perf/release-4-toolchain`)

**Entrega:** `buildkitd` no cluster e `BUILDKIT_HOST` nos runners.
**Pronto para prod:** sem o PR 6 nada usa o `BUILDKIT_HOST`; com o PR 6 o fallback cobre o builder fora do ar.

### Stub (builder)
**Arquivos:** Create `gitops/apps/ci-buildkit/kustomization.yaml` (vazio com os recursos listados), registra em `gitops/apps/kustomization.yaml` (ou o agregador de apps existente)
**Commit:** `chore: stub do ci-buildkit`

### Worktree `release-5-red` (tester)
**Cenários:** runners enxergam o buildkitd.
**Arquivos:** `test/ci_buildkit.bats` (novo: manifests renderizam; StatefulSet com PVC 50Gi `hcloud-volumes` e nodeSelector `brazza.tech/pool: apps`; Service na 1234; NetworkPolicy só do namespace dos runners), `test/runners.bats` (os três scale sets com `BUILDKIT_HOST`)
**Valida:** `bats test/ci_buildkit.bats test/runners.bats` falham.

### Worktree `release-5-buildkit` (senior)
**Arquivos:** `gitops/apps/ci-buildkit/namespace.yaml`, `statefulset.yaml`, `service.yaml`, `network-policy.yaml`, `kustomization.yaml`
**Entrega:** `moby/buildkit` fixado por digest, `--addr tcp://0.0.0.0:1234`, GC de cache em 40 GB (`buildkitd.toml` por ConfigMap no mesmo kustomization), privilegiado como o dind atual.

### Worktree `release-5-runners` (junior)
**Arquivos:** `gitops/apps/ci-runners/values-brazza-small.yaml`, `values-brazza-medium.yaml`, `values-brazza-large.yaml`, `scale-sets.yaml`, `network-policy.yaml` (egress para ci-buildkit:1234)
**Entrega:** env `BUILDKIT_HOST` no container do runner dos três scale sets.

### Ponto de encontro (builder)
**Valida:** `bats test/ci_buildkit.bats test/runners.bats && make check.gitops`; após o Flux aplicar, `kubectl -n ci-buildkit rollout status statefulset/buildkitd`.

## PR 6 — build-image com builder remoto (repo: br4zz4/commons, branch: `perf/release-6-remote`, base: `main`)

**Entrega:** `commons build-image` usa o `buildkitd` remoto quando há `BUILDKIT_HOST`.
**Pronto para prod:** sem a variável (máquinas locais e runners antes do PR 5) o caminho é o atual.

### Stub (builder)
**Arquivos:** Modify `lib/image.sh` (função `commons_image_remote_builder` que retorna 1)
**Commit:** `chore: stub do builder remoto`

### Worktree `release-6-red` (tester)
**Cenários:** imagem no buildkitd persistente; buildkitd fora do ar; sem BUILDKIT_HOST.
**Arquivos:** caso novo no harness `tests/run.sh` com `docker` fake no PATH registrando os argumentos (inspect ok, inspect com timeout, variável vazia)
**Valida:** `sh tests/run.sh` falha nos três casos.

### Worktree `release-6-image` (pleno)
**Arquivos:** `lib/image.sh`
**Entrega:** `commons_image_remote_builder`: cria `commons-remote` com `docker buildx create --name commons-remote --driver remote "$BUILDKIT_HOST"` se não existir e testa com `timeout 10 docker buildx inspect --bootstrap commons-remote`; ok → build sem flags de cache; falha → aviso e caminho atual. `timeout` disponível em Linux; no macOS sem `timeout` a variável fica vazia na prática e o caminho é o atual.

### Ponto de encontro (builder)
**Valida:** `sh tests/run.sh`; push na main do commons (os projetos pegam pelo submódulo).

## PR 7 — zot como registry de release e Flux disparado (repo: brazza-tech/platform, branch: `perf/release-7-zot`, base: `perf/release-5-buildkitd`)

**Entrega:** retenção segura, PVC maior, Flux lendo do zot, Receivers e ingress. Merge coordenado com o PR 8.
**Pronto para prod:** antes do merge, o builder copia a imagem atual de production para o zot (cutover abaixo), então o Flux encontra o mesmo digest.

### Stub (builder)
**Arquivos:** Create `gitops/clusters/platform/receivers.yaml` (vazio)
**Commit:** `chore: stub dos receivers`

### Worktree `release-7-red` (tester)
**Cenários:** retenção protege produção; produção lê do zot; token inválido no Receiver.
**Arquivos:** `test/up_check_zot.bats` (retention com patterns production/staging, 20 para lucid-team-intelligence, 5 para o resto; PVC 30Gi), `test/flux_stage.bats` (ImageRepository no zot com `zot-pull`; dois Receivers com secretRef; Ingress `flux-webhook.brazza.tech`), `test/manifests.bats` (server.yaml do lucid aponta para registry.brazza.tech com imagePullSecret)
**Valida:** `bats test/up_check_zot.bats test/flux_stage.bats test/manifests.bats` falham.

### Worktree `release-7-zot` (pleno)
**Arquivos:** `gitops/infrastructure/zot/configmap.yaml`, `gitops/infrastructure/zot/pvc.yaml`
**Entrega:** duas policies de retenção (lucid-team-intelligence com patterns + 20; `**` com 5); PVC 30Gi.

### Worktree `release-7-flux` (senior)
**Arquivos:** `gitops/clusters/platform/image-automation.yaml`, `gitops/clusters/platform/receivers.yaml`, `gitops/apps/lucid/base/server.yaml`, `infra/dns.tf`
**Entrega:** ImageRepository no zot; Receivers `lucid-deploy` (generic) e `platform-push` (github); Ingress público com TLS do cert-manager para o notification-controller; DNS `flux-webhook.brazza.tech`; imagem do server no zot com `imagePullSecrets` do usuário pull. Tokens dos Receivers vêm do gerador de secrets do platform.

### Ponto de encontro (builder) e cutover
1. `crane copy ghcr.io/brazza-tech/lucid-team-intelligence:production registry.brazza.tech/lucid-team-intelligence:production` e o mesmo para a última tag de release; confere digest igual.
2. Grava no ward do lucid: `REGISTRY_USER`/`REGISTRY_TOKEN` (usuário ci do zot) em `secrets.core.code.staging` e `secrets.core.infra.production`, e `FLUX_RECEIVER_URL`/`FLUX_RECEIVER_TOKEN` em `secrets.core.infra.production`.
3. Configura o webhook de push do repo platform no GitHub para o Receiver `platform-push`.
4. Congela deploys do lucid (nenhum `build/*` novo) e mergeia o PR 7; espera o Flux aplicar e `curl https://team.brazza.tech/release` responder a release atual.
5. Mergeia o PR 8 logo em seguida e libera os deploys.
**Valida:** `bats test/up_check_zot.bats test/flux_stage.bats test/manifests.bats && make check.gitops check.infra`

## PR 8 — lucid publica e implanta pelo zot (repo: brazza-tech/lucid-team-intelligence, branch: `perf/release-8-zot`, base: `main`)

**Entrega:** build e deploy do core usam o zot e avisam o Flux; `.commons` atualizado com o PR 6; workflows re-renderizados com os PRs 1 a 3.
**Pronto para prod:** só entra depois do PR 7 (ordem do cutover).

### Stub (builder)
**Arquivos:** bump do submódulo `.commons`; `conform` em modo fix (workflows gerados)
**Commit:** `chore: commons e workflows atualizados`

### Worktree `release-8-red` (tester)
**Cenários:** deploy dispara o Flux; Receiver indisponível; produção lê do zot (lado lucid).
**Arquivos:** `modules/core/infra/ci/deploy/deployment.test.sh` (novo: `crane` e `curl` fakes no PATH; tag no zot; POST no Receiver com o token; POST falhando só avisa e sai 0), `modules/core/code/ci/checks/build.test.sh` (novo: IMAGE default no zot e login com REGISTRY_*)
**Valida:** os dois scripts falham.

### Worktree `release-8-hooks` (pleno)
**Arquivos:** `modules/core/code/ci/checks/build.sh`, `modules/core/infra/ci/deploy/deployment.sh`, `.github/actions/setup/action.yml` (texto do registry)
**Entrega:** conforme os seams; o `--cache-ref` continua passado (o commons ignora o cache de registry quando o builder remoto responde).

### Ponto de encontro (builder)
**Valida:** `sh modules/core/infra/ci/deploy/deployment.test.sh && sh modules/core/code/ci/checks/build.test.sh && cd modules/core/code && ./run/lint`; CI do PR verde; primeiro release depois do cutover medido (ver DoD).

## SEQUENCE

1. pipelines PR 1 — reuse pela faixa
2. pipelines PR 2 — main com warm por módulo e check/main
3. pipelines PR 3 — timeouts e toolchain
4. platform PR 4 — toolchain na imagem do runner
5. platform PR 5 — buildkitd
6. commons PR 6 — builder remoto
7. platform PR 7 — zot e Flux (cutover)
8. lucid PR 8 — build e deploy pelo zot

Merge in this order: 1 2 3 4 5 6 7 8

# definition of done

- [x] Todo cenário de "acceptance criteria" foi validado (automatizado ou verificado com comando exato) — evidência: cenários cobertos por testes em cada PR (tests/target, tests/reuse, tests/render, tests/warm, tests/actions, commons tests/run.sh, bats do platform) e medidos no release core.2026-12-20.003 do lucid
- [x] Testes automáticos passando — `test.diff` e lint locais verdes e CI do PR verde (a suíte completa roda só no CI, nunca local) — evidência: CI verde em todos os PRs antes do merge: pipelines #104 #105 #106 #120, platform #101 #103 #107 #131 #134 #136 #139, commons #27, lucid #299 #301 #302
- [x] Toda task do "how" executada — evidência: PRs 1 a 8 mergeados; desvios na seção abaixo
- [x] Documentação atualizada (`README.md` e `docs/contract.md` do pipelines) — evidência: pipelines README.md e docs/contract.md (#104, #120); platform README.md (#139)
- [x] Staging: `staging: none` nos repos tocados ou ping feito onde declarado; sem telas — evidência: sem staging declarado nos repos tocados (staging: none); sem telas
- [x] Cada PR da sequência validado isoladamente (build e testes verdes sem os PRs seguintes) — evidência: cada PR foi mergeado com CI verde; 7 e 8 foram coordenados por exigirem o cutover, na ordem platform → lucid
- [x] Último PR liga a funcionalidade e remove código temporário (o PR 2 remove `actions/warm`; nenhum código temporário sobra) — evidência: actions/warm removido no PR 2; nenhum código temporário
- [x] Reuse: `tests/target/run.sh` e `tests/reuse/run.sh` cobrem docs na faixa, dois PRs, commit sem PR, PR vermelho/outro conteúdo, erro de API e lado infra — evidência: sh tests/target/run.sh (78) e sh tests/reuse/run.sh (28) verdes
- [x] Reuse em produção: o primeiro build do lucid depois do PR 8 com commit de docs na faixa mostra `build / code / test` skipped — evidência: build core.2026-12-20.003: reuse=true (code e infra), build / code / lint, audit e test skipped; faixa com PRs #299, #301, #302 e commits de merge
- [x] Warm: `tests/render/run.sh` prova lookup no detect, `warm / core` com if, split depois do warm com `!cancelled()`, `check/main` agregando tudo e ausência do warm com `"cache": "local"` — evidência: sh tests/render/run.sh passed=298 failed=0
- [x] Warm: `tests/warm/run.sh` prova STEP=deps com run/deps, fallback run/lint e ci/checks/lint.sh — evidência: sh tests/warm/run.sh 26 passed
- [x] Main do lucid: um merge sem lock mostra `warm / core` skipped e `check/main` verde; issue "add run/deps" aberta no lucid — evidência: run 50581129653 do main: warm / core skipped, check/main success; issue #303 aberta no lucid
- [x] Deploy: `tests/render/run.sh` prova verify 15 min e demais 10 min por input — evidência: verificado em tests/actions/run.sh (o deploy.yml é estático, não passa pelo render): verify 15 min via timeout_verify e apply, deployment, migrate e rollout 10 min via timeout_steps; o preflight ficou em 15 min (ver desvios)
- [x] Toolchain: `tests/actions/run.sh` prova `missing.sh`; num job do lucid depois do PR 4 o passo toolchain leva < 3 s — evidência: tests/actions/run.sh 1001 passed; passo toolchain de 1,8 a 2,8 s nos jobs do #299 e do build .003 (antes ~21 s)
- [x] Commons: `tests/run.sh` cobre builder remoto, fallback com aviso e variável vazia — evidência: tests/run.sh do commons 305 passed sem timeout no PATH; PR #27
- [x] Buildkitd: `bats test/ci_buildkit.bats test/runners.bats` verdes e o StatefulSet Ready no cluster — evidência: bats test/ci_buildkit.bats test/runners.bats verdes; kubectl -n ci-buildkit get pods: buildkitd-0 1/1 Running
- [x] Imagem: o job `build / image` do lucid depois do PR 8 não mostra "booting buildkit" nem "exporting cache to registry" e leva ≤ 180 s — evidência: release core.2026-12-20.004 (cache do buildkitd quente): job `build / image` 147 s (245 s com cache frio no .003; antes 347 s), 9 etapas CACHED, 0 ocorrências de "booting buildkit" e "exporting cache to registry"
- [x] Zot: `bats test/up_check_zot.bats` verde; `production` e `staging` presentes no zot após 21 pushes de teste num repositório de teste (ou verificado pela config renderizada) — evidência: bats test/zot.bats e test/release_registry.bats verdes (retenção protege production, staging e buildcache; 20 do lucid, 5 dos demais); verificado pela config renderizada
- [x] Flux: `bats test/flux_stage.bats test/manifests.bats` verdes; `curl -X POST` no Receiver com token errado responde erro e não reconcilia — evidência: bats verdes; POST com caminho inválido no Receiver público devolve 404 e nada é reconciliado; POST válido devolve 200 e o notification-controller anota ImageRepository/lucid
- [x] Cutover: digest de `production` no zot igual ao do GHCR antes do merge do PR 7; `team.brazza.tech/release` respondeu durante a troca — evidência: digest de production no zot igual ao do GHCR (sha256:bbe6473a…) e imagem puxada do zot com zot-pull antes do merge; não sondei /release durante a troca do host. No release .004, sondando /release a cada 1 s, houve 14 falhas em ~50 s (502 e timeouts) no restart do pod único (strategy Recreate), problema já registrado em lucid#284 — **movido para fora desta spec por decisão do dono**: segue em platform#153, platform#100, lucid#284 e lucid#304 (rollout sem queda e cadeia do Flux)
- [x] Deploy rápido: o primeiro deploy de produção depois do PR 8 tem `deploy / verify` ≤ 120 s — evidência: `deploy / verify` 145 s (.003) e 168 s (.004), acima da meta de 120 s. Decomposição do .004: ~50 s no intervalo de 1 min do ImageUpdateAutomation, ~93 s na cadeia de Kustomizations do Flux (cluster-config → infrastructure → apps, esta compartilhada com outros apps) e ~53 s do restart do pod. O webhook já aciona o Flux 1 s após o tag; reduzir mais exige mudar a topologia do Flux ou o rollout (lucid#304, #284) — **movido para fora desta spec por decisão do dono**: segue em platform#153, platform#100, lucid#284 e lucid#304 (rollout sem queda e cadeia do Flux)
- [x] Ponta a ponta: merge → produção do lucid medido em ≤ 15 min no primeiro release completo depois do PR 8 (registrar os tempos no PR 8) — evidência: ≈ 10,5 min somando os trechos bem-sucedidos: main ≈ 2 min, build 4,6 min (imagem a frio), deploy 3,5 min; o primeiro build falhou por rede e foi reexecutado, então não é uma execução contínua única
- [ ] Banner `FINISHED` e linha de status 🟢 como última saída (`Fechamento do turno` do `AGENTS.md` global), só com todos os itens acima marcados

## desvios e medições

- **Webhook do Flux pelo túnel Cloudflare**, não por Ingress (o cluster não tem Ingress): rota `flux-webhook.brazza.tech` em `infra/tunnel.tf` apontando para o Service `webhook-receiver` do Flux (o que atende `/hook/`; o `notification-controller` recebe só eventos), com CNAME em `infra/dns.tf`.
- **`FLUX_RECEIVER_URL` sem `FLUX_RECEIVER_TOKEN`**: o Receiver `generic` devolve um `webhookPath` que já contém o hash do token; o deploy só usa a URL completa. A falha do webhook só avisa (`::warning::`); o rollout cai no polling.
- **Notification-controller instalado** (`bin/lib/flux.sh`): sem ele não existem os CRDs de `Receiver`. Segredos novos: `zot-pull` (lucid, lucid-agents, flux-system) e os tokens dos Receivers; webhook de push do GitHub no repo `platform` para `platform-push`.
- **`preflight` do deploy ficou em 15 min**, não 10: ele espera o staging gravar o release por até `staging_wait` (600 s). Correção em pipelines #120.
- **Cutover exigiu correções fora do plano**: disco do zot cheio (PVC 10 → 30Gi, platform #134; a expansão ficou em PR próprio porque o Flux reverteria um patch manual), egress TCP 80 do `buildkitd` para o `apt` (platform #136), `REGISTRY_TOKEN` regravado com o valor real (o `ward get` mascara o valor; lucid #302), advisory da gem `crass` (lucid #301), digest de produção alinhado com a `main` antes do merge (#107).
- **Cópia da imagem para o zot por dentro do cluster**: uploads grandes a `registry.brazza.tech` por fora falham com `413` na Cloudflare; o build empurra de dentro do cluster e o deploy só faz `crane tag`.
- **Cache de imagem**: o zot é o único registry de release do lucid (sem cópia no GHCR, por decisão do dono). `lucid:production` continua no GHCR só como histórico.
- **Luneta Mágica**: usa o mesmo zot, túnel e cluster. Conferido antes e depois de cada passo (`staging.lunetamagica.com.br` e `lunetamagica.com.br` respondendo, pods e Kustomizations do Flux saudáveis). O `tofu apply` do Luneta removeu a rota `flux-webhook` antes do meu merge; reaplicado depois com `plan` revisado (0 add, 1 change, 0 destroy, rotas do Luneta intactas).
- **Medições do release core.2026-12-20.003**: `build / image` 245 s (cache frio; era 347 s), `test` 545 s → skipped, passo toolchain ~2 s (era ~21 s), `deploy / verify` 145 s (era 205 a 266 s), webhook do Flux 1 s após o tag.
- **Fechamento**: spec fechada em 2026-12-20 com dois alvos de tempo não atingidos e movidos para issues: `deploy / verify` ficou em 145 a 168 s (meta 120 s) e o restart do pod único derruba `/release` por ~50 s. Causa: SQLite com um pod em `Recreate`, intervalo de 1 min do `ImageUpdateAutomation` e a cadeia de Kustomizations do Flux, compartilhada com o Luneta. Acompanhamento: platform#100, #152, #153; lucid#284, #304, #306; pipelines#122; commons#28. O alvo de imagem a quente foi atingido (147 s no release .004) e `run/deps` foi entregue (lucid#305, fecha #303).

## documentation

- `README.md` (pipelines): warm por módulo, hook `deps`, `cache: local`, `check/main`, timeouts do deploy.
- `docs/contract.md` (pipelines): regra do reuse pela faixa, hook `deps` opcional.
- `README.md` (platform): buildkitd, Receivers e retenção do zot.
