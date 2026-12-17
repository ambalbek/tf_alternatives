# Optional overlays

Add any of these after `chart/values.yaml` on the Helm command line
(`EXTRA_VALUES="-f values/x.yaml -f values/y.yaml" scripts/install.sh`).
Maps merge; lists replace. Files that redefine `env` lists repeat the base entries on purpose.

| File | Purpose | Extra install-time secrets |
|---|---|---|
| `observability.yaml` | Prometheus metrics on port 9464 via the OpenTelemetry agent, PodMonitor | none |
| `external-postgresql.yaml` | Managed PostgreSQL instead of the bundled one | `terrakube.api.properties.databasePassword` |
| `storage-s3.yaml` | S3 bucket with IAM role authentication instead of MinIO | none (IRSA / Pod Identity) |
| `storage-azure.yaml` | Azure Storage Account instead of MinIO, full procedure in `docs/storage.md` | `terrakube.storage.azure.storageAccountAccessKey` |
| `local-lab.yaml` | Minikube/kind lab: 1 replica each, no PDBs, small resources and volumes; HTTPS via mkcert, see `docs/operations.md` | TLS Secrets + `secrets.local/lab-ca-values.yaml` |
| `auth-disabled.yaml` | No sign-in configured yet: OpenLDAP and local users off, Dex up with an empty password database. Swap for `idp-entra-id.yaml` later | none |
| `idp-entra-id.yaml` | Microsoft Entra ID sign-in instead of local users | Secret `terrakube-dex-connector` created by you |
