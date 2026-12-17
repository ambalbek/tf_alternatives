# Flux manifests

Apply these from your Flux configuration repository (the "fleet" repo). They reference this
repository as a GitRepository source and build the umbrella chart from `terrakube/chart`.
Full explanation in `docs/gitops-flux.md`.

| File | Purpose |
|---|---|
| `source-git.yaml` | GitRepository pointing at this repo, narrowed to `terrakube/` |
| `externalsecret.yaml` | ExternalSecret assembling the single Secret `terrakube-secrets` (passwords + local users as one `values.yaml` key) from key-vault entries |
| `secret-values.example.yaml` | The same Secret written by hand, for the SOPS route instead of ESO |
| `helmrelease.yaml` | HelmRelease building `terrakube/chart`, values from Git, one `valuesFrom` entry for `terrakube-secrets` |
| `kustomization.yaml` | kustomize list of the above |
| `flux-kustomization.yaml` | Flux Kustomization that applies this folder, with SOPS decryption and health checks |

Order: Flux applies the Kustomization, which creates the GitRepository, the Secret and the
HelmRelease; the HelmRelease waits for the Secret referenced in `valuesFrom` to exist.
