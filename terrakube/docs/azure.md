# Running Terrakube on Azure

Everything in this kit that is Azure-specific, in one place: where each setting lives, what you
create in Azure, how the secret reaches the cluster, and the doc page each choice comes from.
Generic steps (hostnames, TLS, install) are in the README; this page only adds the Azure parts.

Legend: **[docs]** = docs.terrakube.io, **[chart]** = verified in the vendored chart templates,
**[dex]** / **[eso]** = Dex or External Secrets Operator documentation, **[assume]** = my assumption.

## 0. What a production deployment on Azure looks like

| Concern | Azure service | Kit piece | Secret delivery |
|---|---|---|---|
| Cluster | AKS with ingress-nginx and cert-manager | `chart/values.yaml` (hostnames via `scripts/configure.sh`) | none |
| State, plan output, uploads, registry files | Storage Account with containers `tfstate`, `tfoutput`, `content`, `registry` | `values/storage-azure.yaml` | storage account access key |
| Database | Azure Database for PostgreSQL Flexible Server | `values/external-postgresql.yaml` | database password |
| Log streaming cache (optional) | Azure Cache for Redis | three `api.properties.redis*` values, see section 4 | Redis access key |
| Secrets for Flux | Key Vault + External Secrets Operator with Workload Identity | `flux/externalsecret.yaml` | the vault is the source |
| Sign-in | Entra ID through Dex's Microsoft connector | `values/idp-entra-id.yaml` | app client secret |
| Cloud credentials for runs | Entra app registration with a federated credential (no stored secret) | `scripts/gen-dynamic-credentials.sh`, section 7 | none |
| Source control | GitHub or Azure DevOps (caveat in section 8) | UI, per organization | OAuth app or PAT |

Order that works: storage account and database first (they are install-time values), then the
install with local admin or `auth-disabled`, then Entra ID, then dynamic credentials per workspace.
Storage cannot be switched later without a manual copy: Terrakube documents no migration between
backends.

## 1. Storage Account for state and artifacts

Source: [Azure Storage Account](https://docs.terrakube.io/getting-started/deployment/storage-backend/azure-storage-account) **[docs]**.
The full procedure with verification, key rotation and troubleshooting is in `docs/storage.md`; this is the summary.

1. One storage account, four containers: `content`, `registry`, `tfoutput`, `tfstate` **[docs]**.
   Blob versioning and soft delete are not required by Terrakube but are the only way to recover an
   overwritten state **[assume]**; the `az` commands are in `docs/storage.md` 3.1.
2. Authentication is the **account access key** only. Keyless access (managed identity, workload
   identity, SAS) is not documented for Azure; only S3 has a role-based mode **[docs: Storage backend]**.
3. Values (`values/storage-azure.yaml`):

   ```yaml
   terrakube:
     storage:
       defaultStorage: false                # also removes the bundled MinIO [chart: Chart.yaml condition]
       azure:
         storageAccountName: "<account>"
         storageAccountResourceGroup: "<resource group>"
         storageAccountAccessKey: ""        # never here; see below
   ```

4. Key delivery:
   - Scripts: `AZURE_STORAGE_KEY=<key>` in `secrets.local/secrets.env`; `install.sh` passes it as
     `terrakube.storage.azure.storageAccountAccessKey`.
   - Flux: vault entry `terrakube-azure-storage-key`, uncomment the `azureStorageKey` data entry and the
     `storage.azure.storageAccountAccessKey` line in `flux/externalsecret.yaml`, and add
     `terrakube/values/storage-azure.yaml` to `valuesFiles`.
5. Network: the API, executor and registry pods need outbound HTTPS to `<account>.blob.core.windows.net`.
   With a private endpoint, the AKS cluster must resolve that name to the private IP **[assume]**.

Terraform itself never sees Azure credentials: the CLI talks to Terrakube's HTTP state backend and the
API writes to the `tfstate` container **[docs: Executor HTTP State Backend]**.

## 2. Azure Database for PostgreSQL

Source: [PostgreSQL](https://docs.terrakube.io/getting-started/deployment/database-backend/postgresql) **[docs]**.
Overlay: `values/external-postgresql.yaml` (sets `api.defaultDatabase: false`, which also removes the bundled PostgreSQL **[chart]**).

| Value | Azure Flexible Server |
|---|---|
| `api.properties.databaseHostname` | `<server>.postgres.database.azure.com` |
| `api.properties.databaseName` / `databaseUser` | a database and a role you create; the kit uses `terrakube` for both |
| `api.properties.databasePort` | `5432` |
| `api.properties.databaseSslMode` | `require` at minimum; the kit sets `verify-full`. Accepted values: disable, allow, prefer, require, verify-ca, verify-full **[docs]** |
| `api.properties.databasePassword` | scripts: `EXTERNAL_POSTGRES_PASSWORD` in `secrets.env`; Flux: `terrakube.api.properties.databasePassword` in the secrets document |

Notes:

- Flexible Server certificates chain to public roots that the Java truststore already contains, so
  `verify-full` normally needs nothing extra **[assume]**. If the API logs a PKIX error, add the server CA
  through `security.caCerts` ([Custom CA Certs](https://docs.terrakube.io/getting-started/deployment/custom-ca-certs) **[docs]**).
- Allow the AKS egress IP or use a private endpoint; Flexible Server rejects everything else by default.
- Terrakube runs Liquibase migrations at API start-up with this user, so it needs ownership of the
  database (seen in the API log during the lab) **[assume: role scope]**.
- Entra-only authentication to PostgreSQL (token instead of password) is not documented by Terrakube.

## 3. Key Vault and External Secrets (Flux path)

The kit's Flux layout expects one `ClusterSecretStore` and reads these vault secrets
(`flux/externalsecret.yaml`, `docs/gitops-flux.md`):

```
terrakube-pat-secret  terrakube-internal-secret  terrakube-ldap-admin-password
terrakube-postgres-password  terrakube-minio-root-password  terrakube-valkey-password
terrakube-admin-password-hash  [terrakube-azure-storage-key]
```

Recommended authentication is Workload Identity **[eso]**: a Kubernetes ServiceAccount annotated
with the client id of a managed identity or app registration, a federated credential on that identity
for the AKS OIDC issuer, and a store that references the ServiceAccount:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: eso-azure-kv
  namespace: external-secrets
  annotations:
    azure.workload.identity/client-id: "<client id>"
    azure.workload.identity/tenant-id: "<tenant id>"
---
apiVersion: external-secrets.io/v1
kind: ClusterSecretStore
metadata:
  name: azure-keyvault               # the name referenced in flux/externalsecret.yaml
spec:
  provider:
    azurekv:
      authType: WorkloadIdentity
      vaultUrl: "https://<vault>.vault.azure.net"
      serviceAccountRef:
        name: eso-azure-kv
        namespace: external-secrets
```

Grant the identity the `Key Vault Secrets User` role on the vault (RBAC vaults) or a `get`/`list`
secrets access policy **[assume: Azure side]**. The `remoteRef.key` values above are plain secret names;
`secret/<name>` is the explicit form **[eso]**.

## 4. Azure Cache for Redis (optional)

The bundled Valkey is "for testing only" **[docs: External Redis]**; it is required whenever a
component runs more than one replica. On Azure
([External Redis](https://docs.terrakube.io/getting-started/deployment/external-redis) **[docs]**):

```yaml
terrakube:
  api:
    defaultRedis: false                          # removes the bundled Valkey [chart: Chart.yaml condition]
    properties:
      redisHostname: "<name>.redis.cache.windows.net"
      redisPort: "6380"                          # TLS port
      redisPassword: ""                          # access key; deliver as a secret, see docs/production.md section 1
```

The same page documents TLS and truststore settings (`TerrakubeRedisSSL`, `TerrakubeRedisTruststore*`)
for the API and executor; Azure Cache uses a public CA, so the truststore settings are normally not needed **[assume]**.

## 5. Entra ID sign-in

Sources: [Azure Active Directory](https://docs.terrakube.io/getting-started/user-management/azure-active-directory) **[docs]**,
[Dex Microsoft connector](https://dexidp.io/docs/connectors/microsoft/) **[dex]**. Overlay: `values/idp-entra-id.yaml`.

Azure side:

1. App registration (single tenant). Web redirect URI: `https://api.<domain>/dex/callback` **[docs]**.
2. Client secret; note the application (client) id and the tenant id.
3. API permissions: delegated `Directory.Read.All` with admin consent **[docs]** **[dex]**. Without it Dex
   cannot read group membership and Terrakube receives no `groups` claim, so nobody has any permission.
   Consent URL: `https://login.microsoftonline.com/<tenant>/adminconsent?client_id=<client id>` **[dex]**.
4. Security groups for Terrakube roles, for example `TERRAKUBE_ADMIN`. Dex sends group **display names**
   by default (`groupNameFormat: name`) **[dex]**; team names in Terrakube must match them exactly, case
   sensitive. `onlySecurityGroups: true` in the overlay drops Microsoft 365 groups and mailing lists **[dex]**.

Kit side:

1. Fill `tenant` and `adminGroup` in `values/idp-entra-id.yaml` (`adminGroup` is the display name of
   the admin security group, the only group allowed to create organizations **[docs: Security]**).
2. Create the connector Secret. Scripts:

   ```bash
   kubectl -n terrakube create secret generic terrakube-dex-connector \
     --from-literal=clientID=<client id> --from-literal=clientSecret=<client secret>
   ```

   Flux: a second ExternalSecret, because Dex reads these as environment variables, not Helm values:

   ```yaml
   apiVersion: external-secrets.io/v1
   kind: ExternalSecret
   metadata: { name: terrakube-dex-connector, namespace: terrakube }
   spec:
     refreshInterval: 1h
     secretStoreRef: { kind: ClusterSecretStore, name: azure-keyvault }
     target: { name: terrakube-dex-connector, creationPolicy: Owner }
     data:
       - { secretKey: clientID,     remoteRef: { key: terrakube-entra-client-id } }
       - { secretKey: clientSecret, remoteRef: { key: terrakube-entra-client-secret } }
   ```

3. Install with the overlay instead of `auth-disabled.yaml` (scripts: `EXTRA_VALUES="-f values/idp-entra-id.yaml"`;
   Flux: swap the entry in `valuesFiles`). The overlay turns OpenLDAP and local users off; the `localUsers`
   block in the Flux secrets document is then ignored.
4. First login: a member of the admin group signs in, creates the organization, and creates teams whose
   names equal Entra group display names ([Team Management](https://docs.terrakube.io/user-guide/organizations/team-management) **[docs]**).

Rotation of the client secret: new secret in Entra, update the vault entry (Flux) or the Secret (scripts),
restart Dex (`kubectl -n terrakube rollout restart deploy/terrakube-dex`); Dex reads the environment at start **[dex]**.

## 6. Dynamic credentials for the azurerm provider

Sources: [Dynamic Provider Credentials](https://docs.terrakube.io/user-guide/workspaces/dynamic-provider-credentials) and
[Azure Dynamic Provider Credentials](https://docs.terrakube.io/user-guide/workspaces/dynamic-provider-credentials/azure-dynamic-provider-credentials) **[docs]**.
Terrakube signs a per-run OIDC token; Entra trusts it through a federated credential, so no cloud secret is stored in any workspace.

Terrakube side (once):

1. `scripts/gen-dynamic-credentials.sh` creates an RSA key pair (private key in PKCS#8, as the docs require)
   and writes `secrets.local/dynamic-credentials-values.yaml` with `api.dynamicCredentials.*` plus the volume
   and mount at `/etc/terrakube/credentials` **[docs]** **[chart: dynamic-credentials.yaml]**. Install with it in
   `EXTRA_VALUES`. For Flux, copy the same `terrakube.api.dynamicCredentials` block into the secrets document.
2. Verify `https://api.<domain>/.well-known/openid-configuration` and `/.well-known/jwks` return the issuer and a key **[docs]**.
   Both must be reachable from the public internet, because Entra fetches the keys **[docs]**.

Azure side (per workspace, or per group of workspaces sharing one identity):

1. App registration + service principal, role assignment on the target scope (the sample uses
   `Contributor` on the subscription; narrow it **[assume]**).
2. Federated credential on the app **[docs: Terrakube repo `dynamic-credential-setup/azure`]**:

   | Field | Value |
   |---|---|
   | Issuer | `https://api.<domain>` |
   | Subject | `organization:<org name>:workspace:<workspace name>` |
   | Audience | `api://AzureADTokenExchange` |

3. Workspace environment variables (same source):

   | Variable | Value |
   |---|---|
   | `ENABLE_DYNAMIC_CREDENTIALS_AZURE` | `true` |
   | `WORKLOAD_IDENTITY_AUDIENCE_AZURE` | `api://AzureADTokenExchange` |
   | `ARM_USE_OIDC` | `true` |
   | `ARM_CLIENT_ID`, `ARM_TENANT_ID`, `ARM_SUBSCRIPTION_ID` | from the app registration and subscription |

Terrakube ships Terraform that creates all of this plus a sample workspace, using the Terrakube
provider with a personal access token: `dynamic-credential-setup/azure` in the Terrakube repository **[docs]**.

## 7. Azure DevOps as VCS provider

Source: [Azure DevOps](https://docs.terrakube.io/user-guide/vcs-providers/azure-devops) **[docs]**.

- The UI flow registers an Azure DevOps OAuth app. Microsoft has deprecated new OAuth apps; the docs point
  to a managed identity / service principal connection that is currently configurable only through the
  Terrakube API (pull request 2101) **[docs]**. Plan on GitHub if you can choose.
- Webhooks: Terrakube creates Azure DevOps service hooks (`git.push`, pull request events). Azure DevOps
  must reach `https://api.<domain>` from the internet **[docs]**. If it cannot, enable outbound polling on
  the API with `AzureDevOpsPollingEnabled=true` (interval `AzureDevOpsPollingInterval`, default 15000 ms) **[docs]**.

## 8. AKS notes

- Ingress: the values target ingress-nginx (`ingressClassName: nginx`, nginx annotations). Application
  Gateway Ingress Controller ignores those annotations; the `proxy-set-headers` one forwards the
  `Authorization` header and is needed **[chart: configMap-ingress.yaml]**, so stay on ingress-nginx **[assume]**.
- Images run as fixed UIDs and drop capabilities (see `chart/values.yaml`); this is compatible with the AKS
  `restricted` Pod Security Standard except for OpenLDAP, which needs `NET_BIND_SERVICE` and privilege
  escalation. Use Entra ID in production and OpenLDAP disappears.
- Egress the cluster needs: Docker Hub and ghcr.io (images), `releases.hashicorp.com`, `registry.terraform.io`,
  `github.com` (executor), `login.microsoftonline.com` and `graph.microsoft.com` (Dex login and groups),
  `<account>.blob.core.windows.net`, `<server>.postgres.database.azure.com`, `<vault>.vault.azure.net`.
  `scripts/preflight.sh --egress` checks the first group.
- Sizing starting points are marked `[assume]` in the values. Executors are the memory consumers;
  one executor pod runs one job.

## 9. Gaps specific to Azure

| Gap | Effect | Workaround |
|---|---|---|
| No keyless Blob access | storage account key in a Secret | rotate on a schedule (`docs/storage.md` 3.5), restrict the account's network |
| Entra-only auth to PostgreSQL not documented | database password in a Secret | Key Vault + rotation |
| Azure DevOps OAuth deprecated | UI connection flow may stop working | API-based managed identity connection, or GitHub |
| No backend migration | storage type fixed after first run | decide on Azure Blob before go-live |
| Dex single replica, memory storage | login unavailable during Dex restarts | accept, or move Dex storage out (undocumented by Terrakube) |
