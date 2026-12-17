# STATUS — Terrakube deployment kit

Living state for humans and for Claude Code sessions (see `../CLAUDE.md`). Keep it short, keep
dates absolute, newest decisions at the top of the log.

## State (2026-12-16, night)

**Validated on a local Minikube lab, then torn down.** The owner signed in to the UI over HTTPS with the
local admin (bundled OpenLDAP) on 2026-12-16. The lab VM, `secrets.local/` and `rendered/` are deleted;
`chart/values.yaml` is back to the `terrakube.example.com` placeholders with https defaults. Homebrew
tools (minikube, kubectl, Helm 4, vfkit, mkcert) remain installed; the mkcert CA remains trusted on the Mac
(`mkcert -uninstall` removes it). Flux path untouched and untested on a cluster (owner: "skip Flux for now").

To recreate the lab: `docs/operations.md`, "Local lab over HTTPS (Minikube)" (about 15 minutes).

## Pending — owner inputs (nothing for Claude to build here)

| Item | Where | Status |
|---|---|---|
| Real base domain replacing `terrakube.example.com` | `chart/values.yaml` via `scripts/configure.sh <domain> https <issuer>` | open |
| This repo's Git URL | `flux/source-git.yaml` | open |
| ClusterSecretStore name | `flux/externalsecret.yaml` | open |
| Seven key-vault entries (6 passwords + `terrakube-admin-password-hash`) | commands in `docs/gitops-flux.md` | open |
| Auth mode: local admin (default) or none (`values/auth-disabled.yaml`) | `flux/helmrelease.yaml` valuesFiles | undecided; owner said "disable LDAP for now, configure later" |
| Identity provider for later | `values/idp-entra-id.yaml` is prepared | not started |
| Cluster prerequisites: ingress-nginx, cert-manager or TLS Secrets, default StorageClass, DNS x3, executor egress | `scripts/preflight.sh --egress` | unknown |

## Next actions when the owner comes back

1. If they report the first Flux reconcile: read HelmRelease status / pod logs they paste, compare
   with `docs/operations.md` troubleshooting, and `scripts/smoke-test.sh` expectations.
2. If they choose an IdP: wire `values/idp-entra-id.yaml` (or a new Dex connector overlay), create
   the `terrakube-dex-connector` Secret via ESO (add keys to `flux/externalsecret.yaml`), remove
   `auth-disabled.yaml` from `valuesFiles`, keep the admin group name consistent.
3. If they want Azure Blob for state: `values/storage-azure.yaml` + `docs/storage.md` procedure;
   the access key goes into the secrets document (commented block exists).
4. Check whether a newer upstream chart exists; upgrade procedure in `docs/gitops-flux.md`.

## Known gaps (documented, not fixable in the chart)

- No keyless Azure Blob auth (access key only); S3 IAM role is the only keyless storage mode.
- No documented backend migration between storage types; no Dex HA documentation (Dex runs 1 replica, memory storage).
- Executors are push-based; no outbound-only agents.
- No audit log, Sentinel or run tasks equivalents. Full table in `docs/production.md`.

## Decision log

- **2026-12-16** http lab mode cannot sign in: oidc-client-ts 3.5.0 (UI 2.34.3) throws "Crypto.subtle is
  available only in secure contexts" on a plain-http non-localhost origin; the UI shows "Unable to reach the
  identity provider". Lab moved to HTTPS with mkcert + `security.caCerts` (recipe in `docs/operations.md`).
  README, `configure.sh` warning and CLAUDE.md corrected (they claimed the UI works over http).
- **2026-12-16** First real deployment (Minikube). Two hardening assumptions were wrong and are fixed in
  `chart/values.yaml`: (a) api/executor/registry images run as user `heroku` (uid/gid 1000, verified with
  `id` inside the images), so `runAsNonRoot: true` needs `runAsUser: 1000` / `runAsGroup: 1000`;
  (b) bitnami `slapd` carries `cap_net_bind_service=eip`, so the OpenLDAP container must keep
  `allowPrivilegeEscalation` enabled and add `NET_BIND_SERVICE` back after `drop: ALL`. Also added
  `values/local-lab.yaml` and an `ADMIN_PASSWORD` override in `scripts/gen-secrets.sh`. Homebrew installs
  Helm 4 now; scripts verified under Helm 4.3.
- **2026-12-16** Benign at first install: the API container exits once (Liquibase before PostgreSQL is
  ready) and recovers on restart. `DynamicCredentialsService ... public-key.pem` ERROR in the API log is
  expected while dynamic credentials are not configured.
- **2026-12-16** Flux secrets consolidated: one Secret `terrakube-secrets`, one `values.yaml` key
  (passwords + local users), built by an ESO `target.template` from per-item vault entries; SOPS
  alternative in `flux/secret-values.example.yaml`. Removed `secret-local-users.example.yaml`.
- **2026-12-16** `scripts/render.sh` now fails while hostnames are still `terrakube.example.com`.
- **2026-12-16** Added `values/auth-disabled.yaml` (OpenLDAP and local users off, Dex with empty
  password DB) at owner's request; documented that nobody can sign in in that state.
- **2026-12-16** Flux manifests added; decision: keep the umbrella chart in Git (GitRepository
  source), not the public Helm repo, because the kit's own templates are needed.
- **2026-12-16** Storage documented: MinIO default, Azure Blob via access key (`docs/storage.md`).
- **2026-12-16** Scope pivot: from environment-specific enterprise design to a self-contained
  chart deployable anywhere with local username/password (bundled OpenLDAP + hashed LDIF users).
- **2026-12-11** Project started: Terrakube 2.34.3 / chart 4.7.20 selected as HCP Terraform
  replacement; rules set (no invented keys, cite docs, secrets never inline, ask before cluster/IAM changes).

## Verification evidence (last run 2026-12-16)

- Live lab (Minikube 1.39, Kubernetes via vfkit, ingress-nginx addon 1.15, Helm 4.3): all 9 pods Running,
  6/6 smoke-test endpoints over HTTPS with a validated chain, CA import logged by API/registry/executor,
  LDIF import verified with ldapsearch, owner confirmed UI sign-in.

- Default render: 11 Secrets, 10 Services, 8 Deployments, 3 Ingresses; no placeholders, no
  upstream demo credentials, no example.com hosts after `configure.sh`.
- Auth-disabled render: no OpenLDAP objects, no users Secret, no Dex bind Secret; Deployments
  dex, minio, valkey, api, executor, registry, ui.
- Flux merge simulation: passwords land in the postgresql/minio/valkey/api Secrets, LDIF has the
  admin user and both groups, Dex bind Secret carries the LDAP password; SOPS example key set
  identical to the ESO template; `helm lint` clean.
- All 27 docs.terrakube.io links cited in the kit return HTTP 200.
