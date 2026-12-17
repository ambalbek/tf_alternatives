# State storage

Where Terrakube keeps Terraform state and the other run artifacts, what the kit uses by
default, and how to move that storage to an Azure Storage Account.

Sources: [Architecture](https://docs.terrakube.io/how-it-works/design-and-architecture),
[Storage backend](https://docs.terrakube.io/getting-started/deployment/storage-backend),
[Azure Storage Account](https://docs.terrakube.io/getting-started/deployment/storage-backend/azure-storage-account),
[Executor HTTP State Backend](https://docs.terrakube.io/getting-started/deployment/http-state-backend),
[Terraform State](https://docs.terrakube.io/run-terraform/workspaces/terraform-state),
chart templates `configMap-api.yaml`, `configMap-executor.yaml`, `configMap-registry.yaml` at tag `terrakube-4.7.20`.

## 1. What is stored, and where

Terrakube keeps metadata in PostgreSQL and every file-shaped artifact in one object storage
backend. The backend is shared by the API, the executor and the registry.

| Data | Container or prefix | Written by | Read by |
|---|---|---|---|
| Terraform state, one object per version | `tfstate` | API (HTTP state backend) | API for the States tab and `terraform_remote_state`, executor at the start of a run |
| Run output and step logs, archived in parts while a step runs | `tfoutput` | executor | API for the Console tab |
| Saved plans and plan artifacts | `tfoutput` | executor | executor in the apply step |
| Module archives for the private registry | `registry` | API | registry |
| Cached Terraform and OpenTofu binaries, workspace content | `content` | executor, API | executor |

On Azure these are four containers. On S3-compatible storage, including the bundled MinIO,
they are prefixes inside a single bucket. Objects are keyed by organization ID and workspace
ID; the HTTP backend path shows the hierarchy:

```
/tfstate/v1/organization/{organizationId}/workspace/{workspaceId}/backend/terraform.tfstate
```

The exact object names inside the containers are not documented. Treat the containers as
opaque and use the UI or API to read state.

How a state write happens with the chart defaults (`storage.httpBackend: true`):

1. The executor generates `terrakube_override.tf` pointing Terraform at the API's HTTP backend and hands it a token scoped to that workspace and valid for the job.
2. Terraform in the executor pushes state to the API.
3. The API validates the token and persists the state version to the `tfstate` container.
4. Plans, logs and artifacts bypass the API: the executor writes them to `tfoutput` directly, so the executor still needs storage credentials even with the HTTP backend on.

Every version is kept. The workspace's **States** tab lists them, shows the JSON and a
resource diagram, and offers a download. The `history` API returns the same list.
The API rejects state uploads larger than `TerraformStateMaxSizeBytes`, 100 MiB by default
(`terrakube.api.properties.stateMaxSizeBytes` in the values).

## 2. Default in this kit: bundled MinIO

| Item | Value | Where |
|---|---|---|
| Service | `terrakube-minio:9000`, S3 API | MinIO subchart |
| Bucket | `terrakube` | `terrakube.minio.defaultBuckets` |
| Credentials | `rootUser: terrakube`, password from `MINIO_ROOT_PASSWORD` in `secrets.local/secrets.env` | passed with `--set-string` |
| Volume | one PersistentVolumeClaim, 20Gi | `terrakube.minio.persistence.size` |
| Replicas | 1 | subchart default |

What this means operationally:

- A single pod and a single volume. The PVC's StorageClass decides durability.
- Growth: state is small, but logs, plans and cached binaries accumulate. Watch the PVC; resize by raising `persistence.size` if the StorageClass allows expansion.
- Backup: mirror the bucket with the MinIO client, or snapshot the volume together with a PostgreSQL dump taken at the same time (see docs/operations.md). State rows in PostgreSQL point at objects, so the two backups must match.
- The docs call the bundled storage evaluation-grade ([Helm Chart](https://docs.terrakube.io/getting-started/deployment/helm-chart)). Use it for labs and first contact, not for production state.

## 3. Azure Storage Account

Terrakube authenticates to Blob storage with a storage account access key. Keyless access
through a managed identity or workload identity is not documented for Azure; only S3 has a
documented role-based mode.

### 3.1 Create the account and containers

Azure CLI, not Terrakube documentation. The first two commands come from the Terrakube
requirement list (four containers); the rest are protection settings worth having for state.

```bash
RG=rg-terrakube; ACCOUNT=tkstate$RANDOM; REGION=westeurope

az storage account create --name "$ACCOUNT" --resource-group "$RG" --location "$REGION" \
  --sku Standard_ZRS --kind StorageV2 --allow-blob-public-access false --min-tls-version TLS1_2

for c in registry tfstate tfoutput content; do
  az storage container create --name "$c" --account-name "$ACCOUNT" --auth-mode login
done

# Versioning and soft delete: recovery from accidental deletion or overwrite.
az storage account blob-service-properties update --account-name "$ACCOUNT" --resource-group "$RG" \
  --enable-versioning true --enable-delete-retention true --delete-retention-days 30 \
  --enable-container-delete-retention true --container-delete-retention-days 30

az storage account keys list --account-name "$ACCOUNT" --resource-group "$RG" --query '[0].value' -o tsv
```

Expected: `az storage container list --account-name "$ACCOUNT" --auth-mode login -o table`
lists `content`, `registry`, `tfoutput`, `tfstate`.

Optional, recommended for production: restrict the account firewall to your cluster's egress
addresses or a private endpoint. With a private endpoint the cluster's DNS must resolve
`<account>.blob.core.windows.net` to the private IP, otherwise the API, executor and
registry pods cannot reach it.

### 3.2 Configure the kit

1. Put the key next to the other install-time secrets. Nothing else in the kit ever sees it in clear text.

   ```bash
   echo "AZURE_STORAGE_KEY=<key from the last command>" >> secrets.local/secrets.env
   ```

2. Edit `values/storage-azure.yaml`:

   ```yaml
   terrakube:
     storage:
       defaultStorage: false
       azure:
         storageAccountName: "tkstate12345"
         storageAccountResourceGroup: "rg-terrakube"
         storageAccountAccessKey: ""      # filled by --set-string from AZURE_STORAGE_KEY
   ```

3. Render, then install with the overlay:

   ```bash
   EXTRA_VALUES="-f values/storage-azure.yaml" scripts/render.sh
   EXTRA_VALUES="-f values/storage-azure.yaml" CONFIRM=yes scripts/install.sh
   ```

Keep `EXTRA_VALUES` on every later `install.sh` run, or the release falls back to MinIO.

### 3.3 What the chart renders

Verified with `helm template` on this kit.

| Component | ConfigMap keys | Secret keys |
|---|---|---|
| API | `StorageType=AZURE`, `AzureAccountName` | `AzureAccountKey` |
| Executor | `TerraformStateType=AzureTerraformStateImpl`, `AzureTerraformStateStorageAccountName`, `AzureTerraformStateResourceGroup`, `AzureTerraformStateStorageContainerName=tfstate`, `TerraformOutputType=AzureTerraformOutputImpl`, `AzureTerraformOutputAccountName`, `TerraformStateHttpBackend=true` | `AzureTerraformStateStorageAccessKey`, `AzureTerraformOutputAccountKey` |
| Registry | `RegistryStorageType=AzureStorageImpl`, `AzureAccountName` | `AzureAccountKey` |
| MinIO | not deployed; its Deployment, Service, Secret and PVC disappear | |

Switching an existing release from MinIO to Azure removes the MinIO PersistentVolumeClaim
only if your StorageClass reclaim policy deletes it; check `kubectl get pvc -n terrakube`
afterwards.

### 3.4 Verify after install

```bash
scripts/smoke-test.sh                                  # endpoints up
kubectl -n terrakube get pods | grep -i minio          # expected: no output
```

Run one plan in a CLI-driven workspace (`examples/cli-workspace`), then:

```bash
az storage blob list --container-name tfoutput --account-name "$ACCOUNT" --auth-mode login -o table | head
```

Expected: objects appear under a path containing the organization and workspace IDs. After
an apply, the same for `tfstate`, and the workspace's **States** tab shows version 1.

### 3.5 Key rotation

1. Regenerate the key you are **not** using: `az storage account keys renew --key secondary ...`.
2. Update `AZURE_STORAGE_KEY` in `secrets.env` to the new key, run `scripts/install.sh`. API, executor and registry restart because their Secrets change.
3. Regenerate the old key.

Jobs running during the restart fail and can be re-run; schedule a quiet window.

### 3.6 Network requirements

| From | To | Port |
|---|---|---|
| API pods | `<account>.blob.core.windows.net` | 443 |
| Executor pods, including any on-prem executor release | same | 443 |
| Registry pods | same | 443 |

The optional NetworkPolicies in the chart already allow egress on 443 to public ranges.
Private endpoints land in a private range: add that CIDR to `networkPolicies.extraApiEgress`
and `extraExecutorEgress`, and remove it from `privateCidrs` exclusions if it overlaps.

### 3.7 Limitations and gaps

- Access-key authentication only. If your policy forbids storage keys, Azure is not usable with Terrakube today; S3 with IAM role authentication is the documented keyless option.
- No documented procedure to migrate existing state between backends. Moving from MinIO to Azure later means copying objects with the MinIO client and `azcopy`, then switching the overlay. Untested here. Choose the backend before production data exists.
- No application-level encryption. Azure's server-side encryption covers data at rest; add a customer-managed key on the account if required.
- Presigned redirects for module downloads exist (`AzureBlobPresignedRedirectEnabled` on the registry) but are off by default and need clients to reach the storage endpoint directly ([Amazon Cloud Storage](https://docs.terrakube.io/getting-started/deployment/storage-backend/amazon-cloud-storage), section on presigned URLs).

### 3.8 Troubleshooting

| Symptom | Likely cause | Check |
|---|---|---|
| API or executor logs show HTTP 403 `AuthenticationFailed` from blob storage | wrong or rotated key, or the key was passed with surrounding whitespace | compare `kubectl -n terrakube get secret terrakube-api-secrets -o jsonpath='{.data.AzureAccountKey}' \| base64 -d` with the Azure key |
| 404 `ContainerNotFound` | one of the four containers missing | `az storage container list` |
| Runs stay `pending`, then fail with storage errors | storage account firewall blocks the cluster, or private DNS not resolved | `kubectl -n terrakube run -it --rm dns --image=busybox:1.37.0 -- nslookup <account>.blob.core.windows.net` |
| State versions visible in the UI but downloads fail | API can list rows in PostgreSQL but the object is missing | bucket versioning and soft delete let you undelete it in Azure |

## 4. Other backends

| Backend | Overlay | Credentials | Notes |
|---|---|---|---|
| AWS S3 | `values/storage-s3.yaml` | none with `AwsEnableRoleAuth`; bind the IAM role to the three ServiceAccounts | the only documented keyless mode |
| Google Cloud Storage | not provided | service-account JSON key in values | documented, but the key would be inline; ask if you need it |
| External MinIO or S3-compatible | adapt `storage-s3.yaml` with `terrakube.storage.minio.*` | access key and secret | tuning variables `AwsEndpointRegion`, `AwsPathStyleAccess`, `AwsChunkedEncodingEnabled`, `AwsChecksumValidationEnabled` |

For the other Azure pieces (database, Key Vault, Entra ID, dynamic credentials, AKS) see `docs/azure.md`.
