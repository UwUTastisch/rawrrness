#!/usr/bin/env bash
# Runs rawrr end to end against fake systemctl, podman, loginctl and journalctl, in a copy of
# the repo under a temp folder. Needs Go, git and tar; no Podman, no systemd, no root.
# Usage: test/fake/run.sh [--keep]
set -euo pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
[[ "${1:-}" == --keep ]] && echo "keeping $TMP" || trap 'rm -rf "$TMP"' EXIT
FAILS=0
ok()   { echo "PASS $*"; }
bad()  { echo "FAIL $*"; FAILS=$((FAILS + 1)); }
check() { local what="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$what"; else bad "$what"; fi; }

mkdir -p "$TMP/repo" "$TMP/bin" "$TMP/xdg"
(cd "$REPO" && tar --exclude=./data --exclude=./bin --exclude=./config/defaults.env -cf - .) | tar -xf - -C "$TMP/repo"
(cd "$TMP/repo" && go build -o bin/rawrr ./cmd/rawrr)
for tool in systemctl podman loginctl journalctl; do
  # Each fake logs its call; "systemctl is-active" answers "active" for every rawrr unit,
  # except the ones listed in $TMP/inactive-units (a test simulates dead children).
  printf '#!/bin/sh\necho "%s $*" >> "%s/calls.log"\n' "$tool" "$TMP" > "$TMP/bin/$tool"
  [[ "$tool" == systemctl ]] && printf '[ "$2" = is-active ] && for u in "$@"; do case "$u" in rawrr-*) if [ -f %s/inactive-units ] && grep -qxF "$u" %s/inactive-units; then echo inactive; else echo active; fi;; esac; done\n' "$TMP" "$TMP" >> "$TMP/bin/$tool"
  printf 'exit 0\n' >> "$TMP/bin/$tool"
  chmod +x "$TMP/bin/$tool"
done
export PATH="$TMP/bin:$PATH" XDG_CONFIG_HOME="$TMP/xdg" USER=rawrr
R="$TMP/repo/bin/rawrr"
DATA="$TMP/repo/data"

check "first setup stops and asks to edit the config" bash -c "! '$R' setup"
sed -i 's/^LLM_PORTS=.*/LLM_PORTS=8080 9000/; s/^PUBLISH_ADDR=.*/PUBLISH_ADDR=192.0.2.10/' "$TMP/repo/config/defaults.env"
check "setup" "$R" setup
check "quadlet folder linked" test -L "$XDG_CONFIG_HOME/containers/systemd/rawrrness"
check "head from flags" "$R" new --name head --project demo --spawn 1 --memory 4G --os arch --yes
printf 'web\ndemo\nnone\nubuntu\nopen\n\n\n\n3000\n\n\n\n\ny\n' | "$R" new >/dev/null \
  && ok "session from the wizard" || bad "session from the wizard"
check "wizard session publishes two ports" grep -q 'PUBLISHED="4096:18001 3000:18002"' "$DATA/sessions/web/session.env"
check "refuses a second session with the same name" bash -c "! '$R' new --name head --yes"
check "refuses memory above TOP_MEMORY" bash -c "! '$R' new --name big --memory 64G --yes"

SOCK="$DATA/sessions/head/spawn"
echo '{"name":"kid","memory":"1G","task":"Write tests."}' > "$SOCK/drafts/a.json"
mv "$SOCK/drafts/a.json" "$SOCK/requests/a.json"
echo '{"name":"greedy","memory":"8G"}' > "$SOCK/requests/b.json"
ln -s /etc/passwd "$SOCK/requests/c.json"
check "broker runs" "$R" serve-broker head
check "broker created kid" grep -q '"ok": true' "$SOCK/responses/a.json"
check "broker refused greedy" grep -q 'more than the parent' "$SOCK/responses/b.json"
check "broker refused a symlink" grep -q 'link' "$SOCK/responses/c.json"
check "requests/ is empty" bash -c "[ -z \"\$(ls -A '$SOCK/requests')\" ]"
check "kid's task is in its shared folder" test -f "$DATA/projects/demo/shared/head/kid/TASK.md"
check "kid has an outbox" test -d "$DATA/projects/demo/shared/head/kid/outbox.git"
check "kid's slice is nested in head's" test -f "$XDG_CONFIG_HOME/systemd/user/rawrr-head-kid.slice"
check "the forwarder doesn't see the mailbox" bash -c "! grep -q spawn '$DATA/quadlet/rawrr-head-fwd.container'"
check "kid gets the main repo read-only" grep -q 'repo.git:/srv/repo.git:ro,z' "$DATA/quadlet/rawrr-kid.container"

check "prestart accepts kid" "$R" prestart kid
SHARED="$DATA/projects/demo/shared/head"
mv "$SHARED/kid" "$SHARED/kid.real" && ln -s /etc "$SHARED/kid"
check "prestart refuses a planted symlink" bash -c "! '$R' prestart kid"
rm "$SHARED/kid" && mv "$SHARED/kid.real" "$SHARED/kid"

echo '{"agent":"changed this"}' > "$DATA/sessions/kid/config/opencode.json"
check "snapshot" "$R" snapshot kid
check "diff shows the agent's change" bash -c "'$R' diff kid | grep -q 'agent'"
check "ls flags the head" bash -c "'$R' ls | grep -q 'head (1 children)'"
check "show prints the password" bash -c "'$R' show kid | grep -q 'password'"

# --- the children limit counts live children only (issue #8) ---
check "head2 with a single slot" "$R" new --name head2 --project demo --spawn 1 --children 1 --yes
SOCK2="$DATA/sessions/head2/spawn"
echo '{"name":"only","memory":"1G"}' > "$SOCK2/requests/only.json"
check "broker creates only" "$R" serve-broker head2
echo '{"name":"second","memory":"1G"}' > "$SOCK2/requests/second.json"
check "broker runs for head2" "$R" serve-broker head2
check "a live child holds the last slot" grep -q 'live children' "$SOCK2/responses/second.json"
echo rawrr-only.service > "$TMP/inactive-units"
echo '{"name":"second","memory":"1G"}' > "$SOCK2/requests/second.json"
check "a dead child frees its slot" bash -c "'$R' serve-broker head2 && grep -q '\"ok\": true' '$SOCK2/responses/second.json'"
check "second was created" test -d "$DATA/sessions/second"
rm "$TMP/inactive-units"

check "rm --yes removes head and kid" "$R" rm head --yes
check "head's data moved to removed/" bash -c "ls '$DATA/removed' | grep -q '^head-'"
check "head's units are gone" test ! -e "$DATA/quadlet/rawrr-head.container"
check "web is untouched" test -f "$DATA/quadlet/rawrr-web.container"

echo
(( FAILS == 0 )) && echo "All checks passed." || { echo "$FAILS check(s) failed."; exit 1; }
