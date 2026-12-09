#!/usr/bin/env bash
# bot-token.sh: mint ~1h GitHub App installation tokens; never prints the key.
# Usage: bot-token.sh token|whoami|inspect|get — get is the git credential
# helper; it answers github.com only, so wire it per URL, never globally.
set -euo pipefail
CFG_DIR="${RAWRR_BOT_DIR:-$HOME/.config/rawrrness-bot}"
KEY="$CFG_DIR/private-key.pem"; APP_ID="$CFG_DIR/app_id"
INST_ID="$CFG_DIR/installation_id"; CACHE="$CFG_DIR/token.cache"
die() { echo "bot-token.sh: $*" >&2; exit 1; }
[ -r "$KEY" ]    || die "private key missing: $KEY (chmod 600, never commit)"
[ -r "$APP_ID" ] || die "app id missing: $APP_ID (the number from the app settings page)"

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '=\n'; }
jwt() {
  local now exp header payload
  now=$(date +%s); exp=$((now + 540))
  header=$(printf '%s' '{"alg":"RS256","typ":"JWT"}' | b64url)
  payload=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' "$((now - 60))" "$exp" \
            "$(cat "$APP_ID")" | b64url)
  printf '%s.%s.%s' "$header" "$payload" \
    "$(printf '%s.%s' "$header" "$payload" |
       openssl dgst -sha256 -sign "$KEY" -binary | b64url)"
}

# The JWT goes in a 600-perm temp file, not argv: argv is world-readable
# through /proc, so a command-line header would leak it to every user.
HDR_FILE=""; trap 'rm -f "$HDR_FILE"' EXIT
api() {
  local path=$1; shift
  HDR_FILE=$(mktemp)
  {
    printf 'Authorization: Bearer %s\n' "$(jwt)"
    printf 'Accept: application/vnd.github+json\n'
  } > "$HDR_FILE"
  curl -sSf -H "@$HDR_FILE" "https://api.github.com/$path" "$@"
}

json_field() { python3 -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1"; }
whoami() { api "app" | json_field slug; }
first_installation_id() {
  # Single-installation apps take the first id; for multi-repo installs check
  # the app's installation page and clear a stale installation_id file.
  local iid=""
  [ -r "$INST_ID" ] && iid=$(cat "$INST_ID")
  if [ -z "$iid" ]; then
    iid=$(api "app/installations" |
          python3 -c 'import json,sys; ids=json.load(sys.stdin); print(ids[0]["id"] if ids else "")')
    [ -n "$iid" ] && echo "$iid" > "$INST_ID"
  fi
  echo "$iid"
}
inspect() {
  local iid
  iid=$(first_installation_id)
  [ -n "$iid" ] || die "app has no installations: install it on a repository first"
  echo "installation id: $iid"
  api "app/installations/$iid" | python3 -m json.tool
}
token() {
  local now exp tok iid resp expires
  if [ -r "$CACHE" ]; then
    read -r exp tok < "$CACHE" || true
    now=$(date +%s)
    if [ -n "${tok:-}" ] && [ "${exp:-0}" -gt $((now + 120)) ]; then
      echo "$tok"; return
    fi
  fi
  iid=$(first_installation_id)
  [ -n "$iid" ] || die "app has no installations: install it on a repository first"
  resp=$(api "app/installations/$iid/access_tokens" -X POST)
  tok=$(printf '%s' "$resp" | json_field token)
  expires=$(printf '%s' "$resp" | json_field expires_at)
  exp=$(python3 -c 'import sys,datetime; print(int(datetime.datetime.strptime(sys.argv[1], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc).timestamp()))' "$expires")
  ( umask 077; echo "$exp $tok" > "$CACHE" )  # never briefly world-readable
  echo "$tok"
}
cred_get() {
  # git sends protocol/host lines then a blank line. Answer only github.com,
  # so even a global wiring can never hand the token to another host.
  local host="" line
  while IFS= read -r line; do
    [ -z "$line" ] && break
    case "$line" in host=*) host="${line#host=}";; esac
  done
  [ "$host" = "github.com" ] || exit 0
  printf 'username=x-access-token\npassword=%s\n' "$(token)"
}
case "${1:-token}" in
  token)       token ;;
  whoami)      whoami ;;
  inspect)     inspect ;;
  get)         cred_get ;;
  store|erase) ;;  # git credential helper: nothing to persist
  *)           die "unknown subcommand: $1" ;;
esac
