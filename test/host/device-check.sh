#!/usr/bin/env bash
# device-check.sh - can a rootless, hardened session use a host device such as /dev/ttyACM0?
#
# The device attribute is "fixed" (only you grant it) with opt-in inheritance - that is policy,
# not tested here. This tests the mechanics: rootless Podman passes the device in, and the
# container can open it with our hardening (--cap-drop all, no-new-privileges, --network none).
# Serial devices usually belong to group "dialout" (Fedora/Ubuntu) or "uucp" (Arch); rootless
# containers only keep that group with --group-add keep-groups.
#
# Usage: ./device-check.sh [--device /dev/ttyACM0]
# Opens the device read/write without sending anything. Cleans up after itself.

set -uo pipefail
DEV="/dev/ttyACM0"
[[ "${1:-}" == "--device" ]] && DEV="${2:?--device needs a path}"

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
  else echo "${G}${B}All device checks passed.${N}"; fi
}

IMAGE="docker.io/library/alpine:latest"
HARDEN=(--rm --network none --cap-drop all --security-opt no-new-privileges)
# open the device for reading and writing without sending data; exit 0 if that works
OPEN_RW="exec 3<>$DEV && echo opened"

# =====================================================================
section "Host side"
# =====================================================================
command -v podman >/dev/null || { fail "podman missing"; summary; }
if [[ ! -e "$DEV" ]]; then
  warn "$DEV does not exist - plug the device in, or pass --device <path>"; summary
fi
GROUP="$(stat -c %G "$DEV")"; MODE="$(stat -c %a "$DEV")"
info "$DEV: owner $(stat -c %U "$DEV"), group $GROUP, mode $MODE"
if id -nG | tr ' ' '\n' | grep -qx "$GROUP"; then
  pass "your user is in group '$GROUP'"
else
  fail "your user is not in group '$GROUP' (sudo usermod -aG $GROUP $(id -un), then log in again)"
fi
if (exec 3<>"$DEV") 2>/dev/null; then pass "you can open $DEV on the host"
else fail "you cannot open $DEV on the host - containers won't either"; fi
(( FAILS )) && summary
podman image exists "$IMAGE" || podman pull -q "$IMAGE" >/dev/null 2>&1

# =====================================================================
section "Inside a hardened rootless session"
# =====================================================================
if podman run "${HARDEN[@]}" --device "$DEV" "$IMAGE" sh -c "$OPEN_RW" >/dev/null 2>&1; then
  pass "works with --device alone"
else
  info "with --device alone: no access (expected: the '$GROUP' group is not kept)"
fi

if OUT="$(podman run "${HARDEN[@]}" --device "$DEV" --group-add keep-groups "$IMAGE" sh -c "$OPEN_RW" 2>&1)"; then
  pass "works with --device + --group-add keep-groups ($OUT)"
  info "=> Quadlet: AddDevice=$DEV and GroupAdd=keep-groups (only on sessions granted the device)"
else
  fail "no access even with keep-groups: $OUT"
  info "keep-groups needs the crun runtime: podman info --format '{{.Host.OCIRuntime.Name}}'"
fi

podman run "${HARDEN[@]}" "$IMAGE" sh -c "test -e $DEV" >/dev/null 2>&1 \
  && fail "$DEV is visible in a session that was not granted it" \
  || pass "a session without the attribute does not see $DEV"

summary
