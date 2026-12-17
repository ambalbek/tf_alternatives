#!/usr/bin/env bash
# Install or upgrade the release. Refuses to run without CONFIRM=yes because it changes cluster state.
# Usage: CONFIRM=yes [EXTRA_VALUES="-f values/observability.yaml"] scripts/install.sh
set -euo pipefail
. "$(dirname "$0")/lib.sh"
need "$HELM"; need "$KUBECTL"
USERS_FILE="$SECRETS_DIR/local-users.yaml"
[ -f "$USERS_FILE" ] || fail "run scripts/gen-secrets.sh first"
SETS=(); while IFS= read -r l; do SETS+=("$l"); done < <(secret_set_args)
CTX="$("$KUBECTL" config current-context 2>/dev/null || echo '<none>')"
log "Release $RELEASE -> namespace $NAMESPACE on context $CTX"
log "Hosts: $(scheme)://$(ui_host)  $(scheme)://$(api_host)  $(scheme)://$(registry_host)"
[ "${CONFIRM:-}" = "yes" ] || fail "set CONFIRM=yes to proceed (this creates/changes Kubernetes resources)"
# shellcheck disable=SC2086
"$HELM" upgrade --install "$RELEASE" "$CHART_DIR" \
  --namespace "$NAMESPACE" --create-namespace \
  -f "$CHART_DIR/values.yaml" -f "$USERS_FILE" ${EXTRA_VALUES:-} "${SETS[@]}" \
  --wait --timeout "${TIMEOUT:-20m}"
ok "helm release applied"
"$KUBECTL" -n "$NAMESPACE" get pods
log "Next: scripts/smoke-test.sh ; credentials in secrets.local/CREDENTIALS.txt"
