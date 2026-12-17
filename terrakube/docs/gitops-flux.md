# Deploying with Flux

## Chart in Git, or pulled from the public Helm repository?

| | Umbrella chart from this Git repo (recommended) | Upstream chart from `https://charts.terrakube.io` | Umbrella chart pushed to your OCI registry |
|---|---|---|---|
| Flux source | `GitRepository` | `HelmRepository` | `OCIRepository` |
| Extra templates (LDAP users Secret, Dex bind Secret, NetworkPolicies, PodMonitor) | rendered by the chart | lost; must become static YAML next to the HelmRelease | rendered by the chart |
| Upstream version pinning | vendored `chart/charts/terrakube-4.7.20.tgz`, bumped by commit | `spec.chart.spec.version`, can float with a semver range | baked into the OCI artifact |
| Needs network to charts.terrakube.io at reconcile time | no | yes | no |
| Review path for a change | pull request on this repo | pull request on the fleet repo | CI build plus tag |
| Fit | one or a few clusters, one team | you do not use the kit's templates | many clusters, environment promotion by tag |

Decision: keep the chart in Git. The deployment depends on the umbrella templates, and a
state-holding system should move versions only when someone reviews the change. Publish to
OCI later if you add clusters.

## How the pieces map

| Imperative (scripts) | GitOps (flux/) |
|---|---|
| `scripts/configure.sh` edits `chart/values.yaml` | run it once per environment, commit the result; Flux reads the file through `valuesFiles` |
| `scripts/gen-secrets.sh` writes `secrets.local/secrets.env` and `local-users.yaml` | one Secret `terrakube-secrets` whose single `values.yaml` key holds the six passwords and the local users; the HelmRelease merges it with one `valuesFrom` entry (Flux: `valuesKey` defaults to `values.yaml`) |
| `scripts/install.sh --set-string ...` | `HelmRelease` spec |
| `EXTRA_VALUES="-f values/x.yaml"` | more entries in `spec.chart.spec.valuesFiles` |
| `scripts/render.sh` | keep it as the pull-request check in CI (lint, template, placeholder scan) |

The HelmRelease must create release name `terrakube` in namespace `terrakube`. The release
name sets the bundled service names the API ConfigMap points at (`terrakube-postgresql`,
`terrakube-valkey`, `terrakube-minio`), and the namespace is referenced by the chart's nginx
header annotation.

## Secrets

Everything the chart needs at install time travels in **one** Secret, `terrakube-secrets`, with
**one** key, `values.yaml`, which is a Helm values document (the six passwords plus the local
users with hashed passwords). Flux merges it with a single `valuesFrom` entry. Two ways to
produce that Secret; pick one:

- **External Secrets Operator** (`flux/externalsecret.yaml`, default): the vault keeps one
  entry per value so each can be rotated alone, and the ExternalSecret's `target.template`
  (ESO Advanced Templating v2) assembles the values document. Rotation is a vault update; ESO
  rewrites the Secret and Flux upgrades the release on the next reconcile.
- **SOPS** (`flux/secret-values.example.yaml`): fill the same document by hand, encrypt it,
  commit it as `secret-values.sops.yaml` in place of `externalsecret.yaml`, and enable
  `decryption` on the Flux Kustomization.

Vault entries for the ESO route, same lengths and character sets as `scripts/gen-secrets.sh`:

```bash
for k in terrakube-pat-secret terrakube-internal-secret terrakube-ldap-admin-password \
         terrakube-postgres-password terrakube-minio-root-password terrakube-valkey-password; do
  az keyvault secret set --vault-name <vault> --name "$k" --value "$(openssl rand -hex 16)" -o none
done
az keyvault secret set --vault-name <vault> --name terrakube-admin-password-hash \
  --value "$(scripts/hash-password.sh)" -o none     # prompts for the admin UI password
```

Rules for the document:

- Do not set `localUsers.enabled` in it. `valuesFrom` is merged after `valuesFiles`, so a
  `true` there would override `values/auth-disabled.yaml` or an IdP overlay and break the
  render. The users block is simply ignored while local users are off.
- Add `terrakube.storage.azure.storageAccountAccessKey` only with `values/storage-azure.yaml`
  (commented in both files), and `terrakube.api.properties.databasePassword` only with
  `values/external-postgresql.yaml`.
- The document holds hashes for users but real passwords for the databases; it is a Secret in
  every sense. Keep it vault-sourced or SOPS-encrypted.

## Dependencies and ordering

- `dependsOn` in the HelmRelease for the ingress controller and cert-manager releases if Flux manages them too. Without them the first reconcile can succeed with Ingress objects nobody serves yet, which is harmless but confusing.
- A default StorageClass must exist before the first install, or the PostgreSQL and MinIO pods stay Pending until the 20-minute timeout.
- `values/observability.yaml` needs the PodMonitor CRD; add `dependsOn` for your monitoring stack or keep `monitoring.podMonitor.enabled: false`.

## Upgrades through Git

1. Bump `dependencies[0].version` in `chart/Chart.yaml`, run `helm dependency update chart`, and commit the new `chart/charts/*.tgz`. Set the four `version:` fields in `chart/values.yaml`.
2. Read the Terrakube Upgrading page notes for the new release, and back up PostgreSQL (docs/operations.md).
3. Open the pull request; CI runs `scripts/render.sh`.
4. Merge. Flux upgrades with `remediation.retries: 3`; a failed upgrade rolls back to the last successful revision because `remediateLastFailure: true`.

`driftDetection: enabled` makes Flux undo manual `kubectl edit` changes to chart-managed
objects. Keep it on; it is the point of GitOps for a system that holds credentials.

## Environments

Each environment needs its own hostnames and usually its own storage. Options:

- One directory per environment, each a copy of `chart/values.yaml` produced by `scripts/configure.sh`, selected with `valuesFiles`. Simple, some duplication.
- One `values.yaml` plus a small per-environment overlay. Hostnames appear in maps **and** in lists (Dex `staticClients[].redirectURIs`, the `env` lists), and Helm replaces lists, so the overlay must repeat those lists. Workable but easy to get wrong.
- The first option is the one `configure.sh` supports today.

## Validating a Flux change locally

```bash
scripts/gen-secrets.sh            # only to have secret-shaped inputs for render.sh
EXTRA_VALUES="-f values/storage-azure.yaml" scripts/render.sh
flux build helmrelease terrakube -n terrakube --path terrakube/flux   # if the Flux CLI is installed
```

`flux build` is optional; `render.sh` is the required gate because it also scans for leftover
placeholders and upstream demo credentials.
