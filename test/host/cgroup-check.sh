#!/usr/bin/env bash
# cgroup-check.sh - tests the resource-pool design on this host with throwaway units:
#   head container in slice  hct-<pid>.slice     (the pool: 256M memory, 64 tasks, 1 CPU)
#   child container in slice hct-<pid>-c1.slice  (nested inside the pool: 200M own limit)
# Checks: Quadlet [Service] Slice= placement, nested slices, the kernel capping the SUM of
# head + child memory, the child's own limit, the shared task (pids) limit, CPU quota set,
# stopping the pool slice stopping the whole subtree, and Quadlet reading units through a
# symlinked directory (the planned data/quadlet layout).
#
# Usage: ./cgroup-check.sh [--keep]
# Exit code: 0 = all good, 1 = at least one FAIL. Cleans up after itself (trap).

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
  else echo "${G}${B}All cgroup checks passed.${N}"; fi
}

ID="hct-$$"
POOL="$ID.slice"            # nests under hct.slice (created implicitly by systemd)
CHILD_SLICE="$ID-c1.slice"  # nests under $POOL because of the name
HEAD="$ID-head"
CHILD="$ID-child"
IMAGE="localhost/$ID-tools:latest"
UNITDIR="$HOME/.config/systemd/user"
DDIR="$HOME/.local/share/$ID"                         # stands in for harness/data
QLINK="$HOME/.config/containers/systemd/$ID"           # symlink -> $DDIR/quadlet
MB=$((1024 * 1024))

cleanup() {
  (( KEEP )) && { echo; info "--keep: left $QLINK, $DDIR, $UNITDIR/$ID*.slice, image $IMAGE"; return; }
  systemctl --user stop "$HEAD.service" "$CHILD.service" "$CHILD_SLICE" "$POOL" >/dev/null 2>&1
  rm -f "$QLINK" "$UNITDIR/$POOL" "$UNITDIR/$CHILD_SLICE"
  systemctl --user daemon-reload >/dev/null 2>&1
  systemctl --user reset-failed "$HEAD.service" "$CHILD.service" >/dev/null 2>&1
  podman rm -f -t 0 "$HEAD" "$CHILD" >/dev/null 2>&1
  podman rmi -f "$IMAGE" >/dev/null 2>&1
  rm -rf "$DDIR"
}
trap cleanup EXIT INT TERM

active() { [[ "$(systemctl --user is-active "$1" 2>/dev/null)" == "active" ]]; }
wait_for() { local t=$1; shift; for ((i = 0; i < t; i++)); do "$@" && return 0; sleep 1; done; return 1; }
cg_dir() { echo "/sys/fs/cgroup$(systemctl --user show -p ControlGroup --value "$1" 2>/dev/null)"; }
cg_read() { cat "$(cg_dir "$1")/$2" 2>/dev/null; }
cg_event() { awk -v k="$3" '$1 == k {print $2}' "$(cg_dir "$1")/$2" 2>/dev/null; }
# alloc <container> <MiB> <seconds>: hold that much touched memory, exit code 137 = OOM-killed
alloc() {
  podman exec "$1" python3 -c "import time; b = b'x' * ($2 * $MB); time.sleep($3)" >/dev/null 2>&1
}

# =====================================================================
section "Prerequisites"
# =====================================================================
have podman || { fail "podman missing"; summary; }
systemctl --user show-environment >/dev/null 2>&1 && pass "systemd --user reachable" \
  || { fail "no systemd user session"; summary; }
QUADLET=""
for q in /usr/libexec/podman/quadlet /usr/lib/podman/quadlet; do [[ -x "$q" ]] && { QUADLET="$q"; break; }; done
[[ -n "$QUADLET" ]] && pass "quadlet generator: $QUADLET" || { fail "quadlet generator not found"; summary; }

USER_CG="/sys/fs/cgroup/user.slice/user-$UID.slice/user@$UID.service"
SUBTREE="$(cat "$USER_CG/cgroup.subtree_control" 2>/dev/null)"
for c in memory pids cpu; do
  [[ " $SUBTREE " == *" $c "* ]] && pass "controller '$c' available to your user manager" \
    || fail "controller '$c' not delegated to user@$UID.service ($SUBTREE)"
done
(( FAILS )) && summary

# =====================================================================
section "Build test image and write units"
# =====================================================================
mkdir -p "$DDIR/build" "$DDIR/quadlet" "$UNITDIR" "$(dirname "$QLINK")"
printf 'FROM docker.io/library/alpine:latest\nRUN apk add --no-cache python3\n' > "$DDIR/build/Containerfile"
if podman build -q -t "$IMAGE" "$DDIR/build" >/dev/null 2>&1; then pass "test image built (alpine + python3)"
else fail "could not build test image (needs internet once)"; summary; fi

# the pool: what a head session with spawn=yes would own
cat > "$UNITDIR/$POOL" <<EOF
[Unit]
Description=cgroup-check pool (head session + children)
[Slice]
MemoryMax=256M
MemorySwapMax=0
TasksMax=64
CPUQuota=100%
EOF
# the child's slice: nested inside the pool by its name, own limit below the pool
cat > "$UNITDIR/$CHILD_SLICE" <<EOF
[Unit]
Description=cgroup-check child slice (inside the pool)
[Slice]
MemoryMax=200M
MemorySwapMax=0
EOF

for who in head child; do
  slice="$POOL"; [[ "$who" == child ]] && slice="$CHILD_SLICE"
  cat > "$DDIR/quadlet/$ID-$who.container" <<EOF
[Unit]
Description=cgroup-check $who container

[Container]
ContainerName=$ID-$who
Image=$IMAGE
Network=none
DropCapability=all
NoNewPrivileges=true
Exec=sleep infinity

[Service]
Slice=$slice
EOF
done
pass "slice units in $UNITDIR, container units in $DDIR/quadlet"

# =====================================================================
section "Quadlet through a symlinked directory (planned data/quadlet layout)"
# =====================================================================
ln -s "$DDIR/quadlet" "$QLINK"
DRY="$("$QUADLET" -dryrun -user 2>&1)"
if grep -q "$ID-head" <<<"$DRY" && grep -q "$ID-child" <<<"$DRY"; then
  pass "Quadlet reads units through the symlink $QLINK -> $DDIR/quadlet"
else
  warn "Quadlet ignored the symlinked directory - copying the units instead"
  rm -f "$QLINK"; mkdir -p "$QLINK"; cp "$DDIR/quadlet/"*.container "$QLINK/"
  info "   => harness should copy (or 'podman quadlet install') instead of symlinking"
fi
grep -A40 "$ID-head" <<<"$DRY" | grep -q "^Slice=$POOL" \
  && pass "[Service] Slice= kept in the generated unit" || warn "could not confirm Slice= in the dry-run output"

# =====================================================================
section "Start and placement"
# =====================================================================
systemctl --user daemon-reload
systemctl --user start "$HEAD.service" "$CHILD.service" \
  && pass "head and child containers started" || { fail "units did not start"; \
  journalctl --user -u "$HEAD.service" -u "$CHILD.service" -n 10 --no-pager | sed 's/^/         /'; summary; }
wait_for 20 active "$HEAD.service"; wait_for 20 active "$CHILD.service"

HEAD_CG="$(cat "/proc/$(podman inspect -f '{{.State.Pid}}' "$HEAD")/cgroup" 2>/dev/null)"
CHILD_CG="$(cat "/proc/$(podman inspect -f '{{.State.Pid}}' "$CHILD")/cgroup" 2>/dev/null)"
[[ "$HEAD_CG" == *"/$POOL/"* ]] && pass "head container runs inside $POOL" \
  || fail "head container not in the pool: $HEAD_CG"
[[ "$CHILD_CG" == *"/$POOL/$CHILD_SLICE/"* ]] && pass "child container runs inside $POOL/$CHILD_SLICE (nested)" \
  || fail "child container not nested in the pool: $CHILD_CG"

[[ "$(cg_read "$POOL" memory.max)" == "$((256 * MB))" ]] && pass "pool memory.max = 256M" \
  || fail "pool memory.max = $(cg_read "$POOL" memory.max)"
[[ "$(cg_read "$CHILD_SLICE" memory.max)" == "$((200 * MB))" ]] && pass "child memory.max = 200M" \
  || fail "child memory.max = $(cg_read "$CHILD_SLICE" memory.max)"
[[ "$(cg_read "$POOL" pids.max)" == "64" ]] && pass "pool pids.max = 64" || fail "pool pids.max = $(cg_read "$POOL" pids.max)"
[[ "$(cg_read "$POOL" cpu.max)" == "100000 100000" ]] && pass "pool cpu.max = 1 CPU" \
  || warn "pool cpu.max = $(cg_read "$POOL" cpu.max)"

# =====================================================================
section "Memory: does the kernel cap the SUM?"
# =====================================================================
alloc "$CHILD" 150 1 && pass "child alone can use 150M (below its 200M and the 256M pool)" \
  || fail "child could not use 150M on its own"
alloc "$CHILD" 230 1; rc=$?
(( rc != 0 )) && pass "child cannot use 230M - its own 200M limit holds (exit $rc)" \
  || fail "child used 230M despite MemoryMax=200M"

OOM_BEFORE="$(cg_event "$POOL" memory.events oom_kill)"; OOM_BEFORE="${OOM_BEFORE:-0}"
alloc "$HEAD" 150 12 & HEAD_JOB=$!
sleep 4
alloc "$CHILD" 150 4; CHILD_RC=$?
wait "$HEAD_JOB"; HEAD_RC=$?
OOM_AFTER="$(cg_event "$POOL" memory.events oom_kill)"; OOM_AFTER="${OOM_AFTER:-0}"
info "head 150M -> exit $HEAD_RC, child 150M -> exit $CHILD_RC, pool oom_kill $OOM_BEFORE -> $OOM_AFTER"
if (( HEAD_RC != 0 || CHILD_RC != 0 )) && (( OOM_AFTER > OOM_BEFORE )); then
  pass "150M + 150M > 256M pool: the kernel killed one of them - the pool is shared, not added up"
else
  fail "head and child together used 300M inside a 256M pool"
fi

# =====================================================================
section "Tasks: one shared pids budget"
# =====================================================================
PIDS_BEFORE="$(cg_event "$POOL" pids.events max)"; PIDS_BEFORE="${PIDS_BEFORE:-0}"
podman exec "$CHILD" sh -c 'n=0; for i in $(seq 100); do sleep 5 & n=$((n+1)); done 2>/dev/null; wait' >/dev/null 2>&1
PIDS_AFTER="$(cg_event "$POOL" pids.events max)"; PIDS_AFTER="${PIDS_AFTER:-0}"
(( PIDS_AFTER > PIDS_BEFORE )) \
  && pass "child hit the pool's 64-task limit (pids.events max $PIDS_BEFORE -> $PIDS_AFTER)" \
  || fail "child started 100 processes inside a 64-task pool"

# =====================================================================
section "Kill switch: stopping the pool stops the subtree"
# =====================================================================
systemctl --user stop "$POOL"
wait_for 20 bash -c "! systemctl --user is-active --quiet $HEAD.service && ! systemctl --user is-active --quiet $CHILD.service" \
  && pass "stopping $POOL stopped head and child" || fail "containers still running after the pool slice stopped"

summary
