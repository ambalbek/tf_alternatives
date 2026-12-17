# From "deploy anywhere" to production

The base values run everything inside one namespace so the chart installs on any cluster.
This page lists what to change, in the order that removes the most risk first, and ends
with the comparison against HCP Terraform.

## 1. Move data services out of the cluster

The docs call the bundled PostgreSQL, MinIO and Valkey "for evaluation only" ([Helm Chart](https://docs.terrakube.io/getting-started/deployment/helm-chart)). The Bitnami images are the frozen `bitnamilegacy` repository.

| Service | Overlay | Secret at install time |
|---|---|---|
| PostgreSQL | `values/external-postgresql.yaml` | `EXTERNAL_POSTGRES_PASSWORD` in `secrets.env` |
| Object storage S3 | `values/storage-s3.yaml` (IAM role auth, documented) | none |
| Object storage Azure | `values/storage-azure.yaml` | `AZURE_STORAGE_KEY` in `secrets.env` |
| Object storage GCS | not provided here; the documented path needs a service-account JSON key in values | |
| Redis / Valkey | set `terrakube.api.defaultRedis: false` and `terrakube.api.properties.redisHostname/redisPort/redisPassword`, TLS via `TerrakubeRedisSSL` env on API and executor ([External Redis](https://docs.terrakube.io/getting-started/deployment/external-redis)) | `redisPassword` by `--set-string` |

Keyless access to Azure Blob or GCS is not documented by Terrakube; only `AwsEnableRoleAuth` is. The Azure procedure, verification and rotation steps are in docs/storage.md.

## 2. Replace local users with your identity provider

`values/auth-disabled.yaml` is the interim state: OpenLDAP off, Dex running with an empty local password database, no possible login. Use it when the identity provider is not ready; swap it for the IdP overlay later.

`values/idp-entra-id.yaml` switches Dex to Microsoft Entra ID and turns OpenLDAP off. Okta is not documented by Terrakube; use the Dex generic `oidc` connector the same way (issuer, clientID, clientSecret, `insecureEnableGroups: true`, and a groups claim configured in Okta). Team names then equal IdP group display names.

## 3. TLS everywhere

Terraform and OpenTofu refuse a plain-HTTP registry or remote backend ([Ingress Configuration](https://docs.terrakube.io/getting-started/deployment/ingress-configuration)). Use `scripts/configure.sh <domain> https <cluster-issuer>` with cert-manager, or create the three TLS Secrets named in the values. On ROSA, ARO or OpenShift the router accepts Ingress objects; set `ingressClassName` to your router's class and drop the nginx-specific annotations. Terrakube documents no Route support.

## 4. Dex availability

Memory storage ties sessions to one Dex pod; a restart logs everyone out. Dex's own storage backends (`kubernetes`, `postgres`) allow more replicas, which Terrakube only hints at on its Keycloak page. If you need it, configure `terrakube.dex.config.storage` per the Dex documentation and raise `terrakube.dex.replicaCount`.

## 5. Executors inside the on-prem network

Second Helm release of the same upstream chart with only the executor enabled ([Self-Hosted Agents](https://docs.terrakube.io/getting-started/deployment/self-hosted-agents)). Values pattern:

```yaml
terrakube:
  executor: { enabled: true, apiServiceUrl: "https://api.<domain>", replicaCount: "2" }
  security: { useOpenLDAP: false, internalSecret: "" }   # same INTERNAL_SECRET via --set-string
  dex: { enabled: false }
  api: { enabled: false, defaultRedis: false, defaultDatabase: false,
         properties: { redisHostname: "<valkey reachable from on-prem>", redisPort: "6379", redisPassword: "" } }
  registry: { enabled: false }
  ui: { enabled: false }
  storage: { defaultStorage: false, ... same backend as the central install ... }
  ingress: { useTls: true, ui: { enabled: false }, api: { enabled: false, domain: "api.<domain>" },
             registry: { enabled: false, domain: "registry.<domain>" }, dex: { enabled: false } }
```

Then register the pool as an agent with its URL and pin workspaces to it:

```bash
curl -X POST "$API/api/v1/organization/$ORG_ID/agent" -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/vnd.api+json" \
  -d '{"data":{"type":"agent","attributes":{"name":"onprem","description":"datacenter pool","url":"http://<executor-endpoint>:8090"}}}'
curl -X PATCH "$API/api/v1/workspace/$WS_ID/relationships/agent" -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/vnd.api+json" -d '{"data":{"type":"agent","id":"<agent id>"}}'
```

Firewall rules this implies:

| Direction | Ports | Note |
|---|---|---|
| API (cluster) to on-prem executor | 8090 | push dispatch; needs VPN, private link or an allow-listed exposed endpoint |
| executor to API and registry hosts | 443 | results, state via HTTP backend, modules |
| executor to Valkey | 6379 or 6380 | live log stream; `LogViaApi` exists in the executor reference as an alternative but is not described further |
| executor to object storage | 443 or 9000 | plans, logs, binaries |
| executor to Git, release index, github.com, cloud and vSphere APIs | 443 | clone, binaries, Terraform work |

Dynamic credentials do not exist for vSphere; use sensitive workspace variables or a Variable Collection, or the documented OpenBao/Vault path.

## 6. Migration from HCP Terraform

Source: [Migrating to Terrakube](https://docs.terrakube.io/reference/migrating-to-terrakube), [CLI-driven Workflow](https://docs.terrakube.io/run-terraform/workspaces/cli-driven-workflow), [GitHub Actions](https://docs.terrakube.io/integrate/ci-cd-integration/github-actions).

`cloud` block changes:

```hcl
terraform {
  cloud {
    hostname     = "api.<domain>"      # was app.terraform.io
    organization = "<terrakube org>"   # was the HCP organization
    workspaces { name = "<workspace>" }  # or tags = [...] / tags = { env = "prod" }
  }
}
```

Token: `terraform login api.<domain>` (the broker is enabled in the values), or `credentials "api.<domain>" { token = "..." }` in the CLI config. In GitHub Actions keep `hashicorp/setup-terraform` and set `cli_config_credentials_hostname: api.<domain>` and `cli_config_credentials_token: ${{ secrets.TERRAKUBE_TOKEN }}`; the registry host needs its own credentials entry if private modules are used. Prefer the documented federated identity (GitHub OIDC to Terrakube, no stored token) once the team mapping is in place.

State, while HCP Terraform is suspended:

1. From a local copy: switch the `cloud` block, `terraform login`, `terraform init`, `terraform state push tf.state`.
2. Without a copy: start empty and `terraform import` the resources, or rebuild.

When the HCP API is back: `terraform login app.terraform.io`, switch the block, `terraform init -migrate-state`; or use the UI Workspaces Importer with an HCP API token, which copies name, description, Terraform version, execution mode, variables, tags and current state. Sensitive HCP variable values are write-only in HCP's API, so expect to re-enter them.

## 7. What Terrakube lacks compared with HCP Terraform

| HCP Terraform | Terrakube | Status |
|---|---|---|
| Sentinel | OPA policy sets with hard/soft/advisory levels, exemptions, nightly compliance ([Policy Governance](https://docs.terrakube.io/govern/policy-enforcement-opa)) | equivalent capability, different language |
| Audit trail of API actions | run creator and approver recorded, policy overrides recorded with justification; no API audit log, no export | no equivalent; ship ingress access logs and API stdout logs |
| Drift detection | scheduled plan-only template plus OPA or script and a notification ([Drift Detection](https://docs.terrakube.io/govern/drift-detection)); nightly policy re-evaluation is separate | pattern, not a built-in toggle |
| Run tasks | template `commands` hooks (`beforeInit`, `before`, `after`, `onFailure`) with Bash or Groovy | no external run-task protocol |
| Cost estimation | Infracost template; native estimates announced for 2.35 | partial |
| Agent pools (pull) | push-dispatched executors | no equivalent; needs network path from API |
| Variable sets | Variable Collections | equivalent |
| Notifications | Slack, Teams, generic webhook | equivalent |
| Run triggers | Run Triggers (2.34) | equivalent |
| State encryption at rest | none in the application; use bucket or storage-account encryption, versioning and soft delete | rely on the storage provider |
| Single hostname | three hostnames in chart 4.7.20; single domain announced for 2.35 | gap |
