# Pipelines

## HARD RULE: tudo em br4zz4 é genérico

Nada neste repo pode depender de algo fora de `br4zz4`: nenhuma org, repo, registry, cluster, nuvem, tenant, host ou ferramenta de deploy de um consumidor (brazza-tech, oporpino, platform, Zot etc.). Os consumidores se adaptam ao pipeline, nunca o contrário; um projeto de qualquer lugar tem que funcionar.

O pipeline só conhece jobs, ordem, ambientes, cache, runners e o vocabulário fechado de hooks (`docs/contract.md`).

- Proibido dentro do pipeline: gcloud, aws, kubectl, flux, crane, zot, helm, terraform, nome de registry, host, org ou tenant.
- Proibido condicionar por dono do repo (`github.repository_owner == '...'`) ou ter default que aponte para um consumidor.
- Toda implementação específica (tagear imagem, aplicar manifest, esperar rollout, falar com cluster ou nuvem) vive no hook do projeto, `ci/deploy/<step>.sh`, ou em ferramenta do projeto (`mise.toml`, `make`). Deploy de GCP, AWS ou Kubernetes é só um hook diferente.
- O que for específico do consumidor entra por input, variável, escopo ward, runner ou hook, nunca embutido aqui.
- Proibido criar action ou input acoplado a uma stack. O hook é a implementação: nenhuma action do pipeline faz o trabalho dele nem o duplica.
- Em revisão, qualquer acoplamento a consumidor ou stack neste repo é [CRÍTICO].

Violações atuais, a remover: `actions/platform-publish`, `actions/platform-deploy` (contrato v5) e o passo `brazza-tech/shared@v1` condicionado à org, em `build.yml` e `deploy.yml`. Não crie outras como elas.

Skill: `br4zz4:ci`.
