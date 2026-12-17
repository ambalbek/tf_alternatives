# shellcheck shell=bash
# Shared helpers for the kit scripts.
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
CHART_DIR="$KIT_DIR/chart"
SECRETS_DIR="$KIT_DIR/secrets.local"
RENDER_DIR="$KIT_DIR/rendered"
HELM="${HELM:-helm}"
KUBECTL="${KUBECTL:-kubectl}"
RELEASE="${RELEASE:-terrakube}"
# The chart's nginx proxy-set-headers annotation references ConfigMap "terrakube/custom-headers",
# so the namespace is fixed unless you edit that annotation in chart/values.yaml.
NAMESPACE="${NAMESPACE:-terrakube}"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m OK \033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARN\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || fail "missing command: $1"; }

# Portable in-place sed (macOS and GNU).
sedi() {
  if sed --version >/dev/null 2>&1; then sed -i "$@"; else sed -i '' "$@"; fi
}

# Read a scalar from chart/values.yaml by key name (first match). Avoids a yq dependency.
values_get() {
  grep -E "^\s*$1:" "$CHART_DIR/values.yaml" | head -1 | sed -E 's/^[^:]+:[[:space:]]*//; s/[[:space:]]+#.*$//; s/^"//; s/"$//'
}

ui_host()       { awk '/^  ingress:/{f=1} f&&/^    ui:/{g=1} g&&/domain:/{gsub(/"/,"",$2);print $2;exit}' "$CHART_DIR/values.yaml"; }
api_host()      { awk '/^  ingress:/{f=1} f&&/^    api:/{g=1} g&&/domain:/{gsub(/"/,"",$2);print $2;exit}' "$CHART_DIR/values.yaml"; }
registry_host() { awk '/^  ingress:/{f=1} f&&/^    registry:/{g=1} g&&/domain:/{gsub(/"/,"",$2);print $2;exit}' "$CHART_DIR/values.yaml"; }
scheme()        { if grep -qE '^    useTls: true' "$CHART_DIR/values.yaml"; then echo https; else echo http; fi; }

# --set-string arguments for every install-time secret, read from secrets.local/secrets.env.
secret_set_args() {
  [ -f "$SECRETS_DIR/secrets.env" ] || fail "secrets.local/secrets.env not found; run scripts/gen-secrets.sh"
  # shellcheck disable=SC1091
  set -a; . "$SECRETS_DIR/secrets.env"; set +a
  : "${PAT_SECRET:?}" "${INTERNAL_SECRET:?}" "${LDAP_ADMIN_PASSWORD:?}" "${POSTGRES_PASSWORD:?}" "${MINIO_ROOT_PASSWORD:?}" "${VALKEY_PASSWORD:?}"
  printf '%s\n' \
    "--set-string" "terrakube.security.patSecret=$PAT_SECRET" \
    "--set-string" "terrakube.security.internalSecret=$INTERNAL_SECRET" \
    "--set-string" "terrakube.openldap.adminPass=$LDAP_ADMIN_PASSWORD" \
    "--set-string" "terrakube.postgresql.auth.password=$POSTGRES_PASSWORD" \
    "--set-string" "terrakube.minio.auth.rootPassword=$MINIO_ROOT_PASSWORD" \
    "--set-string" "terrakube.valkey.auth.aclUsers.default.password=$VALKEY_PASSWORD"
  # Optional secrets for overlays.
  [ -n "${EXTERNAL_POSTGRES_PASSWORD:-}" ] && printf '%s\n' "--set-string" "terrakube.api.properties.databasePassword=$EXTERNAL_POSTGRES_PASSWORD"
  [ -n "${AZURE_STORAGE_KEY:-}" ] && printf '%s\n' "--set-string" "terrakube.storage.azure.storageAccountAccessKey=$AZURE_STORAGE_KEY"
  return 0
}
