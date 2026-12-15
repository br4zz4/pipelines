---
title: Configurable environments per project
status: in_progress
created: 2026-12-14
updated: 2026-12-14
owner: "@oporpino"
certainty: high
---

# Ambientes configuráveis por projeto

> **TLDR**: o `.github/modules.json` ganha `environments`, uma lista ordenada cujo primeiro item é o ambiente que a tag de release implanta. `["staging", "production"]` é o padrão e não muda nada; `["production"]` faz a tag de release implantar produção direto, sem staging.

# what

Como mantenedor de um projeto que não tem staging, quero que a tag de release implante produção direto, com o mesmo track (`preflight → apply → deployment ∥ migrate → rollout → verify → record → notify`), o vault restrito e o runner `production`, sem um deploy de staging que não existe e sem esperar um registro verde de staging que nunca chega.

## out of scope

- Ambientes além de `staging` e `production` (`qa`, `preview`, …) e qualquer ordem que não seja staging antes de production.
- `["staging"]` sozinho: um projeto sempre termina em produção.
- `promote` sem staging: o promote testa a Release URL de staging.
- Os escopos de ward do `build` (imagem) e do `plan` (PR), que seguem em `staging`; num projeto sem staging eles leem `secrets.<m>.infra.staging` do vault padrão (escopo vazio é aviso, não erro).
- Mudar o comportamento de `record`, `verify`, `rollback`, `apply-needed` ou `notify`.

## acceptance criteria

    Cenário: projeto sem `environments` não muda
      Dado um projeto sem a chave `environments`
      Quando o render roda
      Então os workflows gerados ficam byte a byte iguais aos de antes

    Cenário: padrão explícito não muda
      Dado `"environments": ["staging", "production"]`
      Quando o render roda
      Então os workflows gerados ficam byte a byte iguais aos de um projeto sem a chave

    Cenário: projeto só com produção
      Dado `"environments": ["production"]`
      Quando o render roda
      Então o `deploy.yml` gerado tem o dispatch com `options: [ production ]` e `default: production`
      E o `run-name` usa `production` para o push de tag e como padrão do dispatch
      E o job `release-start` passa `default_environment: production` à action `releases`
      E o job `deploy` passa `default_environment: production` ao reusable
      E nenhum workflow gerado menciona staging
      E `pr.yml`, `main.yml` e `build.yml` não mudam
      E nenhum `promote.yml` é gerado

    Cenário: push da tag de release implanta produção
      Dado `default_environment: production`
      Quando `releases` roda num push de tag
      Então `environment=production`

    Cenário: dispatch de staging recusado num projeto sem staging
      Dado `default_environment: production`
      Quando `releases` roda num dispatch com `environment=staging`
      Então ele falha com `staging is not an environment of this project`
      E um dispatch sem `environment` resolve `production`

    Cenário: produção sem staging não espera o registro de staging
      Dado o reusable `deploy.yml` com `environment: production` e `default_environment: production`
      Quando o `preflight` roda
      Então o passo `staging record` é pulado
      E `requirements`, `apply-needed`, `record`, `verify`, `notify` e o rollback seguem iguais (rollback = última release gravada verde em production)

    Cenário alternativo: `environments` inválido
      Dado `environments` vazio, com nome repetido, com nome desconhecido, `["production", "staging"]`, `["staging"]` ou que não é lista
      Quando o render (ou o `conform`) roda
      Então ele sai com código 2 e uma mensagem `environments: ...` que cita `[staging, production]` e `[production]`

    Cenário alternativo: promote sem staging
      Dado `"environments": ["production"]` e a chave `promote`
      Quando o render (ou o `conform`) roda
      Então ele sai com código 2 e a mensagem `environments: promote needs staging, ...`

# why

Projetos pequenos não mantêm um ambiente de staging, e hoje o pipeline obriga um: o push da tag de release sempre implanta staging e a produção espera um registro verde de staging. O resultado é um deploy de staging falso ou um dispatch manual de produção com `preflight` travado. Uma chave opcional no registro tira esse passo sem mudar nada para quem já usa staging.

# how

Integração `pr` (padrão global). Feature flag: não; a chave ausente mantém a saída byte a byte. Telas: nenhuma. Staging: `none` neste repo.

## PR 1: chave `environments` (branch: `feat/environments`, base: `main`)
**Entrega:** a chave `environments`, validada pelo render/conform, e o plumbing até o reusable `deploy.yml`.
**Arquivos:** Modify `actions/conform/render.py`, `actions/releases/action.yml`, `actions/releases/releases.sh`, `.github/workflows/deploy.yml`, `docs/contract.md`, `README.md`; Test (tester, branch `feat/environments-red`) `tests/render/run.sh` + `tests/render/environments_props.py` + fixtures `tests/render/fixtures/prod-only/` e `tests/render/fixtures/invalid/environments-*`, `tests/conform/run.sh`
**Passos:**
1. Tester: fixtures e casos vermelhos para os cenários acima.
2. `render.py`: `DEFAULT_ENVIRONMENTS = ("staging", "production")`, `ALLOWED_ENVIRONMENTS = (DEFAULT_ENVIRONMENTS, ("production",))`; `environments_config(registry)` valida lista, vazio, nome desconhecido, repetido, ordem invertida e combinação não suportada, lançando `RenderError("environments: ...")` com as listas aceitas `[staging, production]` e `[production]`. `load_project` guarda `project["environments"]` e recusa `promote` sem staging (`RenderError("environments: promote needs staging, ...")`). `RUN_NAME` vira um template do ambiente padrão; `render_deploy` monta `description`, `default` e `options` do dispatch a partir de `environments`; `releases_job` e `deploy_job` passam `default_environment: production` **só** quando o padrão não é staging, para manter a saída byte a byte.
3. `actions/releases`: input `default_environment` (padrão `staging`, env `DEFAULT_ENVIRONMENT`); o push de tag e o dispatch sem `environment` usam o padrão; com padrão `production`, um dispatch de `staging` falha.
4. Reusable `deploy.yml`: input `default_environment` (`string`, padrão `staging`); o passo `staging record` do `preflight` roda só com `environment == 'production' && default_environment != 'production'`.
5. `docs/contract.md`: linha `environments` na tabela do registro, nota na tabela de eventos do deploy, `preflight`, segredos e conform. `README.md`: seção Environments e linha do push da tag de release.
6. Commits: `test: environments fixtures` (tester), `feat: configurable environments`, `docs: environments contract`.
**Pronto para prod:** quem não declara `environments` recebe workflows idênticos; o reusable ganha só um input com padrão que mantém o comportamento.
**Valida:** `python3 tasks/check.py && sh tasks/check_rendered.sh && LC_ALL=C sh tests/render/run.sh && sh tests/releases/run.sh && sh tests/conform/run.sh && sh tests/check/run.sh`; CI `self` do PR verde. Depois do merge: `sh tasks/release.sh v3 --push`.

## SEQUENCE
1. PR 1: chave `environments` (`br4zz4/pipelines`)
Merge: PR 1 → `sh tasks/release.sh v3 --push`

# definition of done

- [ ] Todo cenário de "acceptance criteria" foi validado (automatizado ou verificado com comando exato)
- [ ] Testes automáticos passando: `tests/render`, `tests/releases`, `tests/conform`, `tests/check`, `tasks/check.py` e `tasks/check_rendered.sh` verdes localmente e CI `self` do PR verde
- [ ] Toda task do "how" executada
- [ ] Documentação atualizada (`docs/contract.md`, `README.md`)
- [ ] Staging: `staging: none` neste repo
- [ ] Fixture sem `environments` renderiza byte a byte igual ao `main` anterior (goldens `.cksum` e `expected/` intactos)
- [ ] Fixture `["production"]` gera o dispatch só com `production`, `default_environment: production` em `releases` e no reusable, sem nenhuma menção a staging
- [ ] `environments` inválido e `promote` com `["production"]` saem com código 2 e mensagem clara
- [ ] `v3` republicado (`sh tasks/release.sh v3 --push`)
- [ ] Banner `FINISHED` impresso como última saída (`br4zz4:finish`, Step 7), só com todos os itens acima marcados

## documentation

- `docs/contract.md`: chave `environments`, deploy, `preflight`, segredos e conform
- `README.md`: seção Environments
