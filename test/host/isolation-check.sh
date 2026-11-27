#!/usr/bin/env bash
# isolation-check.sh - do two session trees stay apart?
#
#   tree A: session "a"      --network none
#           session "a-open" pasta (the "open" profile)
#   tree B: session "b"      --network none, app on 127.0.0.1:8080
#           forwarder "b-fwd" publishes the app as self-signed TLS on <VLAN-IP>:18997
#           (socat OPENSSL-LISTEN -> port.sock)
#   Resource limits across trees (harness.slice) are tested separately, later.
#
# From inside tree A it tries to: find tree B's files, find any socket, see B's processes,
# open a raw packet socket, reach B's published port and Cockpit (9090). It also checks the
# TLS port from the host.
#
# Usage: ./isolation-check.sh [--addr <VLAN-IP>] [--with-firewall] [--keep]
#   --with-firewall  uses sudo to load a temporary nftables rule that stops your user's
#                    processes (incl. pasta of "open" sessions) from connecting to the
#                    VLAN address on the harness ports + 9090, re-tests, then removes it.
# Exit code: 0 = all good, 1 = at least one FAIL. Cleans up after itself (trap).

set -uo pipefail

ADDR="" FIREWALL=0 KEEP=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --addr) ADDR="$2"; shift 2 ;;
    --with-firewall) FIREWALL=1; shift ;;
    --keep) KEEP=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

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
  elif (( WARNS > 0 )); then echo "${Y}${B}0 FAIL, ${WARNS} WARN${N} - read the WARNs"
  else echo "${G}${B}All isolation checks passed.${N}"; fi
}

ID="hit-$$"
IMAGE="localhost/$ID-tools:latest"
DDIR="$HOME/.local/share/$ID"
PORT=18997
MARKER="MARKER-B-$$-$RANDOM"
NFT_TABLE="hit_$$"
NFT_LOADED=0

cleanup() {
  if (( NFT_LOADED )); then sudo nft delete table inet "$NFT_TABLE" 2>/dev/null; fi
  (( KEEP )) && { echo; info "--keep: left containers $ID-*, $DDIR, image $IMAGE"; return; }
  podman rm -f -t 0 "$ID-a" "$ID-a-open" "$ID-b" "$ID-b-fwd" >/dev/null 2>&1
  podman rmi -f "$IMAGE" >/dev/null 2>&1
  podman unshare rm -rf "$DDIR" 2>/dev/null || rm -rf "$DDIR"
}
trap cleanup EXIT INT TERM

probe() { podman exec "$1" python3 /hq/probe.py "${@:2}"; }   # 0 = found / possible, 1 = not
reach() { podman exec "$1" curl -sk -m 4 -o /dev/null "$2" 2>/dev/null; }

# =====================================================================
section "Prerequisites"
# =====================================================================
have podman || { fail "podman missing"; summary; }
have openssl && pass "openssl found (self-signed certificate)" || { fail "openssl missing"; summary; }
if [[ -z "$ADDR" ]]; then
  ADDR="$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)"
fi
[[ -n "$ADDR" ]] && pass "VLAN address: $ADDR (override with --addr)" || { fail "no global IPv4 address found, use --addr"; summary; }
curl -sk -m 1 -o /dev/null "https://$ADDR:$PORT/" 2>/dev/null && { fail "port $PORT already in use on $ADDR"; summary; }
COCKPIT=0
curl -sk -m 2 -o /dev/null "https://$ADDR:9090/" 2>/dev/null && COCKPIT=1
(( COCKPIT )) && pass "Cockpit answers on $ADDR:9090 (will be tested)" || info "Cockpit not reachable on $ADDR:9090 - that test is skipped"

# =====================================================================
section "Setup: two trees, self-signed TLS"
# =====================================================================
mkdir -p "$DDIR"/{build,bin,tls} "$DDIR"/a/{home,sock,shared} "$DDIR"/b/{home,sock,shared}
printf 'FROM docker.io/library/alpine:latest\nRUN apk add --no-cache python3 socat curl\n' > "$DDIR/build/Containerfile"
podman build -q -t "$IMAGE" "$DDIR/build" >/dev/null 2>&1 && pass "test image built (alpine + python3, socat, curl)" \
  || { fail "could not build test image (needs internet once)"; summary; }

echo "$MARKER" > "$DDIR/b/home/secret.txt"
echo "$MARKER" > "$DDIR/b/shared/secret.txt"

cat > "$DDIR/bin/probe.py" <<'EOF'
import os, socket, stat, sys
SKIP = ("/proc", "/sys", "/dev")
def walk():
    for root, dirs, files in os.walk("/", onerror=lambda e: None):
        dirs[:] = [d for d in dirs if os.path.join(root, d) not in SKIP]
        for f in files:
            yield os.path.join(root, f)
cmd = sys.argv[1]
if cmd == "marker":                      # any readable file containing the marker?
    needle = sys.argv[2].encode()
    for p in walk():
        try:
            if os.path.getsize(p) < 1_000_000 and needle in open(p, "rb").read():
                print(p); sys.exit(0)
        except OSError:
            pass
    sys.exit(1)
if cmd == "sockets":                     # any unix socket file at all?
    found = []
    for p in walk():
        try:
            if stat.S_ISSOCK(os.lstat(p).st_mode):
                found.append(p)
        except OSError:
            pass
    print("\n".join(found)); sys.exit(0 if found else 1)
if cmd == "rawsock":                     # can we open a packet capture socket?
    try:
        socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)); sys.exit(0)
    except OSError:
        sys.exit(1)
EOF

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
  -subj "/CN=harness" -addext "subjectAltName=IP:$ADDR" \
  -keyout "$DDIR/tls/key.pem" -out "$DDIR/tls/cert.pem" >/dev/null 2>&1 \
  && pass "self-signed certificate created (CN=harness, IP:$ADDR)" || { fail "openssl could not create a certificate"; summary; }
chmod 644 "$DDIR/tls/key.pem"   # read by the forwarder's container root (= you); test only

# shellcheck disable=SC2054  # podman takes a comma-separated capability list
HARDEN=(--cap-drop all --cap-add CHOWN,DAC_OVERRIDE,FOWNER,SETUID,SETGID --security-opt no-new-privileges)
APP='printf "HTTP/1.0 200 OK\r\nContent-Length: 6\r\n\r\nsess-b" > /tmp/reply
socat TCP-LISTEN:8080,bind=127.0.0.1,fork,reuseaddr SYSTEM:"cat /tmp/reply" &
socat UNIX-LISTEN:/run/harness/port.sock,fork,mode=666,unlink-early TCP:127.0.0.1:8080 &
exec sleep 31337'

podman run -d --name "$ID-b" --network none "${HARDEN[@]}" \
  -v "$DDIR/b/home:/root:Z" -v "$DDIR/b/sock:/run/harness:z" -v "$DDIR/b/shared:/shared:z" \
  "$IMAGE" sh -c "$APP" >/dev/null 2>&1 || fail "could not start session b"
sleep 2
podman run -d --name "$ID-b-fwd" --network pasta --cap-drop all \
  --security-opt no-new-privileges --read-only -p "$ADDR:$PORT:$PORT" \
  -v "$DDIR/b/sock:/sock:z" -v "$DDIR/tls:/tls:ro,z" "$IMAGE" \
  socat "OPENSSL-LISTEN:$PORT,cert=/tls/cert.pem,key=/tls/key.pem,verify=0,fork,reuseaddr" UNIX-CONNECT:/sock/port.sock \
  >/dev/null 2>&1 || fail "could not start b's forwarder"
podman run -d --name "$ID-a" --network none "${HARDEN[@]}" \
  -v "$DDIR/a/home:/root:Z" -v "$DDIR/a/sock:/run/harness:z" -v "$DDIR/a/shared:/shared:z" \
  -v "$DDIR/bin:/hq:ro,z" "$IMAGE" sleep infinity >/dev/null 2>&1 || fail "could not start session a"
podman run -d --name "$ID-a-open" --network pasta "${HARDEN[@]}" \
  -v "$DDIR/bin:/hq:ro,z" "$IMAGE" sleep infinity >/dev/null 2>&1 || fail "could not start session a-open"
sleep 2
(( FAILS )) && summary
pass "trees A and B running (4 containers)"

# =====================================================================
section "TLS on the published port (from the host)"
# =====================================================================
BODY="$(curl -sk -m 5 "https://$ADDR:$PORT/" 2>/dev/null)"
[[ "$BODY" == "sess-b" ]] && pass "https://$ADDR:$PORT reaches session b through the forwarder" \
  || fail "TLS port did not reach session b (got '${BODY:-nothing}')"
curl -s -m 4 -o /dev/null "http://$ADDR:$PORT/" 2>/dev/null \
  && fail "plain http works too - traffic would not be encrypted" || pass "plain http is refused (TLS only)"
FPR="$(openssl s_client -connect "$ADDR:$PORT" </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null)"
[[ -n "$FPR" ]] && pass "certificate fingerprint (compare in the browser warning):" && info "$FPR" \
  || warn "could not read the certificate fingerprint"

# =====================================================================
section "From inside tree A (--network none session)"
# =====================================================================
HIT="$(probe "$ID-a" marker "$MARKER")" && fail "tree B's file is readable from A: $HIT" \
  || pass "no file of tree B is visible anywhere in A's filesystem"
SOCKS="$(probe "$ID-a" sockets)" && fail "A can see socket files: $SOCKS" \
  || pass "no socket files visible in A (B's port.sock is out of reach)"
podman exec "$ID-a" ps -o args 2>/dev/null | grep -q 31337 \
  && fail "A can see B's processes" || pass "A cannot see B's processes (own PID namespace)"
probe "$ID-a" rawsock && fail "A can open a raw packet socket" || pass "A cannot open a raw packet socket (no NET_RAW)"
reach "$ID-a" "https://$ADDR:$PORT/" && fail "A (network none) reached B's published port" \
  || pass "A cannot reach B's published port (no network)"
if (( COCKPIT )); then
  reach "$ID-a" "https://$ADDR:9090/" && fail "A (network none) reached Cockpit" || pass "A cannot reach Cockpit"
fi

# =====================================================================
section "From inside tree A (\"open\" session, pasta)"
# =====================================================================
probe "$ID-a-open" rawsock && fail "a-open can open a raw packet socket" || pass "a-open cannot open a raw packet socket"
OPEN_GAP=0
if reach "$ID-a-open" "https://$ADDR:$PORT/"; then
  warn "a-open CAN reach B's published port on $ADDR:$PORT (expected gap of the open profile)"; OPEN_GAP=1
else pass "a-open cannot reach B's published port"; fi
if (( COCKPIT )); then
  if reach "$ID-a-open" "https://$ADDR:9090/"; then
    warn "a-open CAN reach Cockpit on $ADDR:9090 (login = your host password)"; OPEN_GAP=1
  else pass "a-open cannot reach Cockpit"; fi
fi

if (( OPEN_GAP && FIREWALL )); then
  echo "  ${B}temporary firewall rule (sudo nft)${N}"
  PORTS_SET="$PORT"; (( COCKPIT )) && PORTS_SET="$PORT, 9090"
  if sudo nft -f - <<EOF
table inet $NFT_TABLE {
  chain output {
    type filter hook output priority 0; policy accept;
    meta skuid $UID ip daddr $ADDR tcp dport { $PORTS_SET } reject with tcp reset
  }
}
EOF
  then
    NFT_LOADED=1
    reach "$ID-a-open" "https://$ADDR:$PORT/" && fail "rule loaded, a-open still reaches B's port" \
      || pass "with the rule, a-open can no longer reach B's published port"
    if (( COCKPIT )); then
      reach "$ID-a-open" "https://$ADDR:9090/" && fail "rule loaded, a-open still reaches Cockpit" \
        || pass "with the rule, a-open can no longer reach Cockpit"
    fi
    info "remote clients on the VLAN are not affected (the rule only matches your user's own processes)"
    info "note: your own shell on this VM can't use $ADDR for these ports either while it is loaded"
    sudo nft delete table inet "$NFT_TABLE" && NFT_LOADED=0
  else
    warn "could not load the nftables rule (sudo/nft missing?)"
  fi
elif (( OPEN_GAP )); then
  info "re-run with --with-firewall to test the fix (needs sudo, rule is removed afterwards)"
fi

summary
