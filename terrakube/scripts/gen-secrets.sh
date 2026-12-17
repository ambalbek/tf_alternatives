#!/usr/bin/env bash
# Generate every install-time secret and the initial local admin user.
# Writes (mode 0600, gitignored):
#   secrets.local/secrets.env         values passed with --set-string by install.sh
#   secrets.local/local-users.yaml    localUsers block with the hashed admin password
#   secrets.local/CREDENTIALS.txt     the admin login (email + password) in clear text
# Re-running keeps existing files unless FORCE=1.
#
# Env overrides: ADMIN_EMAIL (default admin@terrakube.local), ADMIN_USERNAME (default admin), ADMIN_PASSWORD (default random)
set -euo pipefail
. "$(dirname "$0")/lib.sh"
need openssl; need python3
umask 077
mkdir -p "$SECRETS_DIR"
ADMIN_EMAIL="${ADMIN_EMAIL:-admin@terrakube.local}"
ADMIN_USERNAME="${ADMIN_USERNAME:-admin}"

if [ -f "$SECRETS_DIR/secrets.env" ] && [ "${FORCE:-0}" != "1" ]; then
  warn "$SECRETS_DIR/secrets.env exists; not overwriting (FORCE=1 to regenerate)."
else
  log "Generating install-time secrets"
  # 32 hex characters: the length Token Security requires for the two signing secrets,
  # and safe to pass through --set-string (no commas, braces or shell metacharacters).
  cat > "$SECRETS_DIR/secrets.env" <<ENV
# Generated $(date -u +%Y-%m-%dT%H:%M:%SZ). Keep with the database backup: tokens signed with
# PAT_SECRET and executor/API trust via INTERNAL_SECRET both depend on these values.
PAT_SECRET=$(openssl rand -hex 16)
INTERNAL_SECRET=$(openssl rand -hex 16)
LDAP_ADMIN_PASSWORD=$(openssl rand -hex 16)
POSTGRES_PASSWORD=$(openssl rand -hex 16)
MINIO_ROOT_PASSWORD=$(openssl rand -hex 16)
VALKEY_PASSWORD=$(openssl rand -hex 16)
# Optional, used only with values/external-postgresql.yaml and values/storage-azure.yaml:
#EXTERNAL_POSTGRES_PASSWORD=
#AZURE_STORAGE_KEY=
ENV
  ok "wrote $SECRETS_DIR/secrets.env"
fi

if [ -f "$SECRETS_DIR/local-users.yaml" ] && [ "${FORCE:-0}" != "1" ]; then
  warn "$SECRETS_DIR/local-users.yaml exists; not overwriting (FORCE=1 to regenerate)."
else
  log "Generating the initial admin user ($ADMIN_EMAIL)"
  ADMIN_PASSWORD="${ADMIN_PASSWORD:-$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 24)}"   # ADMIN_PASSWORD env overrides (labs)
  ADMIN_HASH="$("$KIT_DIR/scripts/hash-password.sh" "$ADMIN_PASSWORD")"
  cat > "$SECRETS_DIR/local-users.yaml" <<YAML
# Overrides localUsers in chart/values.yaml. Add more users with scripts/hash-password.sh.
# Team names created in Terrakube must equal these group names (case sensitive).
localUsers:
  enabled: true
  organizationName: "Terrakube"
  users:
    - username: $ADMIN_USERNAME
      lastName: Administrator
      email: $ADMIN_EMAIL
      passwordHash: "$ADMIN_HASH"
  groups:
    - name: TERRAKUBE_ADMIN
      members: [$ADMIN_USERNAME]
    - name: TERRAKUBE_DEVELOPERS
      members: [$ADMIN_USERNAME]
YAML
  cat > "$SECRETS_DIR/CREDENTIALS.txt" <<TXT
Terrakube local admin
  login:    $ADMIN_EMAIL
  password: $ADMIN_PASSWORD
  groups:   TERRAKUBE_ADMIN, TERRAKUBE_DEVELOPERS
Change it by generating a new hash (scripts/hash-password.sh), editing local-users.yaml and running scripts/install.sh again.
TXT
  ok "wrote $SECRETS_DIR/local-users.yaml and CREDENTIALS.txt"
fi
log "Done. Next: scripts/configure.sh <base-domain> [https|http] [cluster-issuer], then scripts/render.sh"
