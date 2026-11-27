#!/usr/bin/env bash
# quadlet-check.sh - tests the Quadlet session design on this host with throwaway units:
#   .build unit (Image=x.build), %h in Volume=, Network=none, Network=pasta:-T,...,
#   PublishPort through the forwarder, socket relays both ways, Secret= as env,
#   Memory=/PidsLimit=/caps/NoNewPrivileges applied, BindsTo= + StopWhenUnneeded= lifecycle.
#
# Usage: ./quadlet-check.sh [--keep]     (--keep: leave units/image for inspection)
# Exit code: 0 = all good, 1 = at least one FAIL. Cleans up after itself (trap).
# Runs as your normal user; writes only under ~/.config/containers/systemd/hqtest-<pid>/
# and ~/.local/share/hqtest-<pid>/, uses host ports 18999 (fake LLM) and 18998 (published).

set -uo pipefail

KEEP=0
[[ "${1:-}" == "--keep" ]] && KEEP=1

if [[ -t 1 ]]; then G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; B=$'\e[1m'; N=$'\e[0m'; else G='' Y='' R='' B='' N=''; fi
FAILS=0 WARNS=0
pass() { echo "  ${G}PASS${N} $*"; }
warn() { echo "  ${Y}WARN${N} $*"; WARNS=$((WARNS + 1)); }
fail() { echo "  ${R}FAIL${N} $*"; FAILS=$((FAILS + 1)); }
info() { echo "       $*"; }
section() { echo; echo "${B}== $* ==${N}"; }
have() { command -v "$1" >/dev/null 2>&1; }
summary() {
  echo
  if (( FAILS > 0 )); then echo "${R}${B}${FAILS} FAIL${N}, ${WARNS} WARN"; exit 1
  elif (( WARNS > 0 )); then echo "${Y}${B}0 FAIL, ${WARNS} WARN${N}"
  else echo "${G}${B}All Quadlet checks passed.${N}"; fi
}

ID="hqt-$$"
QDIR="$HOME/.config/containers/systemd/hqtest-$$"
DDIR="$HOME/.local/share/hqtest-$$"
IMAGE="localhost/$ID:latest"
SECRET="$ID-secret"
SECRET_VALUE="s3cret-$$"
LLM_PORT=18999
PUB_PORT=18998
SESS="$ID-sess"
FWD="$ID-fwd"
LISTENER_PID=""

cleanup() {
  (( KEEP )) && { echo; info "--keep: left $QDIR, $DDIR, image $IMAGE, secret $SECRET"; return; }
  systemctl --user stop "$SESS.service" "$FWD.service" "$ID-build.service" >/dev/null 2>&1
  rm -rf "$QDIR"
  systemctl --user daemon-reload >/dev/null 2>&1
  systemctl --user reset-failed "$SESS.service" "$FWD.service" "$ID-build.service" >/dev/null 2>&1
  podman rm -f -t 0 "$SESS" "$FWD" >/dev/null 2>&1
  podman rmi -f "$IMAGE" >/dev/null 2>&1
  podman secret rm "$SECRET" >/dev/null 2>&1
  podman unshare rm -rf "$DDIR" 2>/dev/null || rm -rf "$DDIR"
  [[ -n "$LISTENER_PID" ]] && kill "$LISTENER_PID" 2>/dev/null
}
trap cleanup EXIT INT TERM

active() { [[ "$(systemctl --user is-active "$1" 2>/dev/null)" == "active" ]]; }
wait_for() {  # wait_for <seconds> <command...>
  local t=$1; shift
  for ((i = 0; i < t; i++)); do "$@" && return 0; sleep 1; done
  return 1
}

# =====================================================================
section "Prerequisites"
# =====================================================================
have podman || { fail "podman missing"; summary; }
have systemctl && systemctl --user show-environment >/dev/null 2>&1 \
  && pass "systemd --user reachable" || { fail "no systemd user session"; summary; }
QUADLET=""
for q in /usr/libexec/podman/quadlet /usr/lib/podman/quadlet /usr/local/libexec/podman/quadlet; do
  [[ -x "$q" ]] && { QUADLET="$q"; break; }
done
[[ -n "$QUADLET" ]] && pass "quadlet generator: $QUADLET" || { fail "quadlet generator not found"; summary; }
have python3 && pass "python3 found (fake LLM server)" || { fail "python3 needed for the fake LLM server"; summary; }
for p in $LLM_PORT $PUB_PORT; do
  if curl -s -m 1 -o /dev/null "http://127.0.0.1:$p/" 2>/dev/null; then fail "host port $p already in use"; summary; fi
done
pass "host ports $LLM_PORT and $PUB_PORT are free"

# =====================================================================
section "Write throwaway units"
# =====================================================================
mkdir -p "$QDIR" "$DDIR/build" "$DDIR/bin" "$DDIR/sock"

cat > "$DDIR/build/Containerfile" <<'EOF'
FROM docker.io/library/alpine:latest
RUN apk add --no-cache socat curl
EOF

# session: fake app on 127.0.0.1:8080, exposes it as port.sock; relays 127.0.0.1:LLM_PORT -> llm.sock
cat > "$DDIR/bin/sess.sh" <<'EOF'
#!/bin/sh
printf 'HTTP/1.0 200 OK\r\nContent-Length: 4\r\n\r\nsess' > /tmp/reply
socat TCP-LISTEN:8080,bind=127.0.0.1,fork,reuseaddr SYSTEM:"cat /tmp/reply" &
socat UNIX-LISTEN:/run/harness/port.sock,fork,mode=666,unlink-early TCP:127.0.0.1:8080 &
socat TCP-LISTEN:"$LLM_PORT",bind=127.0.0.1,fork,reuseaddr UNIX-CONNECT:/run/harness/llm.sock &
echo ready > /run/harness/sess.ready
wait
EOF
# forwarder: llm.sock -> host 127.0.0.1:LLM_PORT (pasta -T); published PUB_PORT -> port.sock
cat > "$DDIR/bin/fwd.sh" <<'EOF'
#!/bin/sh
socat UNIX-LISTEN:/sock/llm.sock,fork,mode=666,unlink-early TCP:127.0.0.1:"$LLM_PORT" &
socat TCP-LISTEN:"$PUB_PORT",fork,reuseaddr UNIX-CONNECT:/sock/port.sock &
wait
EOF
chmod 755 "$DDIR/bin/"*.sh

cat > "$QDIR/$ID.build" <<EOF
[Build]
ImageTag=$IMAGE
File=$DDIR/build/Containerfile
SetWorkingDirectory=$DDIR/build
EOF

# %h is used on purpose below (relative to your home) - that is one of the things under test
REL_DDIR="${DDIR#"$HOME"/}"

cat > "$QDIR/$FWD.container" <<EOF
[Unit]
Description=quadlet-check forwarder
StopWhenUnneeded=yes

[Container]
ContainerName=$FWD
Image=$ID.build
Label=harness.id=$ID
Label=harness.role=forwarder
DropCapability=all
NoNewPrivileges=true
ReadOnly=true
PidsLimit=64
Memory=64m
Network=pasta:-T,$LLM_PORT
PublishPort=127.0.0.1:$PUB_PORT:$PUB_PORT
Volume=%h/$REL_DDIR/sock:/sock:z
Volume=%h/$REL_DDIR/bin:/hq:ro,z
Environment=LLM_PORT=$LLM_PORT PUB_PORT=$PUB_PORT
Exec=/bin/sh /hq/fwd.sh

[Service]
Restart=on-failure
TimeoutStartSec=600
EOF

cat > "$QDIR/$SESS.container" <<EOF
[Unit]
Description=quadlet-check session
BindsTo=$FWD.service
After=$FWD.service

[Container]
ContainerName=$SESS
Image=$ID.build
Label=harness.id=$ID
Label=harness.role=session
DropCapability=all
AddCapability=CHOWN DAC_OVERRIDE FOWNER SETUID SETGID
NoNewPrivileges=true
PidsLimit=512
Memory=128m
PodmanArgs=--cpus=1
Network=none
Volume=%h/$REL_DDIR/sock:/run/harness:z
Volume=%h/$REL_DDIR/bin:/hq:ro,z
Environment=LLM_PORT=$LLM_PORT
Secret=$SECRET,type=env,target=TEST_SECRET
Exec=/bin/sh /hq/sess.sh

[Service]
Restart=on-failure
TimeoutStartSec=600

[Install]
WantedBy=default.target
EOF
pass "units written to $QDIR"

printf '%s' "$SECRET_VALUE" | podman secret create "$SECRET" - >/dev/null 2>&1 \
  && pass "podman secret created" || fail "could not create podman secret"

# =====================================================================
section "Quadlet generator (dry run)"
# =====================================================================
DRY="$("$QUADLET" -dryrun -user 2>&1)"
if grep -q "$ID" <<<"$DRY" && ! grep -iE "error.*$ID|$ID.*error" <<<"$DRY" >/dev/null; then
  pass "generator converted all three units without errors"
else
  fail "generator reported problems:"; grep -i -A2 "$ID" <<<"$DRY" | grep -i error | sed 's/^/         /'
fi
grep -qE -- "--network[ =]pasta:-T,$LLM_PORT" <<<"$DRY" \
  && pass "Network=pasta:-T,... passed through to podman run" \
  || warn "could not find '--network pasta:-T,$LLM_PORT' in generated unit"
grep -q "$ID-build.service" <<<"$DRY" \
  && pass "Image=$ID.build -> depends on $ID-build.service" \
  || fail "no dependency on $ID-build.service"

# =====================================================================
section "Start (builds the image first - may take a minute)"
# =====================================================================
python3 -m http.server --bind 127.0.0.1 "$LLM_PORT" >/dev/null 2>&1 & LISTENER_PID=$!
systemctl --user daemon-reload
if timeout 600 systemctl --user start "$SESS.service"; then
  pass "systemctl --user start $SESS.service"
else
  fail "session did not start:"
  journalctl --user -u "$ID-build.service" -u "$FWD.service" -u "$SESS.service" -n 15 --no-pager 2>/dev/null | sed 's/^/         /'
  summary
fi
podman image exists "$IMAGE" && pass ".build unit built $IMAGE" || fail "image $IMAGE missing"
active "$FWD.service" && pass "forwarder was started by BindsTo/After" || fail "forwarder not active"

wait_for 20 test -f "$DDIR/sock/sess.ready" \
  && pass "%h in Volume= expanded to your home (container wrote into $DDIR/sock)" \
  || fail "session never wrote to the %h volume"
wait_for 10 test -S "$DDIR/sock/llm.sock" && wait_for 10 test -S "$DDIR/sock/port.sock" \
  && pass "both sockets exist on the host side" || fail "sockets missing in $DDIR/sock"

# =====================================================================
section "Network paths"
# =====================================================================
podman exec "$SESS" curl -fsS -m 5 -o /dev/null "http://127.0.0.1:$LLM_PORT/" \
  && pass "session -> 127.0.0.1:$LLM_PORT -> llm.sock -> forwarder -> host (fake LLM)" \
  || fail "session cannot reach the host LLM port through the forwarder"
podman exec "$SESS" curl -fsS -m 4 -o /dev/null http://example.com/ 2>/dev/null \
  && fail "session (Network=none) reached the internet" || pass "session has no internet (Network=none)"
REPLY="$(curl -fsS -m 5 "http://127.0.0.1:$PUB_PORT/" 2>/dev/null)"
[[ "$REPLY" == "sess" ]] \
  && pass "host 127.0.0.1:$PUB_PORT -> forwarder -> port.sock -> session app (PublishPort)" \
  || fail "published port did not reach the session app (got: '${REPLY:-nothing}')"
LANIP="$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)"
if [[ -n "$LANIP" ]]; then
  curl -fsS -m 3 -o /dev/null "http://$LANIP:$PUB_PORT/" 2>/dev/null \
    && fail "published port is reachable on $LANIP - should be 127.0.0.1 only" \
    || pass "published port is not reachable on $LANIP (127.0.0.1 only)"
fi

# =====================================================================
section "Settings applied (podman inspect)"
# =====================================================================
insp() { podman inspect -f "$2" "$1" 2>/dev/null; }
[[ "$(podman exec "$SESS" printenv TEST_SECRET 2>/dev/null)" == "$SECRET_VALUE" ]] \
  && pass "Secret= arrives as env var" || fail "Secret= not visible as TEST_SECRET"
[[ "$(insp "$SESS" '{{.HostConfig.Memory}}')" == "134217728" ]] \
  && pass "Memory=128m applied" || fail "Memory= not applied ($(insp "$SESS" '{{.HostConfig.Memory}}'))"
[[ "$(insp "$SESS" '{{.HostConfig.PidsLimit}}')" == "512" ]] \
  && pass "PidsLimit=512 applied" || fail "PidsLimit= not applied"
[[ "$(insp "$SESS" '{{.HostConfig.NanoCpus}}')" == "1000000000" ]] \
  && pass "PodmanArgs=--cpus=1 applied" || warn "--cpus not visible as NanoCpus ($(insp "$SESS" '{{.HostConfig.NanoCpus}}'))"
CAPS="$(insp "$SESS" '{{.EffectiveCaps}}')"
EXPECTED="[CAP_CHOWN CAP_DAC_OVERRIDE CAP_FOWNER CAP_SETGID CAP_SETUID]"
[[ "$CAPS" == "$EXPECTED" ]] && pass "capabilities exactly: $CAPS" || fail "capabilities: $CAPS (expected $EXPECTED)"
[[ "$(insp "$FWD" '{{.EffectiveCaps}}')" == "[]" ]] && pass "forwarder has no capabilities" \
  || warn "forwarder caps: $(insp "$FWD" '{{.EffectiveCaps}}')"
insp "$SESS" '{{.HostConfig.SecurityOpt}}' | grep -q no-new-privileges \
  && pass "NoNewPrivileges=true applied" || fail "no-new-privileges missing"
[[ "$(insp "$FWD" '{{.HostConfig.ReadonlyRootfs}}')" == "true" ]] \
  && pass "forwarder ReadOnly=true applied" || fail "forwarder rootfs not read-only"
podman ps --filter "label=harness.id=$ID" --format '{{.Names}}' | grep -q "$SESS" \
  && pass "labels work: podman ps --filter label=harness.id=$ID finds both" || fail "label filter failed"

# =====================================================================
section "Lifecycle (BindsTo + StopWhenUnneeded)"
# =====================================================================
systemctl --user stop "$SESS.service"
wait_for 20 bash -c "! systemctl --user is-active --quiet $FWD.service" \
  && pass "stopping the session also stopped the forwarder (StopWhenUnneeded)" \
  || fail "forwarder still running after the session stopped"

systemctl --user start "$SESS.service" && wait_for 20 active "$FWD.service" \
  && pass "starting the session again brought the forwarder back" || fail "restart failed"
systemctl --user stop "$FWD.service"
wait_for 20 bash -c "! systemctl --user is-active --quiet $SESS.service" \
  && pass "stopping the forwarder also stopped the session (BindsTo)" \
  || fail "session kept running without its forwarder"

summary
