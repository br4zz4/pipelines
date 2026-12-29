# Pipelines

## O pipeline é 100% genérico

Este repo não conhece cloud, orquestrador, registry nem ferramenta de deploy. Workflows, actions e `conform` só sabem de jobs, ordem, ambientes, cache, runners e do vocabulário fechado de hooks (`docs/contract.md`).

- Proibido dentro do pipeline: gcloud, aws, kubectl, flux, crane, zot, helm, terraform, nome de registry, host ou tenant.
- Toda implementação específica (tagear imagem, aplicar manifest, esperar rollout, falar com cluster ou nuvem) vive no hook do projeto, `ci/deploy/<step>.sh`, ou em ferramenta do projeto (`mise.toml`, `make`). Deploy de GCP, AWS ou Kubernetes é só um hook diferente.
- Proibido criar action ou input acoplado a uma stack. Capacidade nova entra como hook ou como mecanismo neutro (variável, escopo ward, runner) que qualquer stack usa.
- O hook é a implementação: nenhuma action do pipeline faz o trabalho do hook nem o duplica.
- Em revisão, qualquer menção a stack específica neste repo é [CRÍTICO].

`actions/platform-publish` e `actions/platform-deploy` (contrato v5) violam esta regra e estão previstas para sair; ver a issue de remoção. Não crie outras como elas.

Skill: `br4zz4:ci`.
