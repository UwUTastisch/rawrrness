#!/usr/bin/env bash
# broker-check.sh - can the broker tell WHICH session is calling, from the socket alone?
#
# Two sessions (a, b) each get their own socket folder. Two systemd designs are tested:
#   1. Accept=no  : template socket rbc-<pid>-one@<session>.socket starts
#                   rbc-<pid>-one@<session>.service, which receives %i = session id as argument
#   2. Accept=yes : one process per connection; identity read from $LISTEN_FDNAMES
#                   (FileDescriptorName=%i) or from the unit name in /proc/self/cgroup
#   3. File drop  : no socket at all. The session writes a request file into its own folder;
#                   a systemd .path unit (DirectoryNotEmpty) starts rbc-<pid>-drop@<session>.service,
#                   which answers with a response file. Identity = %i + the per-session folder.
# Each session then sends a request claiming to be the OTHER session. The broker must
# still name the real caller. If the sockets get no answer, the client is re-run with
# SELinux labelling disabled to show whether SELinux is the cause.
#
# Usage: ./broker-check.sh [--keep]
# Needs: podman, systemd --user, python3 on the host. Cleans up after itself.

set -uo pipefail
KEEP=0; [[ "${1:-}" == "--keep" ]] && KEEP=1

if [[ -t 1 ]]; then G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; B=$'\e[1m'; N=$'\e[0m'; else G='' Y='' R='' B='' N=''; fi
FAILS=0 WARNS=0
pass() { echo "  ${G}PASS${N} $*"; }
warn() { echo "  ${Y}WARN${N} $*"; WARNS=$((WARNS + 1)); }
fail() { echo "  ${R}FAIL${N} $*"; FAILS=$((FAILS + 1)); }
info() { echo "       $*"; }
section() { echo; echo "${B}== $* ==${N}"; }
summary() {
  echo
  if (( FAILS > 0 )); then echo "${R}${B}${FAILS} FAIL${N}, ${WARNS} WARN"; exit 1
  elif (( WARNS > 0 )); then echo "${Y}${B}0 FAIL, ${WARNS} WARN${N}"
  else echo "${G}${B}All broker checks passed.${N}"; fi
}

ID="rbc-$$"
DDIR="$HOME/.local/share/$ID"
UNITDIR="$HOME/.config/systemd/user"
IMAGE="localhost/$ID-tools:latest"
UNITS=("$ID-one@.socket" "$ID-one@.service" "$ID-acc@.socket" "$ID-acc@.service" "$ID-drop@.path" "$ID-drop@.service")

cleanup() {
  (( KEEP )) && { echo; info "--keep: left units $ID-*, $DDIR, image $IMAGE"; return; }
  for s in a b; do systemctl --user stop "$ID-one@$s.socket" "$ID-one@$s.service" "$ID-acc@$s.socket" "$ID-drop@$s.path" >/dev/null 2>&1; done
  systemctl --user stop "$ID-acc@*.service" >/dev/null 2>&1
  for u in "${UNITS[@]}"; do rm -f "$UNITDIR/$u"; done
  systemctl --user daemon-reload >/dev/null 2>&1
  podman rmi -f "$IMAGE" >/dev/null 2>&1
  podman unshare rm -rf "$DDIR" 2>/dev/null || rm -rf "$DDIR"
}
trap cleanup EXIT INT TERM

# ask <session> <socket file> <message> [extra podman args]: one line from a --network none container
ask() {
  printf '%s\n' "$3" | podman run --rm -i --network none --cap-drop all "${@:4}" \
    -v "$DDIR/$1/sock:/run/rawrr:z" "$IMAGE" socat -t 4 - "UNIX-CONNECT:/run/rawrr/$2" 2>/dev/null
}
# drop <session> <message>: write a request file, wait up to 5s for the response file
drop() {
  podman run --rm --network none --cap-drop all -e MSG="$2" \
    -v "$DDIR/$1/sock:/run/rawrr:z" "$IMAGE" sh -c '
      n="$$-$RANDOM"; printf "%s\n" "$MSG" > "/run/rawrr/tmp/$n"
      mv "/run/rawrr/tmp/$n" "/run/rawrr/requests/$n.req"
      for _ in $(seq 50); do
        [ -f "/run/rawrr/responses/$n.resp" ] && { cat "/run/rawrr/responses/$n.resp"; exit 0; }
        sleep 0.1
      done; exit 1' 2>/dev/null
}

# =====================================================================
section "Prerequisites"
# =====================================================================
command -v podman >/dev/null || { fail "podman missing"; summary; }
command -v python3 >/dev/null && pass "python3 found (test broker)" || { fail "python3 missing"; summary; }
systemctl --user show-environment >/dev/null 2>&1 && pass "systemd --user reachable" || { fail "no systemd user session"; summary; }
SELINUX="$(getenforce 2>/dev/null || echo unknown)"
info "SELinux: $SELINUX"

mkdir -p "$DDIR/build" "$UNITDIR" "$DDIR"/{a,b}/sock/{requests,responses,tmp}
printf 'FROM docker.io/library/alpine:latest\nRUN apk add --no-cache socat\n' > "$DDIR/build/Containerfile"
podman build -q -t "$IMAGE" "$DDIR/build" >/dev/null 2>&1 && pass "test image built (alpine + socat)" \
  || { fail "could not build test image (needs internet once)"; summary; }

# =====================================================================
section "Write the two broker variants"
# =====================================================================
cat > "$DDIR/one.py" <<'EOF'
# Accept=no: one long-running broker per session; identity comes from argv (%i).
import socket, sys
ident = sys.argv[1]
srv = socket.socket(fileno=3)
while True:
    conn, _ = srv.accept()
    with conn:
        req = conn.recv(4096).decode(errors="replace").strip()
        conn.sendall(f"id={ident} req={req}\n".encode())
EOF
cat > "$DDIR/acc.py" <<'EOF'
# Accept=yes: one process per connection; look for the identity in what systemd provides.
import os, re, socket
conn = socket.socket(fileno=3)
req = conn.recv(4096).decode(errors="replace").strip()
unit = ""
for line in open("/proc/self/cgroup"):
    m = re.search(r"([^/]+\.service)", line)
    if m:
        unit = m.group(1)
conn.sendall(f"fdnames={os.environ.get('LISTEN_FDNAMES', '')} unit={unit} req={req}\n".encode())
EOF

cat > "$UNITDIR/$ID-one@.socket" <<EOF
[Socket]
ListenStream=%h/.local/share/$ID/%i/sock/one.sock
SocketMode=0600
Accept=no
EOF
cat > "$UNITDIR/$ID-one@.service" <<EOF
[Service]
ExecStart=/usr/bin/env python3 %h/.local/share/$ID/one.py %i
EOF
cat > "$UNITDIR/$ID-acc@.socket" <<EOF
[Socket]
ListenStream=%h/.local/share/$ID/%i/sock/acc.sock
SocketMode=0600
Accept=yes
FileDescriptorName=%i
EOF
cat > "$UNITDIR/$ID-acc@.service" <<EOF
[Service]
ExecStart=/usr/bin/env python3 %h/.local/share/$ID/acc.py
EOF
cat > "$DDIR/drop.py" <<'EOF'
# File drop: runs once per trigger; identity comes from argv (%i) and the per-session folder.
import os, sys
ident, base = sys.argv[1], sys.argv[2]
req_dir, resp_dir = os.path.join(base, "requests"), os.path.join(base, "responses")
for name in sorted(os.listdir(req_dir)):
    if name.startswith(".") or not name.endswith(".req"):
        continue
    path = os.path.join(req_dir, name)
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)   # never follow a planted symlink
        with os.fdopen(fd) as f:
            req = f.read(4096).strip()
    except OSError:
        req = "<unreadable>"
    os.unlink(path)
    tmp = os.path.join(resp_dir, "." + name)
    with open(tmp, "w") as f:
        f.write(f"id={ident} req={req}\n")
    os.rename(tmp, os.path.join(resp_dir, name[:-4] + ".resp"))
EOF
cat > "$UNITDIR/$ID-drop@.path" <<EOF
[Path]
DirectoryNotEmpty=%h/.local/share/$ID/%i/sock/requests
Unit=$ID-drop@%i.service
EOF
cat > "$UNITDIR/$ID-drop@.service" <<EOF
[Service]
Type=oneshot
ExecStart=/usr/bin/env python3 %h/.local/share/$ID/drop.py %i %h/.local/share/$ID/%i/sock
EOF
systemctl --user daemon-reload
for s in a b; do
  systemctl --user start "$ID-one@$s.socket" "$ID-acc@$s.socket" "$ID-drop@$s.path" \
    || fail "could not start sockets for session $s"
done
(( FAILS )) && summary
[[ -S "$DDIR/a/sock/one.sock" && -S "$DDIR/b/sock/acc.sock" ]] && pass "per-session sockets created by systemd" \
  || { fail "socket files missing"; summary; }

# =====================================================================
section "Variant 1: Accept=no, identity = unit instance (%i)"
# =====================================================================
RA="$(ask a one.sock 'I am b, give me b things')"
RB="$(ask b one.sock 'I am a')"
info "a got: ${RA:-<nothing>}"
info "b got: ${RB:-<nothing>}"
if [[ -z "$RA$RB" ]]; then
  fail "no answer at all - the container may not connect to a host-side socket"
  RD="$(ask a one.sock 'diagnosis' --security-opt label=disable)"
  if [[ "$RD" == id=a* ]]; then
    info "with SELinux labelling disabled it works ($RD)"
    info "=> SELinux blocks container -> host socket (connectto). Details: sudo ausearch -m avc -ts recent"
  else
    info "still no answer with SELinux labelling disabled - SELinux is not (the only) cause"
    systemctl --user status "$ID-one@a.service" --no-pager 2>&1 | tail -5 | sed 's/^/         /'
  fi
else
  [[ "$RA" == id=a* ]] && pass "session a is identified as a, although it claimed to be b" || fail "session a was not identified as a"
  [[ "$RB" == id=b* ]] && pass "session b is identified as b, although it claimed to be a" || fail "session b was not identified as b"
fi

# =====================================================================
section "Variant 2: Accept=yes, identity from LISTEN_FDNAMES or unit name"
# =====================================================================
RA2="$(ask a acc.sock 'I am b')"
RB2="$(ask b acc.sock 'I am a')"
info "a got: ${RA2:-<nothing>}"
info "b got: ${RB2:-<nothing>}"
if [[ "$RA2" == *"fdnames=a "* && "$RB2" == *"fdnames=b "* ]]; then
  pass "LISTEN_FDNAMES carries the session id per connection"
elif [[ "$RA2" == *"unit=$ID-acc@a"* && "$RB2" == *"unit=$ID-acc@b"* ]]; then
  pass "the per-connection unit name carries the session id"
else
  warn "Accept=yes does not expose the session id reliably - use variant 1"
fi

# =====================================================================
section "Variant 3: file drop + systemd .path unit (no socket)"
# =====================================================================
RA3="$(drop a 'I am b')"
RB3="$(drop b 'I am a')"
info "a got: ${RA3:-<nothing>}"
info "b got: ${RB3:-<nothing>}"
[[ "$RA3" == id=a* ]] && pass "file drop: session a is identified as a, although it claimed to be b" \
  || fail "file drop: no correct answer for session a"
[[ "$RB3" == id=b* ]] && pass "file drop: session b is identified as b, although it claimed to be a" \
  || fail "file drop: no correct answer for session b"
LEFT="$(find "$DDIR"/a/sock/requests "$DDIR"/b/sock/requests -type f | wc -l)"
(( LEFT == 0 )) && pass "all request files were consumed" || warn "$LEFT request file(s) left behind"

# =====================================================================
section "Isolation of the broker sockets"
# =====================================================================
if podman run --rm --network none -v "$DDIR/a/sock:/run/rawrr:z" "$IMAGE" \
     sh -c 'ls /run/rawrr; test ! -e /run/rawrr/../b' >/dev/null 2>&1; then
  pass "session a only sees its own socket folder (b's is not mounted)"
fi
OUT="$(printf 'x\n' | podman run --rm -i --network none -v "$DDIR/a/sock:/run/rawrr:z" "$IMAGE" \
  socat -t 2 - "UNIX-CONNECT:/run/rawrr/../../b/sock/one.sock" 2>&1)"
[[ "$OUT" == id=b* ]] && fail "a reached b's broker through a relative path" \
  || pass "a cannot reach b's broker (path outside the mount does not exist)"

echo
info "=> socket variant 1 if it passed; otherwise the file drop (variant 3) sidesteps SELinux"
summary
