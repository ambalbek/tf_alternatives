#!/usr/bin/env bash
# Post-install checks against the public hostnames, then the manual steps for the first run.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
need curl
S="$(scheme)"; UI="$(ui_host)"; API="$(api_host)"; REG="$(registry_host)"
CURL="curl -sS --max-time 20 ${INSECURE:+-k}"
check() { # url expected-substring
  local body; body="$($CURL "$1" || true)"
  if printf '%s' "$body" | grep -q -- "$2"; then ok "$1  contains '$2'"; else warn "$1  did not contain '$2'"; printf '%s\n' "$body" | head -5; return 1; fi
}
RC=0
check "$S://$API/.well-known/openid-configuration" '"issuer"' || RC=1            # dynamic credentials discovery [docs]
check "$S://$API/.well-known/jwks" '"keys"' || RC=1                              # [docs]
check "$S://$API/actuator/health/readiness" '"UP"' || RC=1                       # readiness probe path [chart]
check "$S://$API/dex/.well-known/openid-configuration" "$S://$API/dex" || RC=1  # Dex issuer must equal API URL + /dex [docs]
check "$S://$REG/.well-known/terraform.json" 'modules.v1' || RC=1                # registry discovery [docs]
check "$S://$UI/" '<html' || RC=1
[ "$RC" = 0 ] && ok "endpoint checks passed" || warn "some endpoint checks failed (DNS, TLS or pods still starting?)"
cat <<TXT

Manual smoke test (docs: Your First Run, CLI-driven Workflow):
 1. Open $S://$UI and sign in with the login in secrets.local/CREDENTIALS.txt.
 2. Create an organization (only TERRAKUBE_ADMIN members can).
 3. Organization Settings -> Teams -> Create team named TERRAKUBE_ADMIN, role Admin.
 4. Workspaces -> New workspace -> CLI-driven -> name "smoke", Terraform version e.g. 1.9.8.
 5. On your machine (HTTPS required):
      terraform login $API
      cd examples/cli-workspace && sed -i.bak "s/ORG/<your org>/; s/API_HOST/$API/" main.tf
      terraform init && terraform plan
    Expected: "Running plan in the remote backend..." and a link to the run in the UI.
TXT
