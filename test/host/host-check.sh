#!/usr/bin/env bash
# host-check.sh - checks whether this host can run rawrrness:
#   1. prerequisites (rootless podman, pasta, subuids, cgroup delegation, systemd user session, tools)
#   2. the network design, tested with throwaway containers:
#        session --(internal net)--> gateway --(egress net)--> host LLM ports on 127.0.0.1
#   3. which method reaches a service bound to host 127.0.0.1 (open question on the board)
#
# Usage: ./host-check.sh [--ports 8090,9000] [--image docker.io/library/alpine:latest]
#                           [--no-net-tests] [--keep-image]
# Exit code: 0 = all good, 1 = at least one FAIL. Nothing is left behind (trap cleanup).
# The network tests build a small throwaway image (alpine + socat + curl) and remove it afterwards.

set -uo pipefail

PORTS="8090,9000"
IMAGE="docker.io/library/alpine:latest"
TOOLS="localhost/hcheck-tools:latest"
NET_TESTS=1
KEEP_IMAGE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --ports) PORTS="$2"; shift 2 ;;
    --image) IMAGE="$2"; shift 2 ;;
    --no-net-tests) NET_TESTS=0; shift ;;
    --keep-image) KEEP_IMAGE=1; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

# ---------- output helpers ----------
if [[ -t 1 ]]; then G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; B=$'\e[1m'; N=$'\e[0m'; else G='' Y='' R='' B='' N=''; fi
FAILS=0 WARNS=0
pass() { echo "  ${G}PASS${N} $*"; }
warn() { echo "  ${Y}WARN${N} $*"; WARNS=$((WARNS + 1)); }
fail() { echo "  ${R}FAIL${N} $*"; FAILS=$((FAILS + 1)); }
info() { echo "       $*"; }
section() { echo; echo "${B}== $* ==${N}"; }
have() { command -v "$1" >/dev/null 2>&1; }

# version_ge 5.3.0 4.9.1 -> true if $1 >= $2
version_ge() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" == "$2" ]]; }

# ---------- cleanup ----------
TAG="hcheck-$$"
LISTENER_PID=""
SOCKDIR=""
BUILT_IMAGE=0
cleanup() {
  if have podman; then
    podman rm -f -t 0 "$TAG-gw" "$TAG-sess" "$TAG-fwd" >/dev/null 2>&1
    podman network rm -f "$TAG-int" "$TAG-egr" >/dev/null 2>&1
    (( BUILT_IMAGE && ! KEEP_IMAGE )) && podman rmi -f "$TOOLS" >/dev/null 2>&1
  fi
  [[ -n "$LISTENER_PID" ]] && kill "$LISTENER_PID" 2>/dev/null
  [[ -n "$SOCKDIR" ]] && rm -rf "$SOCKDIR"
}
trap cleanup EXIT INT TERM

# =====================================================================
section "Host basics"
# =====================================================================
if [[ $EUID -eq 0 ]]; then
  fail "running as root - the harness is meant to run rootless as a normal user"
else
  pass "running as normal user $(id -un) (uid $EUID)"
fi

if (( BASH_VERSINFO[0] >= 4 )); then pass "bash $BASH_VERSION"; else fail "bash >= 4 needed (have $BASH_VERSION)"; fi

for t in git jq curl; do
  if have "$t"; then pass "$t found"; else fail "$t missing"; fi
done
if have socat; then pass "socat found (optional on host)"; else info "socat not on host (only needed inside the gateway image)"; fi

# =====================================================================
section "Podman"
# =====================================================================
if ! have podman; then
  fail "podman not installed - nothing else can be checked"
  echo; echo "${R}${FAILS} FAIL${N}, ${WARNS} WARN"; exit 1
fi

PODMAN_VER="$(podman version --format '{{.Client.Version}}' 2>/dev/null || echo 0)"
if version_ge "$PODMAN_VER" 5.3.0; then
  pass "podman $PODMAN_VER (>= 5.3: pasta host mapping for host.containers.internal)"
elif version_ge "$PODMAN_VER" 4.4.0; then
  warn "podman $PODMAN_VER works, but >= 5.3 is recommended for pasta host mapping"
else
  fail "podman $PODMAN_VER is too old (need >= 4.4 for netavark internal networks)"
fi

if ! INFO="$(podman info --format json 2>/dev/null)"; then
  fail "podman info failed - is rootless podman set up? (try: podman system migrate)"
  echo; echo "${R}${FAILS} FAIL${N}, ${WARNS} WARN"; exit 1
fi

ROOTLESS="$(jq -r '.host.security.rootless' <<<"$INFO")"
[[ "$ROOTLESS" == "true" ]] && pass "podman runs rootless" || fail "podman is not rootless"

NETCMD="$(jq -r '.host.rootlessNetworkCmd // "unknown"' <<<"$INFO")"
if [[ "$NETCMD" == "pasta" ]]; then pass "rootless network: pasta"
else warn "rootless network: $NETCMD (pasta recommended; install 'passt' and set default_rootless_network_cmd=\"pasta\")"; fi
have pasta && pass "pasta binary: $(pasta --version 2>/dev/null | head -1)" || warn "pasta binary not found (package 'passt')"

NETBACKEND="$(jq -r '.host.networkBackend // "unknown"' <<<"$INFO")"
[[ "$NETBACKEND" == "netavark" ]] && pass "network backend: netavark" \
  || fail "network backend: $NETBACKEND (netavark needed for --internal networks with DNS)"

DRIVER="$(jq -r '.store.graphDriverName' <<<"$INFO")"
pass "storage driver: $DRIVER"

CGV="$(jq -r '.host.cgroupVersion' <<<"$INFO")"
CTRL="$(jq -r '.host.cgroupControllers | join(" ")' <<<"$INFO")"
if [[ "$CGV" == "v2" ]]; then pass "cgroups v2"; else fail "cgroups $CGV - v2 needed for rootless limits"; fi
for c in cpu memory pids; do
  if [[ " $CTRL " == *" $c "* ]]; then pass "cgroup controller '$c' delegated (limits attribute works)"
  else warn "cgroup controller '$c' not delegated - that part of the 'limits' attribute won't work (systemd user@.service needs Delegate=)"; fi
done

# subuid / subgid
for f in /etc/subuid /etc/subgid; do
  line="$(grep -E "^($(id -un)|$EUID):" "$f" 2>/dev/null | head -1)"
  if [[ -z "$line" ]]; then fail "$f has no range for $(id -un) (usermod --add-subuids/--add-subgids)"; continue; fi
  count="${line##*:}"
  if (( count >= 65536 )); then pass "$f: $count ids"; else warn "$f: only $count ids (65536+ recommended)"; fi
done

[[ -e /dev/fuse ]] && pass "/dev/fuse present" || warn "/dev/fuse missing (only needed for nested podman later)"

# =====================================================================
section "systemd user session (broker sockets)"
# =====================================================================
if have systemctl && systemctl --user show-environment >/dev/null 2>&1; then
  pass "systemd --user is reachable"
  LINGER="$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null || echo unknown)"
  [[ "$LINGER" == "yes" ]] && pass "lingering enabled (sessions survive logout)" \
    || warn "lingering is '$LINGER' - sessions stop at logout (fix: loginctl enable-linger $(id -un))"
else
  fail "no systemd user session (needed for harness-broker@.socket)"
fi

# =====================================================================
section "Local LLM servers on host 127.0.0.1"
# =====================================================================
IFS=',' read -ra PORT_LIST <<<"$PORTS"
TEST_PORT=""
for p in "${PORT_LIST[@]}"; do
  if curl -fsS --max-time 3 "http://127.0.0.1:$p/v1/models" >/dev/null 2>&1; then
    pass "port $p answers /v1/models"
    [[ -z "$TEST_PORT" ]] && TEST_PORT="$p"
  else
    warn "port $p: no /v1/models answer (server down?)"
  fi
done

if [[ -z "$TEST_PORT" && $NET_TESTS -eq 1 ]]; then
  # start a throwaway listener bound to 127.0.0.1 so the gateway test still means something
  TEST_PORT=18999
  if have python3; then
    python3 -m http.server --bind 127.0.0.1 "$TEST_PORT" >/dev/null 2>&1 & LISTENER_PID=$!
  elif have socat; then
    REPLY_FILE="$(mktemp)"; printf 'HTTP/1.0 200 OK\r\nContent-Length: 2\r\n\r\nok' > "$REPLY_FILE"
    socat TCP-LISTEN:"$TEST_PORT",bind=127.0.0.1,fork,reuseaddr SYSTEM:"cat $REPLY_FILE" & LISTENER_PID=$!
  else
    TEST_PORT=""
  fi
  sleep 1
  [[ -n "$TEST_PORT" ]] && info "no LLM server up - using a test listener on 127.0.0.1:$TEST_PORT instead"
fi

# =====================================================================
if [[ $NET_TESTS -eq 0 ]]; then
  section "Network design tests skipped (--no-net-tests)"
else
section "Network design (throwaway containers)"
# =====================================================================
# Small tools image: alpine + socat + curl (busybox alone has no httpd/unix-socket client).
if ! podman image exists "$TOOLS"; then
  BUILDCTX="$(mktemp -d)"
  printf 'FROM %s\nRUN apk add --no-cache socat curl\n' "$IMAGE" > "$BUILDCTX/Containerfile"
  if podman build -q -t "$TOOLS" "$BUILDCTX" >/dev/null 2>&1; then BUILT_IMAGE=1; fi
  rm -rf "$BUILDCTX"
fi
if ! podman image exists "$TOOLS"; then
  fail "could not build test image from $IMAGE (needs internet once) - skipping network tests"
else
  pass "test image ready ($IMAGE + socat + curl)"

  # probe <container> <url> -> 0 if reachable
  probe() { podman exec "$1" curl -fsS -m 4 -o /dev/null "$2" >/dev/null 2>&1; }
  # probe_run <podman-run-args...> -- <url>
  probe_run() {
    local args=() url
    while [[ "$1" != "--" ]]; do args+=("$1"); shift; done; url="$2"
    podman run --rm "${args[@]}" "$TOOLS" curl -fsS -m 4 -o /dev/null "$url" >/dev/null 2>&1
  }
  running() { [[ "$(podman inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == "true" ]]; }

  podman network create --internal "$TAG-int" >/dev/null 2>&1 \
    && pass "internal network can be created rootless" || fail "cannot create --internal network"
  podman network create "$TAG-egr" >/dev/null 2>&1 || fail "cannot create egress bridge network"

  # gateway: on both networks, answers HTTP on :8080 so the session can reach it by name
  podman run -d --name "$TAG-gw" --network "$TAG-int" --network "$TAG-egr" "$TOOLS" sh -c \
    'printf "HTTP/1.0 200 OK\r\nContent-Length: 2\r\n\r\nok" > /reply; exec socat TCP-LISTEN:8080,fork,reuseaddr SYSTEM:"cat /reply"' \
    >/dev/null 2>&1
  # session: internal network only
  podman run -d --name "$TAG-sess" --network "$TAG-int" "$TOOLS" sleep 300 >/dev/null 2>&1
  sleep 1

  GW_OK=0
  if running "$TAG-gw"; then GW_OK=1; else
    fail "gateway test container did not stay up:"
    podman logs "$TAG-gw" 2>&1 | tail -5 | sed 's/^/         /'
  fi
  running "$TAG-sess" || fail "session test container did not stay up"

  echo "  ${B}session container (internal network only)${N}"
  if (( GW_OK )); then
    probe "$TAG-sess" "http://$TAG-gw:8080/" \
      && pass "reaches the gateway by name (aardvark DNS)" || fail "cannot reach gateway by name"
  fi
  probe "$TAG-sess" "http://example.com/" \
    && fail "reaches the internet - internal network is NOT isolated" || pass "no internet (as intended)"
  if [[ -n "$TEST_PORT" ]]; then
    probe "$TAG-sess" "http://host.containers.internal:$TEST_PORT/" \
      && fail "reaches host port $TEST_PORT directly - should only go via the gateway" \
      || pass "no direct access to host port $TEST_PORT (as intended)"
  fi

  if (( GW_OK )); then
    echo "  ${B}gateway container (internal + egress network)${N}"
    probe "$TAG-gw" "http://example.com/" \
      && pass "gateway reaches the internet (needed for allowlist/open)" \
      || warn "gateway has no internet (fine for none/llm, breaks allowlist/open)"
  fi

  if [[ -z "$TEST_PORT" ]]; then
    warn "no listener on host 127.0.0.1 (no LLM server, no python3/socat) - host access not tested"
  else
    echo "  ${B}which method reaches a service bound to host 127.0.0.1:$TEST_PORT?${N}"
    WORKS=()
    if (( GW_OK )) && probe "$TAG-gw" "http://host.containers.internal:$TEST_PORT/"; then
      pass "A: gateway on bridge network -> host.containers.internal"; WORKS+=("A")
    else info "A: gateway on bridge network -> host.containers.internal: no"; fi

    if probe_run --network pasta -- "http://host.containers.internal:$TEST_PORT/"; then
      pass "B: pasta network -> host.containers.internal"; WORKS+=("B")
    else info "B: pasta network -> host.containers.internal: no"; fi

    if probe_run --network "pasta:--map-host-loopback,169.254.1.2" -- "http://169.254.1.2:$TEST_PORT/"; then
      pass "C: pasta --map-host-loopback 169.254.1.2"; WORKS+=("C")
    else info "C: pasta --map-host-loopback: no"; fi

    if probe_run --network "pasta:-T,$TEST_PORT" -- "http://127.0.0.1:$TEST_PORT/"; then
      pass "D: pasta -T $TEST_PORT (container loopback forwarded to host loopback)"; WORKS+=("D")
    else info "D: pasta -T forwarding: no"; fi

    # E: session with --network none talks to a pasta forwarder through a unix socket file.
    SOCKDIR="$(mktemp -d)"
    podman run -d --name "$TAG-fwd" --network "pasta:-T,$TEST_PORT" -v "$SOCKDIR:/sock:z" "$TOOLS" \
      socat UNIX-LISTEN:/sock/llm.sock,fork,mode=666 "TCP:127.0.0.1:$TEST_PORT" >/dev/null 2>&1
    sleep 1
    if podman run --rm --network none -v "$SOCKDIR:/sock:z" "$TOOLS" sh -c \
        "socat TCP-LISTEN:$TEST_PORT,bind=127.0.0.1,fork,reuseaddr UNIX-CONNECT:/sock/llm.sock & sleep 1; \
         curl -fsS -m 4 -o /dev/null http://127.0.0.1:$TEST_PORT/" >/dev/null 2>&1; then
      pass "E: --network none session + unix socket to a pasta forwarder"; WORKS+=("E")
      podman run --rm --network none "$TOOLS" curl -fsS -m 3 -o /dev/null http://example.com/ >/dev/null 2>&1 \
        && fail "   --network none session reached the internet?!" \
        || pass "   and that session has no network at all (as intended)"
    else
      info "E: --network none + unix socket: no"
      running "$TAG-fwd" || podman logs "$TAG-fwd" 2>&1 | tail -3 | sed 's/^/         /'
    fi

    echo
    if [[ " ${WORKS[*]} " == *" A "* ]]; then
      info "=> Design as drawn works: gateway on internal + egress net, LLMs via host.containers.internal."
      [[ " ${WORKS[*]} " == *" E "* ]] && info "   E also works: --network none sessions via unix sockets (stronger isolation)."
    elif [[ " ${WORKS[*]} " == *" E "* ]]; then
      warn "a bridge network cannot reach host 127.0.0.1, but E works."
      info "   => Socket design: sessions run with --network none; LLMs, proxy and ports go through"
      info "      unix sockets to a per-session forwarder using pasta -T (method D)."
    elif [[ ${#WORKS[@]} -gt 0 ]]; then
      warn "only method(s) ${WORKS[*]} reach host 127.0.0.1 - neither the bridge nor the socket design works as is."
    else
      fail "no method reached host 127.0.0.1:$TEST_PORT - bind the LLM servers to a non-loopback address"
    fi
  fi
fi
fi

# =====================================================================
echo
if (( FAILS > 0 )); then
  echo "${R}${B}${FAILS} FAIL${N}, ${WARNS} WARN - fix the FAILs before building the harness."
  exit 1
elif (( WARNS > 0 )); then
  echo "${Y}${B}0 FAIL, ${WARNS} WARN${N} - usable; read the WARNs."
else
  echo "${G}${B}All checks passed.${N}"
fi
