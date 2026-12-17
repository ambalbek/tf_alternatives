#!/usr/bin/env bash
# Print an OpenLDAP {SSHA} hash for a password, for localUsers.users[].passwordHash.
# Usage: scripts/hash-password.sh            (prompts, no echo)
#        scripts/hash-password.sh 'password' (argument; avoid in shared shells, it lands in history)
set -euo pipefail
command -v python3 >/dev/null || { echo "python3 required" >&2; exit 1; }
if [ $# -ge 1 ]; then PW="$1"; else read -r -s -p "Password: " PW; echo >&2; fi
[ -n "$PW" ] || { echo "empty password" >&2; exit 1; }
PW="$PW" python3 - <<'PY'
import base64, hashlib, os
pw = os.environ["PW"].encode()
salt = os.urandom(8)
print("{SSHA}" + base64.b64encode(hashlib.sha1(pw + salt).digest() + salt).decode())
PY
