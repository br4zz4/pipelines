# Pipelines

## HARD RULE: tudo em br4zz4 é genérico

Nada neste repo pode depender de algo fora de `br4zz4`: nenhuma org, repo, registry, cluster, nuvem, tenant, host ou ferramenta de deploy de um consumidor (brazza-tech, oporpino, platform, Zot etc.). Os consumidores se adaptam ao pipeline, nunca o contrário; um projeto de qualquer lugar tem que funcionar.

O pipeline só conhece jobs, ordem, ambientes, cache, runners e o vocabulário fechado de hooks (`docs/contract.md`).

- Proibido dentro do pipeline: gcloud, aws, kubectl, flux, crane, zot, helm, terraform, nome de registry, host, org ou tenant.
- Proibido condicionar por dono do repo (`github.repository_owner == '...'`) ou ter default que aponte para um consumidor.
- Toda implementação específica (tagear imagem, aplicar manifest, esperar rollout, falar com cluster ou nuvem) vive no hook do projeto, `ci/deploy/<step>.sh`, ou em ferramenta do projeto (`mise.toml`, `make`). Deploy de GCP, AWS ou Kubernetes é só um hook diferente.
- O que for específico do consumidor entra por input, variável, runner ou hook do projeto, nunca embutido aqui. O pipeline não instala nem chama ward: repassa `WARD_KEY` e `WARD_KEY_RESTRICTED` como env opaco, e o projeto os usa na `./.github/actions/setup` dele.
- Proibido criar action ou input acoplado a uma stack. O hook é a implementação: nenhuma action do pipeline faz o trabalho dele nem o duplica.
- Em revisão, qualquer acoplamento a consumidor ou stack neste repo é [CRÍTICO].

O `tasks/check.py` aplica a regra (`neutrality`): `uses:` só de `br4zz4/*`, `actions/*`, a `setup` do projeto e `ALLOWED_VENDOR_ACTIONS`; sem `github.repository_owner`; só hosts do GitHub; sem ferramenta de stack. `examples/` é conteúdo de hook e fica de fora. Não afrouxe o lint para fazer algo passar: mova o conteúdo para o hook do projeto.

Contrato: `docs/contract.md` (seção `Skeleton: flow, not content`). Specs: `docs/specs/20261228213000_generic_skeleton_v5.md` e `docs/specs/20261229170000_flat_jobs_v6.md`.

Skill: `br4zz4:ci`.
