---
title: Escolha do fallback de runner dentro de detect e target
status: in_progress
created: 2026-12-19
updated: 2026-12-19
owner: "@oporpino"
certainty: high
---

# Escolha do fallback de runner dentro de detect e target

> **TLDR**: em vez de um job `runners` próprio, a action `actions/runners` passa a ser um step dos jobs `detect` (pr, main) e `target` (build, promote), que já existem em todo run; os `runner_<size>` dinâmicos leem `needs.detect.outputs` ou `needs.target.outputs`.

# what

Como mantenedor de um projeto com `runners.fallback`, quero que a escolha do runner não custe um job a mais por run, para o grafo ficar igual ao de hoje e não gastar uma VM hospedada só para isso.

## out of scope

- Mudar a action `actions/runners`, o `pick.py` ou o formato de `runners.fallback`.
- Mover `detect`, `target`, `conform` ou o gate para `ubuntu-24.04`: continuam no `small` do projeto.
- Projeto sem `runners.fallback`: nada muda, byte a byte.

## acceptance criteria

    Cenário: pr.yml e main.yml escolhem no detect
      Dado runners.fallback declarado
      Quando o render roda
      Então não existe o job "runners"
      E o job detect tem o step "runners" (action runners) e outputs mid/large vindos desse step
      E as chamadas a code.yml (pr) e warm.yml (main) passam runner_<size>: ${{ needs.detect.outputs.<size> }} e têm detect no needs

    Cenário: build.yml e promote.yml escolhem no target
      Dado runners.fallback declarado
      Quando o render roda
      Então o job target tem o step "runners" e outputs mid/large
      E as chamadas a build.yml e promote.yml passam runner_<size>: ${{ needs.target.outputs.<size> }}

    Cenário: deploy e infra continuam estáticos
      Dado runners.fallback declarado
      Quando o render roda
      Então deploy.yml e as chamadas a infra.yml mantêm os labels estáticos

    Cenário: gate sem needs extra
      Dado runners.fallback declarado
      Quando o render roda
      Então o gate e o check-main não ganham needs além dos de hoje e tasks/check.py --standard aprova

    Cenário: sem fallback não muda
      Dado um projeto sem runners.fallback
      Quando o render roda
      Então os golden checksums e fixtures expected atuais seguem iguais

# why

O job `runners` roda em paralelo, mas ocupa uma VM hospedada por run, espalha `needs.runners` por chamadas, gate e check-main, e é um job a mais no grafo. `detect` e `target` existem em todo run e já são o lugar das decisões do run.

# how

Integração `pr`; feature flag não (só afeta quem declara fallback; ninguém declara ainda). Telas: nenhuma. Staging: none.

## seams

```
actions/conform/render.py
  runners_step(project, ref)  -> lista de linhas do step "runners" (id runners, uses actions/runners@ref, with vault/key/pick)
  detect_job, target_job, promote_target_job: com fallback ganham o step e os outputs <size>: ${{ steps.runners.outputs.<size> }}
  runner_inputs(project, source=None): source "detect" ou "target" -> runner_<size>: ${{ needs.<source>.outputs.<size> }}
  sai: runners_job, with_runners
```

## PR 1 — runners dentro de detect e target (branch: `feat/runner-in-detect`, base: `main`)

**Entrega:** render e testes; docs (`docs/contract.md`, `README.md`, `docs/CONTEXT.md` sem mudança).
**Pronto para prod:** sem fallback a saída é idêntica; ninguém declara fallback ainda.

### Stub (builder)
**Arquivos:** nenhum (a assinatura muda junto com a implementação; os testes red falham pelos asserts do render atual).

### Worktree `runner-in-detect-red` (tester, slot n/a)
**Arquivos:** `tests/render/runner_fallback_props.py`, `tests/render/run.sh`
**Valida:** os asserts novos falham contra o render atual.

### Ponto de encontro (builder)
**Valida:** `sh tests/render/run.sh && python3 tasks/check.py && sh tasks/check_rendered.sh`

# definition of done

- [x] Todo cenário de "acceptance criteria" foi validado (automatizado ou verificado com comando exato)
- [x] Testes automáticos passando — `test.diff` e lint locais verdes e CI do PR verde
- [x] Toda task do "how" executada
- [x] Documentação atualizada (`docs/contract.md`, `README.md`)
- [x] Staging: `staging: none`, passo pulado e reportado
- [x] Banner `FINISHED` e linha de status 🟢 como última saída
- [x] Sem fallback: golden checksums e fixtures `expected` inalterados
- [ ] Testado no `ocapitaliso/ya-site` (render com `--ref` da branch, run no GitHub): feito até o caminho sem App (ya-site#49: detect verde, `core / code / test` com label `ocapitaliso-large`); falta o caminho com o App `runners-read` real (escolha pelo count)

## documentation

`docs/contract.md` e `README.md`.
