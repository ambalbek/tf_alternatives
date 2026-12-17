# Operations

## Users and groups (local sign-in)

Users live in `secrets.local/local-users.yaml` (gitignored, overrides `localUsers` in `chart/values.yaml`) and are rendered into the OpenLDAP LDIF Secret by `chart/templates/secret-openldap-users.yaml`.

Add a user:

```bash
scripts/hash-password.sh            # prompts for the password, prints {SSHA}...
```

Append to `localUsers.users` and to the `members` of the groups they belong to, then:

```bash
CONFIRM=yes scripts/install.sh
kubectl -n terrakube rollout status deploy/terrakube-openldap
```

The OpenLDAP pod restarts because the Secret checksum is part of its pod annotations [chart: deployment-openldap.yaml] and re-imports the LDIF. Existing sessions stay valid until their Dex token expires.

Rules that follow from the docs:

- A Terrakube team name must equal the LDAP group name, case sensitive ([Team Management](https://docs.terrakube.io/set-up/organizations/team-management)).
- Only members of `security.adminGroup` can create organizations and global variables ([Security](https://docs.terrakube.io/how-it-works/security)).
- A `groupOfNames` must have at least one member; the template refuses an empty group.

Change the admin password: new hash, edit the file, reinstall. There is no self-service flow.

## Backups

Terrakube documents only "back up the database before upgrading" ([Upgrading](https://docs.terrakube.io/getting-started/upgrading)) and "back up the database alongside signing secrets" ([Token Security](https://docs.terrakube.io/getting-started/deployment/token-security)). What actually holds state in this deployment:

| Data | Where | How to back up |
|---|---|---|
| Metadata: organizations, workspaces, variables, jobs, teams, tokens, policies | PostgreSQL | `pg_dump` (below) or managed-database snapshots |
| Terraform state, plans, logs, module zips, binary cache | MinIO bucket `terrakube` | MinIO `mc mirror` to another bucket, or enable bucket versioning; with S3/Azure/GCS use the provider's versioning and soft delete |
| Signing secrets, DB and storage passwords | `secrets.local/secrets.env` | Store in your password manager. Losing `PAT_SECRET` invalidates every issued token; losing `INTERNAL_SECRET` breaks API, executor and registry trust until all three are redeployed with the same new value |
| Local users | `secrets.local/local-users.yaml` | Same place |
| Values | this repository | git |

Logical dump of the bundled PostgreSQL (replace the release name if you changed it):

```bash
kubectl -n terrakube exec -i terrakube-postgresql-0 -- \
  env PGPASSWORD="$POSTGRES_PASSWORD" pg_dump -U terrakube -d terrakube -Fc > terrakube-$(date +%F).dump
```

Restore into a fresh install of the same Terrakube version, before the API runs (scale `deploy/terrakube-api` to 0 first):

```bash
kubectl -n terrakube exec -i terrakube-postgresql-0 -- \
  env PGPASSWORD="$POSTGRES_PASSWORD" pg_restore -U terrakube -d terrakube --clean --if-exists < terrakube-YYYY-MM-DD.dump
```

State objects and the database must come from the same point in time: a workspace row that points at a state version missing from storage breaks that workspace.

## Upgrades

Procedure from [Upgrading](https://docs.terrakube.io/getting-started/upgrading) and [Helm Chart](https://docs.terrakube.io/getting-started/deployment/helm-chart#upgrading):

1. Back up the database. Migrations only run forward.
2. Read the Upgrading page notes for every version between yours and the target, and the chart's `docs/upgrading.md`.
3. Bump `dependencies[0].version` in `chart/Chart.yaml`, run `helm dependency update chart` (replaces `chart/charts/*.tgz`), and set the four `version:` fields in `chart/values.yaml` to the matching Terrakube release. All four components must run the same version.
4. `scripts/render.sh`, then during a maintenance window with no running jobs: `CONFIRM=yes scripts/install.sh`.
5. Rolling order the docs ask for: API before executors. Helm applies both Deployments at once; if you need strict ordering, scale the executor to 0 first.

Rollback: restore the database backup, then install the previous chart and component versions. An older API against a migrated database is unsupported.

## Token rotation

| Token | Lifetime | Rotation |
|---|---|---|
| Personal access tokens, team tokens | capped at 30 days by `TokenMaxDays` in the values | users recreate them in User Settings or Settings > Teams; revoked or unknown token IDs are rejected ([Token Security](https://docs.terrakube.io/getting-started/deployment/token-security)) |
| `terraform login` tokens | 30 days (`TerraformLoginMaxDays`) | `terraform login <api-host>` again |
| `PAT_SECRET` (signing key) | manual | new value in `secrets.env`, reinstall; every existing PAT and team token stops validating (HMAC signature). Not described in the docs; inferred from how the key is used |
| `INTERNAL_SECRET` | manual | new value, reinstall; API, executor and registry restart together |
| LDAP admin / Dex bind password | manual | new value in `secrets.env`, reinstall; OpenLDAP and Dex restart |
| PostgreSQL, MinIO, Valkey passwords | manual | change in the service first, then in `secrets.env`, then reinstall. The bundled Bitnami charts do not rotate an existing database password on upgrade |

## Monitoring and logs

- Health: `GET /actuator/health/readiness` and `/liveness` on API 8080, executor 8090, registry 8075 [chart probes].
- Metrics: `values/observability.yaml` enables the OpenTelemetry Java agent with the Prometheus exporter on port 9464 for API, executor and registry, and a PodMonitor ([Open Telemetry](https://docs.terrakube.io/getting-started/deployment/open-telemetry)). Metric names are not documented; discover them from the endpoint.
- Logs: all components log to stdout; ship them with your cluster's log agent. Step output of runs is not in `kubectl logs` since 2.34 ([Executor Log Output](https://docs.terrakube.io/getting-started/deployment/executor-log-output)); it is in MinIO under `tfoutput/` and in the UI. Set `ExecutorLogsEchoToServiceLog=true` on the executor if your log pipeline must have it.
- Alerts worth having: pods not ready, PVC usage on PostgreSQL and MinIO, Valkey down (the scheduler stops dispatching), certificate expiry, runs stuck `pending`.

## Scaling

- Executors: `terrakube.executor.replicaCount` equals the number of concurrent runs ([Self-Hosted Agents](https://docs.terrakube.io/getting-started/deployment/self-hosted-agents)). No autoscaling.
- API, registry, UI: horizontal, Valkey is already in place.
- Dex: stays at 1 with memory storage.
- Bundled PostgreSQL, MinIO and Valkey are single instances. See docs/production.md.

## Local lab over HTTPS (Minikube)

Plain http is good for `render.sh` and `smoke-test.sh` only: the UI's OpenID client (oidc-client-ts)
refuses to start the login on a non-localhost http origin ("Crypto.subtle is available only in secure
contexts"), which the UI shows as "Unable to reach the identity provider". A usable lab needs TLS.
This follows the docs page [Minikube + HTTPS](https://docs.terrakube.io/getting-started/deployment/minikube-+-https)
and [Custom CA Certs](https://docs.terrakube.io/getting-started/deployment/custom-ca-certs), adapted to the kit.

```bash
brew install minikube kubectl helm vfkit mkcert
minikube start --driver=vfkit --cpus 4 --memory 8g --profile terrakube-lab
minikube -p terrakube-lab addons enable storage-provisioner
minikube -p terrakube-lab addons enable ingress
D="$(minikube -p terrakube-lab ip).nip.io"          # names resolve from the Mac and from the pods

scripts/gen-secrets.sh                                # or ADMIN_PASSWORD=... scripts/gen-secrets.sh
mkcert -install                                       # once; adds the local CA to the macOS trust store (asks for your password)
mkcert -key-file secrets.local/lab-tls.key -cert-file secrets.local/lab-tls.crt "$D" "*.$D"
for n in ui api registry; do
  kubectl -n terrakube create secret tls tls-terrakube-$n --cert=secrets.local/lab-tls.crt --key=secrets.local/lab-tls.key \
    --dry-run=client -o yaml | kubectl apply -f -     # namespace must exist: kubectl create ns terrakube
done
# The API, registry and executor must trust the CA too (they call the Dex issuer over HTTPS):
{ echo "terrakube:"; echo "  security:"; echo "    caCerts:"; echo "      rootCA.pem: |"; sed 's/^/        /' "$(mkcert -CAROOT)/rootCA.pem"; } > secrets.local/lab-ca-values.yaml

scripts/configure.sh "$D" https                       # the cert-manager annotation is ignored without cert-manager
export EXTRA_VALUES="-f values/local-lab.yaml -f secrets.local/lab-ca-values.yaml"
scripts/render.sh && scripts/preflight.sh --egress && CONFIRM=yes scripts/install.sh
CURL_CA_BUNDLE="$(mkcert -CAROOT)/rootCA.pem" scripts/smoke-test.sh
```

Expected in the API, registry and executor logs: `Added 1 additional CA certificate(s) to system truststore`.
Then open `https://ui.$D` and sign in with `secrets.local/CREDENTIALS.txt`.

Cleanup: `minikube -p terrakube-lab delete`; the mkcert CA stays trusted until `mkcert -uninstall`.
