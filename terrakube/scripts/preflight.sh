#!/usr/bin/env bash
# Read-only prerequisite checks against the current kubectl context (docs: Helm Chart, Ingress Configuration).
# Add --egress to also run a short-lived curl pod that tests outbound access (creates and deletes one pod).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
need "$KUBECTL"; need "$HELM"
RC=0
log "Kubernetes server version (chart needs >= 1.21; >= 1.29 for the executor native sidecar)"
"$KUBECTL" version 2>/dev/null | grep -i server || RC=1
log "Nodes"
"$KUBECTL" get nodes -o wide || RC=1
log "IngressClass (values use ingressClassName: nginx)"
"$KUBECTL" get ingressclass || { warn "no IngressClass found; install an ingress controller"; RC=1; }
log "Default StorageClass (bundled PostgreSQL and MinIO need PersistentVolumes)"
if "$KUBECTL" get storageclass -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}{"\n"}{end}' | grep -q true; then
  ok "a default StorageClass exists"; else warn "no default StorageClass; set terrakube.postgresql.primary.persistence.storageClass and terrakube.minio.persistence.storageClass"; RC=1; fi
if [ "$(scheme)" = https ]; then
  log "cert-manager ClusterIssuer"
  "$KUBECTL" get clusterissuer 2>/dev/null || warn "cert-manager not found: create Secrets tls-terrakube-ui/api/registry yourself in namespace $NAMESPACE"
fi
log "DNS for the three hostnames"
for h in "$(ui_host)" "$(api_host)" "$(registry_host)"; do
  if python3 -c "import socket,sys; socket.gethostbyname(sys.argv[1])" "$h" 2>/dev/null; then ok "$h resolves"; else warn "$h does not resolve yet"; RC=1; fi
done
log "Namespace $NAMESPACE"
"$KUBECTL" get ns "$NAMESPACE" >/dev/null 2>&1 && ok "exists" || warn "will be created by install.sh (--create-namespace)"
if [ "${1:-}" = "--egress" ]; then
  log "Outbound access from the cluster (releases.hashicorp.com, github.com, registry.terraform.io, registry.opentofu.org)"
  "$KUBECTL" run tk-egress-check --rm -i --restart=Never --image=curlimages/curl:8.11.1 -- sh -c \
    'for u in https://releases.hashicorp.com/terraform/index.json https://github.com https://registry.terraform.io/.well-known/terraform.json https://registry.opentofu.org/.well-known/terraform.json; do printf "%s " "$u"; curl -s -o /dev/null -w "%{http_code}\n" --max-time 10 "$u"; done' || RC=1
fi
[ "$RC" = 0 ] && ok "preflight passed" || warn "preflight found issues (see above)"
