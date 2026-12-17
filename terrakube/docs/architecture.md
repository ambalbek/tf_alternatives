# Architecture

Sources: [Architecture](https://docs.terrakube.io/how-it-works/design-and-architecture),
[Run Lifecycle](https://docs.terrakube.io/how-it-works/run-lifecycle), chart templates at tag `terrakube-4.7.20`.

## Components in this deployment

| Component | Image, port | Replicas | Needs | Notes |
|---|---|---|---|---|
| API | `azbuilder/api-server:2.34.3`, 8080 | 2 | PostgreSQL, Valkey, MinIO, Dex issuer, `PatSecret`, `InternalSecret` | Source of truth, scheduler, Terraform-compatible API, OIDC discovery and JWKS, HTTP state backend. Liquibase migrations run at start. |
| Executor | `azbuilder/executor:2.34.3`, 8090 | 2 | API, Valkey, MinIO, Git, registry host, release index, extensions repo | One job per pod, goes not-ready while busy. Secret arrives through an in-memory volume filled by an init container. |
| Registry | `azbuilder/open-registry:2.34.3`, 8075 | 2 | MinIO, Dex issuer, API service | Private module and provider registry. API address is hardcoded to the in-namespace service. |
| UI | `azbuilder/terrakube-ui:2.34.3`, 8080 | 2 | nothing at runtime | Browser calls API, registry and Dex directly. |
| Dex | Dex 2.44.0 (subchart 0.24.0), 5556 | 1 | OpenLDAP | Served at `https://<api-host>/dex`. Memory storage, so one pod. |
| OpenLDAP | `bitnamilegacy/openldap:2.6.10-debian-12-r4`, 1389 | 1 | the users LDIF Secret | Local users and groups. Stateless: re-imports the LDIF on restart. |
| PostgreSQL | Bitnami subchart, 5432 | 1 | PVC 8Gi | Bundled. Replace with a managed instance for production. |
| Valkey | Valkey subchart, 6379 | 1 | none | Scheduler locks and live log stream. Required for more than one API or executor replica. |
| MinIO | Bitnami subchart, 9000 | 1 | PVC 20Gi | State, plans, logs, module zips, cached Terraform binaries. Bucket `terrakube`. |

## Network flows

Inbound through the ingress controller on 443 (or 80 in http mode):

| From | To | Why |
|---|---|---|
| Browsers | UI, API, Dex under `/dex` | Sign-in and the app |
| Terraform or OpenTofu CLI, CI runners | API, registry | `cloud` block runs, `terraform login`, state push, module and provider downloads |
| GitHub, GitLab, Bitbucket, Azure DevOps | API | Webhooks (when a VCS provider is connected) |
| AWS STS, Entra ID, Google STS | API `/.well-known/openid-configuration`, `/.well-known/jwks` | Trust for dynamic credentials; must be reachable from the internet |

Inside the namespace and outbound:

| From | To | Why |
|---|---|---|
| API | PostgreSQL 5432, Valkey 6379, MinIO 9000 | Core state, locks and logs, objects |
| API | Executor service 8090 | Dispatches each step. The API calls the executor, never the reverse. |
| API | Its own public Dex URL | Validates user tokens against the issuer, so the API must reach its own ingress (hairpin) |
| API | GitHub API, releases.hashicorp.com, api.github.com, notification endpoints | Webhook management, PR comments, version lists, Slack/Teams/webhooks |
| Executor | API 8080, public API URL, Valkey, MinIO | Results, live logs, plans and logs; state through the API (HTTP backend) |
| Executor | Git hosts, registry host, release index, github.com (extensions), cloud APIs | Clone, modules, binaries, Terraform work |
| Registry | MinIO, API 8080, Dex issuer | Serve modules, validate tokens |
| Dex | OpenLDAP 1389 | Bind and search users and groups |

`chart/templates/networkpolicies.yaml` encodes exactly this matrix. Enable it with `networkPolicies.enabled: true` after the smoke tests pass.

## Sign-in flow with local users

1. The UI redirects to Dex at `https://<api-host>/dex`.
2. Dex shows the LDAP login form (email and password), binds to OpenLDAP as the root DN using the password from Secret `terrakube-dex-ldap-bind`, finds the user under `ou=users`, verifies the password, and collects the `groupOfNames` entries under `ou=Groups` that list the user as `member`.
3. Dex issues an ID token with `email` and `groups`. Terrakube compares `groups` against team names in each organization and against `security.adminGroup` for instance-admin rights. Names are case sensitive ([Troubleshooting](https://docs.terrakube.io/reference/troubleshooting)).

Limits of this model: no self-service password change, no MFA, no password policy. Changing a password means generating a new hash, editing `secrets.local/local-users.yaml` and running `scripts/install.sh` (the OpenLDAP pod restarts and re-imports the LDIF). For anything beyond a small team, switch to `values/idp-entra-id.yaml` or another Dex connector.

## On-prem execution

Terrakube agents are push-based: the API opens a connection to the executor's URL ([Agent API](https://docs.terrakube.io/api-reference/methods/agent), [Self-Hosted Agents](https://docs.terrakube.io/getting-started/deployment/self-hosted-agents)). Running executors inside an on-prem network therefore needs a route from the API to that network (VPN, private link, or an exposed executor endpoint with network allow-listing), plus outbound access from the executor to the API, registry, MinIO or your object store, Valkey, Git and the release index. Workspaces are pinned to an agent through the `agent` relationship on the workspace (`PATCH /workspace/{id}/relationships/agent`, OpenAPI spec) or `agent_id` in the Terraform provider's workspace resources. See docs/production.md for the second Helm release that runs only the executor.
