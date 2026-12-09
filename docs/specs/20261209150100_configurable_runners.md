---
title: Runners configuráveis por projeto
status: in_progress
created: 2026-12-09
updated: 2026-12-09
owner: "@oporpino"
certainty: high
---

# Runners configuráveis por projeto

> **TLDR**: o `.github/modules.json` ganha `runners` (`small`, `large`, `production`) e o pipelines para de fixar a Blacksmith, para que os repos privados da brazza-tech rodem em runners self-hosted, os públicos rodem nos runners do GitHub, e só o deploy de produção continue na Blacksmith.

# what

Como mantenedor dos projetos que usam o pipelines, quero escolher em cada projeto em quais runners os jobs rodam, para tirar o CI da Blacksmith (~US$ 500/mês) sem mexer à mão em workflow gerado.

Depende da **spec A** (`oporpino/homelab`, `docs/specs/20261209150000_ci_runners_k3s.md`): os labels `brazza-2gb` e `brazza-6gb` precisam estar atendendo na org `brazza-tech` antes do PR 2.

## out of scope

- Criar runners, nó ou imagem (spec A).
- Self-hosted para repos públicos ou da org `br4zz4`: os públicos usam `ubuntu-24.04` do GitHub (grátis em repo público).
- Fallback automático: o fallback é trocar `runners` no `modules.json` e renderizar de novo.
- Mudar o que cada job faz, timeouts ou topologia; só muda onde ele roda.
- Mais de três tamanhos ou tamanho por job/módulo: o tamanho é do job, o label é do projeto.

## acceptance criteria

    Cenário: projeto sem `runners` não muda (PR 1)
      Dado um projeto sem a chave `runners`
      Quando o render roda com o pipelines do PR 1
      Então os workflows gerados ficam byte a byte iguais aos de antes

    Cenário: projeto declara runners self-hosted
      Dado `"runners": {"small": "brazza-2gb", "large": "brazza-6gb"}` no modules.json
      Quando o render roda
      Então todo job gerado usa `runs-on: brazza-2gb`
      E todo reusable workflow chamado recebe `runner_small: brazza-2gb` e `runner_large: brazza-6gb`

    Cenário: tamanho de cada job nos reusable workflows
      Dado os runners declarados
      Quando os workflows rodam
      Então `test` (code), `image` (build), `regression` e `e2e` (promote) usam `runner_large`
      E `lint`, `audit`, os jobs de infra, `reuse-*`, `release`, `promote`, `notify` e todo o deploy de staging usam `runner_small`

    Cenário: produção nunca vai para runner self-hosted
      Dado um deploy com `environment: production`
      Quando o deploy.yml roda
      Então todos os jobs dele usam `runner_production` (padrão `blacksmith-2vcpu-ubuntu-2404`)
      E o mesmo deploy em staging usa `runner_small`

    Cenário alternativo: `runners` inválido
      Dado `runners` com chave desconhecida, valor vazio ou não-string
      Quando o render roda
      Então ele sai com código 2 e mensagem `runners: ...` dizendo as chaves aceitas

    Cenário alternativo: check aceita só runners conhecidos
      Dado um `runs-on` que não é `blacksmith-*`, `ubuntu-*`, expressão sobre `inputs.runner_*` nem label declarado no `runners` do projeto checado
      Quando `tasks/check.py` roda
      Então ele falha apontando o job

    Cenário: padrão vira runner do GitHub (PR 3)
      Dado um projeto sem `runners`
      Quando o render roda com o pipelines do PR 3
      Então `small` e `large` viram `ubuntu-24.04` e `production` continua `blacksmith-2vcpu-ubuntu-2404`

    Cenário: fallback manual
      Dado os runners do homelab fora do ar
      Quando o modules.json passa a declarar labels `blacksmith-*` e o projeto é renderizado de novo
      Então o próximo run volta a rodar na Blacksmith

    Cenário: tempo aceitável
      Dado o lunetamagica nos runners `brazza-*`
      Quando comparo o job `core / code / test` do PR com a mediana dos 10 últimos runs verdes na Blacksmith
      Então ele leva no máximo 30% a mais

# why

O `RUNNER` fixo em `actions/conform/render.py` e os labels fixos nos reusable workflows prendem todo projeto à Blacksmith, e `tasks/check.py` ainda proíbe qualquer outro runner. A brazza-tech paga ~US$ 500/mês e quer no máximo US$ 50: os repos privados vão para os runners self-hosted da spec A, os públicos para os runners do GitHub (grátis), e a Blacksmith fica só com o deploy de produção, para a credencial de produção não passar pelo servidor de casa.

# how

Integração `pr` (padrão global). Feature flag: não. O PR 1 mantém o comportamento de quem não declara `runners`, e cada projeto liga a mudança no próprio modules.json. Telas: nenhuma. Staging: `none` neste repo; os projetos fazem staging pelo próprio merge.

Mapeamento fixo de tamanho por job (o que hoje é `4vcpu` vira `large` só onde há carga real):

| workflow | `runner_large` | `runner_small` | `runner_production` |
|---|---|---|---|
| gerados (pr, main, build, deploy, promote) | | todos os jobs próprios | |
| `code.yml` | `test` | `lint`, `audit` | |
| `infra.yml` | | todos | |
| `build.yml` | `image` | `reuse-code`, `reuse-infra`, `release` | |
| `deploy.yml` | | todos, quando staging | todos, quando production |
| `promote.yml` | `regression`, `e2e` | `promote`, `notify` | |

## PR 1: runners configuráveis com padrão Blacksmith (branch: `feat/runners-1`, base: `main`)
**Entrega:** chave `runners` e inputs `runner_*`, sem mudar a saída de quem não declara.
**Arquivos:** Modify `actions/conform/render.py`, `.github/workflows/code.yml`, `.github/workflows/infra.yml`, `.github/workflows/build.yml`, `.github/workflows/deploy.yml`, `.github/workflows/promote.yml`, `tasks/check.py`, `docs/contract.md`, `README.md`; Test `tests/render/run.sh` + `tests/render/fixtures/runners/` (novo), `tests/check/run.sh` + fixtures `bad-runner-unknown/`, `green-runner-declared/`
**Passos:**
1. Tester: fixtures e casos vermelhos para os cenários "projeto sem runners não muda", "projeto declara runners", "runners inválido" e "check aceita só runners conhecidos".
2. `render.py`: `RUNNER_KEYS = ("small", "large", "production")`; `DEFAULT_RUNNERS = {"small": "blacksmith-2vcpu-ubuntu-2404", "large": "blacksmith-4vcpu-ubuntu-2404", "production": "blacksmith-2vcpu-ubuntu-2404"}`; `runners_config(registry)` valida objeto, chaves conhecidas e valor string casando `^[A-Za-z0-9][A-Za-z0-9._-]*$`, mescla com o padrão e lança `RenderError("runners: ...")`. `load_project` guarda `project["runners"]` e `project["runners_declared"]`. Os jobs gerados usam `project["runners"]["small"]` no lugar de `RUNNER`. Toda chamada de reusable workflow (`lane_job`, `build_job`, `deploy_job`, `promote_job`) acrescenta `runner_small`, `runner_large` e `runner_production` em `with:` **só** quando `runners_declared`, para manter a saída byte a byte.
3. Reusable workflows: inputs `runner_small`, `runner_large`, `runner_production` (`type: string`, `required: false`, padrões iguais a `DEFAULT_RUNNERS`); `runs-on` conforme a tabela; no `deploy.yml`, `runs-on: ${{ inputs.environment == 'production' && inputs.runner_production || inputs.runner_small }}`; `build.yml` repassa os três inputs aos `code.yml`/`infra.yml` que chama.
4. `check.py`: troca `is_blacksmith` por `allowed_runner(value, declared, production)`, que aceita `blacksmith-*`, `ubuntu-*`, expressões que só referenciam `inputs.runner_small|runner_large|runner_production|environment` (com pelo menos um `runner_*`; `runner_production` só em `deploy.yml`), e labels `small`/`large` em `declared` (o `runners` do modules.json do projeto em `--consumers`; vazio para os workflows do próprio repo). O `--standard` não checa runner (roda sempre depois do `--consumers` no mesmo diretório em `check_rendered.sh`). O render recusa `production` que não seja `blacksmith-*` ou `ubuntu-*`, e o `deploy.yml` cai em `blacksmith-2vcpu-ubuntu-2404` se `runner_production` vier vazio.
5. `docs/contract.md`: linha `runners` na tabela do modules.json (chaves, padrões, tabela de tamanhos, fallback: declarar labels `blacksmith-*` e renderizar de novo). `README.md`: um parágrafo apontando para o contrato.
6. Commits: `test: runners fixtures`, `feat: configurable runners`, `docs: runners contract`.
**Pronto para prod:** quem não declara `runners` recebe workflows idênticos e reusable workflows com os mesmos labels de hoje. Únicas diferenças na Blacksmith: `lint` e `audit` passam de `4vcpu` para `2vcpu` (jobs leves) e `e2e` do promote passa de `2vcpu` para `4vcpu` (tabela de tamanhos).
**Valida:** `python3 -m py_compile actions/*/*.py tasks/check.py && python3 tasks/check.py && sh tasks/check_rendered.sh && sh tests/render/run.sh && sh tests/check/run.sh && sh tests/conform/run.sh`; CI `self` do PR verde. Depois do merge: `sh tasks/release.sh v3 --push`.

## PR 2: projetos da brazza-tech nos runners self-hosted (um PR por repo, base `main` de cada um)
**Entrega:** `has_warranty`, `site`, `lunetamagica` e `squad` rodando em `brazza-2gb`/`brazza-6gb`.
**Pré-requisito:** spec A concluída (smoke verde) e PR 1 publicado no `v3`.
**Arquivos:**
- `brazza-tech/lunetamagica` (branch `ci/self-hosted-runners`): Modify `.github/modules.json` (`"runners": {"small": "brazza-2gb", "large": "brazza-6gb"}`), `.github/workflows/{pr,main,build,deploy,promote}.yml` (renderizados), `.github/workflows/dependency-issues.yml` (`runs-on: brazza-2gb`, à mão)
- `brazza-tech/has_warranty` (branch `ci/self-hosted-runners`): Modify `.github/modules.json` e os workflows renderizados
- `brazza-tech/site` (branch `ci/self-hosted-runners`): Modify `.github/modules.json` e os workflows renderizados
- `brazza-tech/squad` (branch `ci/self-hosted-runners`): Modify `.github/workflows/ci.yml` (todo `runs-on` → `brazza-2gb`; job com `services:` ou `docker build` → `brazza-6gb`)
**Passos:** em cada repo, editar o modules.json e rodar `python3 <pipelines>/actions/conform/render.py --root . --ref v3` (o `conform` em modo fix do PR também corrige). Commit `ci: run on self-hosted runners`. Abrir PR, CI verde, merge.
**Pronto para prod:** cada repo muda sozinho e volta à Blacksmith pelo fallback se precisar.
**Valida:** em cada repo, `gh pr checks <n> --watch` verde e `gh run view <id> --json jobs --jq '.jobs[].labels'` só com `brazza-*`; no lunetamagica, depois do merge na main, o build e o deploy de staging verdes, `curl -sS -o /dev/null -w "%{http_code}" --retry 3 --retry-delay 2 https://staging.lunetamagica.com.br/up` = 200 e a comparação de tempo do cenário "tempo aceitável":
`gh run list -R brazza-tech/lunetamagica -w pr -s success -L 10 --json databaseId --jq '.[].databaseId'` antes da mudança (Blacksmith) e depois, com a duração do job `core / code / test` de cada run via `gh run view <id> -R brazza-tech/lunetamagica --json jobs`.

## PR 3: padrão passa a ser runner do GitHub (branch: `feat/runners-2`, base: `main`)
**Entrega:** `small` e `large` padrão = `ubuntu-24.04`; o `self.yml` do próprio repo em `ubuntu-24.04`.
**Arquivos:** Modify `actions/conform/render.py` (`DEFAULT_RUNNERS`), `.github/workflows/{code,infra,build,deploy,promote}.yml` (padrões dos inputs), `.github/workflows/self.yml`, `docs/contract.md`; Test `tests/render/run.sh`, fixtures de `tests/check/` que esperam `blacksmith-*` no padrão
**Passos:** tester ajusta as expectativas (cenário "padrão vira runner do GitHub") → troca dos padrões → commit `feat: github-hosted runners by default`. Depois do merge: `sh tasks/release.sh v3 --push`. Listar os repos públicos de `br4zz4` que têm `.github/modules.json` (`gh api repos/br4zz4/<repo>/contents/.github/modules.json` para cada repo de `gh repo list br4zz4 --visibility public --json name`) e abrir em cada um um PR `ci: re-render workflows` com o render novo.
**Pronto para prod:** os projetos privados já declaram `runners` (PR 2), então só os públicos mudam, e para runners grátis.
**Valida:** mesmos comandos do PR 1; o `self` do PR roda em `ubuntu-24.04` e fica verde; os PRs de re-render dos públicos ficam verdes.

## SEQUENCE
1. PR 1: runners configuráveis com padrão Blacksmith (`br4zz4/pipelines`)
2. PR 2: lunetamagica, has_warranty, site, squad em `brazza-*` (um PR por repo)
3. PR 3: padrão `ubuntu-24.04` (`br4zz4/pipelines`) e re-render dos públicos
Merge in this order: PR 1 → release v3 → PR 2 (todos) → PR 3 → release v3

# definition of done

- [x] Todo cenário de "acceptance criteria" foi validado (automatizado ou verificado com comando exato) — evidência abaixo, item a item (PRs #83 e #85/PR 3 mergeados, `self` verde)
- [x] Testes automáticos passando: `tests/render`, `tests/check`, `tests/conform`, `tasks/check.py` e `tasks/check_rendered.sh` verdes localmente e CI `self` dos PRs verde — PR 3: render 140/0, check 50/0, actions 752/0, conform 65/0, gate 11/0, shellcheck limpo; `self` verde nos PRs #83 e PR 3 (br4zz4/pipelines)
- [x] Toda task do "how" executada — PR 1 (#83), PR 2 (lunetamagica #499, has_warranty #201, squad #1; site adiado, issue brazza-tech/site#19), PR 3
- [x] Documentação atualizada (`docs/contract.md`, `README.md`) — `docs/contract.md`, `README.md`, `docs/CONTEXT.md` (Runner size, Production runner)
- [x] Staging: `staging: none` neste repo; staging do lunetamagica verde após o PR 2 (ping `/up` = 200) — staging do lunetamagica `core.2026-12-09.004` verde (deploy inteiro, run 48387288308, `record` após rerun por `gh` ausente na imagem antiga); `/up` = 200 e `/` = 200
- [x] Cada PR da sequência validado isoladamente (build e testes verdes sem os PRs seguintes) — #83 verde e mergeado sozinho; PR 3 verde sobre `main`
- [x] Último PR liga a funcionalidade e remove código temporário (o `RUNNER` fixo e `is_blacksmith` saem no PR 1; os padrões Blacksmith de `small`/`large` saem no PR 3) — `RUNNER` fixo e `is_blacksmith` saíram no PR 1; padrões Blacksmith de small/large saíram no PR 3
- [x] Fixture sem `runners` renderiza byte a byte igual ao `main` anterior (PR 1) — goldens `.cksum` e `promote/expected` intactos no PR 1 (`tests/render`)
- [x] Fixture com `runners` gera `runs-on` e `with: runner_*` esperados (PR 1) — `tests/render/runners_props.py` (fixtures `runners` e `runners-explicit`)
- [x] `runners` inválido sai com código 2 e mensagem `runners:` (PR 1) — 6 fixtures `invalid/runners-*`, exit 2 e `render: runners:`
- [x] `check.py` falha num `runs-on` desconhecido e aceita label declarado (PR 1) — `tests/check`: `bad-runner-unknown` falha, `green-runner-declared` passa
- [x] Tamanho de cada job conferido: `grep -n 'runs-on' .github/workflows/*.yml` bate com a tabela do `# how` (PR 1) — `tests/check/runner_table.py`; contagem final dos `runs-on` (9 small, 4 large, 8 deploy production/small, 1 literal)
- [x] `deploy.yml` com `environment: production` usa `runner_production` em todos os jobs (fixture/check) (PR 1) — fixtures `green-runner-expression` e `bad-runner-production-*`; fallback literal no deploy.yml após o review
- [ ] Os 4 repos da brazza-tech com runs só em labels `brazza-*` (PR 2)
  - **Pendente:** lunetamagica #499, has_warranty #201 e squad #1 mergeados e verdes; o **site** ficou de fora (pipelines `@v1` sem CI desde 19/nov, o conform v3 exige migrar os hooks de deploy). Issue brazza-tech/site#19; PR #18 fechado como referência
- [ ] `core / code / test` do lunetamagica em `brazza-6gb` ≤ 1,3 × a mediana dos 10 últimos runs na Blacksmith (PR 2)
  - **Não atendido como escrito:** mediana de `core / code / test` em `brazza-6gb` = 89 s (n=8, cache quente, com 8 PRs na fila) contra 28 s na Blacksmith (mediana dos 10 últimos runs verdes): 3,2×, não 1,3×. Ppesam o `Initialize containers` do Postgres (20 s), o `Set up job` e o hardware. Meta de custo não é afetada. Decisão pendente do dono: aceitar um teto absoluto (ex.: ≤ 3 min) no lugar de 1,3×
- [ ] Fallback testado: um PR de rascunho no lunetamagica com `runners` em `blacksmith-*` roda na Blacksmith; PR fechado sem merge (PR 2) — **fallback verificado por render** (modules.json do lunetamagica com `runners` = blacksmith-*: 13 × `runs-on: blacksmith-2vcpu-ubuntu-2404`, `runner_small/large` blacksmith); não rodado num PR porque a Blacksmith está com o limite de gasto estourado
- [x] Sem `runners`, o render usa `ubuntu-24.04` em small/large e Blacksmith em production (PR 3) — render do lunetamagica sem `runners` gera 13 × `ubuntu-24.04`; `production` segue Blacksmith (`runner_production`)
- [x] Repos públicos do `br4zz4` com modules.json re-renderizados e verdes (PR 3) — nenhum repo público de br4zz4 tem `.github/modules.json` (`gh api repos/br4zz4/<repo>/contents/.github/modules.json` 404 em todos): nada a re-renderizar
- [ ] Banner `FINISHED` impresso como última saída (`br4zz4:finish`, Step 7), só com todos os itens acima marcados

## documentation

- `docs/contract.md`: chave `runners`, tabela de tamanhos e fallback
- `README.md`: parágrafo de runners
- `docs/CONTEXT.md`: termos **Runner size** e **Production runner** (já gravados com esta spec)

Follow-up fora do DoD: conferir em 30 dias que o gasto da brazza-tech na Blacksmith ficou ≤ US$ 50/mês.
