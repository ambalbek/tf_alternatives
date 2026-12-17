#!/usr/bin/env bash
# Offline validation: helm lint + helm template into rendered/, then checks for leftover
# placeholders, upstream demo passwords and the three hostnames. Needs no cluster.
# Usage: EXTRA_VALUES="-f values/observability.yaml" scripts/render.sh
set -euo pipefail
. "$(dirname "$0")/lib.sh"
need "$HELM"
mkdir -p "$RENDER_DIR"
USERS_FILE="$SECRETS_DIR/local-users.yaml"
[ -f "$USERS_FILE" ] || fail "run scripts/gen-secrets.sh first (needs $USERS_FILE)"
SETS=(); while IFS= read -r l; do SETS+=("$l"); done < <(secret_set_args)
# shellcheck disable=SC2086
log "helm lint"
"$HELM" lint "$CHART_DIR" -f "$CHART_DIR/values.yaml" -f "$USERS_FILE" ${EXTRA_VALUES:-} "${SETS[@]}" --quiet
# shellcheck disable=SC2086
log "helm template -> $RENDER_DIR/all.yaml"
"$HELM" template "$RELEASE" "$CHART_DIR" -n "$NAMESPACE" -f "$CHART_DIR/values.yaml" -f "$USERS_FILE" ${EXTRA_VALUES:-} "${SETS[@]}" \
  --kube-version "${KUBE_VERSION:-1.30.0}" > "$RENDER_DIR/all.yaml"

if grep -n 'CHANGE_ME' "$RENDER_DIR/all.yaml" >/dev/null; then
  grep -n 'CHANGE_ME' "$RENDER_DIR/all.yaml" | head; fail "placeholders left in rendered output"
fi
for bad in terrakubepassword superadmin 7p9iWVeRV4S944 bAUaAojZP3XhkuE2rWBtR3gRAHPzQKkx AxxPdgpCi72f8WhMXCTGhtfMRp6AuBfj admin@example.com; do
  grep -q "$bad" "$RENDER_DIR/all.yaml" && fail "upstream demo credential '$bad' found in rendered output"
done
if grep -q 'terrakube\.example\.com' "$RENDER_DIR/all.yaml"; then
  fail "hostnames still use terrakube.example.com; run scripts/configure.sh <base-domain> [https|http] [cluster-issuer] first"
fi
ok "no placeholders, no upstream demo credentials, no example.com hostnames"
log "Rendered kinds:"
grep -E '^kind:' "$RENDER_DIR/all.yaml" | sort | uniq -c | sort -rn
log "Hostnames: $(scheme)://$(ui_host)  $(scheme)://$(api_host)  $(scheme)://$(registry_host)"
ok "render passed; review $RENDER_DIR/all.yaml, then scripts/preflight.sh and scripts/install.sh"
