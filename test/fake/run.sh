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
  # Each fake logs its call; "systemctl is-active" answers "active" for every unit.
  printf '#!/bin/sh\necho "%s $*" >> "%s/calls.log"\n' "$tool" "$TMP" > "$TMP/bin/$tool"
  [[ "$tool" == systemctl ]] && printf '[ "$2" = is-active ] && for u in "$@"; do case "$u" in rawrr-*) echo active;; esac; done\n' >> "$TMP/bin/$tool"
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

# --- rawrr new --import starts a project from an existing repo (issue #5) ---
git init --quiet "$TMP/src-repo"
git -C "$TMP/src-repo" -c user.name=rawrr -c user.email=rawrr@rawrr.local commit --quiet --allow-empty -m "imported repo"
check "new --import clones the source repo" "$R" new --name importer --project imported --import "$TMP/src-repo" --no-start --yes
check "the imported project has the commit" bash -c "git -C '$DATA/projects/imported/repo.git' log --oneline | grep -q 'imported repo'"
check "the import does not keep the source as a remote" bash -c "! git -C '$DATA/projects/imported/repo.git' remote get-url origin"
check "import refuses an existing project" bash -c "! '$R' new --name importer2 --project imported --import '$TMP/src-repo' --no-start --yes"
check "import refuses a missing source" bash -c "! '$R' new --name importer3 --project imp2 --import '$TMP/nope' --no-start --yes"
check "import refuses a URL" bash -c "! '$R' new --name importer4 --project imp3 --import 'https://example.invalid/repo.git' --no-start --yes"
check "import refuses an scp-style remote" bash -c "! '$R' new --name importer5 --project imp4 --import 'evil.example:/srv/pub.git' --no-start --yes"

check "rm --yes removes head and kid" "$R" rm head --yes
check "head's data moved to removed/" bash -c "ls '$DATA/removed' | grep -q '^head-'"
check "head's units are gone" test ! -e "$DATA/quadlet/rawrr-head.container"
check "web is untouched" test -f "$DATA/quadlet/rawrr-web.container"

echo
(( FAILS == 0 )) && echo "All checks passed." || { echo "$FAILS check(s) failed."; exit 1; }
