# CLAUDE.md — tf_alternatives

Instructions for Claude Code sessions in this project. Read this first, then `terrakube/STATUS.md`
(the living state: what is done, what was decided, what is pending). Update STATUS.md at the end
of every session that changes anything.

## What this project is

Replacement for HCP Terraform (suspended 2026-12-11) with self-hosted **Terrakube**. The
deliverable is a deployment kit in `terrakube/`: an umbrella Helm chart that vendors the upstream
chart, overlays, Flux manifests, scripts and docs. The owner deploys it with **FluxCD from a
separate fleet repository**; the scripts are the imperative alternative and the offline validation
path. Nothing has ever been installed on a cluster from this kit. All validation is
`helm lint` + `helm template` offline.

## Working rules the owner set (do not relax them)

1. **Never invent Helm values keys, env vars or CLI flags.** Verify in the vendored chart
   (`terrakube/chart/charts/terrakube-*.tgz`), the docs source (github.com/terrakube-io/docs)
   or the application code. If a thing is undocumented, say so and stop on that item.
2. **Cite the doc page** for each configuration choice; mark chart-derived facts separately from
   docs-derived facts. Mark every assumption as such.
3. **Secrets never inline** in committed files. Imperative path: `secrets.local/` (gitignored)
   via `--set-string`. Flux path: one Secret `terrakube-secrets` from a key vault or SOPS.
4. **Ask before any action that changes cluster state or cloud IAM.** `kubectl apply`,
   `helm install`, `az`/`aws`/`gcloud` writes, Flux bootstrap: all need an explicit yes.
   Read-only cluster commands are fine.
5. Work step by step; when giving the owner steps to run, end each with the command and the
   expected output, then wait for the result.
6. Keep the three paths consistent when changing anything: `chart/values.yaml` + `values/*.yaml`
   (what), `scripts/` (imperative how), `flux/` (GitOps how), and the docs that describe them.

## Layout

```
terrakube/
  README.md            entry point: requirements, imperative install, Flux install, decisions table
  STATUS.md            living state and decision log  <-- read at session start, update at end
  chart/               umbrella chart "terrakube-platform"; values.yaml is the single source of config
    charts/            vendored upstream terrakube-<ver>.tgz (never edit; bump via Chart.yaml + helm dependency update)
    templates/         our additions: LDIF users Secret, Dex bind Secret, NetworkPolicies, PodMonitor
  values/              optional overlays (auth-disabled, idp-entra-id, storage-azure, storage-s3, external-postgresql, observability)
  flux/                GitRepository, ExternalSecret -> Secret terrakube-secrets, HelmRelease, Kustomizations, SOPS example
  scripts/             gen-secrets, configure, render, preflight, install, smoke-test, hash-password, lib
  docs/                architecture, operations, production (gaps table), storage, gitops-flux
  examples/            CLI-driven workspace sample
```

## Facts you will otherwise have to rediscover

- Upstream chart `https://charts.terrakube.io`, vendored version in `chart/Chart.yaml`
  (4.7.20 = Terrakube 2.34.3 as of 2026-12-16). Check for a newer release at session start if the
  task touches versions; docs at docs.terrakube.io lag the chart slightly.
- Release name must be `terrakube`, namespace must be `terrakube` (bundled service names and the
  nginx `proxy-set-headers: terrakube/custom-headers` annotation depend on it).
- Three hostnames are mandatory: `ui.`, `api.`, `registry.<domain>`; Dex is served under the API
  host at `/dex`. Hostnames appear in ~10 places in `chart/values.yaml` including inside lists;
  `scripts/configure.sh` rewrites them all. `render.sh` fails while they are still
  `terrakube.example.com`.
- Authorization is entirely via the Dex `groups` claim. Dex static passwords carry no groups, so
  "local username and password" = bundled OpenLDAP + our LDIF Secret with `{SSHA}` hashes.
  `values/auth-disabled.yaml` turns that off; then nobody can sign in and no organization can be
  created. Only `security.adminGroup` (TERRAKUBE_ADMIN) members can create organizations.
- Helm replaces lists wholesale: overlays that touch `env:` lists or Dex `redirectURIs` must repeat
  the whole list. Upstream renders its Secrets from plain values (PatSecret/InternalSecret are
  b64 of the 32-char value).
- Flux: `valuesFiles` disables automatic reading of the chart's values.yaml, so it is listed
  explicitly. `valuesFrom` merges after `valuesFiles`; the secrets document must not set
  `localUsers.enabled`. ESO templates are evaluated in full, comments included: no `{{ }}`
  reference to a key that is not in `data`.
- Storage default is bundled MinIO (bucket `terrakube`, 20Gi PVC); Azure Blob works with an
  access key only (no keyless mode documented); state goes through the API when
  `storage.httpBackend: true` (default).
- Executors are push-dispatched by the API (port 8090); there are no pull-based agents.
- `TerraformLoginEnabled` needs HTTPS; `configure.sh ... http` turns it off. http mode is smoke-test only:
  the UI (oidc-client-ts 3.5) throws "Crypto.subtle is available only in secure contexts" on a plain-http,
  non-localhost origin, shown as "Unable to reach the identity provider". Labs need HTTPS (mkcert + `security.caCerts`).

## Local environment quirks

- Installed via Homebrew on 2026-12-16: minikube, kubectl, **Helm 4** (scripts verified with it), vfkit,
  mkcert. Scripts honour `HELM=/path/to/helm` if a Helm 3 binary is wanted. No Docker on this Mac;
  the lab cluster is the Minikube profile `terrakube-lab` (vfkit driver).
- macOS `bash` is 3.2 (no `mapfile`, no associative arrays) and `sed` is BSD. Scripts are written
  for that; keep them so.
- `yq` here is python-yq (jq syntax). `python3` has no PyYAML; run Python with `-I`.
- `grep` is ugrep: `{{` in a regex errors. Use `-F` or escape.

## How to validate a change (no cluster needed)

```bash
cd terrakube
scripts/gen-secrets.sh                                   # throwaway secrets, gitignored
scripts/configure.sh tk.example.org https letsencrypt-prod
scripts/render.sh                                        # lint + template + placeholder/demo-credential scan
EXTRA_VALUES="-f values/auth-disabled.yaml" scripts/render.sh
```

Do this in a scratch copy of `terrakube/` when the real `chart/values.yaml` must keep its
placeholders; `configure.sh` edits in place and records state in `chart/.configured`. Remove
`secrets.local/` and `rendered/` afterwards if you created them in the real tree. To test the
Flux merge, extract the `values.yaml` template from `flux/externalsecret.yaml`, substitute the
`{{ .key }}` references, and pass it as a second `-f` after `chart/values.yaml`.

## Session start checklist

1. Read `terrakube/STATUS.md`: current state, pending inputs, last changes.
2. If the owner reports a result (render output, Flux status, UI behaviour), start from that.
3. Before changing config, open the vendored chart template or doc page that defines it.

## Session end checklist

1. Update `terrakube/STATUS.md`: state line, decision log entry with date, pending list.
2. Re-run the validation above if anything under `chart/`, `values/`, `flux/` or `scripts/` changed.
3. Leave no `secrets.local/`, `rendered/` or `chart/.configured` behind unless the owner created them.
