# Terrakube: complete Helm deployment with local username and password

Installs Terrakube 2.34.3 (upstream chart 4.7.20) on any Kubernetes cluster with an ingress
controller. Sign-in is local: users and groups you define, stored in the bundled OpenLDAP
directory with hashed passwords. PostgreSQL, MinIO and Valkey are bundled. Nothing here has
been applied to a cluster; the chart was validated offline with `helm lint` and `helm template`.

```
chart/            umbrella chart "terrakube-platform" (vendored upstream chart in chart/charts)
chart/values.yaml the complete, commented configuration
values/           optional overlays: observability, external PostgreSQL, S3, Azure, Entra ID
scripts/          gen-secrets, configure, render, preflight, install, smoke-test, hash-password, gen-dynamic-credentials
docs/             architecture.md, storage.md, operations.md, production.md, gitops-flux.md
flux/             GitRepository, HelmRelease, ExternalSecret and Kustomization examples for Flux
examples/         first CLI-driven workspace
```

Current state, pending inputs and the decision log live in `STATUS.md`. Working rules for Claude Code
sessions are in `../CLAUDE.md`.

## Requirements

- Kubernetes 1.21 or newer and Helm 3 ([chart docs](https://github.com/terrakube-io/terrakube-helm-chart/blob/main/docs/installation.md)). Kubernetes 1.29 or newer lets the executor use a native sidecar for its secret.
- An ingress controller. The values assume `ingressClassName: nginx`; the nginx annotations are ignored by other controllers.
- A default StorageClass for the two PersistentVolumeClaims (PostgreSQL 8Gi, MinIO 20Gi).
- Three DNS names pointing at the ingress: `ui.<domain>`, `api.<domain>`, `registry.<domain>`.
- TLS: cert-manager with a ClusterIssuer, or three TLS Secrets you create (`tls-terrakube-ui`, `tls-terrakube-api`, `tls-terrakube-registry`). Without TLS nobody can sign in: the UI's OpenID client needs a secure context (HTTPS, or a localhost origin), and the Terraform CLI needs HTTPS too.
- Outbound access from the cluster to Docker Hub, `releases.hashicorp.com`, `github.com` and `registry.terraform.io`.
- Locally: `helm`, `kubectl`, `openssl`, `python3`, `curl`.

## Install

```bash
cd terrakube
scripts/gen-secrets.sh                                     # signing secrets, DB/MinIO/Valkey/LDAP passwords, admin user
scripts/configure.sh tk.example.com https letsencrypt-prod # your base domain, scheme, ClusterIssuer
scripts/render.sh                                          # offline: lint + template + placeholder/demo-credential checks
scripts/preflight.sh [--egress]                            # read-only cluster checks
CONFIRM=yes scripts/install.sh                             # helm upgrade --install into namespace terrakube
scripts/smoke-test.sh                                      # endpoint checks + first-run steps
```

The admin login is written to `secrets.local/CREDENTIALS.txt`. Everything under `secrets.local/`
is gitignored and is the only place passwords exist; the values files contain none.

Lab mode without TLS (`scripts/configure.sh tk.example.com http`) only proves that the pods start and the endpoints answer; the UI login fails with "Unable to reach the identity provider" because browsers expose Web Crypto only on HTTPS or localhost origins. For a usable lab follow the HTTPS recipe in `docs/operations.md` (mkcert + `security.caCerts`). On Minikube or kind add
`EXTRA_VALUES="-f values/local-lab.yaml"` (one replica each, no PDBs, small volumes) and use
`<minikube-ip>.nip.io` as the domain so the names resolve from the host and from the pods. For a cluster without a
default StorageClass set `terrakube.postgresql.primary.persistence.storageClass` and
`terrakube.minio.persistence.storageClass`, or set both `persistence.enabled: false` for a throwaway install.

To deploy without any sign-in configured yet, add `-f values/auth-disabled.yaml`; nobody can log in until
an identity overlay replaces it (see `values/README.md`).

Optional overlays go through `EXTRA_VALUES`, for example
`EXTRA_VALUES="-f values/observability.yaml" CONFIRM=yes scripts/install.sh`. See `values/README.md`.

## Deploy with Flux instead

With Flux nothing in `scripts/` runs on the cluster. The HelmRelease builds the chart from Git,
and the secrets arrive as Kubernetes Secrets. One-time preparation, all offline:

1. Hostnames: set the three `*.terrakube.example.com` names in `chart/values.yaml` to your domain and
   commit. `scripts/configure.sh <domain> https <issuer>` is only a find-and-replace helper for this
   step (the names appear in ten places); editing by hand is equivalent.
2. Secrets: one Kubernetes Secret, `terrakube-secrets`, with one `values.yaml` key holding the six
   passwords and the admin user's `{SSHA}` hash (`scripts/hash-password.sh`). Either let
   `flux/externalsecret.yaml` build it from seven key-vault entries, or fill
   `flux/secret-values.example.yaml` and SOPS-encrypt it. Vault entry names and rules are in
   `docs/gitops-flux.md`.
3. Fill the `CHANGE_ME` fields in `flux/source-git.yaml` (this repo's URL) and
   `flux/externalsecret.yaml` (your ClusterSecretStore), then apply `flux/` from your fleet repo.
4. After the first reconcile, `scripts/smoke-test.sh` is an optional read-only check of the three
   endpoints; `scripts/render.sh` is an optional pull-request gate. `install.sh` and `preflight.sh`
   are for the imperative path only.

Details, secret delivery options and per-environment layout: `docs/gitops-flux.md`.

## What the install creates

| Object | Count | From |
|---|---|---|
| Deployments: API, executor, registry, UI, Dex, OpenLDAP | 2, 2, 2, 2, 1, 1 replicas | upstream chart |
| StatefulSet PostgreSQL, Deployment Valkey, Deployment MinIO + bucket job | 1 each | bundled subcharts |
| Ingress: ui, api (with `/dex`), registry | 3 | upstream chart |
| Secrets: `terrakube-openldap-secrets` (your users), `terrakube-dex-ldap-bind` | 2 | this chart |
| Secrets: api, executor, registry, ui, dex config | 5 | upstream chart, from `--set-string` values |
| PodDisruptionBudgets | 4 | upstream chart |
| NetworkPolicies, PodMonitor | optional | this chart (`networkPolicies.enabled`, `monitoring.podMonitor.enabled`) |

## Design decisions and their sources

| Decision | Why | Source |
|---|---|---|
| Local users through OpenLDAP, not Dex static passwords | Terrakube needs a `groups` claim; Dex's built-in password database has none | [User Authentication (DEX)](https://docs.terrakube.io/getting-started/deployment/user-authentication-dex), [Security](https://docs.terrakube.io/how-it-works/security) |
| Our own LDIF Secret, `security.existingSecret: true` | Otherwise the chart ships public demo users (`admin@example.com` / `admin`) | chart `secret-openldap.yaml`, [Minikube](https://docs.terrakube.io/getting-started/deployment/minikube) |
| Dex bind password from a Secret via `$LDAP_BIND_PASSWORD` | Dex expands environment variables in connector config (`DEX_EXPAND_ENV`, default on) | Dex 2.44 `pkg/featureflags` |
| Passwords passed with `--set-string`, never in values | The upstream chart renders its Secrets from plain values and has no `existingSecret` for the OpenLDAP admin password | chart `deployment-openldap.yaml`, `secrets-*.yaml` |
| Two replicas of API, executor, registry, UI; one Dex | Valkey makes multi-replica safe; Dex memory storage is per pod | [Self-Hosted Agents](https://docs.terrakube.io/getting-started/deployment/self-hosted-agents), [Architecture](https://docs.terrakube.io/how-it-works/design-and-architecture) |
| `TokenMaxDays=30`, `TokenAllowPatIssuance=false`, `DexAudienceValidation=true` | Recommended production controls | [Recommended Settings](https://docs.terrakube.io/getting-started/recommended-settings) |
| `TerraformLoginEnabled=true` with `/oauth/callback` redirect URI | Revocable CLI tokens through the Terrakube broker; HTTPS only | [CLI-driven Workflow](https://docs.terrakube.io/run-terraform/workspaces/cli-driven-workflow) |
| HTTP state backend on | Chart default; executor writes state through the API with scoped tokens | [Executor HTTP State Backend](https://docs.terrakube.io/getting-started/deployment/http-state-backend) |
| Namespace `terrakube` | the chart's nginx `proxy-set-headers` annotation references `terrakube/custom-headers` | chart `configMap-ingress.yaml` |
| Resource requests and limits | not documented; starting points marked `[assume]` in the values | |

Where state is stored and how to move it to Azure Blob storage is in `docs/storage.md`.
Everything Azure (Blob, PostgreSQL Flexible Server, Key Vault, Entra ID, dynamic credentials, Azure DevOps, AKS) is in `docs/azure.md`.
Deploying through Flux, with secrets from a key vault or SOPS, is in `docs/gitops-flux.md` and `flux/`.
Known limits of the local-user model and the path to production are in `docs/production.md`.
Day-2 procedures (adding users, backups, upgrades, rotation) are in `docs/operations.md`.
