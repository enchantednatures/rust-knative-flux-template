# Environment Selection

This project was generated with an explicit environment selection. Disabled
environments were omitted from the generated tree instead of leaving dangling
overlays, Flux wiring, local Kind tooling, prompts, or documentation.

## Toggles and defaults

The generation inputs live in `.cargo-generate/values.toml`:

| Toggle | Default | Generated surface |
| --- | --- | --- |
| `env_local` | `true` | Local Kind manifests, lifecycle scripts, local Make targets, and local-dev docs |
| `env_dev` | `true` | Dev overlay, Flux config/Kustomization, and dev-specific values |
| `env_staging` | `true` | Staging overlay, Flux config/Kustomization, and staging-specific values |
| `env_prod` | `true` | Prod overlay, Flux config/Kustomization, and prod-specific values |

All four default to `true`, so the default output is unchanged from the full
environment matrix.

### Selected in this project

- **local**: `{{ env_local }}`
- **dev**: `{% if env_dev or env_local %}true{% else %}false{% endif %}{% if env_local and env_dev == false %} (implied by local){% endif %}`
- **staging**: `{{ env_staging }}`
- **prod**: `{{ env_prod }}`

## Coupling and valid combinations

- **Local implies dev.** The local Kind workflow renders a Kind-only overlay
  that includes the dev overlay. Selecting `env_local = true` therefore
  generates the dev overlay and Flux config even if `env_dev = false`.
- **Any subset of deploy environments is valid.** Disabling an environment
  removes only its overlay, Flux config/Kustomization, Make/CI references, and
  stage-specific prompts.
- **Base-only projects are valid.** If `env_local`, `env_dev`, `env_staging`,
  and `env_prod` are all `false`, the shared `deploy/base`, `deploy/chart`,
  `deploy/components`, `deploy/infrastructure`, and Flux GitRepository/image
  resources remain, but no environment overlays, Flux Kustomizations, or
  `make bootstrap`/`make deploy` targets are generated.
- **Environment-only prompts are only active for enabled environments.**
  Per-environment scaling/replicas, Kafka bootstrap servers, PostgreSQL
  instances/backup retention, Ceph RGW endpoints, Flagger Prometheus URLs, and
  workload replicas are skipped (and omitted from the snapshot) when their
  environment is disabled.
- **Smoke workflow.** `feature_cluster_smoke` still allows choosing an
  environment, but the workflow is omitted if the chosen `smoke_environment`
  is not enabled.

## How to add an omitted environment later

1. Set the matching `<env>` toggle to `true` in `.cargo-generate/values.toml`
   (and update any environment-only values such as `<env>_min_scale`,
   `workload_replicas_<env>`, `kafka_bootstrap_servers_<env>`,
   `postgres_instances_<env>`, `backup_retention_<env>`,
   `ceph_rgw_endpoint_<env>`, or `flagger_prometheus_url_<env>` that are
   missing for your workload/features).
2. Run `make template-update` to preview, then `make template-update APPLY=1`
   to merge template changes. Because the update helper re-renders the base
   with the current snapshot, newly enabled environment files are normally
   treated as absent locally rather than added automatically.
3. Regenerate the project with the updated values into a temporary directory
   and copy the new `deploy/overlays/<env>`, `deploy/flux/config/<env>`, and
   `deploy/flux/kustomization-<env>.yaml` files (plus anything from the
   `make template-update` preview), then register any existing added services
   in that overlay.
4. Run `kubectl kustomize deploy/overlays/<env>` and
   `make bootstrap <env>` when ready.
