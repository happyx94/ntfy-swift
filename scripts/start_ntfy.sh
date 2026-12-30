#!/usr/bin/env bash
# Start a throwaway ntfy server for IntegrationTests.
# Usage: start_ntfy.sh NTFY_BINARY PORT ENV_OUT
# Writes NTFY_URL, NTFY_REQUIRED and the auth test settings to ENV_OUT (KEY=value lines).
set -euo pipefail
NTFY="$1"
PORT="$2"
OUT="$3"
DIR="$(mktemp -d)"
export NTFY_AUTH_FILE="$DIR/auth.db"
export NTFY_AUTH_DEFAULT_ACCESS=read-write


# Sign-up needs login turned on. The server allows 6 sign-ups per address a day, so restart it after a few
# local test runs.
NTFY_BASE_URL="http://127.0.0.1:$PORT" \
NTFY_LISTEN_HTTP="127.0.0.1:$PORT" \
NTFY_CACHE_FILE="$DIR/cache.db" \
NTFY_ATTACHMENT_CACHE_DIR="$DIR/attachments" \
NTFY_VISITOR_REQUEST_LIMIT_EXEMPT_HOSTS="127.0.0.1" \
NTFY_ENABLE_RESERVATIONS=true \
NTFY_ENABLE_LOGIN=true \
NTFY_ENABLE_SIGNUP=true \
NTFY_TERMS_URL=https://example.com/terms \
  nohup "$NTFY" serve > "$DIR/server.log" 2>&1 &

for i in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:$PORT/v1/health" > /dev/null 2>&1; then break; fi
  sleep 1
done
curl -fsS "http://127.0.0.1:$PORT/v1/health" > /dev/null || { cat "$DIR/server.log"; exit 1; }

# The auth database is created by the server, so users come after it starts.
PASS="pw-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
NTFY_PASSWORD="$PASS" "$NTFY" user add tester > /dev/null
"$NTFY" access tester locked rw > /dev/null
"$NTFY" access everyone locked deny > /dev/null
TOKEN="$("$NTFY" token add tester | grep -o 'tk_[A-Za-z0-9]*' | head -n1)"
test -n "$TOKEN"

# A user on a tier that allows reservations, and one whose password the tests change.
"$NTFY" tier add --name=Member --reservation-limit=2 member > /dev/null
MEMBER_PASS="pw-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
NTFY_PASSWORD="$MEMBER_PASS" "$NTFY" user add member > /dev/null
"$NTFY" user change-tier member member > /dev/null
PW_PASS="pw-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
NTFY_PASSWORD="$PW_PASS" "$NTFY" user add pwchange > /dev/null
# An admin, for the admin-only server calls.
ADMIN_PASS="pw-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
NTFY_PASSWORD="$ADMIN_PASS" "$NTFY" user add --role=admin admin > /dev/null

cat > "$OUT" <<EOF
NTFY_URL=http://127.0.0.1:$PORT
NTFY_REQUIRED=1
NTFY_PROTECTED_TOPIC=locked
NTFY_USER=tester
NTFY_PASS=$PASS
NTFY_TOKEN=$TOKEN
NTFY_LOG=$DIR/server.log
NTFY_MEMBER_USER=member
NTFY_MEMBER_PASS=$MEMBER_PASS
NTFY_PW_USER=pwchange
NTFY_PW_PASS=$PW_PASS
NTFY_ADMIN_USER=admin
NTFY_ADMIN_PASS=$ADMIN_PASS
EOF
echo "ntfy up on $PORT ($DIR)"
