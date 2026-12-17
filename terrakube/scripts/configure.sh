#!/usr/bin/env bash
# Set the base domain, scheme and cert-manager issuer across chart/values.yaml and values/*.yaml.
# Usage: scripts/configure.sh <base-domain> [https|http] [cluster-issuer]
#   base-domain     e.g. tk.example.com -> ui.tk.example.com, api.tk.example.com, registry.tk.example.com
#   https (default) TLS via cert-manager ClusterIssuer (3rd arg, default letsencrypt-prod) or
#                   pre-created Secrets tls-terrakube-{ui,api,registry}
#   http            lab mode: no TLS, and TerraformLoginEnabled is set to false because the API
#                   refuses a non-HTTPS TerraformLoginApiUrl [docs: CLI-driven Workflow]
# Idempotent: the current domain is remembered in chart/.configured.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
[ $# -ge 1 ] || { sed -n '2,10p' "$0"; exit 1; }
NEW_DOMAIN="$1"; SCHEME="${2:-https}"; ISSUER="${3:-letsencrypt-prod}"
case "$SCHEME" in https|http) ;; *) fail "scheme must be https or http";; esac
STATE="$CHART_DIR/.configured"
OLD_DOMAIN="terrakube.example.com"; [ -f "$STATE" ] && OLD_DOMAIN="$(head -1 "$STATE")"
FILES=("$CHART_DIR/values.yaml" "$KIT_DIR"/values/*.yaml)

log "Domain: $OLD_DOMAIN -> $NEW_DOMAIN"
OLD_RE="$(printf "%s" "$OLD_DOMAIN" | sed "s/[.]/\\\\./g")"
for f in "${FILES[@]}"; do sedi "s/$OLD_RE/$NEW_DOMAIN/g" "$f"; done

log "Scheme: $SCHEME"
if [ "$SCHEME" = "http" ]; then
  for f in "${FILES[@]}"; do sedi -E "s#https://(ui|api|registry)\\.$NEW_DOMAIN#http://\\1.$NEW_DOMAIN#g" "$f"; done
  sedi -E 's/^(    useTls:|      useTls:) true/\1 false/' "$CHART_DIR/values.yaml"
  sedi -E '/name: TerraformLoginEnabled/{n;s/value: "true"/value: "false"/;}' "$CHART_DIR/values.yaml" "$KIT_DIR"/values/*.yaml
  warn "TLS off: pods and endpoints can be checked, but the UI cannot sign in (OpenID client needs HTTPS or localhost) and terraform login needs HTTPS."
else
  for f in "${FILES[@]}"; do sedi -E "s#http://(ui|api|registry)\\.$NEW_DOMAIN#https://\\1.$NEW_DOMAIN#g" "$f"; done
  sedi -E 's/^(    useTls:|      useTls:) false/\1 true/' "$CHART_DIR/values.yaml"
  sedi -E '/name: TerraformLoginEnabled/{n;s/value: "false"/value: "true"/;}' "$CHART_DIR/values.yaml" "$KIT_DIR"/values/*.yaml
  log "cert-manager ClusterIssuer: $ISSUER"
  sedi -E "s/(cert-manager.io\\/cluster-issuer: )\"[^\"]*\"/\\1\"$ISSUER\"/" "$CHART_DIR/values.yaml"
fi
echo "$NEW_DOMAIN" > "$STATE"
ok "UI       $(scheme)://$(ui_host)"
ok "API      $(scheme)://$(api_host)"
ok "Registry $(scheme)://$(registry_host)"
log "Point DNS for the three names at your ingress controller, then run scripts/render.sh"
